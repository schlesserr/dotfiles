#!/bin/bash
# Screen lock policy (docs/lockscreen.md): the i3 config, and the behaviour
# of .config/i3/lockscreen.sh against recording fakes of loginctl, pgrep,
# xss-lock and i3lock. Nothing is locked and no real session is touched:
# every command the script runs is a fake in the sandbox PATH. i3 -C only
# parses a file. When betterlockscreen is installed, its own lock() runs in
# the sandbox (fake i3lock, fake xset) to prove the same look.

. "$(dirname "$0")/lib/assert.sh"

CONF="$T_REPO/.config/i3/config"
LS="$T_REPO/.config/i3/lockscreen.sh"
code=$(grep -v '^[[:space:]]*#' "$CONF")

# ================================================================ i3 config ===
START_LINE="exec --no-startup-id ~/.config/i3/lockscreen.sh start || i3-nagbar -t error -m 'Screen lock is NOT active: xss-lock did not start or stopped. Run ~/.config/i3/lockscreen.sh check'"
LOCK_LINE='bindsym $mod+Shift+comma exec --no-startup-id ~/.config/i3/lockscreen.sh lock'

assert_eq 1 "$(printf '%s\n' "$code" | grep -c 'lockscreen.sh start' || true)" "one lockscreen.sh start line in the i3 config"
assert_eq 1 "$(printf '%s\n' "$code" | grep -cxF -- "$START_LINE" || true)" \
    "xss-lock is started through lockscreen.sh once per session (exec), with a nagbar when it fails"
assert_eq "" "$(printf '%s\n' "$code" | grep -n 'exec_always.*lockscreen' || true)" "lockscreen.sh start never runs on reload/restart"
assert_eq "" "$(printf '%s\n' "$code" | grep -vxF -- "$START_LINE" | grep -nE '(^|[^-[:alnum:]])xss-lock([^-[:alnum:]]|$)' || true)" \
    "i3 never starts xss-lock directly (only lockscreen.sh validates the session)"
assert_eq "" "$(printf '%s\n' "$code" | grep -nE '(^|[^-[:alnum:]./])i3lock([^-[:alnum:]]|$)' || true)" \
    "i3 never calls i3lock directly"
assert_eq "" "$(printf '%s\n' "$code" | grep -nE 'betterlockscreen[^#]*(-l|--lock|-s|--suspend)([[:space:]]|$)' || true)" \
    "betterlockscreen never locks from i3 (no concurrent locker)"
assert_eq 1 "$(printf '%s\n' "$code" | grep -cxF -- 'exec --no-startup-id betterlockscreen -w dim' || true)" \
    "betterlockscreen still sets the wallpaper"
assert_eq 1 "$(printf '%s\n' "$code" | grep -cxF -- "$LOCK_LINE" || true)" "manual lock goes through logind (lockscreen.sh lock)"
assert_eq 1 "$(printf '%s\n' "$code" | grep -cxF -- 'bindsym $mod+Shift+period exec systemctl suspend' || true)" \
    "suspend binding preserved (xss-lock locks before sleep)"
assert_eq "" "$(printf '%s\n' "$code" | grep -nE '[;,]' | grep -E 'lockscreen' || true)" \
    "no i3 command separator (; or ,) inside the lock lines"

# The idle timeout and DPMS stay at the X server defaults: no dotfile sets them.
timers=$(grep -rnIE --exclude-dir=.git --exclude-dir=docs --exclude-dir=tests \
    '(^|[^[:alnum:]_-])xset([[:space:]]|$)' "$T_REPO" || true)
assert_eq "" "$timers" "no xset in the dotfiles: screen saver and DPMS timers unchanged"

