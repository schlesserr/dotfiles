#!/bin/bash
# Screen lock of the i3 session (Arch). Policy, decisions and manual checks:
# docs/lockscreen.md in the dotfiles repository.
#
#   lockscreen.sh start      from the i3 config, once per session: validate the
#                            logind session, take the session lock and
#                            supervise xss-lock, the only component that
#                            starts the locker
#   lockscreen.sh stop       stop that supervisor and its xss-lock on purpose
#   lockscreen.sh lock       manual lock ($mod+Shift+comma): ask logind, then
#                            confirm that the locker grabbed the keyboard
#   lockscreen.sh locker     the command xss-lock runs: exec i3lock
#                            (i3lock-color) in the foreground with the
#                            betterlockscreen look
#   lockscreen.sh check      operational check of the running session: exit 0
#                            only when a supervised xss-lock serves it and
#                            holds the sleep delay lock; locks nothing
#   lockscreen.sh preflight  pre-installation diagnosis: session, tools, look;
#                            does not need (nor prove) a running xss-lock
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

log() {
    # stderr (the tty of the display manager) and the journal:
    # journalctl -t lockscreen
    err "$*"
    logger -t lockscreen -p user.warning -- "$*" >/dev/null 2>&1 || true
}

case "$0" in
    /*) SELF="$0" ;;
    *) SELF="$PWD/$0" ;;
esac

# Same path betterlockscreen -l dim uses (it renders it with -u).
LOCK_IMAGE="${XDG_CACHE_HOME:-$HOME/.cache}/betterlockscreen/current/lock_dim.png"

# Polling steps of 0.2 s.
START_TRIES=15  # 3 s for xss-lock to start the locker after lock-session
GRAB_TRIES=75   # 15 s for i3lock to grab (it gives up after 10000 tries: seconds)
READY_TRIES=25  # 5 s for a restarted xss-lock to take its sleep delay lock
STOP_TRIES=25   # 5 s for a stopped supervisor to release the session lock
MAX_RESTARTS=3  # unexpected xss-lock exits handled per session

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

locked_hint() {
    # locked_hint ID -> LockedHint of the session (yes/no), empty on error.
    loginctl show-session "$1" -p LockedHint --value 2>/dev/null
}

# --------------------------------------------------------- processes ----

xss_locks() {
    # xss_locks ID -> one "PID serving|unknown" line per xss-lock of this
    # user that serves session ID (--session ID) or may serve it (no
    # --session: xss-lock then takes the session of its own cgroup). An
    # xss-lock with --session of another session is not listed. 2 when
    # pgrep fails.
    local out pid cmd
    out=$(pgrep -u "$UID" -a -x xss-lock 2>/dev/null)
    case $? in 0|1) ;; *) return 2 ;; esac
    while read -r pid cmd; do
        [ -n "$pid" ] || continue
        case " $cmd " in
            *" --session $1 "*|*" --session=$1 "*) printf '%s serving\n' "$pid" ;;
            *" --session "*|*" --session="*) ;;
            *) printf '%s unknown\n' "$pid" ;;
        esac
    done <<EOF
$out
EOF
}

serving_xss_lock() {
    # serving_xss_lock ID -> the pid of the only xss-lock that serves
    # session ID; 1 when there is none, more than one, or one that may
    # serve it without naming it.
    local list
    list=$(xss_locks "$1") || return 1
    case "$list" in
        *[!0-9a-z\ ]*) return 1 ;;  # more than one line
        *" serving") printf '%s\n' "${list%% *}" ;;
        *) return 1 ;;
    esac
}

child_i3lock() {
    # child_i3lock PID -> the first i3lock of this user whose parent is PID.
    local out
    out=$(pgrep -u "$UID" -P "$1" -x i3lock 2>/dev/null) || return 1
    printf '%s\n' "${out%%[!0-9]*}"
}

has_sleep_inhibitor() {
    # has_sleep_inhibitor PID -> 0 when logind lists a "sleep" inhibitor in
    # "delay" mode of this user held by PID (what xss-lock takes with
    # --transfer-sleep-lock). 2 when logind cannot be asked.
    local out str='"([^"\\]|\\.)*"'
    out=$(busctl --json=short call org.freedesktop.login1 /org/freedesktop/login1 \
        org.freedesktop.login1.Manager ListInhibitors 2>/dev/null) || return 2
    printf '%s\n' "$out" | grep -Eq '\["sleep",'"$str,$str"',"delay",'"$UID,$1"'\]'
}

# ------------------------------------------------------ session lock ----
# One supervisor per logind session: start takes an exclusive flock on a
# file in XDG_RUNTIME_DIR and holds it (descriptor 9) until it exits; the
# kernel releases it if the supervisor dies. The file holds the
# supervisor's pid. Descriptor 8 only probes the lock.

lock_file() {
    # lock_file ID -> path of the session lock file.
    local d="${XDG_RUNTIME_DIR:-}"
    if [ -z "$d" ] || [ ! -d "$d" ] || [ -L "$d" ] || [ ! -O "$d" ]; then
        err "XDG_RUNTIME_DIR is not a private directory of uid $UID: '$d'"
        return 1
    fi
    printf '%s/lockscreen-session-%s.lock\n' "$d" "$1"
}

supervisor_pid() {
    # supervisor_pid ID -> pid of the lockscreen.sh start holding the lock
    # of session ID; 1 when nobody holds it, 2 when it cannot be probed.
    local f pid=""
    f=$(lock_file "$1" 2>/dev/null) || return 2
    [ -f "$f" ] || return 1
    flock -n 8 8<"$f" 2>/dev/null
    case $? in
        0) return 1 ;;  # acquired (and released at once): nobody holds it
        1) ;;
        *) return 2 ;;
    esac
    read -r pid < "$f" 2>/dev/null
    case "$pid" in
        ''|*[!0-9]*) return 2 ;;
    esac
    printf '%s\n' "$pid"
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
    # Always i3lock, even when another i3lock runs: a process proves no lock
    # (it may be starting, exiting, on another display or unable to grab).
    # The X keyboard grab is exclusive: of two lockers on one display only
    # one locks, the other cannot grab and exits non-zero within seconds,
    # which also releases the sleep delay lock.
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

# ---------------------------------------------------------- supervisor ----

STOP_REQUESTED=""

relock() {
    # relock ID XPID: lock again through the new xss-lock XPID and log only
    # what confirm_lock proves. Called when the previous xss-lock ended
    # without LockedHint=no. That hint proves no lock: xss-lock sets it
    # when it starts the locker (before any grab, even when the spawn
    # fails) and clears it only when it sees the locker end, so it stays
    # yes after a locker that was still grabbing, or from an older
    # xss-lock. This may therefore lock a screen that was not locked: the
    # safe side. xss-lock exposes no readiness signal: its sleep delay lock
    # shows that it reached logind, and the session proxy follows within
    # milliseconds (a lock event before it aborts xss-lock 0.4.0). Without
    # that lock, nothing is asked of logind.
    local i=0
    while ! has_sleep_inhibitor "$2"; do
        [ -z "$STOP_REQUESTED" ] || return 0
        i=$((i + 1))
        if [ "$i" -ge "$READY_TRIES" ]; then
            log "xss-lock $2 shows no sleep delay lock within 5 s (not ready, or logind not answering): screen NOT locked again in session $1"
            return 1
        fi
        sleep 0.2
    done
    [ -z "$STOP_REQUESTED" ] || return 0
    sleep 1
    if ! loginctl lock-session "$1"; then
        log "loginctl lock-session $1 failed after the restart: screen NOT locked again"
        return 1
    fi
    confirm_lock "$2"
    case $? in
        0) log "screen locked again in session $1 (the locker grabbed the keyboard)" ;;
        1) log "xss-lock $2 started no locker within 3 s: screen NOT locked again in session $1" ;;
        2) log "the new locker exited before it grabbed the keyboard: screen NOT confirmed locked in session $1 (an i3lock left by the old xss-lock may still hold it)" ;;
        *) log "the new locker did not confirm its keyboard grab within 15 s: the screen may NOT be locked in session $1" ;;
    esac
}

session_gone() {
    # session_gone ID -> 0 when logind proves that session ID ended: it is
    # closing, or a session list it returned lacks it. 1 while it exists,
    # 2 when logind cannot tell (no answer, or listed but unreadable).
    local state list sid
    if state=$(loginctl show-session "$1" -p State --value 2>/dev/null); then
        case "$state" in
            closing) return 0 ;;
            '') return 2 ;;
            *) return 1 ;;
        esac
    fi
    list=$(loginctl list-sessions --no-legend 2>/dev/null) || return 2
    while read -r sid _; do
        [ "$sid" != "$1" ] || return 2
    done <<EOF
$list
EOF
    return 0
}

supervise() {
    # supervise ID: run xss-lock for session ID, restart it after an
    # unexpected exit at most MAX_RESTARTS times, stop quietly at logout or
    # on request. Exit 1 (the i3 nagbar) when giving up.
    local id="$1" restarts=0 status xpid hint again=""

    trap 'STOP_REQUESTED=1' TERM INT HUP
    while :; do
        # Descriptor 9 (the session lock) stays with the supervisor only.
        xss-lock --verbose --session "$id" --transfer-sleep-lock -- "$SELF" locker 9>&- &
        xpid=$!
        [ -z "$again" ] || relock "$id" "$xpid"
        status=0
        [ -n "$STOP_REQUESTED" ] || { wait "$xpid"; status=$?; }
        if [ -n "$STOP_REQUESTED" ]; then
            # Asked to stop (lockscreen.sh stop, or the session is torn
            # down): end xss-lock too, so none is left unsupervised.
            kill -TERM "$xpid" 2>/dev/null
            wait "$xpid" 2>/dev/null
            err "stopped (session $id)"
            exit 0
        fi
        # xss-lock ended by itself: SIGTERM/SIGINT/SIGHUP (status 0, the
        # locker killed), a crash, or the end of the X session (status 1).
        # Lock again unless logind says no locker of it was running.
        hint=$(locked_hint "$id")
        again=""
        [ "$hint" = no ] || again=1
        sleep 2
        [ -z "$STOP_REQUESTED" ] || exit 0
        # Only a proven end of the session is a logout; when logind cannot
        # tell, the exit counts as unexpected (bounded by MAX_RESTARTS).
        session_gone "$id"
        case $? in
            0) err "xss-lock ended (status $status) with session $id: logout"
               exit 0 ;;
            2) log "xss-lock ended (status $status) and logind cannot tell whether session $id still exists: not taken for a logout" ;;
        esac
        if [ "$restarts" -ge "$MAX_RESTARTS" ]; then
            log "xss-lock ended (status $status) after $MAX_RESTARTS restarts: giving up, screen lock NOT active in session $id"
            exit 1
        fi
        restarts=$((restarts + 1))
        log "xss-lock ended unexpectedly (status $status) in session $id: restart $restarts of $MAX_RESTARTS${again:+, LockedHint ${hint:-unknown}: locking again}"
    done
}

# ------------------------------------------------------------ commands ----

cmd_start() {
    local id f c found pid kind
    id=$(session_id) || exit 1
    for c in xss-lock flock; do
        if ! command -v "$c" >/dev/null 2>&1; then
            err "$c not found"
            exit 1
        fi
    done
    f=$(lock_file "$id") || exit 1
    if ! exec 9<>"$f"; then
        err "cannot open $f"
        exit 1
    fi
    # Atomic: of two concurrent starts for this session, one gets the lock.
    if ! flock -n 9; then
        err "another lockscreen.sh start supervises session $id: not starting another"
        exit 1
    fi
    # An xss-lock started outside this script for this session (or for an
    # unknown one) would answer the same events.
    if ! found=$(xss_locks "$id"); then
        err "pgrep failed: cannot tell whether xss-lock already runs"
        exit 1
    fi
    if [ -n "$found" ]; then
        while read -r pid kind; do
            err "xss-lock $pid already runs ($kind for session $id): not starting another"
        done <<EOF
$found
EOF
        exit 1
    fi
    printf '%s\n' "$$" > "$f"
    supervise "$id"
}

cmd_stop() {
    local id sup i=0
    id=$(session_id) || exit 1
    sup=$(supervisor_pid "$id")
    case $? in
        0) ;;
        1) err "no lockscreen.sh start supervises session $id"; exit 1 ;;
        *) err "cannot probe the session lock of session $id: nothing stopped"; exit 1 ;;
    esac
    kill -TERM "$sup" || exit 1
    # Stopped only once the lock is seen free; a failed probe proves nothing.
    while [ "$i" -lt "$STOP_TRIES" ]; do
        supervisor_pid "$id" >/dev/null
        case $? in
            0) ;;
            1) err "stopped: session $id has no automatic screen lock now"
               exit 0 ;;
            *) err "cannot probe the session lock of session $id after SIGTERM to $sup: stop NOT confirmed"
               exit 1 ;;
        esac
        i=$((i + 1))
        sleep 0.2
    done
    err "supervisor $sup still holds session $id"
    exit 1
}

confirm_lock() {
    # confirm_lock XPID -> whether the locker of xss-lock XPID locked:
    # 0 yes: the locker (the i3lock child of XPID, after exec) forked its
    #   raise-window child, which i3lock does only once it has grabbed the
    #   keyboard and the pointer (i3lock-color 2.13.c.5, i3lock.c main())
    # 1 no locker started; 2 the locker exited first; 3 not confirmed
    local xpid="$1" lpid="" i=0
    while [ "$i" -lt "$START_TRIES" ]; do
        lpid=$(child_i3lock "$xpid") && break
        lpid=""
        i=$((i + 1))
        sleep 0.2
    done
    [ -n "$lpid" ] || return 1
    i=0
    while [ "$i" -lt "$GRAB_TRIES" ]; do
        child_i3lock "$lpid" >/dev/null && return 0
        [ "$(child_i3lock "$xpid")" = "$lpid" ] || return 2
        i=$((i + 1))
        sleep 0.2
    done
    return 3
}

lock_failed() {
    # lock_failed TYPE MESSAGE -> journal and nagbar (blocks until closed).
    log "manual lock: $2"
    i3-nagbar -t "$1" -m "Manual screen lock: $2. Run ~/.config/i3/lockscreen.sh check" >/dev/null 2>&1
    exit 1
}

lock_directly() {
    # The locker as a child (not exec): its exit status tells the outcome.
    # i3lock --nofork exits 0 only after an unlock with the password.
    local st
    "$SELF" locker
    st=$?
    [ "$st" -ne 0 ] || exit 0
    lock_failed error "i3lock exited with status $st, the screen was NOT locked by it"
}

cmd_lock() {
    local id xpid
    if ! id=$(session_id); then
        log "manual lock: no valid session, locking directly"
        lock_directly
    fi
    if ! xpid=$(serving_xss_lock "$id"); then
        log "manual lock: no single xss-lock serves session $id, locking directly"
        lock_directly
    fi
    if ! loginctl lock-session "$id"; then
        log "manual lock: loginctl lock-session $id failed, locking directly"
        lock_directly
    fi
    confirm_lock "$xpid"
    case $? in
        0) exit 0 ;;
        1) log "manual lock: xss-lock $xpid started no locker within 3 s, locking directly"
           lock_directly ;;
        2) lock_failed warning "the locker exited before it grabbed the keyboard; if you did not unlock it, the screen was NOT locked" ;;
        *) lock_failed warning "the locker did not confirm its keyboard grab within 15 s; the screen may NOT be locked" ;;
    esac
}

# ---------------------------------------------------------- diagnosis ----

say() {
    # say STATUS TEXT: one diagnosis line; STATUS ok, FAIL, note or empty.
    printf '%-5s%s\n' "$1" "$2"
}

diagnose_base() {
    # Session, tools and look. Sets DIAG_ID (empty for an invalid session)
    # and DIAG_RC.
    local c q line f
    DIAG_ID="" DIAG_RC=0
    say "" "script $SELF"
    if DIAG_ID=$(session_id); then
        say ok "session $DIAG_ID: x11, local, uid $UID, DISPLAY $DISPLAY"
        if f=$(lock_file "$DIAG_ID"); then
            say ok "session lock file $f"
        else
            say FAIL "no private XDG_RUNTIME_DIR for the session lock"
            DIAG_RC=1
        fi
    else
        DIAG_ID=""
        say FAIL "session invalid: start refuses, lock locks directly"
        DIAG_RC=1
    fi
    for c in xss-lock i3lock loginctl pgrep flock busctl logger i3-nagbar; do
        if command -v "$c" >/dev/null 2>&1; then
            say ok "$c installed"
        else
            say FAIL "$c NOT INSTALLED"
            DIAG_RC=1
        fi
    done
    command -v i3lock >/dev/null 2>&1 || return 0
    locker_args
    if [ "$LOCKER_FLAVOR" = i3lock-color ]; then
        say ok "i3lock is i3lock-color: themed lock screen"
    else
        say FAIL "i3lock is not i3lock-color: plain lock screen"
        DIAG_RC=1
    fi
    if [ -n "$LOCKER_IMAGE" ]; then
        say ok "image $LOCKER_IMAGE"
    else
        say FAIL "image missing or invalid ($LOCK_IMAGE): black background"
        DIAG_RC=1
    fi
    line="i3lock"
    for q in "${LOCKER_ARGS[@]}"; do
        line="$line $(printf '%q' "$q")"
    done
    say "" "locker: $line"
}

cmd_preflight() {
    # Can "start" run in this session? Proves nothing about a running lock.
    local found pid kind
    diagnose_base
    if [ -n "$DIAG_ID" ] && found=$(xss_locks "$DIAG_ID") && [ -n "$found" ]; then
        while read -r pid kind; do
            say note "xss-lock $pid already runs ($kind for session $DIAG_ID): start refuses until it stops"
        done <<EOF
$found
EOF
    fi
    say note "preflight only: it does not prove that this session is protected (run check)"
    return "$DIAG_RC"
}

cmd_check() {
    # Is this session protected now? 0 only when every line is ok.
    local id sup found xpid="" pid kind rc
    diagnose_base
    rc=$DIAG_RC
    id=$DIAG_ID
    if [ -z "$id" ]; then
        say FAIL "NOT protected: no valid session"
        return 1
    fi
    sup=$(supervisor_pid "$id")
    case $? in
        0) say ok "supervisor lockscreen.sh start, pid $sup" ;;
        1) say FAIL "no lockscreen.sh start supervises session $id"; sup=""; rc=1 ;;
        *) say FAIL "cannot probe the session lock: supervisor unknown"; sup=""; rc=1 ;;
    esac
    if ! found=$(xss_locks "$id"); then
        say FAIL "NOT verified: pgrep failed"
        return 1
    fi
    while read -r pid kind; do
        [ -n "$pid" ] || continue
        if [ "$kind" = serving ] && [ -z "$xpid" ]; then
            xpid=$pid
        else
            say FAIL "xss-lock $pid also runs ($kind for session $id)"
            rc=1
        fi
    done <<EOF
$found
EOF
    if [ -z "$xpid" ]; then
        say FAIL "NOT protected: no xss-lock serves session $id"
        return 1
    fi
    if [ -n "$sup" ] && [ "$(pgrep -u "$UID" -P "$sup" -x xss-lock 2>/dev/null)" = "$xpid" ]; then
        say ok "xss-lock $xpid serves session $id under the supervisor"
    else
        say FAIL "xss-lock $xpid serves session $id but is not supervised: no restart, no nagbar"
        rc=1
    fi
    if has_sleep_inhibitor "$xpid"; then
        say ok "xss-lock $xpid holds the sleep delay lock (locks before suspend)"
    else
        say FAIL "xss-lock $xpid holds no sleep delay lock: suspend may not wait for the lock"
        rc=1
    fi
    return "$rc"
}

case "${1:-}" in
    start) cmd_start ;;
    stop) cmd_stop ;;
    lock) cmd_lock ;;
    locker) cmd_locker ;;
    check) cmd_check; exit $? ;;
    preflight) cmd_preflight; exit $? ;;
    *)
        printf 'usage: %s start|stop|lock|locker|check|preflight\n' "${0##*/}" >&2
        exit 2
        ;;
esac
