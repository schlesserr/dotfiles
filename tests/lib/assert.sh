# shellcheck shell=bash
# Minimal test helpers. No external dependencies.
#
# Every test file sources this file, then calls t_sandbox to get an isolated
# HOME/XDG tree and a PATH whose first entry holds generated mocks. Real
# HOME is never used by the code under test.

set -u

T_PASS=0
T_FAIL=0
T_NAME="$(basename "$0" .sh)"
T_REPO=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
T_ORIG_PATH="$PATH"
T_ORIG_HOME="$HOME"
T_TMP=""
# Base for every sandbox, fixed once: TMPDIR is redirected inside each
# sandbox and must never be reused after that sandbox is deleted.
T_ORIG_TMPDIR=$(cd -P "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P) || {
    printf 'FATAL: temporary directory unavailable\n' >&2
    exit 1
}

t_is_sandbox_path() {
    # Only paths created by t_sandbox qualify (absolute, under the original
    # temp base, with the dotfiles-test.XXXXXX name).
    case "$1" in
        "$T_ORIG_TMPDIR"/dotfiles-test.??????) [ -d "$1" ] && [ ! -L "$1" ] ;;
        *) return 1 ;;
    esac
}

t_cleanup() {
    if [ -n "$T_TMP" ] && t_is_sandbox_path "$T_TMP"; then
        chmod -R u+w "$T_TMP" 2>/dev/null || true
        rm -rf "$T_TMP"
    fi
    T_TMP=""
}
trap t_cleanup EXIT

t_abort() {
    printf 'FATAL (test harness): %s\n' "$*" >&2
    exit 1
}

