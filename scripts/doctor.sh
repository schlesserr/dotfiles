#!/bin/bash
# shellcheck disable=SC2088
# SC2088 is off file-wide: "~/..." in report messages is display text, never a path.
# doctor.sh — read-only diagnosis of the dotfiles environment.
#
# Never installs, writes, refreshes package databases, asks for sudo, starts
# or changes services, touches the network, or talks to a security key.
# Never reads private key material or prints configuration values.
#
# Exit codes:
#   0  no FAIL (warnings may exist)
#   1  at least one FAIL: a requirement of the selected profiles is missing
#   2  usage error
#   3  unsupported platform

set -euo pipefail

usage() {
    cat <<'HELP'
Usage:
  scripts/doctor.sh [--profile LIST] [--help]

Options:
  --profile LIST  Comma-separated profiles (default: essential,development)
                  Arch:  essential development desktop system apps extras
                         intel thirdparty aur
                  macOS: essential development extras apps
  --help          Show this help

States: OK, WARN (recommended or optional item missing), FAIL (requirement
of a selected profile missing), SKIP (check not applicable or not possible
without side effects).

Exit codes: 0 no FAIL, 1 FAIL present, 2 usage error, 3 unsupported platform.
HELP
}

script_path="${BASH_SOURCE[0]}"
REPO=$(cd -P "$(dirname "$script_path")/.." && pwd -P)
# shellcheck source=scripts/lib/common.sh
. "$REPO/scripts/lib/common.sh"

profile_arg=""
while [ $# -gt 0 ]; do
    case "$1" in
        --profile)
            [ $# -ge 2 ] || { dot_err "Missing value for --profile"; exit "$EXIT_USAGE"; }
            profile_arg="$2"
            shift 2
            ;;
        --profile=*)
            profile_arg="${1#--profile=}"
            shift
            ;;
        --help|-h)
            usage
            exit "$EXIT_OK"
            ;;
        *)
            dot_err "Unknown option: $1"
            usage >&2
            exit "$EXIT_USAGE"
            ;;
    esac
done

dot_detect_platform
if [ "$DOT_OS" = "unsupported" ]; then
    printf '[FAIL] Unsupported platform: %s %s (supported: Arch Linux, macOS)\n' "$(uname -s 2>/dev/null || echo unknown)" "$DOT_MACHINE"
    exit "$EXIT_UNSUPPORTED"
fi

dot_parse_profiles "$DOT_OS" "${profile_arg:-$DOT_DEFAULT_PROFILES}" || exit "$EXIT_USAGE"
PROFILES="$DOT_PROFILES"

has_profile() {
    case " $PROFILES " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

# Severity of a missing package for a profile.
missing_state() {
    case "$1" in
        essential|development|desktop) printf 'FAIL' ;;
        *) printf 'WARN' ;;
    esac
}

printf 'dotfiles doctor (read-only)\n'
printf 'repository: %s\n' "$REPO"
printf 'profiles:   %s\n' "$PROFILES"

# ------------------------------------------------------------- platform ---

dot_section "Platform"
dot_report OK "Platform: $DOT_OS ($DOT_MACHINE)"
bash_major="${BASH_VERSINFO[0]:-0}"
if [ "$bash_major" -ge 3 ]; then
    dot_report OK "Bash ${BASH_VERSION%%(*}"
else
    dot_report FAIL "Bash ${BASH_VERSION:-unknown} is older than 3.2"
fi

if [ "$DOT_OS" = "macos" ]; then
    case "$DOT_MACHINE" in
        arm64) BREW_PREFIX="${HOMEBREW_PREFIX:-/opt/homebrew}" ;;
        *)     BREW_PREFIX="${HOMEBREW_PREFIX:-/usr/local}"
               dot_report WARN "Non Apple Silicon Mac: rex-yubikey expects /opt/homebrew" ;;
    esac
    APPS_DIR="${DOTFILES_MACOS_APPS_DIR:-/Applications}"
fi

if dot_is_linked_worktree "$REPO"; then
    dot_report WARN "Running from a linked Git worktree: Stow results refer to this checkout, not to the active one"
