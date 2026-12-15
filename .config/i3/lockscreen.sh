#!/bin/bash
# Screen lock of the i3 session (Arch). Policy, decisions and manual checks:
# docs/lockscreen.md in the dotfiles repository.
#
#   lockscreen.sh start    from the i3 config, once per session: validate the
#                          logind session of this X session and exec xss-lock,
#                          the only component that starts the locker
#   lockscreen.sh lock     manual lock ($mod+Shift+comma): ask logind to lock
#                          the session, so xss-lock starts the locker
#   lockscreen.sh locker   the command xss-lock runs: exec i3lock (i3lock-color)
#                          in the foreground with the betterlockscreen look
#   lockscreen.sh check    print what start and locker would do; locks nothing
#
# Never forks the locker: xss-lock waits for it, kills it on a forced unlock
# and, before sleep, hands it the logind delay lock in XSS_SLEEP_LOCK_FD,
# which i3lock closes once the lock screen is mapped. "locker" therefore
# replaces itself with i3lock (exec) and leaves that descriptor alone. No
# X screen saver or DPMS timer is changed here.

set -u

err() {
    printf 'lockscreen: %s\n' "$*" >&2
}

case "$0" in
    /*) SELF="$0" ;;
    *) SELF="$PWD/$0" ;;
esac

# Same path betterlockscreen -l dim uses (it renders it with -u).
LOCK_IMAGE="${XDG_CACHE_HOME:-$HOME/.cache}/betterlockscreen/current/lock_dim.png"

# Look of `betterlockscreen -l dim` (betterlockscreen 4.4.0, lock()), with the
# values of ~/.config/betterlockscreen/betterlockscreenrc (not versioned).
# Names as in that file. On 14/12/2026 these values were the betterlockscreen
# defaults; the comparison command is in docs/lockscreen.md.
display_on=0
bgcolor=000000ff
ringcolor=ffffffff
insidecolor=00000000
separatorcolor=00000000
ringvercolor=ffffffff
insidevercolor=00000000
ringwrongcolor=ffffffff
insidewrongcolor=d23c3dff
timecolor=ffffffff
time_format='%H:%M:%S'
greetercolor=ffffffff
layoutcolor=ffffffff
keyhlcolor=d23c3dff
bshlcolor=d23c3dff
locktext='Type password to unlock...'
veriftext='Verifying...'
verifcolor=ffffffff
wrongtext='Failure!'
wrongcolor=d23c3dff
modifcolor=d23c3dff
font=sans-serif
fontlg=32
fontmd=16
fontsm=12

# ------------------------------------------------------------ session ----

session_id() {
    # Print the logind session id of this X session, taken from
    # XDG_SESSION_ID (set by pam_systemd for the display manager's session
    # and inherited by i3) and checked against logind. Anything else is
    # refused: xss-lock 0.4.0 aborts on its first lock event when its
    # --session does not resolve.
    local id="${XDG_SESSION_ID:-}" props line key value
    local s_id="" s_user="" s_type="" s_class="" s_remote="" s_state="" s_display=""

    case "$id" in
        '') err "XDG_SESSION_ID is not set"; return 1 ;;
        *[!A-Za-z0-9]*) err "XDG_SESSION_ID is not a logind session id: '$id'"; return 1 ;;
    esac
    if [ -z "${DISPLAY:-}" ]; then
        err "DISPLAY is not set"
        return 1
    fi
    if ! props=$(loginctl show-session "$id" -p Id -p User -p Type -p Class -p Remote -p State -p Display 2>/dev/null); then
        err "logind has no session '$id'"
        return 1
    fi
    while IFS= read -r line; do
        key=${line%%=*}
        value=${line#*=}
        case "$key" in
            Id) s_id=$value ;;
            User) s_user=$value ;;
            Type) s_type=$value ;;
            Class) s_class=$value ;;
            Remote) s_remote=$value ;;
            State) s_state=$value ;;
            Display) s_display=$value ;;
        esac
    done <<EOF
$props
EOF

    if [ "$s_id" != "$id" ]; then
        err "logind returned session '$s_id' for '$id'"
        return 1
    fi
    if [ "$s_user" != "$UID" ]; then
        err "session $id belongs to uid '$s_user', not $UID"
        return 1
    fi
    if [ "$s_type" != x11 ]; then
        err "session $id has type '$s_type', not x11"
        return 1
    fi
    if [ "$s_class" != user ]; then
        err "session $id has class '$s_class', not user"
        return 1
    fi
    if [ "$s_remote" != no ]; then
        err "session $id is remote"
        return 1
    fi
    case "$s_state" in
        active|online) ;;
        *) err "session $id is in state '$s_state'"; return 1 ;;
    esac
    # logind knows the display only when the display manager registered it.
    if [ -n "$s_display" ] && [ "$s_display" != "$DISPLAY" ]; then
        err "session $id is on display '$s_display', not '$DISPLAY'"
        return 1
    fi
    printf '%s\n' "$id"
}

running() {
    # running PGREP-ARGS... -> 0 when pgrep finds a process of this user,
    # 1 when it finds none, 2 when pgrep itself fails.
    pgrep -u "$UID" "$@" >/dev/null 2>&1
    case $? in
        0) return 0 ;;
        1) return 1 ;;
        *) return 2 ;;
    esac
}

xss_lock_of() {
    # xss_lock_of ID -> 0 when an xss-lock of this user serves session ID.
    running -f -- "^([^ ]*/)?xss-lock .*--session $1( |\$)"
}

