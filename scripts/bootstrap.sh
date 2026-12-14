#!/bin/bash
# bootstrap.sh — configure an already installed Arch Linux or macOS system.
#
# Default: print the plan (dry-run). Nothing is installed, refreshed, written,
# linked, and sudo is not requested. Changes require --apply.
#
# Never: partitions disks, touches the bootloader, removes packages, enables
# services, changes the network, adds repositories or keys, builds AUR
# packages, runs `curl | sh`, uses `--noconfirm`, `brew bundle cleanup`,
# `stow --adopt` or overwrites existing files.
#
# Exit codes:
#   0  plan printed (dry-run) / apply finished and the final doctor passed
#   1  a step failed, a package query failed, or the final doctor reported
#      FAIL (re-run to resume: every phase is idempotent)
#   2  usage error
#   3  unsupported platform
#   4  refused: root user, Stow conflicts or unsafe Stow options, linked
#      worktree, no confirmation

set -euo pipefail

usage() {
    cat <<'HELP'
Usage:
  scripts/bootstrap.sh [--profile LIST] [--apply [--yes]] [options]

Without --apply, prints the plan only (dry-run, no changes).

Options:
  --profile LIST   Comma-separated profiles (default: essential,development)
                   Arch:  essential development desktop system apps extras
                          intel thirdparty aur
                   macOS: essential development extras apps
                   thirdparty and aur are always manual (listed, never run)
  --apply          Execute the plan (asks for confirmation)
  --yes            Skip this script's confirmation prompt (requires --apply).
                   pacman and brew still ask their own questions.
  --skip-packages  Do not install packages
  --skip-stow      Do not link dotfiles
  --sync-upgrade   Arch: run a full system upgrade (`pacman -Syu`), also
                   installing missing packages (`--needed`). Runs even when
                   nothing is missing. Not combinable with --skip-packages.
  --help           Show this help

Exit codes: 0 ok, 1 step failed / query failed / final doctor FAIL,
2 usage, 3 unsupported platform, 4 refused.
HELP
}

script_path="${BASH_SOURCE[0]}"
REPO=$(cd -P "$(dirname "$script_path")/.." && pwd -P)
# shellcheck source=scripts/lib/common.sh
. "$REPO/scripts/lib/common.sh"

# ------------------------------------------------------------ arguments ---

profile_arg=""
apply=0
assume_yes=0
skip_packages=0
skip_stow=0
sync_upgrade=0

while [ $# -gt 0 ]; do
    case "$1" in
        --profile)
            [ $# -ge 2 ] || { dot_err "Missing value for --profile"; exit "$EXIT_USAGE"; }
            profile_arg="$2"
            shift 2
            continue
            ;;
        --profile=*)    profile_arg="${1#--profile=}" ;;
        --apply)        apply=1 ;;
        --yes)          assume_yes=1 ;;
        --skip-packages) skip_packages=1 ;;
        --skip-stow)    skip_stow=1 ;;
        --sync-upgrade) sync_upgrade=1 ;;
        --help|-h)      usage; exit "$EXIT_OK" ;;
        *)
            dot_err "Unknown option: $1"
            usage >&2
            exit "$EXIT_USAGE"
            ;;
    esac
    shift
done

if [ "$assume_yes" -eq 1 ] && [ "$apply" -eq 0 ]; then
    dot_die "$EXIT_USAGE" "--yes requires --apply"
fi
if [ "$skip_packages" -eq 1 ] && [ "$skip_stow" -eq 1 ]; then
    dot_die "$EXIT_USAGE" "--skip-packages and --skip-stow together leave nothing to do"
fi
if [ "$sync_upgrade" -eq 1 ] && [ "$skip_packages" -eq 1 ]; then
    dot_die "$EXIT_USAGE" "--sync-upgrade and --skip-packages contradict each other"
fi

