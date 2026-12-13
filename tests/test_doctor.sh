#!/bin/bash
# shellcheck disable=SC2046
# SC2046 is off file-wide: package lists from all_pkgs are split on purpose
# (names come from manifests validated against the package-name regex).
# doctor.sh: platforms, profiles, missing tools, services, Stow state, exit
# codes, and proof of no side effects (snapshots + forbidden mock calls).

. "$(dirname "$0")/lib/assert.sh"
. "$T_REPO/scripts/lib/common.sh"

FORBIDDEN="sudo curl wget ssh ssh-add ssh-agent ssh-keygen scp ykman fido2-token gpg ping nc brew yay makepkg podman fc-list rex reflector timedatectl"
SECRET_MARK="DO-NOT-PRINT-$$"

setup_repo() {
    REPO="$T_TMP/dotfiles"
    t_repo_copy "$REPO"
    DOCTOR="$REPO/scripts/doctor.sh"
}

all_pkgs() {
    # all_pkgs profile... -> names from the Arch manifests
    local p
    for p in "$@"; do
        dot_manifest_read "$(dot_profile_manifest "$REPO" arch "$p")"
    done
}

stow_home() {
    # Link the repo into the sandbox HOME with the real stow (test setup).
    local os="$1" ign=""
    if [ "$os" = arch ]; then
        ign='--ignore=^\.local/bin/rex-yubikey$'
        (cd "$REPO" && stow --dir="$REPO" --target="$HOME" "$ign" .)
    else
        (cd "$REPO" && stow --dir="$REPO" --target="$HOME" '--ignore=^\.config/i3(/.*)?$' '--ignore=^\.config/i3status(/.*)?$' .)
    fi
}

fake_user_env() {
    mkdir -p "$HOME/.ssh" "$HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting" "$HOME/.vim/autoload" "$HOME/.vim/plugged" "$HOME/.config/sqls" "$HOME/Pictures"
    chmod 700 "$HOME/.ssh"
    for id in principal backup; do
        printf '%s\n' "$SECRET_MARK" > "$HOME/.ssh/id_ed25519_sk_$id"
        printf 'fake-pub\n' > "$HOME/.ssh/id_ed25519_sk_$id.pub"
        chmod 600 "$HOME/.ssh/id_ed25519_sk_$id"
    done
    printf '# %s\n' "$SECRET_MARK" > "$HOME/.ssh/config"
    chmod 600 "$HOME/.ssh/config"
    touch "$HOME/.oh-my-zsh/oh-my-zsh.sh" "$HOME/.vim/autoload/plug.vim" "$HOME/.config/sqls/config.yml" "$HOME/Pictures/ascii.jpg" "$HOME/.config/picom.conf"
    printf '[user]\n\tname = %s\n\temail = x@example.invalid\n' "$SECRET_MARK" > "$HOME/.gitconfig"
    export SHELL=/bin/zsh
}

run_doctor() {
    out=$(bash "$DOCTOR" "$@" 2>&1); rc=$?
}

assert_no_side_effects() {
    # $1 = description; compares snapshots taken before the run.
    local after_home after_repo calls
    after_home=$(t_snapshot "$HOME")
    after_repo=$(t_snapshot "$REPO")
    assert_eq "$before_home" "$after_home" "$1: HOME unchanged"
    assert_eq "$before_repo" "$after_repo" "$1: repository unchanged"
    # shellcheck disable=SC2086
    calls=$(t_forbidden_calls $FORBIDDEN)
    assert_eq "" "$calls" "$1: no forbidden command called"
    calls=$(grep -E '^pacman ' "$MOCK_LOG" | grep -vE '^pacman -T ' || true)
    assert_eq "" "$calls" "$1: pacman only used with -T (local query)"
    calls=$(grep -E '^systemctl ' "$MOCK_LOG" | grep -vE ' is-(active|enabled|failed) ' || true)
    assert_eq "" "$calls" "$1: systemctl only queried"
    calls=$(grep -E '^git (fetch|pull|push|clone|ls-remote|remote)' "$MOCK_LOG" || true)
    assert_eq "" "$calls" "$1: no git network command"
    assert_not_contains "$out" "$SECRET_MARK" "$1: no key/config content printed"
}