# ------------------------------------------------------------- locker ----

lock_image_ok() {
    # lock_image_ok FILE -> 0 for a readable, non-empty regular file starting
    # with the PNG signature. Keeps i3lock away from what it cannot show: a
    # directory switches it to slideshow mode (it exits when the directory
    # has no image), a FIFO blocks it before the screen is locked. Builtins
    # only.
    local f="$1" sig="" LC_ALL=C
    [ -f "$f" ] && [ -r "$f" ] && [ -s "$f" ] || return 1
    IFS= read -r -d '' -n 8 sig < "$f" 2>/dev/null
    [ "$sig" = $'\x89PNG\r\n\x1a\n' ]
}

i3lock_is_color() {
    # i3lock-color prints "version 2.13.c.5"; upstream i3lock "version 2.15".
    local v
    v=$(i3lock --version 2>&1)
    case "$v" in
        *"version "[0-9]*.c.[0-9]*) return 0 ;;
    esac
    return 1
}

locker_args() {
    # Set LOCKER_ARGS (the i3lock arguments), LOCKER_IMAGE (empty: black
    # background) and LOCKER_FLAVOR (i3lock-color or plain i3lock).
    LOCKER_IMAGE=""
    if lock_image_ok "$LOCK_IMAGE"; then
        LOCKER_IMAGE="$LOCK_IMAGE"
    fi
    if i3lock_is_color; then
        LOCKER_FLAVOR=i3lock-color
        LOCKER_ARGS=(
            --color "$bgcolor"
            -S "$display_on"
            --ind-pos="x+310:y+h-80"
            --radius=25
            --ring-width=5
            --inside-color="$insidecolor"
            --ring-color="$ringcolor"
            --separator-color="$separatorcolor"
            --insidever-color="$insidevercolor"
            --insidewrong-color="$insidewrongcolor"
            --ringver-color="$ringvercolor"
            --ringwrong-color="$ringwrongcolor"
            --line-uses-inside
            --keyhl-color="$keyhlcolor"
            --bshl-color="$bshlcolor"
            --clock --force-clock
            --time-pos="ix-265:iy-10"
            --time-align 1
            --time-str "$time_format"
            --time-color="$timecolor"
            --time-font="$font"
            --time-size="$fontlg"
            --date-str ""
            --greeter-pos="ix-265:iy+12"
            --greeter-align 1
            --greeter-text "$locktext"
            --greeter-color="$greetercolor"
            --greeter-font="$font"
            --greeter-size="$fontmd"
            --layout-pos="ix-265:iy+32"
            --layout-align 1
            --layout-color="$layoutcolor"
            --layout-font="$font"
            --layout-size="$fontsm"
            --verif-pos="ix+35:iy-34"
            --verif-align 2
            --verif-text="$veriftext"
            --verif-color="$verifcolor"
            --verif-font="$font"
            --verif-size="$fontsm"
            --wrong-pos="ix+24:iy-34"
            --wrong-align 2
            --wrong-text="$wrongtext"
            --wrong-color="$wrongcolor"
            --wrong-font="$font"
            --wrong-size="$fontsm"
            --modif-pos="ix+45:iy+43"
            --modif-align 2
            --modif-size="$fontsm"
            --modif-color="$modifcolor"
            --noinput-text=""
            --pass-media-keys
            --pass-screen-keys
            --pass-volume-keys
            --pass-power-keys
            --nofork
        )
        if [ -n "$LOCKER_IMAGE" ]; then
            LOCKER_ARGS=(--image="$LOCKER_IMAGE" "${LOCKER_ARGS[@]}")
        fi
    else
        # Upstream i3lock rejects the i3lock-color options and would exit
        # without locking: lock anyway, plain.
        LOCKER_FLAVOR=i3lock
        LOCKER_ARGS=(--color=000000 --nofork)
        if [ -n "$LOCKER_IMAGE" ]; then
            LOCKER_ARGS=(--image="$LOCKER_IMAGE" "${LOCKER_ARGS[@]}")
        fi
    fi
}

