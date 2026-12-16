#!/bin/bash
# Screen lock policy (docs/lockscreen.md): the i3 config, and the behaviour
# of .config/i3/lockscreen.sh against recording fakes of loginctl, pgrep,
# busctl, flock, logger, sleep, xss-lock, i3lock and i3-nagbar. Nothing is
# locked and no real session is touched: every command the script runs is a
# fake in the sandbox PATH (the fake pgrep reads a process table fixture,
# the fake sleep only advances a clock). i3 -C only parses a file. When
# betterlockscreen is installed, its own lock() runs in the sandbox (fake
# i3lock, fake xset) to prove the same look.

. "$(dirname "$0")/lib/assert.sh"

CONF="$T_REPO/.config/i3/config"
LS="$T_REPO/.config/i3/lockscreen.sh"
code=$(grep -v '^[[:space:]]*#' "$CONF")
# Real tools for the test itself (the sandbox fakes sleep and flock).
REAL_SLEEP=$(command -v sleep)
REAL_FLOCK=$(command -v flock 2>/dev/null || true)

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
XSS_LINE='xss-lock --verbose --session "$id" --transfer-sleep-lock -- "$SELF" locker 9>&- &'
assert_eq 1 "$(printf '%s\n' "$ls_code" | grep -cE '^[[:space:]]*exec i3lock "\$\{LOCKER_ARGS\[@\]\}"$' || true)" "the locker replaces itself with i3lock (exec)"
assert_eq 1 "$(printf '%s\n' "$ls_code" | sed 's/^[[:space:]]*//' | grep -cxF -- "$XSS_LINE" || true)" \
    "the supervisor runs xss-lock with the explicit session, the sleep lock handed to the locker, without the session lock descriptor"
assert_eq "" "$(printf '%s\n' "$ls_code" | grep -n 'XSS_SLEEP_LOCK_FD' || true)" "the script never touches XSS_SLEEP_LOCK_FD"
assert_eq "$XSS_LINE" "$(printf '%s\n' "$ls_code" | grep -E '[0-9]+[<>]&-|&[[:space:]]*$' | sed 's/^[[:space:]]*//')" \
    "the only closed descriptor and the only background process: descriptor 9 of xss-lock, run by the supervisor"
assert_eq "" "$(printf '%s\n' "$ls_code" | grep -nE '(^|[^[:alnum:]_-])(disown|nohup|setsid)([[:space:]]|$)' || true)" \
    "nothing is detached from the supervisor"
assert_eq "" "$(printf '%s\n' "$ls_code" | grep -nE '(^|[^[:alnum:]_-])(xset|systemctl|sudo|betterlockscreen)([[:space:]]|$)' || true)" \
    "the script changes no timer, unit or betterlockscreen state"
locker_body=$(sed -n '/^cmd_locker() {/,/^}/p' "$LS" | grep -v '^[[:space:]]*#')
assert_contains "$locker_body" 'exec i3lock' "cmd_locker found"
assert_eq "" "$(printf '%s\n' "$locker_body" | grep -nE 'pgrep|running|child_i3lock|exit 0' || true)" \
    "H01: the locker never takes an existing process for a lock (no process check, no exit 0)"

# ----------------------------------------------------------------- fakes ---
UIDN=$(id -u)

fake() {
    # fake NAME BODY -> executable in $FAKE_DIR (default: the sandbox PATH);
    # BODY is bash.
    local dir="${FAKE_DIR:-$T_TMP/bin}"
    t_valid_name "$1" || t_abort "invalid fake name: '$1'"
    t_within_sandbox "$dir/$1" || t_abort "fake outside the sandbox: $1"
    printf '#!/bin/bash\nprintf "%%s %%s\\n" %q "$*" >> "$MOCK_LOG"\n%s\n' "$1" "$2" > "$dir/$1"
    chmod 755 "$dir/$1"
}

SANDBOX=""
setup() {
    # Session c1 of this user, nothing running, valid image. The sandbox
    # (t_sandbox: ~0.6 s) is created once; each scenario gets fresh state,
    # fakes, PATH and environment.
    if [ -z "$SANDBOX" ] || [ "$SANDBOX" != "$T_TMP" ]; then
        t_sandbox
        SANDBOX=$T_TMP
        mkdir -p "$T_TMP/fakes"
        FAKE_DIR="$T_TMP/fakes" make_fakes
    fi
    t_require_sandbox
    t_rm "$MOCK_FIX" "$T_TMP/run" "$T_TMP/run-link" "$HOME/.cache" "$T_TMP/other-cache" "$T_TMP/sp ace"
    mkdir -p "$MOCK_FIX"
    : > "$MOCK_LOG"
    cp -p "$T_TMP/fakes/"* "$T_TMP/bin/"
    export PATH="$T_TMP/bin:$T_ORIG_PATH" XDG_CACHE_HOME="$HOME/.cache"
    export XDG_SESSION_ID=c1 DISPLAY=:0 XDG_RUNTIME_DIR="$T_TMP/run" FAKE_REAL_SLEEP="$REAL_SLEEP"
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    unset XSS_SLEEP_LOCK_FD FAKE_LOCK_EXIT FAKE_PGREP_EXIT FAKE_BUSCTL_EXIT FAKE_FLOCK_EXIT \
        FAKE_XSS_MODES FAKE_XSS_INHIBIT FAKE_XSS_LOCKER FAKE_I3LOCK_EXIT FAKE_I3LOCK_VERSION || true
    session c1
    : > "$MOCK_FIX/procs"
    mkdir -p "$XDG_CACHE_HOME/betterlockscreen/current"
    IMG="$XDG_CACHE_HOME/betterlockscreen/current/lock_dim.png"
    printf '\211PNG\r\n\032\nrest-of-image' > "$IMG"
    LOCKF="$XDG_RUNTIME_DIR/lockscreen-session-c1.lock"
}

