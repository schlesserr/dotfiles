#!/bin/bash
# Mock dispatcher. Usage (from generated wrappers): mocks.sh NAME ARGS...
#
# Every call is appended to $MOCK_LOG as "NAME ARGS". Behaviour is driven by
# fixture files under $MOCK_FIX. No mock performs a real system change.

set -u
name="$1"
shift
printf '%s %s\n' "$name" "$*" >> "${MOCK_LOG:?MOCK_LOG not set}"
fix="${MOCK_FIX:?MOCK_FIX not set}"

real() {
    # Run the real command from the original PATH (only for safe tools).
    local cmd="$1"
    shift
    PATH="$MOCK_REAL_PATH" exec "$cmd" "$@"
}

in_list() {
    # in_list FILE WORD
    [ -f "$1" ] && grep -Fxq -- "$2" "$1"
}

case "$name" in
    uname)
        case "${1:-}" in
            -s) printf '%s\n' "${MOCK_UNAME_S:-Linux}" ;;
            -m) printf '%s\n' "${MOCK_UNAME_M:-x86_64}" ;;
            -r) printf '%s\n' "6.0.0-mock" ;;
            *)  printf '%s\n' "${MOCK_UNAME_S:-Linux}" ;;
        esac
        ;;

    sudo)
        # Record and run the command through the mocks (never real root).
        [ "${MOCK_SUDO_FAIL:-0}" = 1 ] && exit 1
        exec "$@"
        ;;

    pacman)
        case "${1:-}" in
            -T)
                shift
                # Failure modes of the query itself (database error, lock...).
                if [ -n "${MOCK_PACMAN_T_EXIT:-}" ]; then
                    printf 'error: failed to initialize alpm library\n' >&2
                    exit "$MOCK_PACMAN_T_EXIT"
                fi
                [ "${MOCK_PACMAN_T_SILENT127:-0}" = 1 ] && exit 127
                if [ -n "${MOCK_PACMAN_T_GARBAGE:-}" ]; then
                    printf '%s\n' "$MOCK_PACMAN_T_GARBAGE"
                    exit 127
                fi
                missing=0
                for p in "$@"; do
                    [ "$p" = "--" ] && continue
                    if ! in_list "$fix/pacman-installed" "$p"; then
                        printf '%s\n' "$p"
                        missing=1
                    fi
                done
                [ "$missing" -eq 0 ] || exit 127
                ;;
            -Qq)
                [ -f "$fix/pacman-installed" ] && cat "$fix/pacman-installed"
                ;;
            -Si)
                shift
                [ "${1:-}" = "--" ] && shift
                in_list "$fix/pacman-sync" "${1:-}" || exit 1
                ;;
            -S|-Syu|-Su)
                # On success the requested packages become "installed".
                rc="${MOCK_PACMAN_EXIT:-0}"
                if [ "$rc" -eq 0 ]; then
                    shift
                    for p in "$@"; do
                        case "$p" in -*) continue ;; esac
                        in_list "$fix/pacman-installed" "$p" || printf '%s\n' "$p" >> "$fix/pacman-installed"
                    done
                fi
                exit "$rc"
                ;;
            *)
                exit 1
                ;;
        esac
        ;;

    brew)
        exit "${MOCK_BREW_EXIT:-0}"
        ;;

    systemctl)
        # Fixture: $fix/systemd/<scope>/<unit> containing "active enabled"
        scope=system
        args=""
        for a in "$@"; do
            case "$a" in
                --user) scope=user ;;
                --quiet|-q|--no-pager) ;;
                *) args="$args $a" ;;
            esac
        done
        # shellcheck disable=SC2086
        set -- $args
        verb="${1:-}"
        unit="${2:-}"
        f="$fix/systemd/$scope/$unit"
        case "$verb" in
            is-active)
                if [ -f "$f" ]; then
                    state=$(awk '{print $1}' "$f")
                    printf '%s\n' "$state"
                    [ "$state" = active ]
                else
                    printf 'inactive\n'
                    exit 3
                fi
                ;;
            is-enabled)
                if [ -f "$f" ]; then
                    state=$(awk '{print $2}' "$f")
                    printf '%s\n' "$state"
                    case "$state" in enabled|static|indirect|alias) exit 0 ;; *) exit 1 ;; esac
                else
                    printf 'not-found\n'
                    exit 1
                fi
                ;;
            is-failed)
                if [ -f "$f" ] && [ "$(awk '{print $1}' "$f")" = failed ]; then
                    printf 'failed\n'
                    exit 0
                fi
                printf 'inactive\n'
                exit 1
                ;;
            *)
                exit 1
                ;;
        esac
        ;;

    loginctl)
        printf '%s\n' "${MOCK_LINGER:-no}"
        ;;

    git)
        case "${1:-}" in
            fetch|pull|push|clone|ls-remote|remote|submodule)
                exit 1
                ;;
        esac
        real git "$@"
        ;;

    lsblk)
        # Device is the last argument. -d selects the disk-only form.
        dev=""
        mode=tree
        for a in "$@"; do
            case "$a" in
                --*) ;;
                -*d*) mode=disk ;;
            esac
            dev="$a"
        done
        f="$fix/lsblk/$(basename "$dev").$mode"
        [ -f "$f" ] || exit 32
        cat "$f"
        ;;

    findmnt)
        last=""
        for a in "$@"; do last="$a"; done
        case "$last" in
            /*) key=$(printf '%s' "$last" | tr '/' '_') ;;
            *)  key=all ;;
        esac
        f="$fix/findmnt/$key"
        [ -f "$f" ] || exit 1
        cat "$f"
        ;;

    *)
        # Network, hardware-key, disk and install commands: record only.
        exit "${MOCK_DEFAULT_EXIT:-0}"
        ;;
esac