# ============================================================ the script ===
if [ -x "$LS" ]; then t_pass "lockscreen.sh is executable"; else t_fail "lockscreen.sh is executable"; fi
if bash -n "$LS" 2>/dev/null; then t_pass "bash -n lockscreen.sh"; else t_fail "bash -n lockscreen.sh"; fi
assert_eq "#!/bin/bash" "$(head -n 1 "$LS")" "lockscreen.sh runs with bash"
tracked=$(cd "$T_REPO" && git check-ignore -q .config/i3/lockscreen.sh; echo $?)
assert_eq 1 "$tracked" "lockscreen.sh is not ignored by .gitignore (Stow links it)"
ls_code=$(grep -v '^[[:space:]]*#' "$LS")
assert_eq 1 "$(printf '%s\n' "$ls_code" | grep -cE '^[[:space:]]*exec i3lock "\$\{LOCKER_ARGS\[@\]\}"$' || true)" "the locker replaces itself with i3lock (exec)"
assert_eq 1 "$(printf '%s\n' "$ls_code" | grep -cE '^[[:space:]]*exec xss-lock --verbose --session "\$id" --transfer-sleep-lock -- "\$SELF" locker$' || true)" \
    "start replaces itself with xss-lock (exec), explicit session, sleep lock handed to the locker"
assert_eq "" "$(printf '%s\n' "$ls_code" | grep -nE 'XSS_SLEEP_LOCK_FD|[0-9]+[<>]&-|&[[:space:]]*$|disown|nohup|setsid' || true)" \
    "the script never touches XSS_SLEEP_LOCK_FD nor backgrounds a process"
assert_eq "" "$(printf '%s\n' "$ls_code" | grep -nE '(^|[^[:alnum:]_-])(xset|systemctl|sudo|betterlockscreen)([[:space:]]|$)' || true)" \
    "the script changes no timer, unit or betterlockscreen state"

# ----------------------------------------------------------------- fakes ---
UIDN=$(id -u)

fake() {
    # fake NAME BODY -> executable in the sandbox PATH; BODY is bash.
    t_valid_name "$1" || t_abort "invalid fake name: '$1'"
    t_within_sandbox "$T_TMP/bin/$1" || t_abort "fake outside the sandbox: $1"
    printf '#!/bin/bash\nprintf "%%s %%s\\n" %q "$*" >> "$MOCK_LOG"\n%s\n' "$1" "$2" > "$T_TMP/bin/$1"
    chmod 755 "$T_TMP/bin/$1"
}

setup() {
    # Fresh sandbox, session c1 of this user, nothing running, valid image.
    t_sandbox
    export XDG_SESSION_ID=c1 DISPLAY=:0
    unset XSS_SLEEP_LOCK_FD || true
    # loginctl: show-session prints $MOCK_FIX/session-<id> (fails without it);
    # lock-session exits with $FAKE_LOCK_EXIT.
    fake loginctl '
case "$1" in
    show-session) f="$MOCK_FIX/session-$2"; [ -f "$f" ] || { echo "Failed to get session" >&2; exit 1; }; cat "$f" ;;
    lock-session) exit "${FAKE_LOCK_EXIT:-0}" ;;
    *) exit 1 ;;
esac'
    # pgrep: filters $MOCK_FIX/procs ("uid<TAB>comm<TAB>cmdline") like
    # procps: -u uid, -x exact comm, -f extended regex on the command line.
    fake pgrep '
[ -n "${FAKE_PGREP_EXIT:-}" ] && exit "$FAKE_PGREP_EXIT"
u=""; x=""; f=""
while [ $# -gt 0 ]; do
    case "$1" in
        -u) u="$2"; shift 2 ;;
        -x) x=1; shift ;;
        -f) f=1; shift ;;
        --) shift; break ;;
        *) break ;;
    esac
done
pat="$1"; hit=1
[ -f "$MOCK_FIX/procs" ] || exit 1
while IFS="	" read -r pu pc pcmd; do
    [ -z "$u" ] || [ "$pu" = "$u" ] || continue
    if [ -n "$f" ]; then printf "%s\n" "$pcmd" | grep -Eq -- "$pat" || continue
    elif [ -n "$x" ]; then [ "$pc" = "$pat" ] || continue
    else case "$pc" in *"$pat"*) ;; *) continue ;; esac
    fi
    hit=0