make_fakes() {
    # sleep: no wait, advances the clock of the process table.
    fake sleep 'c=$(cat "$MOCK_FIX/clock" 2>/dev/null || echo 0); echo $((c + 1)) > "$MOCK_FIX/clock"'
    # loginctl: show-session prints the -p properties of
    # $MOCK_FIX/session-<id> (fails without it), --value only the values;
    # list-sessions lists the fixtures; lock-session exits with
    # $FAKE_LOCK_EXIT. Everything fails while $MOCK_FIX/logind-down exists.
    fake loginctl '
[ ! -f "$MOCK_FIX/logind-down" ] || { echo "Failed to connect to bus" >&2; exit 1; }
case "$1" in
    list-sessions)
        for f in "$MOCK_FIX"/session-*; do
            [ -f "$f" ] && printf " %s %s user seat0 tty1 active no -\n" "${f##*/session-}" "$(id -u)"
        done
        exit 0 ;;
    show-session)
        f="$MOCK_FIX/session-$2"; shift 2
        [ -f "$f" ] || { echo "Failed to get session" >&2; exit 1; }
        ! grep -q "^Unreadable=" "$f" || { echo "Connection timed out" >&2; exit 1; }
        props=" "; value=""
        while [ $# -gt 0 ]; do
            case "$1" in -p) props="$props$2 "; shift 2 ;; --value) value=1; shift ;; *) shift ;; esac
        done
        while IFS= read -r line; do
            case "$props" in *" ${line%%=*} "*) ;; *) continue ;; esac
            if [ -n "$value" ]; then printf "%s\n" "${line#*=}"; else printf "%s\n" "$line"; fi
        done < "$f" ;;
    lock-session) exit "${FAKE_LOCK_EXIT:-0}" ;;
    *) exit 1 ;;
esac'
    # pgrep: filters $MOCK_FIX/procs ("pid ppid uid comm from until cmdline",
    # tab separated) like procps: -u uid, -P parent, -x exact comm, -a pid
    # and command line. A process exists while from <= clock < until ("-":
    # forever).
    fake pgrep '
[ -n "${FAKE_PGREP_EXIT:-}" ] && exit "$FAKE_PGREP_EXIT"
u=""; P=""; x=""; a=""
while [ $# -gt 0 ]; do
    case "$1" in
        -u) u="$2"; shift 2 ;;
        -P) P="$2"; shift 2 ;;
        -x) x=1; shift ;;
        -a) a=1; shift ;;
        --) shift; break ;;
        -*) echo "fake pgrep: unsupported option $1" >&2; exit 2 ;;
        *) break ;;
    esac
done
pat="$1"; hit=1
now=$(cat "$MOCK_FIX/clock" 2>/dev/null || echo 0)
[ -f "$MOCK_FIX/procs" ] || exit 1
while IFS="	" read -r pid ppid pu pc from until pcmd; do
    [ -z "$u" ] || [ "$pu" = "$u" ] || continue
    [ -z "$P" ] || [ "$ppid" = "$P" ] || continue
    [ "$now" -ge "$from" ] || continue
    [ "$until" = - ] || [ "$now" -lt "$until" ] || continue
    if [ -n "$x" ]; then [ "$pc" = "$pat" ] || continue
    else case "$pc" in *"$pat"*) ;; *) continue ;; esac
    fi
    if [ -n "$a" ]; then printf "%s %s\n" "$pid" "$pcmd"; else printf "%s\n" "$pid"; fi
    hit=0
done < "$MOCK_FIX/procs"
exit "$hit"'
    # busctl: ListInhibitors as JSON, one entry per line of $MOCK_FIX/inhibitors.
    fake busctl '
[ -n "${FAKE_BUSCTL_EXIT:-}" ] && exit "$FAKE_BUSCTL_EXIT"
printf "{\"type\":\"a(ssssuu)\",\"data\":[["
sep=""
if [ -f "$MOCK_FIX/inhibitors" ]; then
    while IFS= read -r l; do printf "%s%s" "$sep" "$l"; sep=","; done < "$MOCK_FIX/inhibitors"
fi
printf "]]}\n"'
    # flock -n FD: the lock of descriptor 9 is held by the pid in
    # $MOCK_FIX/flock-holder while it lives (released when it dies, like the
    # kernel); descriptor 8 only probes it. Once the holder is gone,
    # $MOCK_FIX/flock-error makes it fail (checked last: a holder writes it
    # before it exits).
    fake flock '
[ -n "${FAKE_FLOCK_EXIT:-}" ] && exit "$FAKE_FLOCK_EXIT"
h="$MOCK_FIX/flock-holder"
if [ -f "$h" ] && kill -0 "$(cat "$h")" 2>/dev/null; then exit 1; fi
[ ! -f "$MOCK_FIX/flock-error" ] || exit 2
[ "$2" = 8 ] || printf "%s\n" "$PPID" > "$h"
exit 0'
    fake logger ':'
    fake i3-nagbar ':'
    # xss-lock records pid, argv and whether it inherited descriptor 9, then
    # behaves as the n-th word of $FAKE_XSS_MODES (the last one repeats):
    # exit:N, logout:N (the session disappears, exit N), closing:N (the
    # session goes closing, exit N), logind:N (logind stops answering until
    # the next xss-lock, exit N), unreadable:N (logind lists the session
    # but show-session fails, exit N), kill (SIGKILL), block (waits for a
    # signal). FAKE_XSS_LOCKER puts what a lock event would start in the
    # process table: grab (i3lock and its raise child), nograb (i3lock that
    # never grabs), exit (i3lock that exits within a few clock ticks).
    # FAKE_XSS_INHIBIT=1 then lists its sleep lock.
    fake xss-lock '