dot_detect_platform
if [ "$DOT_OS" = "unsupported" ]; then
    dot_die "$EXIT_UNSUPPORTED" "unsupported platform $(uname -s 2>/dev/null || echo unknown) (supported: Arch Linux, macOS)"
fi
if [ "$sync_upgrade" -eq 1 ] && [ "$DOT_OS" != "arch" ]; then
    dot_die "$EXIT_USAGE" "--sync-upgrade is only valid on Arch Linux"
fi
dot_parse_profiles "$DOT_OS" "${profile_arg:-$DOT_DEFAULT_PROFILES}" || exit "$EXIT_USAGE"
PROFILES="$DOT_PROFILES"

uid=$(id -u 2>/dev/null) || uid=""
case "$uid" in
    ''|*[!0-9]*) dot_die "$EXIT_REFUSED" "cannot determine the current user id" ;;
    0) dot_die "$EXIT_REFUSED" "do not run as root; sudo is requested only for package installation" ;;
esac

case "$DOT_OS:$DOT_MACHINE" in
    macos:arm64) BREW_PREFIX="${HOMEBREW_PREFIX:-/opt/homebrew}" ;;
    macos:*)     BREW_PREFIX="${HOMEBREW_PREFIX:-/usr/local}" ;;
    *)           BREW_PREFIX="" ;;
esac

# ------------------------------------------------------------- planning ---

PLAN_PKG_ARCH=""          # missing official packages (space separated)
PLAN_BREWFILES=()         # Brewfiles with missing entries
PLAN_MANUAL=()            # human steps, never executed
PLAN_BLOCKERS=()          # reasons an --apply would be refused
PLAN_WARNINGS=()
STOW_PENDING=""
STOW_CONFLICTS=""
STOW_UNEXPECTED=""
STOW_UNTRACKED=""         # LINK targets Git does not track
STOW_AMBIGUOUS=""         # repository paths whose names make Stow's plan ambiguous
STOW_STATE="unknown"      # clean | pending | conflicts | unsafe | untracked | unverified | ambiguous | invalid | unavailable | skipped
QUERY_FAILED=0            # a package query failed: state unknown, exit 1

add_manual()   { PLAN_MANUAL+=("$*"); }
add_blocker()  { PLAN_BLOCKERS+=("$*"); }
add_warning()  { PLAN_WARNINGS+=("$*"); }

plan_arch_packages() {
    local profile manifest pkgs missing
    if ! command -v pacman >/dev/null 2>&1; then
        add_blocker "pacman not found"
        return
    fi
    for profile in $PROFILES; do
        manifest=$(dot_profile_manifest "$REPO" arch "$profile")
        pkgs=$(dot_manifest_read "$manifest") || dot_die "$EXIT_FAIL" "invalid manifest $manifest (run scripts/validate-manifests.sh)"
        # Local database query only (no refresh). A failed query is never
        # read as "nothing missing" (see dot_pacman_missing).
        # shellcheck disable=SC2086
        if ! missing=$(dot_pacman_missing $pkgs); then
            QUERY_FAILED=1
            add_blocker "package query failed for profile $profile (pacman -T): installation state unknown"
            continue
        fi
        missing=$(printf '%s\n' "$missing" | sed '/^$/d' | tr '\n' ' ' | sed 's/ $//')
        [ -n "$missing" ] || continue
        if dot_profile_is_manual arch "$profile"; then
            case "$profile" in
                aur)
                    add_manual "AUR ($profile): review each PKGBUILD and build as your user with makepkg -si: $missing"
                    ;;
                thirdparty)
                    add_manual "Third-party repositories: add and verify the repository and its signing key yourself, then install: $missing"
                    ;;
            esac
        else
            PLAN_PKG_ARCH="${PLAN_PKG_ARCH:+$PLAN_PKG_ARCH }$missing"
        fi
    done
    # de-duplicate, keep order
    local p out="" seen=" "
    for p in $PLAN_PKG_ARCH; do
        case "$seen" in *" $p "*) ;; *) seen="$seen$p "; out="${out:+$out }$p" ;; esac
    done
    PLAN_PKG_ARCH="$out"
    if { [ -n "$PLAN_PKG_ARCH" ] || [ "$sync_upgrade" -eq 1 ]; } && ! command -v sudo >/dev/null 2>&1; then
        add_blocker "sudo not found (needed to install packages)"
    fi
}