fi

# ------------------------------------------------------------- packages ---

dot_section "Packages"

check_arch_profile() {
    local profile="$1" manifest pkgs missing state
    manifest=$(dot_profile_manifest "$REPO" arch "$profile")
    if ! pkgs=$(dot_manifest_read "$manifest" 2>/dev/null); then
        dot_report FAIL "Manifest for profile $profile is invalid (run scripts/validate-manifests.sh)"
        return
    fi
    # pacman -T only reads the local database. A failed query is a FAIL,
    # never "nothing missing" (see dot_pacman_missing).
    # shellcheck disable=SC2086
    if ! missing=$(dot_pacman_missing $pkgs 2>/dev/null); then
        dot_report FAIL "Profile $profile: package query failed (pacman -T error); installation state unknown"
        return
    fi
    missing=$(printf '%s\n' "$missing" | sed '/^$/d' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')
    if [ -z "$missing" ]; then
        dot_report OK "Profile $profile: all $(printf '%s\n' "$pkgs" | wc -l | tr -d ' ') packages installed"
    elif dot_profile_is_manual arch "$profile"; then
        dot_report WARN "Profile $profile (manual install): missing $missing"
    else
        state=$(missing_state "$profile")
        dot_report "$state" "Profile $profile: missing $missing"
    fi
}

brew_entry_present() {
    # brew_entry_present KIND NAME
    local kind="$1" name="$2" short user repo
    short="${name##*/}"
    case "$kind" in
        brew) [ -d "$BREW_PREFIX/Cellar/$short" ] ;;
        cask) [ -d "$BREW_PREFIX/Caskroom/$short" ] ;;
        tap)
            user="${name%%/*}"
            repo="${name#*/}"
            [ -d "$BREW_PREFIX/Library/Taps/$user/homebrew-$repo" ]
            ;;
        *) return 1 ;;
    esac
}

check_macos_profile() {
    local profile="$1" manifest entries missing="" n=0 kind name state
    manifest=$(dot_profile_manifest "$REPO" macos "$profile")
    if ! entries=$(dot_brewfile_read "$manifest" 2>/dev/null); then
        dot_report FAIL "Brewfile for profile $profile is invalid (run scripts/validate-manifests.sh)"
        return
    fi
    while read -r kind name; do
        [ -n "$kind" ] || continue
        n=$((n + 1))
        if ! brew_entry_present "$kind" "$name"; then
            missing="${missing:+$missing }$kind:$name"
        fi
    done <<EOF
$entries
EOF
    if [ -z "$missing" ]; then
        dot_report OK "Profile $profile: all $n entries present"
    else
        state=$(missing_state "$profile")
        dot_report "$state" "Profile $profile: missing $missing"
    fi
}

if [ "$DOT_OS" = "arch" ]; then
    if command -v pacman >/dev/null 2>&1; then
        for profile in $PROFILES; do
            check_arch_profile "$profile"
        done
    else
        dot_report FAIL "pacman not found"
    fi
    if has_profile desktop; then
        # Desktop requirements that only exist in the AUR.
        if ! aur_missing=$(dot_pacman_missing betterlockscreen 2>/dev/null); then
            dot_report FAIL "betterlockscreen: package query failed (pacman -T error)"
        elif [ -z "$aur_missing" ]; then
            dot_report OK "betterlockscreen (AUR) installed"
        else
            dot_report WARN "betterlockscreen (AUR, manual) missing: i3 lock and wallpaper bindings will fail"
        fi
        if ! font_missing=$(dot_pacman_missing nerd-fonts-complete-mono-glyphs ttf-firacode-nerd 2>/dev/null); then
            dot_report FAIL "FiraCode Nerd Font: package query failed (pacman -T error)"
        elif [ "$(printf '%s\n' "$font_missing" | sed '/^$/d' | wc -l | tr -d ' ')" -lt 2 ]; then
            dot_report OK "FiraCode Nerd Font Mono provider installed (i3 font)"
        else
            dot_report WARN "No FiraCode Nerd Font provider: install ttf-firacode-nerd or the AUR font"
        fi
    fi