n=$(cat "$MOCK_FIX/xss-count" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$MOCK_FIX/xss-count"
rm -f "$MOCK_FIX/logind-down"
{
    printf "pid=%s\n" "$$"
    if { : >&9; } 2>/dev/null; then echo "fd9=open"; else echo "fd9=closed"; fi
    for a in "$@"; do printf "arg=%s\n" "$a"; done
} > "$MOCK_FIX/xss-lock.call"
c=$(cat "$MOCK_FIX/clock" 2>/dev/null || echo 0); l=$((900000 + n))
case "${FAKE_XSS_LOCKER:-}" in
    grab) printf "%s\t%s\t%s\ti3lock\t0\t-\ti3lock\n%s\t%s\t%s\ti3lock\t0\t-\ti3lock\n" \
              "$l" "$$" "$(id -u)" "$((l + 1000))" "$l" "$(id -u)" >> "$MOCK_FIX/procs" ;;
    nograb) printf "%s\t%s\t%s\ti3lock\t0\t-\ti3lock\n" "$l" "$$" "$(id -u)" >> "$MOCK_FIX/procs" ;;
    exit) printf "%s\t%s\t%s\ti3lock\t0\t%s\ti3lock\n" "$l" "$$" "$(id -u)" "$((c + 6))" >> "$MOCK_FIX/procs" ;;
esac
[ -z "${FAKE_XSS_INHIBIT:-}" ] || printf "[\"sleep\",\"xss-lock\",\"Lock screen first\",\"delay\",%s,%s]\n" "$(id -u)" "$$" >> "$MOCK_FIX/inhibitors"
mode=""; i=1
for m in ${FAKE_XSS_MODES:-exit:0}; do mode=$m; [ "$i" -ge "$n" ] && break; i=$((i + 1)); done
case "$mode" in
    exit:*) exit "${mode#exit:}" ;;
    logout:*) rm -f "$MOCK_FIX/session-$XDG_SESSION_ID"; exit "${mode#logout:}" ;;
    closing:*) f="$MOCK_FIX/session-$XDG_SESSION_ID"
               { grep -v "^State=" "$f"; echo State=closing; } > "$f.new"; mv "$f.new" "$f"
               exit "${mode#closing:}" ;;
    logind:*) : > "$MOCK_FIX/logind-down"; exit "${mode#logind:}" ;;
    unreadable:*) echo Unreadable=1 >> "$MOCK_FIX/session-$XDG_SESSION_ID"; exit "${mode#unreadable:}" ;;
    kill) kill -KILL $$ ;;
    block) exec "$FAKE_REAL_SLEEP" 30 ;;
esac'
    # i3lock records pid, argv and the sleep lock descriptor.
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
}

session() {
    # session ID [KEY=VALUE...] -> logind fixture, valid by default.
    local id="$1" kv
    shift
    {
        printf 'Id=%s\nUser=%s\nType=x11\nClass=user\nRemote=no\nState=active\nDisplay=\nLockedHint=no\n' "$id" "$UIDN"
        for kv in "$@"; do printf '%s\n' "$kv"; done
    } > "$MOCK_FIX/session-$id.tmp"
    # Later KEY= lines replace earlier ones (last wins, as a real override).
    awk -F= '{v[$1]=$0; if (!($1 in o)) {o[$1]=++n; k[n]=$1}} END {for (i=1;i<=n;i++) print v[k[i]]}' \
        "$MOCK_FIX/session-$id.tmp" > "$MOCK_FIX/session-$id"
    rm -f "$MOCK_FIX/session-$id.tmp"
}

proc() {
    # proc PID PPID COMM CMDLINE [FROM [UNTIL [UID]]] -> process table entry
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "${7:-$UIDN}" "$3" "${5:-0}" "${6:--}" "$4" >> "$MOCK_FIX/procs"
}

inhibitor() {
    # inhibitor PID [WHAT [MODE [UID]]] -> logind inhibitor entry
    printf '["%s","xss-lock","Lock screen first","%s",%s,%s]\n' "${2:-sleep}" "${3:-delay}" "${4:-$UIDN}" "$1" >> "$MOCK_FIX/inhibitors"
}

