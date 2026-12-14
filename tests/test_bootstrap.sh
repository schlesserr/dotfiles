#!/bin/bash
# shellcheck disable=SC2046
# SC2046 is off file-wide: package lists from all_pkgs are split on purpose
# (names come from manifests validated against the package-name regex).
# bootstrap.sh: arguments, dry-run default, explicit apply, package manager
# commands (mocked), failures, idempotence, refusals.

. "$(dirname "$0")/lib/assert.sh"
. "$T_REPO/scripts/lib/common.sh"

setup() {
    t_sandbox
    REPO="$HOME/.dotfiles"
    t_repo_copy "$REPO"
    BOOT="$REPO/scripts/bootstrap.sh"
    t_restrict_path stow git vim zsh
    export SHELL=/bin/zsh
}

all_pkgs() {
    local p
    for p in "$@"; do
        dot_manifest_read "$(dot_profile_manifest "$REPO" arch "$p")"
    done
}

run_boot() {
    out=$(bash "$BOOT" "$@" < /dev/null 2>&1); rc=$?
}

no_changes() {
    # $1 description; requires before_* snapshots
    assert_eq "$before_home" "$(t_snapshot "$HOME")" "$1: HOME unchanged"
    calls=$(t_forbidden_calls sudo brew yay makepkg curl wget ssh)
    assert_eq "" "$calls" "$1: no sudo/brew/AUR/network call"
    calls=$(grep -E '^pacman ' "$MOCK_LOG" | grep -vE '^pacman -T ' || true)
    assert_eq "" "$calls" "$1: pacman only queried"
}

# ---------------------------------------------------------------- usage ---
setup; t_as_arch
run_boot --help
assert_eq 0 "$rc" "--help exits 0"
assert_contains "$out" "Without --apply, prints the plan only" "--help explains dry-run default"
for args in "--bogus" "--profile" "--yes" "--profile nope" "--profile essential,," "--skip-packages --skip-stow"; do
    # shellcheck disable=SC2086
    run_boot $args
    assert_eq 2 "$rc" "usage error: $args"
done
t_as_macos
run_boot --sync-upgrade
assert_eq 2 "$rc" "--sync-upgrade rejected on macOS"
t_os_release debian; export MOCK_UNAME_S=Linux
run_boot
assert_eq 3 "$rc" "non-Arch Linux unsupported"
t_as_arch
t_fake_cmd id 0
run_boot
assert_eq 4 "$rc" "root is refused"
assert_contains "$out" "do not run as root" "root refusal explained"
t_rm "$T_TMP/bin/id"

# ------------------------------------------------------- Arch dry-run ------
setup; t_as_arch
t_pacman_installed $(all_pkgs essential development | grep -vx ripgrep | grep -vx npm)
before_home=$(t_snapshot "$HOME")
run_boot
assert_eq 0 "$rc" "dry-run exits 0"
assert_contains "$out" "DRY-RUN (no changes)" "dry-run is the default"
assert_contains "$out" "sudo pacman -S --needed -- ripgrep npm" "plan shows exact pacman command"
assert_not_contains "$out" "--noconfirm" "never --noconfirm"
assert_not_contains "$out" "-Sy " "never -Sy partial upgrade"
assert_contains "$out" "link " "plan lists links"
assert_contains "$out" "+ .zshrc" "plan lists .zshrc link"
assert_not_contains "$out" "rex-yubikey" "rex-yubikey not planned on Arch"
assert_contains "$out" "Re-run with --apply" "dry-run explains how to apply"
no_changes "arch dry-run"
assert_file_absent "$HOME/.local/state/dotfiles" "dry-run writes no log"

run_boot --sync-upgrade
assert_contains "$out" "sudo pacman -Syu --needed -- ripgrep npm" "--sync-upgrade plans a full upgrade"

run_boot --profile essential,development,aur,thirdparty
assert_contains "$out" "AUR (aur): review each PKGBUILD" "AUR only as manual step"
assert_contains "$out" "Third-party repositories" "third-party repos only as manual step"
assert_not_contains "$out" "betterlockscreen ripgrep" "AUR packages not mixed into pacman command"
no_changes "arch dry-run with manual profiles"

# ------------------------------------------------------- Arch apply -------
run_boot --apply
assert_eq 4 "$rc" "apply without terminal and without --yes is refused"
no_changes "apply refused"