done < "$MOCK_FIX/procs"
exit "$hit"'
    # xss-lock and i3lock record argv, pid and the sleep lock descriptor.
    fake xss-lock '
{ printf "pid=%s\n" "$$"; for a in "$@"; do printf "arg=%s\n" "$a"; done; } > "$MOCK_FIX/xss-lock.call"
exit "${FAKE_XSS_EXIT:-0}"'
    fake i3lock '
if [ "${1:-}" = "--version" ]; then
    printf "%s\n" "${FAKE_I3LOCK_VERSION:-i3lock: version 2.13.c.5 © 2010 Michael Stapelberg, © 2015 Cassandra Fox, © 2021 Raymond Li}" >&2
    exit 0
fi
{
    printf "pid=%s\n" "$$"
    printf "fdvar=%s\n" "${XSS_SLEEP_LOCK_FD:-}"
    if [ -n "${XSS_SLEEP_LOCK_FD:-}" ] && { printf "held-by-i3lock\n" >&"$XSS_SLEEP_LOCK_FD"; } 2>/dev/null; then
        printf "fd=open\n"
    else
        printf "fd=closed\n"
    fi
    for a in "$@"; do printf "arg=%s\n" "$a"; done
} > "$MOCK_FIX/i3lock.call"
exit "${FAKE_I3LOCK_EXIT:-0}"'
    session c1
    : > "$MOCK_FIX/procs"
    mkdir -p "$XDG_CACHE_HOME/betterlockscreen/current"
    IMG="$XDG_CACHE_HOME/betterlockscreen/current/lock_dim.png"
    printf '\211PNG\r\n\032\nrest-of-image' > "$IMG"
}

session() {
    # session ID [KEY=VALUE...] -> logind fixture, valid by default.
    local id="$1" kv
    shift
    {
        printf 'Id=%s\nUser=%s\nType=x11\nClass=user\nRemote=no\nState=active\nDisplay=\n' "$id" "$UIDN"
        for kv in "$@"; do printf '%s\n' "$kv"; done
    } > "$MOCK_FIX/session-$id.tmp"
    # Later KEY= lines replace earlier ones (last wins, as a real override).
    awk -F= '{v[$1]=$0; if (!($1 in o)) {o[$1]=++n; k[n]=$1}} END {for (i=1;i<=n;i++) print v[k[i]]}' \
        "$MOCK_FIX/session-$id.tmp" > "$MOCK_FIX/session-$id"
    rm -f "$MOCK_FIX/session-$id.tmp"
}

proc() {
    # proc COMM CMDLINE [UID] -> a running process for the pgrep fake.
    printf '%s\t%s\t%s\n' "${3:-$UIDN}" "$1" "$2" >> "$MOCK_FIX/procs"
}

args_of() {
    # args_of CALLFILE -> one argument per line
    sed -n 's/^arg=//p' "$1" 2>/dev/null
}

run_ls() {
    # run_ls ARGS... -> OUT (stdout+stderr), RC
    OUT=$(bash "$LS" "$@" 2>&1)
    RC=$?
}

# ================================================================= start ===
setup
run_ls start
assert_eq 0 "$RC" "start: valid session -> runs xss-lock"
assert_eq "--verbose
--session
c1
--transfer-sleep-lock
--
$LS
locker" "$(args_of "$MOCK_FIX/xss-lock.call")" "start: xss-lock --verbose --session c1 --transfer-sleep-lock -- <absolute script> locker"
assert_contains "$(t_log)" "loginctl show-session c1 " "start: the session id is checked with logind"

# exec: xss-lock keeps the pid of the shell that ran the script.
setup
pid=$(bash -c 'printf "%s" "$$"; exec bash "$1" start >/dev/null 2>&1' _ "$LS")
assert_eq "pid=$pid" "$(sed -n 1p "$MOCK_FIX/xss-lock.call")" "start: xss-lock replaces the script process (exec, no fork)"

setup
export XDG_SESSION_ID=18
session 18
run_ls start
assert_contains "$(args_of "$MOCK_FIX/xss-lock.call")" "18" "start: the session id comes from XDG_SESSION_ID (not fixed to c1)"