snapshot_before() {
    before_home=$(t_snapshot "$HOME")
    before_repo=$(t_snapshot "$REPO")
}

# ---------------------------------------------------------------- usage ----
t_sandbox; setup_repo; t_as_arch
run_doctor --help
assert_eq 0 "$rc" "--help exits 0"
assert_contains "$out" "Exit codes" "--help documents exit codes"
run_doctor --bogus
assert_eq 2 "$rc" "unknown option exits 2"
run_doctor --profile
assert_eq 2 "$rc" "--profile without value exits 2"
run_doctor --profile nope
assert_eq 2 "$rc" "unknown profile exits 2"

t_os_release ubuntu
run_doctor
assert_eq 3 "$rc" "non-Arch Linux is unsupported (exit 3)"
export MOCK_UNAME_S=FreeBSD
run_doctor
assert_eq 3 "$rc" "FreeBSD is unsupported (exit 3)"

t_as_macos
run_doctor --profile desktop
assert_eq 2 "$rc" "desktop profile does not exist on macOS (exit 2)"

# ---------------------------------------------------- Arch, all present ----
t_sandbox; setup_repo; t_as_arch
t_restrict_path stow git vim zsh fzf fd rg bat eza zoxide
t_pacman_installed $(all_pkgs essential development desktop system) betterlockscreen nerd-fonts-complete-mono-glyphs
fake_user_env
stow_home arch
mkdir -p "$MOCK_FIX/systemd/system"
for u in systemd-networkd.service systemd-resolved.service systemd-timesyncd.service iwd.service sshd.service tailscaled.service ufw.service; do
    printf 'active enabled\n' > "$MOCK_FIX/systemd/system/$u"
done
printf 'failed enabled\n' > "$MOCK_FIX/systemd/system/systemd-networkd-wait-online.service"
snapshot_before
run_doctor --profile essential,development,desktop,system
assert_eq 0 "$rc" "arch complete environment exits 0"
assert_contains "$out" "Platform: arch (x86_64)" "arch detected"
assert_contains "$out" "[OK  ] Profile essential: all" "essential satisfied"
assert_contains "$out" "[OK  ] Profile desktop: all" "desktop satisfied"
assert_contains "$out" "All dotfiles linked to this checkout" "stow state clean"
assert_contains "$out" "rex-yubikey not linked on Arch" "rex-yubikey absent on Arch"
assert_contains "$out" "known issue" "wait-online failure is a known WARN"
assert_contains "$out" "Summary:" "summary printed"
assert_not_contains "$out" "[FAIL]" "no FAIL in complete environment"
assert_contains "$out" "Obsolete base.sh present" "base.sh flagged as obsolete"
assert_no_side_effects "arch complete"
first="$out"
run_doctor --profile essential,development,desktop,system
assert_eq "$first" "$out" "output is deterministic across runs"

# ------------------------------------------------ Arch, missing things ----
t_sandbox; setup_repo; t_as_arch
t_restrict_path stow git zsh
t_pacman_installed $(all_pkgs essential development | grep -vx stow | grep -vx ripgrep)
fake_user_env
snapshot_before
run_doctor
assert_eq 1 "$rc" "missing essential packages/commands exit 1"
assert_contains "$out" "[FAIL] Profile essential: missing ripgrep stow" "missing packages listed sorted"
assert_contains "$out" "[FAIL] vim not found (essential)" "missing vim is FAIL"
assert_contains "$out" "[WARN] fzf not found" "optional command is WARN"
assert_contains "$out" "Not linked yet" "unlinked dotfiles reported"
assert_no_side_effects "arch missing"