supervisor_fixture() {
    # supervisor_fixture PID -> PID holds the session lock (PID must live).
    printf '%s\n' "$1" > "$LOCKF"
    printf '%s\n' "$1" > "$MOCK_FIX/flock-holder"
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

count_of() {
    # count_of PATTERN -> lines of the mock log matching PATTERN (ERE)
    grep -cE -- "$1" "$MOCK_LOG" || true
}

wait_file() {
    # wait_file FILE -> wait up to 5 s for FILE to be non-empty
    local i=0
    while [ ! -s "$1" ] && [ "$i" -lt 100 ]; do
        "$REAL_SLEEP" 0.05
        i=$((i + 1))
    done
}

alive() {
    kill -0 "$1" 2>/dev/null
}

reap() {
    # reap PID [STEPS] -> REAPED: exit status of the background PID, or 124
    # after STEPS x 0.05 s (default 200: 10 s), when it is killed. A
    # supervisor that never ends fails the test instead of hanging it.
    local i=0
    while alive "$1" && [ "$i" -lt "${2:-200}" ]; do
        "$REAL_SLEEP" 0.05
        i=$((i + 1))
    done
    if alive "$1"; then
        kill -KILL "$1" 2>/dev/null
        wait "$1" 2>/dev/null
        REAPED=124
        return
    fi
    wait "$1"
    REAPED=$?
}

run_start() {
    # start in the background, bounded to 20 s -> RC, OUT
    bash "$LS" start > "$T_TMP/start.out" 2>&1 &
    reap $! 400
    RC=$REAPED
    OUT=$(cat "$T_TMP/start.out")
}

bg_start() {
    # bg_start -> SUP: a supervisor running in the background ($SUP_OUT)
    SUP_OUT="$T_TMP/sup.out"
    bash "$LS" start > "$SUP_OUT" 2>&1 &
    SUP=$!
    wait_file "$MOCK_FIX/xss-lock.call"
    XPID=$(sed -n 's/^pid=//p' "$MOCK_FIX/xss-lock.call")
}

# ================================================================= start ===
setup; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "start: valid session -> runs xss-lock (logout ends it quietly)"
assert_eq "--verbose
--session
c1
--transfer-sleep-lock
--
$LS
locker" "$(args_of "$MOCK_FIX/xss-lock.call")" "start: xss-lock --verbose --session c1 --transfer-sleep-lock -- <absolute script> locker"
assert_eq "fd9=closed" "$(grep '^fd9=' "$MOCK_FIX/xss-lock.call")" "start: xss-lock (and so the locker) does not inherit the session lock descriptor"
assert_contains "$(t_log)" "loginctl show-session c1 " "start: the session id is checked with logind"
assert_contains "$(t_log)" "flock -n 9" "start: takes the session lock"

setup
export XDG_SESSION_ID=18 FAKE_XSS_MODES="logout:1"
session 18
run_start
assert_contains "$(args_of "$MOCK_FIX/xss-lock.call")" "18" "start: the session id comes from XDG_SESSION_ID (not fixed to c1)"
assert_file_absent "$LOCKF" "start: the lock file is per session (none for c1 when serving 18)"

start_refused() {
    # start_refused DESCRIPTION EXPECTED-MESSAGE -> run start, expect refusal
    run_start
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

# M01: one supervisor per session, decided atomically by the session lock.
setup; supervisor_fixture $$
start_refused "M01: another start holds the session lock" "another lockscreen.sh start supervises session c1"
setup; proc 200 1 xss-lock "xss-lock --verbose --session c1 --transfer-sleep-lock -- i3lock --nofork"
start_refused "an xss-lock started elsewhere serves this session" "xss-lock 200 already runs (serving for session c1)"
setup; proc 200 1 xss-lock "/usr/bin/xss-lock --session=c1 -- i3lock -n"
start_refused "an xss-lock serves this session (--session=ID, absolute path)" "xss-lock 200 already runs (serving"
setup; proc 200 1 xss-lock "xss-lock -- i3lock -n"
start_refused "an xss-lock without --session (may serve this session)" "xss-lock 200 already runs (unknown"
setup; export FAKE_PGREP_EXIT=3
start_refused "pgrep fails" "pgrep failed"
setup; unset XDG_RUNTIME_DIR
start_refused "XDG_RUNTIME_DIR unset" "XDG_RUNTIME_DIR is not a private directory"
setup; chmod 755 "$XDG_RUNTIME_DIR"; ln -s "$XDG_RUNTIME_DIR" "$T_TMP/run-link"; export XDG_RUNTIME_DIR="$T_TMP/run-link"
start_refused "XDG_RUNTIME_DIR is a symlink" "XDG_RUNTIME_DIR is not a private directory"
setup; t_restrict_path; rm -f "$T_TMP/bin/xss-lock"
start_refused "xss-lock not installed" "xss-lock not found"
setup; t_restrict_path; rm -f "$T_TMP/bin/flock"
start_refused "flock not installed" "flock not found"

setup; session c1 Display=:0; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "start: logind display equal to DISPLAY is accepted"
setup; session c1 State=online; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "start: session state online is accepted"
setup; proc 200 1 xss-lock "xss-lock --session c12 -- x"; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "start: an xss-lock of another session (c12, not c1) does not block this one"
setup; proc 200 1 xss-lock "xss-lock -- i3lock" 0 - 4242; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "start: another user's xss-lock does not block this one"
setup; printf '4242\n' > "$LOCKF"; printf '999999999\n' > "$MOCK_FIX/flock-holder"; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "start: a stale lock file (supervisor gone) does not block"

# ========================================================= supervision (H03) ===
setup; export FAKE_XSS_MODES="exit:0"
run_start
assert_eq 1 "$RC" "H03: xss-lock keeps ending with status 0 (SIGTERM/SIGINT/SIGHUP) -> gives up with 1 (i3 nagbar)"
assert_eq 4 "$(cat "$MOCK_FIX/xss-count")" "H03: restarted 3 times, never more (no restart loop)"
assert_contains "$OUT" "xss-lock ended unexpectedly (status 0) in session c1: restart 1 of 3" "H03: the unexpected exit is reported"
assert_contains "$OUT" "after 3 restarts: giving up, screen lock NOT active" "H03: giving up is reported"
assert_eq 4 "$(count_of '^logger -t lockscreen -p user.warning -- ')" "H03: each unexpected exit goes to the journal"
assert_eq 0 "$(count_of '^loginctl lock-session')" "H03: unlocked when it ended (LockedHint=no) -> no new lock"

setup; export FAKE_XSS_MODES="exit:0 logout:1"
run_start
assert_eq 0 "$RC" "H03: restart, then logout -> ends quietly (no nagbar)"
assert_eq 2 "$(cat "$MOCK_FIX/xss-count")" "H03: one restart before the logout"
assert_contains "$OUT" "with session c1: logout" "H03: logout recognised by logind (session gone)"

setup; export FAKE_XSS_MODES="logout:1"
run_start
assert_eq 0 "$RC" "H03: end of the X session (status 1, session closed) -> quiet"
assert_eq 1 "$(cat "$MOCK_FIX/xss-count")" "H03: no restart after logout"
assert_eq 0 "$(count_of '^logger')" "H03: a logout is not reported as a failure"

setup; export FAKE_XSS_MODES="kill logout:1"
run_start
assert_eq 2 "$(cat "$MOCK_FIX/xss-count")" "H03: xss-lock killed (SIGKILL) -> restarted"
assert_contains "$OUT" "status 137" "H03: the status of the killed xss-lock is reported"

setup; session c1 LockedHint=yes; export FAKE_XSS_MODES="exit:0 logout:1" FAKE_XSS_INHIBIT=1 FAKE_XSS_LOCKER=grab
run_start
assert_eq 1 "$(count_of '^loginctl lock-session c1')" "H03: ended while locked (its exit kills the locker) -> locks again through the new xss-lock"
assert_contains "$OUT" "LockedHint yes: locking again" "H04: the restart says why it locks again (the hint, not a proof)"
assert_contains "$OUT" "screen locked again in session c1 (the locker grabbed the keyboard)" "H04: locked again only once the grab is confirmed"
assert_contains "$(t_log)" "busctl --json=short call org.freedesktop.login1" "H03: waits for the new xss-lock's sleep lock before asking logind"

# H04: lock-session succeeding proves nothing; each confirm_lock outcome is
# reported as such, never as "locked again".
relock_case() {
    # relock_case LOCKER-MODE EXPECTED DESCRIPTION
    setup; session c1 LockedHint=yes
    export FAKE_XSS_MODES="exit:0 logout:1" FAKE_XSS_INHIBIT=1
    if [ -n "$1" ]; then export FAKE_XSS_LOCKER="$1"; fi
    run_start
    assert_eq 0 "$RC" "H04 $3: the supervisor carries on (logout ends it)"
    assert_eq 1 "$(count_of '^loginctl lock-session c1')" "H04 $3: logind was asked once"
    assert_contains "$OUT" "$2" "H04 $3: reported"
    assert_not_contains "$OUT" "screen locked again in" "H04 $3: not reported as locked again"
}
relock_case "" "started no locker within 3 s: screen NOT locked again" "no locker started"
relock_case exit "exited before it grabbed the keyboard: screen NOT confirmed locked" "locker exits before the grab"
relock_case nograb "did not confirm its keyboard grab within 15 s: the screen may NOT be locked" "grab never confirmed"

setup; session c1 LockedHint=yes; export FAKE_XSS_MODES="exit:0 logout:1" FAKE_XSS_LOCKER=grab
run_start
assert_eq 0 "$(count_of '^loginctl lock-session')" "H04: new xss-lock never shows its sleep delay lock -> logind is not asked to lock"
assert_contains "$OUT" "no sleep delay lock within 5 s (not ready, or logind not answering): screen NOT locked again" "H04: the timeout is reported as not locked"
assert_eq 25 "$(count_of '^busctl ')" "H04: the readiness wait is bounded (5 s in 0.2 s steps)"

setup; session c1 LockedHint=yes; export FAKE_XSS_MODES="exit:0 logout:1" FAKE_LOCK_EXIT=1 FAKE_XSS_INHIBIT=1
run_start
assert_contains "$OUT" "lock-session c1 failed after the restart: screen NOT locked again" "H03: a failed new lock is reported"

setup; session c1 LockedHint=no; export FAKE_XSS_MODES="exit:0 logout:1" FAKE_XSS_INHIBIT=1 FAKE_XSS_LOCKER=grab
run_start
assert_eq 0 "$(count_of '^loginctl lock-session')" "H04: LockedHint=no after the exit (no locker of it running) -> no new lock"
assert_not_contains "$OUT" "locking again" "H04: LockedHint=no -> the restart announces no new lock"

# M04: only a proven end of the session is a logout.
setup; export FAKE_XSS_MODES="closing:1"
run_start
assert_eq 0 "$RC" "M04: session closing after the exit -> logout, quiet"
assert_eq 1 "$(cat "$MOCK_FIX/xss-count")" "M04: session closing -> no restart"
assert_contains "$OUT" "with session c1: logout" "M04: closing session reported as logout"

setup; export FAKE_XSS_MODES="logind:1"
run_start
assert_eq 1 "$RC" "M04: logind never answers after the exits -> not a logout: gives up with 1 (nagbar)"
assert_eq 4 "$(cat "$MOCK_FIX/xss-count")" "M04: logind unreachable -> restarts, bounded (3)"
assert_contains "$OUT" "logind cannot tell whether session c1 still exists: not taken for a logout" "M04: the unknown state is reported"
assert_not_contains "$OUT" "with session c1: logout" "M04: a failed logind query is never called a logout"

setup; export FAKE_XSS_MODES="unreadable:1"
run_start
assert_eq 1 "$RC" "M04: logind lists the session but cannot read it -> not a logout: gives up with 1"
assert_contains "$OUT" "logind cannot tell whether session c1 still exists" "M04: listed but unreadable reported as unknown"

setup; export FAKE_XSS_MODES="logind:1 logout:1"
run_start
assert_eq 0 "$RC" "M04: logind briefly unreachable, then the session ends -> logout after one restart"
assert_eq 2 "$(cat "$MOCK_FIX/xss-count")" "M04: one restart while logind could not tell"
assert_contains "$OUT" "LockedHint unknown: locking again" "M04/H04: hint unknown (logind down) -> tries to lock again, the safe side"

# Stop on request: the supervisor ends xss-lock and itself, status 0.
setup; export FAKE_XSS_MODES="block"
bg_start
if alive "$XPID"; then t_pass "supervisor: xss-lock runs (block)"; else t_fail "supervisor: xss-lock runs (block)"; fi
assert_eq "$SUP" "$(cat "$LOCKF" 2>/dev/null)" "M01: the session lock file holds the supervisor pid"
run_start
assert_eq 1 "$RC" "M01: a second start while the supervisor runs is refused"
assert_eq 1 "$(cat "$MOCK_FIX/xss-count")" "M01: still one xss-lock"
# check against the live supervisor: the process table shows its xss-lock.
proc "$XPID" "$SUP" xss-lock "xss-lock --verbose --session c1 --transfer-sleep-lock -- $LS locker"
inhibitor "$XPID"
run_ls check
assert_eq 0 "$RC" "check: live supervisor, its xss-lock serving c1 with the sleep lock -> 0"
run_ls stop
assert_eq 0 "$RC" "stop: stops the supervisor"
reap "$SUP"; sup_rc=$REAPED
assert_eq 0 "$sup_rc" "stop: the supervisor ends with 0 (no nagbar)"
if alive "$XPID"; then t_fail "stop: xss-lock is stopped with it"; kill "$XPID"; else t_pass "stop: xss-lock is stopped with it"; fi
assert_contains "$(cat "$SUP_OUT")" "stopped (session c1)" "stop: reported by the supervisor"

# SIGINT too (same trap), but a background job of a non-interactive shell
# ignores SIGINT, so only the trap line proves it here.
assert_eq 1 "$(printf '%s\n' "$ls_code" | grep -cxF -- "    trap 'STOP_REQUESTED=1' TERM INT HUP" || true)" \
    "supervisor: SIGTERM, SIGINT and SIGHUP all mean stop"
for sig in TERM HUP; do
    setup; export FAKE_XSS_MODES="block"
    bg_start
    kill -"$sig" "$SUP"
    reap "$SUP"; sup_rc=$REAPED
    assert_eq 0 "$sup_rc" "supervisor: SIG$sig (logout, terminate-session) -> ends with 0"
    if alive "$XPID"; then t_fail "supervisor: SIG$sig -> xss-lock not left unsupervised"; kill "$XPID"; else t_pass "supervisor: SIG$sig -> xss-lock not left unsupervised"; fi
    assert_eq 1 "$(cat "$MOCK_FIX/xss-count")" "supervisor: SIG$sig -> no restart"
done

setup; export FAKE_XSS_MODES="block"
bg_start
kill -TERM "$XPID"
i=0; while [ "$(cat "$MOCK_FIX/xss-count")" != 2 ] && [ "$i" -lt 100 ]; do "$REAL_SLEEP" 0.05; i=$((i + 1)); done
assert_eq 2 "$(cat "$MOCK_FIX/xss-count")" "H03: SIGTERM to xss-lock itself (status 143 here) -> restarted"
XPID2=$(sed -n 's/^pid=//p' "$MOCK_FIX/xss-lock.call")
kill -TERM "$SUP"; reap "$SUP"
if alive "$XPID2"; then kill "$XPID2"; fi

setup
run_ls stop
assert_eq 1 "$RC" "stop: nothing to stop -> 1"
assert_contains "$OUT" "no lockscreen.sh start supervises session c1" "stop: reported"

# M05: an error probing the session lock is neither "no supervisor" nor
# "stopped".
setup; printf '4242\n' > "$LOCKF"; export FAKE_FLOCK_EXIT=2
run_ls stop
assert_eq 1 "$RC" "M05: the session lock cannot be probed -> stop fails"
assert_contains "$OUT" "cannot probe the session lock of session c1: nothing stopped" "M05: probe error reported as such"
assert_not_contains "$OUT" "no lockscreen.sh start supervises" "M05: probe error is not taken for an absent supervisor"
run_ls check
assert_contains "$OUT" "cannot probe the session lock: supervisor unknown" "M05: check reports the probe error too"

setup; printf 'x\n' > "$LOCKF"; printf '%s\n' "$$" > "$MOCK_FIX/flock-holder"
run_ls stop
assert_eq 1 "$RC" "M05: lock held but its pid unreadable -> stop fails"
assert_contains "$OUT" "cannot probe the session lock" "M05: invalid pid reported as a probe error"

setup
# A holder that, on SIGTERM, leaves the lock unprobeable and exits; the
# test waits until its trap is set.
bash -c 'trap ": > \"$1\"; exit 0" TERM; echo up > "$3"; while :; do "$2" 0.05; done' \
    _ "$MOCK_FIX/flock-error" "$REAL_SLEEP" "$MOCK_FIX/holder-up" &
holder=$!
wait_file "$MOCK_FIX/holder-up"
supervisor_fixture "$holder"
run_ls stop
assert_eq 1 "$RC" "M05: probe fails after SIGTERM -> stop is not reported as done"
assert_contains "$OUT" "after SIGTERM to $holder: stop NOT confirmed" "M05: unconfirmed stop reported"
assert_not_contains "$OUT" "stopped:" "M05: no success message"
reap "$holder"

# M01 with the real flock(1) (Linux): two concurrent starts, one xss-lock.
if [ -n "$REAL_FLOCK" ]; then
    setup; export FAKE_XSS_MODES="block"
    printf '#!/bin/bash\nexec %q "$@"\n' "$REAL_FLOCK" > "$T_TMP/bin/flock"
    bash "$LS" start > "$T_TMP/a.out" 2>&1 &
    sa=$!
    bash "$LS" start > "$T_TMP/b.out" 2>&1 &
    sb=$!
    wait_file "$MOCK_FIX/xss-lock.call"
    "$REAL_SLEEP" 0.5
    n_alive=0
    for s in "$sa" "$sb"; do alive "$s" && n_alive=$((n_alive + 1)); done
    assert_eq 1 "$n_alive" "M01 (real flock): of two concurrent starts, one supervises"
    assert_eq 1 "$(cat "$MOCK_FIX/xss-count")" "M01 (real flock): exactly one xss-lock"
    assert_contains "$(cat "$T_TMP/a.out" "$T_TMP/b.out")" "another lockscreen.sh start supervises session c1" "M01 (real flock): the other one is refused"
    XPID=$(sed -n 's/^pid=//p' "$MOCK_FIX/xss-lock.call")
    run_ls stop
    assert_eq 0 "$RC" "stop (real flock): releases the session lock"
    reap "$sa"; reap "$sb"
    if alive "$XPID"; then t_fail "stop (real flock): xss-lock stopped"; kill "$XPID"; else t_pass "stop (real flock): xss-lock stopped"; fi
else
    printf '  skip flock not installed: real lock contention not run\n'
fi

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

# H01: an i3lock process is no proof of a lock (starting, exiting, another
# display, no grab): the locker always runs its own i3lock.
setup; proc 500 1 i3lock "i3lock -n -i /x.png"
run_ls locker
assert_eq 0 "$RC" "H01: another i3lock of this user -> the locker still runs i3lock"
assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" "H01: no false success from an existing i3lock"
assert_not_contains "$OUT" "already running" "H01: no duplicate refusal"
setup; proc 500 1 i3lock "i3lock -n"
XSS_SLEEP_LOCK_FD=9 bash "$LS" locker 9>"$T_TMP/delay-lock" >/dev/null 2>&1
assert_eq "fd=open" "$(grep '^fd=' "$MOCK_FIX/i3lock.call")" \
    "H01: before sleep with another i3lock, the delay lock goes to the new i3lock (not released early)"
assert_eq 0 "$(count_of '^pgrep')" "H01: the locker looks at no process"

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
XSS_CMD="xss-lock --verbose --session c1 --transfer-sleep-lock -- $LS locker"
lock_setup() {
    # xss-lock 200 serves c1.
    setup
    proc 200 1 xss-lock "$XSS_CMD"
}

# Confirmed: the locker (i3lock 300, child of xss-lock) forked its raise
# child (i3lock 301), which i3lock does only after the grab.
lock_setup; proc 300 200 i3lock "i3lock --nofork" 0; proc 301 300 i3lock "i3lock --nofork" 2
run_ls lock
assert_eq 0 "$RC" "lock: xss-lock serves the session -> asks logind, locker confirmed"
assert_contains "$(t_log)" "loginctl lock-session c1" "lock: loginctl lock-session <validated id>"
assert_file_absent "$MOCK_FIX/i3lock.call" "lock: no direct i3lock (xss-lock starts the locker)"
assert_eq 0 "$(count_of '^i3-nagbar')" "lock: confirmed -> no nagbar"

lock_setup; proc 300 200 i3lock "i3lock --nofork" 5; proc 301 300 i3lock "i3lock --nofork" 9
run_ls lock
assert_eq 0 "$RC" "M02: locker and grab confirmed a few steps later -> 0"

lock_setup; proc 300 200 i3lock "i3lock --nofork" 0 4
run_ls lock
assert_eq 1 "$RC" "M02: the locker exits before the grab (no raise child) -> 1"
assert_contains "$(t_log)" "i3-nagbar -t warning" "M02: failure signalled by a nagbar"
assert_contains "$OUT" "exited before it grabbed the keyboard" "M02: reason reported"
assert_file_absent "$MOCK_FIX/i3lock.call" "M02: no second locker after a failed grab"

lock_setup; proc 300 200 i3lock "i3lock --nofork" 0
run_ls lock
assert_eq 1 "$RC" "M02: the locker never confirms its grab -> 1"
assert_contains "$OUT" "did not confirm its keyboard grab within 15 s" "M02: unconfirmed lock reported"
assert_contains "$(t_log)" "i3-nagbar -t warning" "M02: unconfirmed lock signalled by a nagbar"

lock_setup; session c1 LockedHint=yes
run_ls lock
assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" \
    "M02: LockedHint=yes without a locker is no proof -> locks directly"
assert_contains "$OUT" "started no locker within 3 s" "M02: missing locker reported"

lock_setup; proc 500 1 i3lock "i3lock -n"
run_ls lock
assert_eq "--image=$IMG" "$(args_of "$MOCK_FIX/i3lock.call" | head -n 1)" \
    "M02/H01: an i3lock outside xss-lock is no proof -> locks directly"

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
setup; proc 200 1 xss-lock "xss-lock --session c12 -- x"
lock_direct "xss-lock of another session (c12 is not c1)"
setup; proc 200 1 xss-lock "xss-lock --session c1 -- x" 0 - 4242
lock_direct "xss-lock of another user"
lock_setup; proc 201 1 xss-lock "xss-lock --session c1 -- y"
lock_direct "two xss-lock serve the session"
lock_setup; proc 201 1 xss-lock "xss-lock -- y"
lock_direct "an xss-lock without --session also runs"
lock_setup; export FAKE_LOCK_EXIT=1
lock_direct "loginctl lock-session fails"
unset FAKE_LOCK_EXIT
setup; unset XDG_SESSION_ID
lock_direct "no session id"

setup; export FAKE_I3LOCK_EXIT=1
run_ls lock
assert_eq 1 "$RC" "M02: direct lock, i3lock fails (no grab) -> 1"
assert_contains "$(t_log)" "i3-nagbar -t error" "M02: failed direct lock signalled by a nagbar"
assert_contains "$OUT" "i3lock exited with status 1" "M02: the i3lock status is reported"
unset FAKE_I3LOCK_EXIT

# ========================================================== check (H02) ===
check_setup() {
    # A supervisor (this test process, alive) holds c1; its xss-lock 200
    # serves c1 and holds the sleep delay lock.
    setup
    supervisor_fixture $$
    proc 200 $$ xss-lock "$XSS_CMD"
    inhibitor 200
}
check_setup
run_ls check
assert_eq 0 "$RC" "check: supervised xss-lock with its sleep lock -> 0"
assert_contains "$OUT" "ok   supervisor lockscreen.sh start, pid $$" "check: shows the supervisor"
assert_contains "$OUT" "ok   xss-lock 200 serves session c1 under the supervisor" "check: shows xss-lock"
assert_contains "$OUT" "ok   xss-lock 200 holds the sleep delay lock" "check: shows the sleep lock"
assert_contains "$OUT" "ok   image $IMG" "check: shows the image"
assert_not_contains "$OUT" "FAIL" "check: no failure line"
assert_file_absent "$MOCK_FIX/i3lock.call" "check: never locks"
assert_file_absent "$MOCK_FIX/xss-lock.call" "check: never starts xss-lock"
assert_eq "" "$(grep 'lock-session' "$MOCK_LOG" || true)" "check: never asks logind to lock"

check_fails() {
    # check_fails DESCRIPTION EXPECTED-LINE
    run_ls check
    assert_eq 1 "$RC" "H02 check: $1 -> 1"
    assert_contains "$OUT" "$2" "H02 check: $1 (reported)"
}
setup
check_fails "no xss-lock at all" "NOT protected: no xss-lock serves session c1"
setup; proc 200 1 xss-lock "$XSS_CMD"; inhibitor 200
check_fails "xss-lock without supervisor (started by hand)" "not supervised"
check_setup; : > "$MOCK_FIX/inhibitors"
check_fails "no sleep delay lock" "holds no sleep delay lock"
check_setup; : > "$MOCK_FIX/inhibitors"; inhibitor 201
check_fails "sleep lock of another process" "holds no sleep delay lock"
check_setup; : > "$MOCK_FIX/inhibitors"; inhibitor 200 shutdown
check_fails "inhibitor of shutdown, not sleep" "holds no sleep delay lock"
check_setup; : > "$MOCK_FIX/inhibitors"; inhibitor 200 sleep block
check_fails "inhibitor in block mode, not delay" "holds no sleep delay lock"
check_setup; : > "$MOCK_FIX/inhibitors"; inhibitor 200 sleep delay 4242
check_fails "inhibitor of another uid" "holds no sleep delay lock"
check_setup; export FAKE_BUSCTL_EXIT=1
check_fails "logind not reachable" "holds no sleep delay lock"
check_setup; proc 201 1 xss-lock "xss-lock -- other"
check_fails "a second xss-lock may serve the session" "xss-lock 201 also runs (unknown"
setup; supervisor_fixture $$; proc 200 1 xss-lock "$XSS_CMD"; inhibitor 200
check_fails "the serving xss-lock is not the supervisor's child" "not supervised"
check_setup; printf '999999999\n' > "$MOCK_FIX/flock-holder"
check_fails "lock file left by a dead supervisor" "no lockscreen.sh start supervises session c1"
check_setup; export FAKE_PGREP_EXIT=3
check_fails "pgrep fails" "NOT verified: pgrep failed"
check_setup; rm -f "$IMG"
check_fails "image missing" "black background"
check_setup; unset XDG_SESSION_ID
check_fails "invalid session" "NOT protected: no valid session"

# ============================================================== preflight ===
setup
run_ls preflight
assert_eq 0 "$RC" "preflight: installation ready, nothing running -> 0"
assert_contains "$OUT" "does not prove that this session is protected" "preflight: says it is no protection check"
assert_file_absent "$MOCK_FIX/xss-lock.call" "preflight: never starts xss-lock"
assert_file_absent "$MOCK_FIX/i3lock.call" "preflight: never locks"
setup; proc 200 1 xss-lock "xss-lock --verbose --session c1 -- i3lock"
run_ls preflight
assert_eq 0 "$RC" "preflight: an xss-lock started by hand is a note, not an installation failure"
assert_contains "$OUT" "note xss-lock 200 already runs (serving for session c1): start refuses until it stops" "preflight: the conflict with start is noted"
setup; unset XDG_SESSION_ID
run_ls preflight
assert_eq 1 "$RC" "preflight: invalid session -> 1"
setup; rm -f "$IMG"
run_ls preflight
assert_eq 1 "$RC" "preflight: image missing -> 1"
setup; t_restrict_path; rm -f "$T_TMP/bin/flock"
run_ls preflight
assert_eq 1 "$RC" "preflight: flock missing -> 1"
assert_contains "$OUT" "FAIL flock NOT INSTALLED" "preflight: missing tool named"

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