start_refused() {
    # start_refused DESCRIPTION EXPECTED-MESSAGE -> run start, expect refusal
    run_ls start
    assert_eq 1 "$RC" "start refused: $1"
    assert_contains "$OUT" "$2" "start refused: $1 (reason printed)"
    assert_file_absent "$MOCK_FIX/xss-lock.call" "start refused: $1 (no xss-lock)"
}

setup; unset XDG_SESSION_ID
start_refused "XDG_SESSION_ID unset" "XDG_SESSION_ID is not set"
setup; export XDG_SESSION_ID='c1;x'
start_refused "XDG_SESSION_ID not an id" "not a logind session id"
assert_eq "" "$(grep '^loginctl' "$MOCK_LOG" || true)" "start refused: a malformed id never reaches loginctl"
setup; export XDG_SESSION_ID=c9
start_refused "session unknown to logind" "logind has no session 'c9'"
setup; session c1 User=4242
start_refused "session of another user" "belongs to uid '4242'"
setup; session c1 Type=tty
start_refused "tty session" "type 'tty', not x11"
setup; session c1 Type=wayland
start_refused "wayland session" "type 'wayland', not x11"
setup; session c1 Class=greeter
start_refused "greeter session" "class 'greeter'"
setup; session c1 Remote=yes
start_refused "remote session" "is remote"
setup; session c1 State=closing
start_refused "closing session" "state 'closing'"
setup; session c1 Id=c2
start_refused "logind answers for another id" "returned session 'c2'"
setup; session c1 Display=:1
start_refused "logind display differs from DISPLAY" "on display ':1', not ':0'"
setup; unset DISPLAY
start_refused "DISPLAY unset" "DISPLAY is not set"
setup; proc xss-lock "xss-lock --session c1 -- i3lock -n"
start_refused "an xss-lock of this user already runs" "already running"

setup; session c1 Display=:0
run_ls start
assert_eq 0 "$RC" "start: logind display equal to DISPLAY is accepted"
setup; session c1 State=online
run_ls start
assert_eq 0 "$RC" "start: session state online is accepted"
setup; proc xss-lock "xss-lock -- i3lock" 4242
run_ls start
assert_eq 0 "$RC" "start: another user's xss-lock does not block this one"
setup; t_restrict_path; rm -f "$T_TMP/bin/xss-lock"
run_ls start
assert_eq 1 "$RC" "start refused: xss-lock not installed"
assert_contains "$OUT" "xss-lock not found" "start refused: xss-lock not installed (reason printed)"

# ================================================================ locker ===
EXPECTED_LOOK="--color
000000ff
-S
0
--ind-pos=x+310:y+h-80
--radius=25
--ring-width=5
--inside-color=00000000
--ring-color=ffffffff
--separator-color=00000000
--insidever-color=00000000
--insidewrong-color=d23c3dff
--ringver-color=ffffffff
--ringwrong-color=ffffffff
--line-uses-inside
--keyhl-color=d23c3dff
--bshl-color=d23c3dff
--clock
--force-clock
--time-pos=ix-265:iy-10
--time-align
1
--time-str
%H:%M:%S
--time-color=ffffffff
--time-font=sans-serif
--time-size=32
--date-str

--greeter-pos=ix-265:iy+12
--greeter-align
1
--greeter-text
Type password to unlock...
--greeter-color=ffffffff
--greeter-font=sans-serif
--greeter-size=16
--layout-pos=ix-265:iy+32
--layout-align
1
--layout-color=ffffffff
--layout-font=sans-serif
--layout-size=12
--verif-pos=ix+35:iy-34
--verif-align
2
--verif-text=Verifying...
--verif-color=ffffffff
--verif-font=sans-serif
--verif-size=12
--wrong-pos=ix+24:iy-34
--wrong-align
2
--wrong-text=Failure!
--wrong-color=d23c3dff
--wrong-font=sans-serif
--wrong-size=12
--modif-pos=ix+45:iy+43
--modif-align
2
--modif-size=12
--modif-color=d23c3dff
--noinput-text=
--pass-media-keys
--pass-screen-keys
--pass-volume-keys
--pass-power-keys
--nofork"