brew_entry_present() {
    local kind="$1" name="$2" short="${2##*/}" user repo
    case "$kind" in
        brew) [ -d "$BREW_PREFIX/Cellar/$short" ] ;;
        cask) [ -d "$BREW_PREFIX/Caskroom/$short" ] ;;
        tap)
            user="${name%%/*}"
            repo="${name#*/}"
            [ -d "$BREW_PREFIX/Library/Taps/$user/homebrew-$repo" ]
            ;;
    esac
}

plan_macos_packages() {
    local profile manifest entries kind name missing
    if [ ! -x "$BREW_PREFIX/bin/brew" ]; then
        add_blocker "Homebrew not found at $BREW_PREFIX"
        add_manual "Install Homebrew from https://brew.sh after reviewing the installer; this script never downloads or pipes installers"
        return
    fi
    for profile in $PROFILES; do
        manifest=$(dot_profile_manifest "$REPO" macos "$profile")
        entries=$(dot_brewfile_read "$manifest") || dot_die "$EXIT_FAIL" "invalid Brewfile $manifest (run scripts/validate-manifests.sh)"
        missing=""
        while read -r kind name; do
            [ -n "$kind" ] || continue
            brew_entry_present "$kind" "$name" || missing="${missing:+$missing }$name"
        done <<ENTRIES
$entries
ENTRIES
        if [ -n "$missing" ]; then
            PLAN_BREWFILES+=("$manifest")
            add_warning "Brewfile.$profile missing: $missing"
        fi
    done
}

STOW_IGNORES=()
while IFS= read -r _ign; do
    [ -n "$_ign" ] && STOW_IGNORES+=("$_ign")
done <<IGN
$(dot_stow_platform_ignores "$DOT_OS")
IGN

stow_run() {
    # stow_run [extra stow args...] — validated repository options only,
    # isolated from ~/.stowrc, ./.stowrc and ~/.stow-global-ignore
    # (see dot_stow_exec in scripts/lib/common.sh).
    dot_stow_exec "$REPO" "$HOME" ${STOW_IGNORES[@]+"${STOW_IGNORES[@]}"} "$@"
}