else
    if [ -x "$BREW_PREFIX/bin/brew" ]; then
        dot_report OK "Homebrew found at $BREW_PREFIX (not executed)"
    else
        dot_report FAIL "Homebrew not found at $BREW_PREFIX (install manually, see docs/bootstrap.md)"
    fi
    for profile in $PROFILES; do
        check_macos_profile "$profile"
    done
fi

# ------------------------------------------------------------- commands ---

dot_section "Commands"

safe_version() {
    # Only for tools whose --version has no side effects. The whole output
    # is captured first: piping into `head` would raise SIGPIPE under
    # `set -o pipefail` for long outputs such as `vim --version`.
    local v
    v=$("$@" 2>/dev/null) || true
    v="${v%%$'\n'*}"
    printf '%s\n' "${v%$'\r'}"
}

for cmd in zsh git stow vim; do
    if command -v "$cmd" >/dev/null 2>&1; then
        case "$cmd" in
            vim)
                v=$(safe_version vim --version)
                major=$(printf '%s\n' "$v" | sed -n 's/.*Vi IMproved \([0-9][0-9]*\).*/\1/p')
                if [ -n "$major" ] && [ "$major" -ge 9 ]; then
                    dot_report OK "vim: $v"
                else
                    dot_report FAIL "vim is not Vim 9+ (.vim/lsp.vim uses vim9script): ${v:-unknown}"
                fi
                ;;
            *)
                dot_report OK "$cmd: $(safe_version "$cmd" --version)"
                ;;
        esac
    else
        dot_report FAIL "$cmd not found (essential)"
    fi
done

for cmd in fzf fd rg bat eza zoxide atuin oh-my-posh; do
    if command -v "$cmd" >/dev/null 2>&1; then
        dot_report OK "$cmd available"
    else
        dot_report WARN "$cmd not found (optional in .zshrc/.vim)"
    fi
done

if has_profile development; then
    for cmd in gopls pyright-langserver ruff sqls; do
        if command -v "$cmd" >/dev/null 2>&1; then
            dot_report OK "LSP $cmd available"
        else
            dot_report WARN "LSP $cmd not found (.vim/lsp.vim)"
        fi
    done
    if command -v podman >/dev/null 2>&1; then
        dot_report OK "podman available (storage, volumes and containers not inspected)"
    else
        dot_report WARN "podman not found"
    fi
fi

# ---------------------------------------------------------------- stow ----

dot_section "Dotfiles (Stow)"

if [ -e "$HOME/.stow-global-ignore" ]; then
    dot_report WARN "$HOME/.stow-global-ignore exists: ignored by doctor/bootstrap, but it replaces Stow's default ignore list in manual stow runs"
fi
if [ -e "$REPO/.stow-local-ignore" ]; then
    dot_report WARN "$REPO/.stow-local-ignore exists: it replaces Stow's default ignore list (README, .git…)"
fi
if [ -e "$HOME/.stowrc" ] || [ -L "$HOME/.stowrc" ]; then
    dot_report WARN "$HOME/.stowrc exists: ignored by doctor/bootstrap, but it changes every manual stow run (look for an adopt option there)"
fi
if [ -e "$REPO/base.sh" ]; then
    dot_report WARN "Obsolete base.sh present: never execute it (see docs/recovery.md)"
fi

for d in .config .vim .local .local/bin; do
    p="$HOME/$d"
    if [ -L "$p" ]; then
        dot_report FAIL "$p is a symlink; expected a real directory (--no-folding)"
    elif [ -d "$p" ]; then
        dot_report OK "$p is a real directory"
    else
        dot_report WARN "$p does not exist yet"
    fi
done

if command -v stow >/dev/null 2>&1; then
    stow_ignores=()
    while IFS= read -r a; do
        [ -n "$a" ] && stow_ignores+=("$a")
    done <<IGN