run_boot --apply --yes
assert_eq 0 "$rc" "apply --yes succeeds"
assert_contains "$(t_log)" "sudo pacman -S --needed -- ripgrep npm" "sudo pacman called with --needed and exact packages"
assert_not_contains "$(t_log)" "--noconfirm" "no --noconfirm passed"
assert_symlink "$HOME/.zshrc" ".zshrc linked after apply"
log_files=$(ls "$HOME/.local/state/dotfiles/" 2>/dev/null | wc -l | tr -d ' ')
assert_eq 1 "$log_files" "apply writes one log file"
assert_contains "$out" "doctor (read-only)" "doctor runs at the end"

# second apply: packages now "installed", links present -> no actions
t_pacman_installed $(all_pkgs essential development)
: > "$MOCK_LOG"
before_home_links=$(cd "$HOME" && find . -type l -print | LC_ALL=C sort | while read -r l; do printf '%s %s\n' "$l" "$(readlink "$l")"; done)
run_boot --apply --yes
assert_eq 0 "$rc" "second apply succeeds"
assert_contains "$out" "nothing to install" "second run installs nothing"
assert_contains "$out" "dotfiles already linked" "second run links nothing"
calls=$(t_forbidden_calls sudo)
assert_eq "" "$calls" "second run does not call sudo"
after_links=$(cd "$HOME" && find . -type l -print | LC_ALL=C sort | while read -r l; do printf '%s %s\n' "$l" "$(readlink "$l")"; done)
assert_eq "$before_home_links" "$after_links" "links identical after second run"

# ---------------------------------------------- Arch failures ------------
setup; t_as_arch
t_pacman_installed $(all_pkgs essential development | grep -vx jq)
export MOCK_PACMAN_EXIT=1
run_boot --apply --yes
assert_eq 1 "$rc" "pacman failure exits 1"
assert_contains "$out" "Nothing is rolled back automatically" "failure explains recovery"
assert_file_absent "$HOME/.zshrc" "no linking after a failed package step"
unset MOCK_PACMAN_EXIT

t_rm "$T_TMP/bin/sudo"
: > "$MOCK_LOG"
run_boot --apply --yes
assert_eq 4 "$rc" "missing sudo blocks apply before changes"
assert_contains "$out" "sudo not found" "missing sudo explained"
assert_file_absent "$HOME/.zshrc" "nothing linked when blocked"

# stow missing and not planned
setup; t_as_arch
t_rm "$T_TMP/sysbin/stow"
t_pacman_installed $(all_pkgs essential development | grep -vx stow)
run_boot --skip-packages
assert_eq 4 "$rc" "dry-run reports blocked when stow can never be available"
run_boot
assert_eq 0 "$rc" "stow missing but planned: dry-run ok"
assert_contains "$out" "links are planned after the package step" "stow plan deferred"

# ----------------------------------------------------------- worktree -----
setup; t_as_arch
t_pacman_installed $(all_pkgs essential development)
t_rm "$REPO/.git"
printf 'gitdir: /somewhere/.git/worktrees/x\n' > "$REPO/.git"
before_home=$(t_snapshot "$HOME")
run_boot
assert_eq 4 "$rc" "linked worktree: dry-run reports BLOCKED"
assert_contains "$out" "linked Git worktree" "worktree refusal explained"
run_boot --apply --yes
assert_eq 4 "$rc" "linked worktree: apply refused"
no_changes "worktree refusal"

# --------------------------------------------------------- repo location --
setup; t_as_arch
t_pacman_installed $(all_pkgs essential development)
OTHER="$T_TMP/elsewhere/dotfiles"
t_repo_copy "$OTHER"
out=$(bash "$OTHER/scripts/bootstrap.sh" < /dev/null 2>&1)
assert_contains "$out" "repository is not at ~/.dotfiles" "warns when repo is not ~/.dotfiles"

# ------------------------------------------------------------ macOS -------
setup; t_as_macos
before_home=$(t_snapshot "$HOME")
run_boot
assert_eq 4 "$rc" "macOS without Homebrew: dry-run BLOCKED"
assert_contains "$out" "never downloads or pipes installers" "Homebrew install left manual"
no_changes "macOS without Homebrew"

t_macos_complete "$REPO" essential
t_brew_installed node uv
before_home=$(t_snapshot "$HOME")
: > "$MOCK_LOG"
run_boot
assert_eq 0 "$rc" "macOS dry-run exits 0"
assert_contains "$out" "brew bundle install --no-upgrade --file=$REPO/packages/macos/Brewfile.development" "plan shows brew bundle for missing profile only"
assert_not_contains "$out" "Brewfile.essential" "complete Brewfile not reapplied"
assert_contains "$out" "+ .local/bin/rex-yubikey" "rex-yubikey planned on macOS"
assert_not_contains "$out" ".config/i3/config" "i3 not planned on macOS"
no_changes "macOS dry-run"