plan_stow() {
    local out rc
    if [ "$skip_stow" -eq 1 ]; then
        STOW_STATE="skipped"
        return
    fi
    if dot_is_linked_worktree "$REPO"; then
        add_blocker "repository is a linked Git worktree (development checkout): link from the stable checkout instead"
    fi
    if [ "$REPO" != "$HOME/.dotfiles" ]; then
        add_warning "repository is not at ~/.dotfiles: links will point to $REPO"
    fi
    if [ -e "$HOME/.stowrc" ] || [ -L "$HOME/.stowrc" ]; then
        add_warning "$HOME/.stowrc is ignored by this script; it still changes manual stow runs (look for an adopt option there)"
    fi
    if [ -e "$HOME/.stow-global-ignore" ]; then
        add_warning "$HOME/.stow-global-ignore is ignored by this script; it still changes manual stow runs"
    fi
    if ! dot_stow_load_options "$REPO"; then
        STOW_STATE="invalid"
        add_blocker "$REPO/.stowrc holds options outside the allowlist (only --no-folding and --ignore='REGEX')"
        return
    fi
    # Stow's plan is read line by line: names with control characters or
    # " => " could forge or hide operations. Refused before Stow runs.
    if ! STOW_AMBIGUOUS=$(dot_ambiguous_names "$REPO"); then
        STOW_STATE="ambiguous"
        STOW_AMBIGUOUS="(the repository tree could not be scanned)"
        add_blocker "cannot scan $REPO for file names that make the Stow plan ambiguous"
        return
    elif [ -n "$STOW_AMBIGUOUS" ]; then
        STOW_STATE="ambiguous"
        add_blocker "file names with control characters or ' => ' in the repository (shown with ? for control characters): rename or remove them"
        return
    fi
    if ! command -v stow >/dev/null 2>&1; then
        STOW_STATE="unavailable"
        return
    fi
    out=$(stow_run -n -v 2>&1) && rc=0 || rc=$?
    dot_stow_classify "$out"
    STOW_PENDING="$DOT_STOW_PENDING"
    STOW_CONFLICTS="$DOT_STOW_CONFLICTS"
    STOW_UNEXPECTED="$DOT_STOW_UNEXPECTED"
    if [ -n "$STOW_UNEXPECTED" ]; then
        STOW_STATE="unsafe"
        add_blocker "Stow simulation planned operations other than LINK/MKDIR (only new links are ever created)"
    elif [ "$rc" -ne 0 ] || [ -n "$STOW_CONFLICTS" ]; then
        STOW_STATE="conflicts"
        [ -n "$STOW_CONFLICTS" ] || STOW_CONFLICTS="stow simulation failed: $(printf '%s' "$out" | tail -n 1)"
        add_blocker "Stow conflicts: move or remove the listed files yourself (never --adopt)"
    elif [ -n "$STOW_PENDING" ]; then
        # Only files tracked by Git are ever linked: Stow would also link
        # local, untracked or ignored files lying in the checkout.
        if ! STOW_UNTRACKED=$(dot_untracked_files "$REPO" "$STOW_PENDING"); then
            STOW_STATE="unverified"
            add_blocker "cannot list the files tracked by Git in $REPO (git missing or not a Git checkout): only tracked files are ever linked"
        elif [ -n "$STOW_UNTRACKED" ]; then
            STOW_STATE="untracked"
            add_blocker "Stow would link files that Git does not track (local, untracked or ignored): move them out of the repository, or commit them if they belong there"
        else
            STOW_STATE="pending"
        fi
    else
        STOW_STATE="clean"
    fi
}

plan_manual_common() {
    [ -e "$HOME/.oh-my-zsh/oh-my-zsh.sh" ] ||
        add_manual "Oh My Zsh: clone https://github.com/ohmyzsh/ohmyzsh to ~/.oh-my-zsh after review (.zshrc works without it)"
    [ -e "$HOME/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting" ] ||
        add_manual "zsh-syntax-highlighting: clone https://github.com/zsh-users/zsh-syntax-highlighting into ~/.oh-my-zsh/custom/plugins/"
    [ -e "$HOME/.vim/autoload/plug.vim" ] ||
        add_manual "vim-plug: download plug.vim from https://github.com/junegunn/vim-plug into ~/.vim/autoload/, review, then :PlugInstall"
    case "${SHELL:-}" in
        */zsh) ;;
        *) add_manual "Login shell: chsh -s \"\$(command -v zsh)\"" ;;
    esac
    if [ "$DOT_OS" = "arch" ]; then
        case " $PROFILES " in
            *" system "*)
                add_manual "Services are never enabled by bootstrap: enable what you need with systemctl (see docs/bootstrap.md)"
                ;;
        esac
        case " $PROFILES " in
            *" desktop "*)
                add_manual "Desktop: betterlockscreen and the FiraCode Nerd Font are in the aur profile; picom.conf and ~/Pictures/ascii.jpg are not versioned"
                ;;
        esac
    fi
}

if [ "$skip_packages" -eq 0 ]; then
    if [ "$DOT_OS" = "arch" ]; then
        plan_arch_packages
    else
        plan_macos_packages
    fi
fi
plan_stow
plan_manual_common