$(dot_stow_platform_ignores "$DOT_OS")
IGN
    if ! dot_stow_load_options "$REPO" 2>/dev/null; then
        dot_report FAIL "$REPO/.stowrc holds options outside the allowlist (only --no-folding and --ignore='REGEX'); bootstrap would refuse"
    elif ! stow_ambiguous=$(dot_ambiguous_names "$REPO"); then
        dot_report FAIL "Cannot scan $REPO for file names that make the Stow plan ambiguous; bootstrap would refuse"
    elif [ -n "$stow_ambiguous" ]; then
        dot_report FAIL "File names with control characters or ' => ' in the repository (? = control character); bootstrap would refuse:"
        printf '%s\n' "$stow_ambiguous" | sed 's/^/         - /'
    else
        # Simulation only (-n), isolated from ~/.stowrc and ./.stowrc.
        stow_out=$(dot_stow_exec "$REPO" "$HOME" -n -v ${stow_ignores[@]+"${stow_ignores[@]}"} 2>&1) && stow_rc=0 || stow_rc=$?
        dot_stow_classify "$stow_out"
        if [ -n "$DOT_STOW_UNEXPECTED" ]; then
            dot_report FAIL "Stow simulation planned operations other than LINK/MKDIR; bootstrap would refuse:"
            printf '%s\n' "$DOT_STOW_UNEXPECTED" | sed 's/^/         - /'
        elif [ "$stow_rc" -ne 0 ] && [ -z "$DOT_STOW_CONFLICTS" ]; then
            dot_report FAIL "Stow simulation failed (exit $stow_rc): $(printf '%s' "$stow_out" | tail -n 1)"
        elif [ -n "$DOT_STOW_CONFLICTS" ]; then
            dot_report FAIL "Stow conflicts ($(printf '%s\n' "$DOT_STOW_CONFLICTS" | sed '/^$/d' | wc -l | tr -d ' ')); bootstrap would refuse to link:"
            printf '%s\n' "$DOT_STOW_CONFLICTS" | sed '/^$/d' | sed 's/^/         - /'
        elif [ -n "$DOT_STOW_PENDING" ]; then
            if ! stow_untracked=$(dot_untracked_files "$REPO" "$DOT_STOW_PENDING"); then
                dot_report FAIL "Cannot list the files tracked by Git in $REPO (git missing or not a Git checkout); bootstrap would refuse to link"
            elif [ -n "$stow_untracked" ]; then
                dot_report FAIL "Stow would link files Git does not track (local, untracked or ignored); bootstrap would refuse:"
                printf '%s\n' "$stow_untracked" | sed 's/^/         - /'
            else
                dot_report WARN "Not linked yet ($(printf '%s\n' "$DOT_STOW_PENDING" | wc -l | tr -d ' ')):"
                printf '%s\n' "$DOT_STOW_PENDING" | sed 's/^/         - /'
            fi
        else
            dot_report OK "All dotfiles linked to this checkout"
        fi
    fi
else
    dot_report SKIP "stow not installed: link state not checked"
fi

points_into_repo() {
    # True when symlink $1 resolves inside $REPO (portable, no readlink -f).
    local link="$1" target dir
    [ -L "$link" ] || return 1
    target=$(readlink "$link")
    case "$target" in
        /*) ;;
        *) target="$(dirname "$link")/$target" ;;
    esac
    dir=$(cd -P "$(dirname "$target")" 2>/dev/null && pwd -P) || return 1
    case "$dir/" in "$REPO"/*) return 0 ;; *) return 1 ;; esac
}

if [ "$DOT_OS" = "arch" ]; then
    if [ -e "$HOME/.local/bin/rex-yubikey" ] || [ -L "$HOME/.local/bin/rex-yubikey" ]; then
        dot_report WARN "~/.local/bin/rex-yubikey exists on Arch (macOS-only tool)"
    else
        dot_report OK "rex-yubikey not linked on Arch"
    fi
else
    for f in .config/i3/config .config/i3status/config; do
        if points_into_repo "$HOME/$f"; then
            dot_report WARN "~/$f is linked on macOS (Arch-only)"
        fi
    done
    if points_into_repo "$HOME/.local/bin/rex-yubikey" && [ -x "$HOME/.local/bin/rex-yubikey" ]; then
        dot_report OK "rex-yubikey linked and executable"
    else
        dot_report WARN "rex-yubikey not linked/executable at ~/.local/bin"
    fi
fi

# ------------------------------------------------------- shell / editor ---

dot_section "Shell and editor"

check_path() {
    # check_path STATE-IF-MISSING PATH DESCRIPTION
    if [ -e "$2" ]; then
        dot_report OK "$3"
    else
        dot_report "$1" "$3 — missing: $2"
    fi
}

case "${SHELL:-}" in
    */zsh) dot_report OK "Login shell is zsh" ;;
    *)     dot_report WARN "Login shell is not zsh (change manually with chsh)" ;;