# optional profile missing -> WARN only
t_pacman_installed $(all_pkgs essential development)
t_fake_cmd vim "VIM - Vi IMproved 9.1 (2024)"
run_doctor --profile essential,extras
assert_contains "$out" "[WARN] Profile extras: missing" "missing optional profile is WARN"
assert_contains "$out" "[WARN] Profile" "WARN state used"

# manual profile -> WARN with manual note
run_doctor --profile essential,aur
assert_contains "$out" "Profile aur (manual install): missing" "AUR profile reported as manual"

# Vim 8 -> FAIL
t_fake_cmd vim "VIM - Vi IMproved 8.2 (2019)"
run_doctor --profile essential
assert_contains "$out" "is not Vim 9+" "Vim older than 9 is FAIL"

# ----------------------------------------- Arch, Stow conflicts/folding ----
t_sandbox; setup_repo; t_as_arch
t_restrict_path stow git vim zsh
t_pacman_installed $(all_pkgs essential development)
fake_user_env
printf 'local zshrc\n' > "$HOME/.zshrc"
mkdir -p "$T_TMP/elsewhere/vim"
ln -s "$T_TMP/elsewhere/vim" "$HOME/.vim.tmp"
mkdir -p "$HOME/.local/bin"
ln -s "$REPO/.local/bin/rex-yubikey" "$HOME/.local/bin/rex-yubikey"
t_rm "$HOME/.config"
ln -s "$T_TMP/elsewhere" "$HOME/.config"
snapshot_before
run_doctor
assert_eq 1 "$rc" "stow conflict exits 1"
assert_contains "$out" "[FAIL] Stow conflicts" "conflict reported"
assert_contains "$out" ".zshrc" "conflicting file named"
assert_contains "$out" "is a symlink; expected a real directory" "folded .config detected"
assert_contains "$out" "rex-yubikey exists on Arch" "rex-yubikey on Arch warned"
assert_no_side_effects "arch conflicts"
assert_eq "local zshrc" "$(cat "$HOME/.zshrc")" "conflicting file content untouched"

# ---------------------------------------------- Arch, bad permissions ----
t_sandbox; setup_repo; t_as_arch
t_restrict_path stow git vim zsh
t_pacman_installed $(all_pkgs essential development)
fake_user_env
chmod 644 "$HOME/.ssh/id_ed25519_sk_backup"
chmod 666 "$HOME/.ssh/config"
printf '[commit]\n\tgpgsign = true\n' >> "$HOME/.gitconfig"
snapshot_before
run_doctor
assert_contains "$out" "Key handle 'backup' has mode 644" "wrong key handle mode is FAIL"
assert_contains "$out" "group/other writable" "writable ssh config is FAIL"
assert_contains "$out" "commit.gpgsign=true" "mandatory signing warned"
assert_no_side_effects "arch permissions"

# ------------------------------------------------------- macOS fixture ----
t_sandbox; setup_repo; t_as_macos
t_restrict_path stow git vim zsh
fake_user_env
printf '#!/bin/bash\nexit 0\n' > "$HOMEBREW_PREFIX/bin/brew"
for b in ssh ssh-agent ssh-add; do
    printf '#!/bin/bash\nexit 0\n' > "$HOMEBREW_PREFIX/bin/$b"
done
chmod 755 "$HOMEBREW_PREFIX/bin/"*
export PATH="$HOMEBREW_PREFIX/bin:$PATH"
for kind_name in $(dot_brewfile_read "$REPO/packages/macos/Brewfile.essential" | awk '{print $2}') $(dot_brewfile_read "$REPO/packages/macos/Brewfile.development" | awk '{print $2}'); do
    t_brew_installed "$kind_name"