# If stow itself will be installed by this run, the link plan comes later.
if [ "$STOW_STATE" = "unavailable" ]; then
    case " $PLAN_PKG_ARCH " in
        *" stow "*) ;;
        *)
            if [ "$DOT_OS" = "macos" ] && [ "${#PLAN_BREWFILES[@]}" -gt 0 ]; then
                :
            else
                add_blocker "stow is not installed and not planned (select the essential profile)"
            fi
            ;;
    esac
fi

# ---------------------------------------------------------------- report --

pkg_command_arch() {
    if [ "$sync_upgrade" -eq 1 ] && [ -n "$PLAN_PKG_ARCH" ]; then
        printf 'sudo pacman -Syu --needed -- %s' "$PLAN_PKG_ARCH"
    elif [ "$sync_upgrade" -eq 1 ]; then
        printf 'sudo pacman -Syu'
    else
        printf 'sudo pacman -S --needed -- %s' "$PLAN_PKG_ARCH"
    fi
}

arch_package_step() {
    # True when the Arch package phase has something to run.
    [ -n "$PLAN_PKG_ARCH" ] || [ "$sync_upgrade" -eq 1 ]
}

print_plan() {
    local f i
    printf 'dotfiles bootstrap — %s\n' "$([ "$apply" -eq 1 ] && echo APPLY || echo 'DRY-RUN (no changes)')"
    printf 'platform:   %s (%s)\n' "$DOT_OS" "$DOT_MACHINE"
    printf 'repository: %s\n' "$REPO"
    printf 'target:     %s\n' "$HOME"
    printf 'profiles:   %s\n' "$PROFILES"

    printf '\n1. Packages\n'
    if [ "$skip_packages" -eq 1 ]; then
        printf '   skipped (--skip-packages)\n'
    elif [ "$DOT_OS" = "arch" ]; then
        if [ "$QUERY_FAILED" -eq 1 ]; then
            printf '   UNKNOWN: the package query failed (see BLOCKED below)\n'
        fi
        if arch_package_step; then
            printf '   %s\n' "$(pkg_command_arch)"
            if [ "$sync_upgrade" -eq 0 ]; then
                printf '   note: no database refresh; run a full `sudo pacman -Syu` first if packages are not found\n'
            else
                printf '   note: --sync-upgrade performs a FULL system upgrade\n'
                [ -n "$PLAN_PKG_ARCH" ] || printf '   (nothing missing: upgrade only)\n'
            fi
        elif [ "$QUERY_FAILED" -eq 0 ]; then
            printf '   nothing to install\n'
        fi
    else
        if [ "${#PLAN_BREWFILES[@]}" -gt 0 ]; then
            for f in "${PLAN_BREWFILES[@]}"; do
                printf '   brew bundle install --no-upgrade --file=%s\n' "$f"
            done
        else
            printf '   nothing to install\n'
        fi
    fi

    printf '\n2. Dotfiles (Stow, --no-folding)\n'
    case "$STOW_STATE" in
        skipped)     printf '   skipped (--skip-stow)\n' ;;
        unavailable) printf '   stow not installed yet: links are planned after the package step\n' ;;
        clean)       printf '   nothing to link: every dotfile already points to this checkout\n' ;;
        pending)
            printf '   link %s file(s):\n' "$(printf '%s\n' "$STOW_PENDING" | wc -l | tr -d ' ')"
            printf '%s\n' "$STOW_PENDING" | sed 's/^/     + /'
            ;;
        conflicts)
            printf '   CONFLICTS (nothing will be linked):\n'
            printf '%s\n' "$STOW_CONFLICTS" | sed 's/^/     ! /'
            ;;
        unsafe)
            printf '   UNSAFE: Stow would do more than create links (nothing will be linked):\n'
            printf '%s\n' "$STOW_UNEXPECTED" | sed 's/^/     ! /'
            ;;
        untracked)
            printf '   UNTRACKED: Stow would link files Git does not track (nothing will be linked):\n'
            printf '%s\n' "$STOW_UNTRACKED" | sed 's/^/     ! /'
            ;;
        unverified)
            printf '   UNVERIFIED: the files tracked by Git are unknown (nothing will be linked)\n'
            ;;
        ambiguous)
            printf '   AMBIGUOUS: file names Stow cannot report unambiguously (nothing will be linked):\n'
            printf '%s\n' "$STOW_AMBIGUOUS" | sed 's/^/     ! /'
            ;;
        invalid)
            printf '   INVALID repository .stowrc (nothing will be linked)\n'
            ;;
    esac

    printf '\n3. Manual steps (never executed by this script)\n'
    if [ "${#PLAN_MANUAL[@]}" -eq 0 ]; then
        printf '   none\n'
    else
        for i in "${PLAN_MANUAL[@]}"; do
            printf '   - %s\n' "$i"
        done
    fi

    if [ "${#PLAN_WARNINGS[@]}" -gt 0 ]; then
        printf '\nWarnings\n'
        for i in "${PLAN_WARNINGS[@]}"; do
            printf '   - %s\n' "$i"
        done
    fi
    if [ "${#PLAN_BLOCKERS[@]}" -gt 0 ]; then
        printf '\nApply is BLOCKED:\n'
        for i in "${PLAN_BLOCKERS[@]}"; do
            printf '   x %s\n' "$i"
        done
    fi
}