esac
check_path WARN "$HOME/.oh-my-zsh/oh-my-zsh.sh" "Oh My Zsh (manual; .zshrc falls back without it)"
check_path WARN "$HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting" "zsh-syntax-highlighting plugin (manual)"
check_path WARN "$HOME/.vim/autoload/plug.vim" "vim-plug (manual)"
check_path WARN "$HOME/.vim/plugged" "Vim plugins directory (:PlugInstall, manual)"
if has_profile development; then
    check_path WARN "$HOME/.config/sqls/config.yml" "sqls configuration (not versioned)"
fi
if [ "$DOT_OS" = "arch" ] && has_profile desktop; then
    check_path WARN "$HOME/Pictures/ascii.jpg" "i3 wallpaper (not versioned)"
    check_path WARN "$HOME/.config/picom.conf" "picom configuration (not versioned)"
fi

# ----------------------------------------------------------- platform -----

if [ "$DOT_OS" = "macos" ]; then
    dot_section "macOS"
    if [ -x "$BREW_PREFIX/bin/ssh" ] && [ -x "$BREW_PREFIX/bin/ssh-agent" ] && [ -x "$BREW_PREFIX/bin/ssh-add" ]; then
        dot_report OK "Homebrew OpenSSH present (required for FIDO / rex-yubikey)"
    else
        dot_report FAIL "Homebrew OpenSSH missing at $BREW_PREFIX/bin (required for FIDO / rex-yubikey)"
    fi
    ssh_path=$(command -v ssh 2>/dev/null || true)
    if [ "$ssh_path" = "$BREW_PREFIX/bin/ssh" ]; then
        dot_report OK "ssh in PATH resolves to Homebrew OpenSSH"
    else
        dot_report WARN "ssh in PATH is ${ssh_path:-absent}, not $BREW_PREFIX/bin/ssh"
    fi
    for app in Ghostty AeroSpace Rex Tailscale; do
        check_path WARN "$APPS_DIR/$app.app" "$app.app"
    done
    dot_report SKIP "AeroSpace configuration is not versioned yet"
fi

# -------------------------------------------------------------- git/ssh ---

dot_section "Git and SSH (no content read, no network)"

if command -v git >/dev/null 2>&1; then
    for key in user.name user.email; do
        if git config --global --get "$key" >/dev/null 2>&1; then
            dot_report OK "git $key is set"
        else
            dot_report WARN "git $key is not set"
        fi
    done
    if [ "$(git config --global --get commit.gpgsign 2>/dev/null || true)" = "true" ]; then
        dot_report WARN "commit.gpgsign=true: every commit will require the security key"
    else
        dot_report OK "Commit signing is optional (commit.gpgsign not true)"
    fi
fi