setup
run_ls locker
assert_eq 0 "$RC" "locker: runs i3lock"
assert_eq "--image=$IMG
$EXPECTED_LOOK" "$(args_of "$MOCK_FIX/i3lock.call")" "locker: lock_dim.png with the full betterlockscreen look, --nofork last"
assert_not_contains "$OUT" "black background" "locker: no fallback warning with a valid image"

setup
FAKE_I3LOCK_EXIT=42 run_ls locker
assert_eq 42 "$RC" "locker: the exit status is i3lock's (xss-lock sees the locker itself)"
pid=$(bash -c 'printf "%s" "$$"; exec bash "$1" locker >/dev/null 2>&1' _ "$LS")
assert_eq "pid=$pid" "$(sed -n 1p "$MOCK_FIX/i3lock.call")" "locker: i3lock replaces the script process (exec, no fork)"

# Sleep: xss-lock passes the logind delay lock as an open descriptor.
setup
XSS_SLEEP_LOCK_FD=9 bash "$LS" locker 9>"$T_TMP/delay-lock" >/dev/null 2>&1
assert_eq "fdvar=9" "$(grep '^fdvar=' "$MOCK_FIX/i3lock.call")" "locker: XSS_SLEEP_LOCK_FD reaches i3lock unchanged"
assert_eq "fd=open" "$(grep '^fd=' "$MOCK_FIX/i3lock.call")" "locker: the delay lock descriptor is still open in i3lock"
assert_eq "held-by-i3lock" "$(cat "$T_TMP/delay-lock")" "locker: it is the descriptor xss-lock passed (same file)"
setup
run_ls locker
assert_eq "fdvar=" "$(grep '^fdvar=' "$MOCK_FIX/i3lock.call")" "locker: no XSS_SLEEP_LOCK_FD outside sleep"

black() {
    # black DESCRIPTION -> locker ran i3lock without image, black background
    run_ls locker
    assert_eq 0 "$RC" "locker, $1: still locks"
    assert_eq "$EXPECTED_LOOK" "$(args_of "$MOCK_FIX/i3lock.call")" "locker, $1: no --image, black --color 000000ff"
    assert_contains "$OUT" "black background" "locker, $1: fallback reported"
}
setup; rm -f "$IMG"
black "image missing"
setup; rm -rf "$XDG_CACHE_HOME/betterlockscreen"
black "cache missing"
setup; printf 'not a png\n' > "$IMG"
black "not a PNG"
setup; : > "$IMG"
black "empty file"
setup; printf '\211PNG\r\n' > "$IMG"
black "truncated signature"
setup; rm -f "$IMG"; mkdir "$IMG"; printf '\211PNG\r\n\032\nx' > "$IMG/a.png"
black "directory (i3lock slideshow mode)"
# A writer feeds a PNG signature into the FIFO: if the script ever opened it,
# it would not hang but take the FIFO as the image, and the check fails.
setup; rm -f "$IMG"; mkfifo "$IMG"
printf '\211PNG\r\n\032\nx' > "$IMG" &
fifo_writer=$!
black "FIFO (would block i3lock)"
kill "$fifo_writer" 2>/dev/null
wait "$fifo_writer" 2>/dev/null
setup; chmod 000 "$IMG"
black "unreadable"
chmod 644 "$IMG"
setup; rm -f "$IMG"; printf '\211PNG\r\n\032\nx' > "$T_TMP/elsewhere.png"; ln -s "$T_TMP/elsewhere.png" "$IMG"
run_ls locker
assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" "locker: a symlink to a valid PNG is used (betterlockscreen cache layout)"

setup; export XDG_CACHE_HOME="$T_TMP/other-cache"
mkdir -p "$XDG_CACHE_HOME/betterlockscreen/current"
printf '\211PNG\r\n\032\nx' > "$XDG_CACHE_HOME/betterlockscreen/current/lock_dim.png"
run_ls locker
assert_eq "--image=$XDG_CACHE_HOME/betterlockscreen/current/lock_dim.png" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" \
    "locker: follows XDG_CACHE_HOME like betterlockscreen"