print_plan

if [ "$apply" -eq 0 ]; then
    printf '\nDry-run only. Re-run with --apply to execute.\n'
    [ "$QUERY_FAILED" -eq 0 ] || exit "$EXIT_FAIL"
    [ "${#PLAN_BLOCKERS[@]}" -eq 0 ] || exit "$EXIT_REFUSED"
    exit "$EXIT_OK"
fi

# ----------------------------------------------------------------- apply --

if [ "$QUERY_FAILED" -eq 1 ]; then
    dot_die "$EXIT_FAIL" "package query failed: apply refused before any change"
fi
if [ "${#PLAN_BLOCKERS[@]}" -gt 0 ]; then
    dot_die "$EXIT_REFUSED" "apply refused before any change (see BLOCKED above)"
fi

if [ "$assume_yes" -eq 0 ]; then
    if [ ! -t 0 ]; then
        dot_die "$EXIT_REFUSED" "no terminal for confirmation; pass --yes to confirm non-interactively"
    fi
    printf '\nType "apply" to execute the plan above: '
    answer=""
    read -r answer || true
    [ "$answer" = "apply" ] || dot_die "$EXIT_REFUSED" "not confirmed; nothing changed"
fi

LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"
mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/bootstrap-$(date '+%Y%m%d-%H%M%S').log"
log() {
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$*" >> "$LOG_FILE"
}
log "start os=$DOT_OS profiles=$PROFILES repo=$REPO"

step_fail() {
    log "FAILED: $*"
    dot_err "Step failed: $*"
    dot_err "Nothing is rolled back automatically. Fix the cause and re-run; completed steps are skipped. Log: $LOG_FILE"
    exit "$EXIT_FAIL"
}

# Phase: packages
if [ "$skip_packages" -eq 0 ]; then
    if [ "$DOT_OS" = "arch" ] && arch_package_step; then
        log "packages: $(pkg_command_arch)"
        printf '\n==> %s\n' "$(pkg_command_arch)"
        # shellcheck disable=SC2086
        if [ "$sync_upgrade" -eq 1 ] && [ -n "$PLAN_PKG_ARCH" ]; then
            sudo pacman -Syu --needed -- $PLAN_PKG_ARCH || step_fail "pacman -Syu --needed"
        elif [ "$sync_upgrade" -eq 1 ]; then
            sudo pacman -Syu || step_fail "pacman -Syu"
        else
            sudo pacman -S --needed -- $PLAN_PKG_ARCH || step_fail "pacman -S --needed"
        fi
        log "packages: done"
    elif [ "$DOT_OS" = "macos" ] && [ "${#PLAN_BREWFILES[@]}" -gt 0 ]; then
        for f in "${PLAN_BREWFILES[@]}"; do
            log "packages: brew bundle install --no-upgrade --file=$f"
            printf '\n==> brew bundle install --no-upgrade --file=%s\n' "$f"
            "$BREW_PREFIX/bin/brew" bundle install --no-upgrade --file="$f" || step_fail "brew bundle install --file=$f"
        done
        log "packages: done"
    fi