t_require_sandbox() {
    [ -n "$T_TMP" ] && t_is_sandbox_path "$T_TMP" || t_abort "no active sandbox"
    case "$HOME/" in
        "$T_TMP"/*) ;;
        *) t_abort "HOME is outside the sandbox" ;;
    esac
}

t_pass() {
    T_PASS=$((T_PASS + 1))
    printf '  ok   %s\n' "$*"
}

t_fail() {
    T_FAIL=$((T_FAIL + 1))
    printf '  FAIL %s\n' "$*"
}

t_done() {
    printf '%s: %d passed, %d failed\n' "$T_NAME" "$T_PASS" "$T_FAIL"
    [ "$T_FAIL" -eq 0 ]
}

assert_eq() {
    # assert_eq expected actual description
    if [ "$1" = "$2" ]; then
        t_pass "$3"
    else
        t_fail "$3 (expected '$1', got '$2')"
    fi
}

assert_contains() {
    # assert_contains haystack needle description
    case "$1" in
        *"$2"*) t_pass "$3" ;;
        *) t_fail "$3 (missing '$2')"; T_LAST_OUTPUT="$1"; t_show_output ;;
    esac
}

assert_not_contains() {
    case "$1" in
        *"$2"*) t_fail "$3 (unexpected '$2')"; T_LAST_OUTPUT="$1"; t_show_output ;;
        *) t_pass "$3" ;;
    esac
}

T_LAST_OUTPUT=""
t_show_output() {
    if [ -n "${T_VERBOSE:-}" ]; then
        printf '%s\n' "$T_LAST_OUTPUT" | sed 's/^/        | /'
    fi
}

assert_file_absent() {
    if [ -e "$1" ] || [ -L "$1" ]; then t_fail "$2 ($1 exists)"; else t_pass "$2"; fi
}

assert_symlink() {
    if [ -L "$1" ]; then t_pass "$2"; else t_fail "$2 ($1 is not a symlink)"; fi
}

assert_real_dir() {
    if [ -d "$1" ] && [ ! -L "$1" ]; then t_pass "$2"; else t_fail "$2 ($1 is not a real directory)"; fi
}

# ------------------------------------------------------------- sandbox ----

t_sandbox() {
    # Fresh isolated environment for one scenario.
    t_cleanup
    export PATH="$T_ORIG_PATH"
    local created
    created=$(mktemp -d "$T_ORIG_TMPDIR/dotfiles-test.XXXXXX") || t_abort "mktemp failed"
    t_is_sandbox_path "$created" || t_abort "unexpected sandbox path: '$created'"
    T_TMP="$created"
    case "$T_ORIG_HOME/" in
        "$T_TMP"/*) t_abort "sandbox would contain the real HOME" ;;
    esac
    mkdir -p "$T_TMP/home" "$T_TMP/bin" "$T_TMP/fixtures" || t_abort "cannot populate sandbox"
    export HOME="$T_TMP/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    export XDG_STATE_HOME="$HOME/.local/state"
    export XDG_CACHE_HOME="$HOME/.cache"
    export XDG_DATA_HOME="$HOME/.local/share"
    export MOCK_LOG="$T_TMP/mock.log"
    export MOCK_FIX="$T_TMP/fixtures"
    export MOCK_REAL_PATH="$T_ORIG_PATH"
    export TMPDIR="$T_TMP/tmp"
    mkdir -p "$TMPDIR"
    : > "$MOCK_LOG"
    export PATH="$T_TMP/bin:$T_ORIG_PATH"
    unset HOMEBREW_PREFIX DOTFILES_OS_RELEASE DOTFILES_MACOS_APPS_DIR || true
    unset MOCK_UNAME_S MOCK_UNAME_M || true
    t_mock_default
}

# Commands mocked in every sandbox. Anything that could change the system,
# reach the network or touch a hardware key is here.
T_DEFAULT_MOCKS="uname sudo pacman yay makepkg brew systemctl loginctl curl wget ssh ssh-add ssh-agent ssh-keygen scp ykman fido2-token gpg ping nc rex git
lsblk findmnt swapon blkid sgdisk sfdisk fdisk parted wipefs dd mkfs.fat mkfs.ext4 mkfs.btrfs mkswap mount umount pacstrap genfstab arch-chroot partprobe udevadm hwclock efibootmgr grub-install cryptsetup timedatectl reflector visudo podman fc-list"

t_mock_default() {
    local c
    for c in $T_DEFAULT_MOCKS; do
        t_mock "$c"
    done
}

t_mock() {
    # Create (or replace) a mock for command $1 that dispatches to mocks.sh.
    t_require_sandbox
    local name="$1"
    printf '#!/bin/bash\nexec bash "%s" "%s" "$@"\n' "$T_REPO/tests/mocks/mocks.sh" "$name" > "$T_TMP/bin/$name"
    chmod 755 "$T_TMP/bin/$name"
}

T_BASE_TOOLS="bash sh env sed grep awk sort uniq tr wc head tail cat cut dirname basename mkdir mktemp rm rmdir ls stat readlink find cksum perl id date tee tar chmod touch cp mv ln sleep true false comm xargs tput"

t_restrict_path() {
    # PATH = mocks + a directory holding only the base tools plus the extra
    # real tools given as arguments (e.g. stow git vim zsh). Lets tests
    # model "command not installed" on a host where it is installed.
    local tool real
    t_require_sandbox
    mkdir -p "$T_TMP/sysbin"
    for tool in $T_BASE_TOOLS "$@"; do
        real=$(PATH="$T_ORIG_PATH" command -v "$tool" 2>/dev/null) || continue
        ln -sf "$real" "$T_TMP/sysbin/$tool"
    done
    export PATH="$T_TMP/bin:$T_TMP/sysbin"
}

t_fake_cmd() {
    # t_fake_cmd NAME OUTPUT -> command printing OUTPUT (for version checks)
    t_require_sandbox
    printf '#!/bin/bash\nprintf "%%s\\n" "%s"\n' "$2" > "$T_TMP/bin/$1"
    chmod 755 "$T_TMP/bin/$1"
}

t_log() {
    cat "$MOCK_LOG"
}

t_repo_copy() {
    # Copy the working tree (without .git) to $1, so tests can mutate it and
    # so bootstrap sees a normal (non-worktree) checkout.
    local dest="$1"
    t_require_sandbox
    case "$dest/" in "$T_TMP"/*) ;; *) t_abort "copy outside sandbox: $dest" ;; esac
    mkdir -p "$dest"
    (cd "$T_REPO" && tar cf - --exclude=./.git .) | (cd "$dest" && tar xf -)
}

t_snapshot() {
    # Deterministic snapshot of a tree: type, mode, size, mtime, link target,
    # content checksum. Used to prove that nothing was written.
    local dir="$1"
    t_require_sandbox
    case "$dir/" in "$T_TMP"/*) ;; *) t_abort "snapshot outside sandbox: $dir" ;; esac
    (
        cd "$dir" || exit 1
        find . -print | LC_ALL=C sort | while IFS= read -r p; do
            if [ -L "$p" ]; then
                printf 'L %s -> %s\n' "$p" "$(readlink "$p")"
            elif [ -d "$p" ]; then
                printf 'D %s %s\n' "$p" "$(stat -c '%a %Y' "$p" 2>/dev/null || stat -f '%Lp %m' "$p")"
            else
                printf 'F %s %s %s\n' "$p" "$(stat -c '%a %s %Y' "$p" 2>/dev/null || stat -f '%Lp %z %m' "$p")" "$(cksum < "$p")"
            fi
        done
    )
}

t_os_release() {
    # t_os_release ID -> fixture file, exported as DOTFILES_OS_RELEASE
    printf 'NAME="Test"\nID=%s\n' "$1" > "$MOCK_FIX/os-release"
    export DOTFILES_OS_RELEASE="$MOCK_FIX/os-release"
}

t_as_arch() {
    export MOCK_UNAME_S=Linux MOCK_UNAME_M=x86_64
    t_os_release arch
}

t_as_macos() {
    export MOCK_UNAME_S=Darwin MOCK_UNAME_M=arm64
    export HOMEBREW_PREFIX="$T_TMP/homebrew"
    export DOTFILES_MACOS_APPS_DIR="$T_TMP/Applications"
    mkdir -p "$HOMEBREW_PREFIX/bin" "$HOMEBREW_PREFIX/Cellar" "$HOMEBREW_PREFIX/Caskroom" "$DOTFILES_MACOS_APPS_DIR"
}

t_pacman_installed() {
    # Write the list of "installed" packages for the pacman mock.
    printf '%s\n' "$@" > "$MOCK_FIX/pacman-installed"
}

t_brew_installed() {
    # t_brew_installed formula... -> Cellar dirs; casks with cask: prefix
    local item
    for item in "$@"; do
        case "$item" in
            cask:*) mkdir -p "$HOMEBREW_PREFIX/Caskroom/${item#cask:}" ;;
            *) mkdir -p "$HOMEBREW_PREFIX/Cellar/$item/1.0" ;;
        esac
    done
}

t_forbidden_calls() {
    # Print mock log lines matching any of the given command names.
    local pattern="" c
    for c in "$@"; do
        pattern="${pattern:+$pattern|}$c"
    done
    grep -E "^($pattern)( |$)" "$MOCK_LOG" || true
}