done
for app in Ghostty AeroSpace Rex Tailscale; do mkdir -p "$DOTFILES_MACOS_APPS_DIR/$app.app"; done
stow_home macos
snapshot_before
run_doctor
assert_eq 0 "$rc" "macOS complete fixture exits 0"
assert_contains "$out" "Platform: macos (arm64)" "macOS detected"
assert_contains "$out" "Homebrew OpenSSH present" "Homebrew OpenSSH detected"
assert_contains "$out" "ssh in PATH resolves to Homebrew OpenSSH" "ssh PATH order checked"
assert_contains "$out" "rex-yubikey linked and executable" "rex-yubikey linked on macOS"
assert_file_absent "$HOME/.config/i3/config" "i3 not linked on macOS"
assert_contains "$out" "All dotfiles linked to this checkout" "macOS stow clean with platform ignores"
assert_no_side_effects "macOS complete"
calls=$(grep -E '^brew ' "$MOCK_LOG" || true)
assert_eq "" "$calls" "brew never executed by doctor"

t_rm "$HOMEBREW_PREFIX/Cellar/openssh" "$HOMEBREW_PREFIX/bin/ssh-agent"
run_doctor
assert_eq 1 "$rc" "macOS without Homebrew OpenSSH exits 1"
assert_contains "$out" "Homebrew OpenSSH missing" "missing Homebrew OpenSSH is FAIL"
assert_contains "$out" "missing brew:openssh" "openssh missing from essential profile"

t_rm "$HOMEBREW_PREFIX/bin/brew"
run_doctor
assert_contains "$out" "Homebrew not found" "missing Homebrew reported"

# ----------------------------------- H04: failed package query is a FAIL ---
arch_complete_env() {
    t_sandbox; setup_repo; t_as_arch
    t_restrict_path stow git vim zsh fzf fd rg bat eza zoxide
    t_pacman_installed $(all_pkgs essential development desktop) betterlockscreen nerd-fonts-complete-mono-glyphs
    fake_user_env
    stow_home arch
}
for mode in "MOCK_PACMAN_T_EXIT=1" "MOCK_PACMAN_T_SILENT127=1" "MOCK_PACMAN_T_GARBAGE=not-requested"; do
    arch_complete_env
    export "${mode?}"
    snapshot_before
    run_doctor --profile essential,development,desktop
    assert_eq 1 "$rc" "H04 doctor exits 1 when pacman -T fails ($mode)"
    assert_contains "$out" "[FAIL] Profile essential: package query failed" "H04 profile query failure is FAIL ($mode)"
    assert_contains "$out" "[FAIL] betterlockscreen: package query failed" "H04 AUR query failure is FAIL ($mode)"
    assert_not_contains "$out" "Profile essential: all" "H04 failed query never reported as installed ($mode)"
    assert_no_side_effects "H04 $mode"
    unset MOCK_PACMAN_T_EXIT MOCK_PACMAN_T_SILENT127 MOCK_PACMAN_T_GARBAGE
done

# --------------------------------- H03: ~/.stowrc cannot change the view ---
arch_complete_env
t_rm "$HOME/.zshrc"
printf 'local zshrc\n' > "$HOME/.zshrc"
printf -- '--adopt\n--ignore=zshrc\n--simulate\n' > "$HOME/.stowrc"
printf '^\\.zshrc$\n' > "$HOME/.stow-global-ignore"
snapshot_before
run_doctor --profile essential,development,desktop
assert_eq 1 "$rc" "H03 doctor: conflict still detected with --adopt/--ignore in ~/.stowrc"
assert_contains "$out" "Stow conflicts (1)" "H03 doctor: .zshrc conflict reported, not adopted or ignored"
assert_contains "$out" ".stowrc exists: ignored by doctor/bootstrap" "H03 doctor: ~/.stowrc reported as ignored"
assert_contains "$out" ".stow-global-ignore exists: ignored" "H03 doctor: ~/.stow-global-ignore reported as ignored"
assert_no_side_effects "H03 hostile ~/.stowrc"

arch_complete_env
printf -- '--adopt\n' >> "$REPO/.stowrc"
snapshot_before
run_doctor --profile essential,development,desktop
assert_eq 1 "$rc" "H03 doctor: repo .stowrc outside the allowlist is FAIL"
assert_contains "$out" "outside the allowlist" "H03 doctor: allowlist reason given"
assert_no_side_effects "H03 repo .stowrc"

t_done