fi

# Phase: stow (re-validated right before linking)
if [ "$skip_stow" -eq 0 ]; then
    command -v stow >/dev/null 2>&1 || step_fail "stow is still not available after the package step"
    plan_stow
    case "$STOW_STATE" in
        conflicts)
            log "stow: conflicts detected at apply time"
            printf '%s\n' "$STOW_CONFLICTS" | sed 's/^/  ! /' >&2
            dot_die "$EXIT_REFUSED" "Stow conflicts appeared; nothing was linked"
            ;;
        untracked|unverified|ambiguous)
            log "stow: files not tracked by Git, tracking unknown or ambiguous file names, at apply time ($STOW_STATE)"
            printf '%s\n' "$STOW_UNTRACKED$STOW_AMBIGUOUS" | sed '/^$/d' | sed 's/^/  ! /' >&2
            dot_die "$EXIT_REFUSED" "Stow would link files Git does not track, tracking is unknown, or file names are ambiguous; nothing was linked"
            ;;
        unsafe|invalid)
            log "stow: unsafe or invalid Stow configuration at apply time ($STOW_STATE)"
            printf '%s\n' "$STOW_UNEXPECTED" | sed '/^$/d' | sed 's/^/  ! /' >&2
            dot_die "$EXIT_REFUSED" "Stow would do more than create links; nothing was linked"
            ;;
        clean)
            printf '\n==> dotfiles already linked\n'
            log "stow: nothing to do"
            ;;
        pending)
            printf '\n==> linking dotfiles into %s\n' "$HOME"
            log "stow: linking $(printf '%s\n' "$STOW_PENDING" | wc -l | tr -d ' ') file(s)"
            stow_out=$(stow_run -v 2>&1) || { printf '%s\n' "$stow_out" >&2; step_fail "stow"; }
            dot_stow_classify "$stow_out"
            [ -z "$DOT_STOW_UNEXPECTED$DOT_STOW_CONFLICTS" ] || step_fail "stow reported unexpected operations: $DOT_STOW_UNEXPECTED$DOT_STOW_CONFLICTS"
            plan_stow
            [ "$STOW_STATE" = "clean" ] || step_fail "post-link verification (state: $STOW_STATE)"
            log "stow: done"
            ;;
        *)
            step_fail "unexpected stow state: $STOW_STATE"
            ;;
    esac
fi

# Phase: final check (read-only)
printf '\n==> doctor (read-only)\n'
doctor_rc=0
bash "$REPO/scripts/doctor.sh" --profile "$(printf '%s' "$PROFILES" | tr ' ' ',')" || doctor_rc=$?
log "doctor exit=$doctor_rc"
if [ "${#PLAN_MANUAL[@]}" -gt 0 ]; then
    printf 'Manual steps remain (see section 3 of the plan).\n'
fi
if [ "$doctor_rc" -ne 0 ]; then
    log "finished: final doctor reported problems (exit $doctor_rc)"
    printf '\nBootstrap applied its steps, but the final doctor reported FAIL (exit %s): the environment is NOT complete. Fix the FAIL items above and re-run. Log: %s\n' "$doctor_rc" "$LOG_FILE" >&2
    exit "$EXIT_FAIL"
fi
log "finished"
printf '\nBootstrap finished. Doctor passed. Log: %s\n' "$LOG_FILE"
exit "$EXIT_OK"