ssh_dir="$HOME/.ssh"
if [ -d "$ssh_dir" ]; then
    mode=$(dot_file_mode "$ssh_dir" || echo unknown)
    case "$mode" in
        700) dot_report OK "~/.ssh mode 700" ;;
        *)   dot_report WARN "~/.ssh mode is $mode (expected 700)" ;;
    esac
    for id in principal backup; do
        key="$ssh_dir/id_ed25519_sk_$id"
        if [ -f "$key" ] && [ -f "$key.pub" ]; then
            mode=$(dot_file_mode "$key" || echo unknown)
            case "$mode" in
                600|400) dot_report OK "Security key handle '$id' present (mode $mode)" ;;
                *)       dot_report FAIL "Key handle '$id' has mode $mode (expected 600)" ;;
            esac
        else
            dot_report WARN "Security key handle '$id' not found (expected for this setup)"
        fi
    done
    if [ -f "$ssh_dir/config" ]; then
        mode=$(dot_file_mode "$ssh_dir/config" || echo unknown)
        case "$mode" in
            *[2367]?|*?[2367]) dot_report FAIL "~/.ssh/config is group/other writable (mode $mode)" ;;
            *) dot_report OK "~/.ssh/config present (mode $mode, not read)" ;;
        esac
    else
        dot_report WARN "~/.ssh/config not found"
    fi
else
    dot_report WARN "~/.ssh not found"
fi
dot_report SKIP "Security key presence and GitHub authentication are never tested by doctor"

# ------------------------------------------------------------- services ---

if [ "$DOT_OS" = "arch" ] && command -v systemctl >/dev/null 2>&1; then
    dot_section "Services (state only, nothing is changed)"

    unit_report() {
        # unit_report SCOPE UNIT
        local scope_flag="" active enabled
        [ "$1" = user ] && scope_flag="--user"
        # shellcheck disable=SC2086
        active=$(systemctl $scope_flag is-active "$2" 2>/dev/null || true)
        # shellcheck disable=SC2086
        enabled=$(systemctl $scope_flag is-enabled "$2" 2>/dev/null || true)
        active=$(printf '%s' "$active" | head -n 1)
        enabled=$(printf '%s' "$enabled" | head -n 1)
        if [ "$active" = active ]; then
            dot_report OK "$1 $2: active (${enabled:-unknown})"
        else
            dot_report WARN "$1 $2: ${active:-unknown} (${enabled:-unknown})"
        fi
    }

    if has_profile system; then
        for unit in systemd-networkd.service systemd-resolved.service systemd-timesyncd.service iwd.service sshd.service tailscaled.service ufw.service; do
            unit_report system "$unit"
        done
        wo=$(systemctl is-failed systemd-networkd-wait-online.service 2>/dev/null || true)
        if [ "$(printf '%s' "$wo" | head -n 1)" = failed ]; then
            dot_report WARN "systemd-networkd-wait-online failed: known issue (Ethernet without carrier, Wi-Fi online). See docs/recovery.md"
        else
            dot_report OK "systemd-networkd-wait-online not failed"
        fi
    else
        dot_report SKIP "System services: select --profile ...,system to check"
    fi

    if has_profile desktop || has_profile thirdparty; then
        if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -S "$XDG_RUNTIME_DIR/bus" ]; then
            if has_profile desktop; then
                for unit in pipewire.socket pipewire-pulse.socket wireplumber.service; do
                    unit_report user "$unit"
                done
            fi
            if has_profile thirdparty; then
                unit_report user rex.socket
                dot_report SKIP "rex.service may be disabled: socket activation starts it"
            fi
        else
            dot_report SKIP "User services: no user systemd session available"
        fi
        if has_profile thirdparty && command -v loginctl >/dev/null 2>&1; then
            linger=$(loginctl show-user "${USER:-$(id -un)}" --property=Linger --value 2>/dev/null || true)
            if [ "$linger" = yes ]; then
                dot_report OK "Linger enabled (user services survive logout)"
            else
                dot_report WARN "Linger not enabled (rex.socket stops at logout)"
            fi
        fi
    fi
fi

# -------------------------------------------------------------- summary ---

printf '\nSummary: %d OK, %d WARN, %d FAIL, %d SKIP\n' "$DOT_N_OK" "$DOT_N_WARN" "$DOT_N_FAIL" "$DOT_N_SKIP"
if [ "$DOT_N_FAIL" -gt 0 ]; then
    exit "$EXIT_FAIL"
fi
exit "$EXIT_OK"