setup
mkdir -p "$T_TMP/sp ace/betterlockscreen/current"
export XDG_CACHE_HOME="$T_TMP/sp ace"
printf '\211PNG\r\n\032\nx' > "$XDG_CACHE_HOME/betterlockscreen/current/lock_dim.png"
run_ls locker
assert_eq "--image=$T_TMP/sp ace/betterlockscreen/current/lock_dim.png" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" \
    "locker: image path with a space stays one argument"

setup; proc i3lock "i3lock -n -i /x.png"
run_ls locker
assert_eq 0 "$RC" "locker: another i3lock of this user -> exits 0 (screen already locked)"
assert_file_absent "$MOCK_FIX/i3lock.call" "locker: no second i3lock"
assert_contains "$OUT" "already running" "locker: duplicate refusal reported"
setup; proc i3lock "i3lock -n" 4242
run_ls locker
assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" "locker: another user's i3lock does not block the lock"
setup; export FAKE_PGREP_EXIT=3
run_ls locker
assert_eq 0 "$RC" "locker: pgrep failure -> locks anyway (fail safe)"
assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" "locker: pgrep failure -> i3lock started"
unset FAKE_PGREP_EXIT

setup; export FAKE_I3LOCK_VERSION="i3lock: version 2.15 © 2010 Michael Stapelberg"
run_ls locker
assert_eq "--image=$IMG
--color=000000
--nofork" "$(args_of "$MOCK_FIX/i3lock.call")" "locker: upstream i3lock -> plain lock it accepts (still locks)"
assert_contains "$OUT" "not i3lock-color" "locker: plain lock reported"
unset FAKE_I3LOCK_VERSION

setup; t_restrict_path; rm -f "$T_TMP/bin/i3lock"
run_ls locker
assert_eq 127 "$RC" "locker: i3lock not installed -> exit 127"
assert_contains "$OUT" "screen NOT locked" "locker: i3lock not installed is reported"

# ================================================================== lock ===
setup; proc xss-lock "xss-lock --verbose --session c1 --transfer-sleep-lock -- $LS locker"
run_ls lock
assert_eq 0 "$RC" "lock: xss-lock serves the session -> asks logind"
assert_contains "$(t_log)" "loginctl lock-session c1" "lock: loginctl lock-session <validated id>"
assert_file_absent "$MOCK_FIX/i3lock.call" "lock: no direct i3lock (xss-lock starts the locker)"

setup; proc xss-lock "/usr/bin/xss-lock --session c1 -- i3lock -n"
run_ls lock
assert_contains "$(t_log)" "loginctl lock-session c1" "lock: xss-lock started by absolute path is recognised"

lock_direct() {
    # lock_direct DESCRIPTION -> lock ran the locker itself
    run_ls lock
    assert_eq 0 "$RC" "lock, $1: still locks"
    assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" "lock, $1: locker run directly"
    assert_contains "$OUT" "locking directly" "lock, $1: fallback reported"
}
setup
lock_direct "no xss-lock"
assert_eq "" "$(grep 'lock-session' "$MOCK_LOG" || true)" "lock, no xss-lock: logind not asked"
setup; proc xss-lock "xss-lock --session c12 -- x"
lock_direct "xss-lock of another session (c12 is not c1)"
setup; proc xss-lock "xss-lock --session c1 -- x" 4242
lock_direct "xss-lock of another user"
setup; proc xss-lock "xss-lock --session c1 -- x"; export FAKE_LOCK_EXIT=1
lock_direct "loginctl lock-session fails"
unset FAKE_LOCK_EXIT
setup; unset XDG_SESSION_ID
lock_direct "no session id"
setup; proc xss-lock "xss-lock --session c1 -- x"; proc i3lock "i3lock -n"; export FAKE_LOCK_EXIT=1
run_ls lock
assert_file_absent "$MOCK_FIX/i3lock.call" "lock: fallback still refuses a second i3lock"
unset FAKE_LOCK_EXIT