run_boot --apply --yes
assert_eq 0 "$rc" "macOS apply succeeds"
brew_calls=$(grep -E '^brew ' "$MOCK_LOG")
assert_eq "brew bundle install --no-upgrade --file=$REPO/packages/macos/Brewfile.development" "$brew_calls" "only one brew bundle install, with --no-upgrade"
assert_not_contains "$brew_calls" "cleanup" "no brew cleanup"
assert_not_contains "$brew_calls" "update" "no brew update"
assert_symlink "$HOME/.local/bin/rex-yubikey" "rex-yubikey linked on macOS"
assert_file_absent "$HOME/.config/i3" "i3 not linked on macOS"

export MOCK_BREW_EXIT=1
t_rm "$HOMEBREW_PREFIX/Cellar/gh"
run_boot --apply --yes --profile essential,development,extras
assert_eq 1 "$rc" "brew failure exits 1"
unset MOCK_BREW_EXIT

# ------------------------------- H04: failed package query is not "ok" ---
for mode in "MOCK_PACMAN_T_EXIT=1" "MOCK_PACMAN_T_SILENT127=1" "MOCK_PACMAN_T_GARBAGE=not-requested"; do
    setup; t_as_arch
    t_pacman_installed $(all_pkgs essential development)
    export "${mode?}"
    before_home=$(t_snapshot "$HOME")
    run_boot
    assert_eq 1 "$rc" "H04 dry-run exits 1 when pacman -T fails ($mode)"
    assert_contains "$out" "package query failed" "H04 failed query reported ($mode)"
    assert_not_contains "$out" "nothing to install" "H04 failed query is not 'nothing to install' ($mode)"
    run_boot --apply --yes
    assert_eq 1 "$rc" "H04 apply refused when pacman -T fails ($mode)"
    no_changes "H04 $mode"
    assert_file_absent "$HOME/.zshrc" "H04 nothing linked after a failed query ($mode)"
    unset MOCK_PACMAN_T_EXIT MOCK_PACMAN_T_SILENT127 MOCK_PACMAN_T_GARBAGE
done

# ------------------------------------ M01: final doctor FAIL -> exit 1 ---
setup; t_as_arch
t_pacman_installed $(all_pkgs essential development | grep -vx jq)
run_boot --skip-packages --apply --yes
assert_eq 1 "$rc" "M01 apply exits 1 when the final doctor reports FAIL"
assert_contains "$out" "final doctor reported FAIL" "M01 incomplete environment explained"
assert_symlink "$HOME/.zshrc" "M01 completed steps are kept (links created)"
log=$(cat "$HOME/.local/state/dotfiles/"bootstrap-*.log)
assert_contains "$log" "final doctor reported problems" "M01 log records the doctor failure"
t_pacman_installed $(all_pkgs essential development)
run_boot --skip-packages --apply --yes
assert_eq 0 "$rc" "M01 re-run with a passing doctor exits 0"
assert_contains "$out" "Doctor passed" "M01 success states the doctor passed"

# ---------------------------- M02: --sync-upgrade with nothing missing ---
setup; t_as_arch
t_pacman_installed $(all_pkgs essential development)
run_boot --sync-upgrade
assert_eq 0 "$rc" "M02 dry-run with --sync-upgrade and nothing missing"
assert_contains "$out" "sudo pacman -Syu" "M02 plan shows the full upgrade"
assert_contains "$out" "upgrade only" "M02 plan explains that only the upgrade runs"
assert_not_contains "$out" "nothing to install" "M02 upgrade is not skipped"
: > "$MOCK_LOG"
run_boot --sync-upgrade --apply --yes
assert_eq 0 "$rc" "M02 apply --sync-upgrade succeeds"
assert_contains "$(t_log)" "sudo pacman -Syu" "M02 sudo pacman -Syu executed although nothing was missing"
assert_eq "pacman -Syu" "$(grep -E '^pacman -S' "$MOCK_LOG" | sed 's/ *$//')" "M02 exactly one pacman -Syu, no package list"
run_boot --sync-upgrade --skip-packages
assert_eq 2 "$rc" "M02 --sync-upgrade with --skip-packages is a usage error"
t_rm "$T_TMP/bin/sudo"
run_boot --sync-upgrade
assert_eq 4 "$rc" "M02 --sync-upgrade without sudo is blocked"
assert_contains "$out" "sudo not found" "M02 missing sudo explained"

t_done