cmd_locker() {
    # Never two lockers: one may come from outside xss-lock (betterlockscreen
    # -l, its systemd unit). Exit 0: the screen is already locked, and before
    # sleep this releases the delay lock at once.
    if running -x i3lock; then
        err "i3lock already running: no second locker"
        exit 0
    fi
    if ! command -v i3lock >/dev/null 2>&1; then
        err "i3lock not found (package i3lock-color): screen NOT locked"
        exit 127
    fi
    locker_args
    if [ -z "$LOCKER_IMAGE" ]; then
        err "lock image missing or invalid ($LOCK_IMAGE): black background"
    fi
    [ "$LOCKER_FLAVOR" = i3lock-color ] || err "i3lock is not i3lock-color: plain lock screen"
    exec i3lock "${LOCKER_ARGS[@]}"
}

# ------------------------------------------------------------ commands ----

cmd_start() {
    local id
    id=$(session_id) || exit 1
    if ! command -v xss-lock >/dev/null 2>&1; then
        err "xss-lock not found"
        exit 1
    fi
    # One xss-lock per user: two would each start a locker on every event.
    if running -x xss-lock; then
        err "xss-lock already running for uid $UID: not starting another"
        exit 1
    fi
    exec xss-lock --verbose --session "$id" --transfer-sleep-lock -- "$SELF" locker
}

cmd_lock() {
    local id
    if id=$(session_id) && xss_lock_of "$id"; then
        loginctl lock-session "$id" && exit 0
        err "loginctl lock-session $id failed: locking directly"
    else
        err "no xss-lock for this session: locking directly"
    fi
    cmd_locker
}

cmd_check() {
    local id rc=0 q
    printf 'script:   %s\n' "$SELF"
    if id=$(session_id); then
        printf 'session:  %s (logind: x11, local, uid %s)\n' "$id" "$UID"
        if xss_lock_of "$id"; then
            printf 'xss-lock: running for session %s\n' "$id"
        else
            printf 'xss-lock: not running for session %s\n' "$id"
        fi
    else
        printf 'session:  INVALID (start would refuse, lock would lock directly)\n'
        rc=1
    fi
    command -v xss-lock >/dev/null 2>&1 || { printf 'xss-lock: NOT INSTALLED\n'; rc=1; }
    if ! command -v i3lock >/dev/null 2>&1; then
        printf 'i3lock:   NOT INSTALLED\n'
        return 1
    fi
    locker_args
    printf 'i3lock:   %s\n' "$LOCKER_FLAVOR"
    [ "$LOCKER_FLAVOR" = i3lock-color ] || rc=1
    if [ -n "$LOCKER_IMAGE" ]; then
        printf 'image:    %s\n' "$LOCKER_IMAGE"
    else
        printf 'image:    missing or invalid (%s): black background\n' "$LOCK_IMAGE"
        rc=1
    fi
    printf 'locker:   i3lock'
    for q in "${LOCKER_ARGS[@]}"; do
        printf ' %q' "$q"
    done
    printf '\n'
    return "$rc"
}

case "${1:-}" in
    start) cmd_start ;;
    lock) cmd_lock ;;
    locker) cmd_locker ;;
    check) cmd_check; exit $? ;;
    *)
        printf 'usage: %s start|lock|locker|check\n' "${0##*/}" >&2
        exit 2
        ;;
esac