# ========================================================== check, usage ===
setup; proc xss-lock "xss-lock --session c1 -- x"
run_ls check
assert_eq 0 "$RC" "check: everything valid -> 0"
assert_contains "$OUT" "session:  c1" "check: shows the session"
assert_contains "$OUT" "xss-lock: running for session c1" "check: shows xss-lock"
assert_contains "$OUT" "image:    $IMG" "check: shows the image"
assert_file_absent "$MOCK_FIX/i3lock.call" "check: never locks"
assert_file_absent "$MOCK_FIX/xss-lock.call" "check: never starts xss-lock"
assert_eq "" "$(grep 'lock-session' "$MOCK_LOG" || true)" "check: never asks logind to lock"
setup; rm -f "$IMG"; unset XDG_SESSION_ID
run_ls check
assert_eq 1 "$RC" "check: invalid session or image -> 1"
assert_contains "$OUT" "session:  INVALID" "check: reports the invalid session"
assert_contains "$OUT" "black background" "check: reports the missing image"

setup
run_ls
assert_eq 2 "$RC" "no subcommand -> usage, exit 2"
run_ls bogus
assert_eq 2 "$RC" "unknown subcommand -> usage, exit 2"
assert_file_absent "$MOCK_FIX/i3lock.call" "usage errors never lock"

# ============================================ same look as betterlockscreen ===
# Runs betterlockscreen's own init_config and lock() (read from the installed
# script, defaults only: no betterlockscreenrc in the sandbox) with a fake
# i3lock, and compares its arguments with the locker's. -i/-n are spelled
# --image=/--nofork by the locker.
BLS=/usr/bin/betterlockscreen
if [ -r "$BLS" ] && grep -q '^lock() {' "$BLS" && grep -q '^init_config () {' "$BLS"; then
    setup
    fake xset 'printf "DPMS is Disabled\n"'
    fake i3lock-color "$(sed -n '2,$p' "$T_TMP/bin/i3lock")"
    sed -n '/^cmd_exists () {/,/^}/p; /^echof() {/,/^}/p; /^init_config () {/,/^}/p; /^lock() {/,/^}/p' "$BLS" > "$T_TMP/bls-functions.sh"
    (
        # shellcheck source=/dev/null
        . "$T_TMP/bls-functions.sh"
        # shellcheck disable=SC2034 # read by the sourced lock()
        lockargs=(-n)
        init_config >/dev/null 2>&1
        # shellcheck disable=SC2034 # read by the sourced echof()
        quiet=true
        # shellcheck disable=SC2154 # set by the sourced init_config
        lock "$CUR_L_DIM"
    ) >/dev/null 2>&1
    bls_args=$(args_of "$MOCK_FIX/i3lock.call" | awk 'p == 1 {print "--image=" $0; p = 0; next} $0 == "-i" {p = 1; next} $0 == "-n" {print "--nofork"; next} {print}')
    assert_eq "--image=$IMG
$EXPECTED_LOOK" "$bls_args" "same arguments as betterlockscreen -l dim (lock() of the installed $BLS, default theme)"
else
    printf '  skip betterlockscreen not installed: look comparison not run\n'
fi

# ============================================================== i3 -C check ===
if command -v i3 >/dev/null 2>&1; then
    t_sandbox
    out=$(i3 -C -c "$CONF" 2>&1); rc=$?
    assert_eq 0 "$rc" "i3 -C accepts the i3 config"
    assert_not_contains "$out" "ERROR" "i3 -C reports no error"

    # Sanity: the check really fails on an invalid directive.
    cp "$CONF" "$T_TMP/broken"
    printf 'this_is_not_an_i3_directive 1\n' >> "$T_TMP/broken"
    out=$(i3 -C -c "$T_TMP/broken" 2>&1); rc=$?
    assert_eq 1 "$rc" "sanity: i3 -C rejects an invalid directive"
    assert_contains "$out" "this_is_not_an_i3_directive" "sanity: i3 -C names the invalid line"
else
    printf '  skip i3 not installed: i3 -C not run\n'
fi

t_done
