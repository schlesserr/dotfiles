#!/bin/bash
# Validate package manifests: syntax, names, duplicates, profile coverage
# and, optionally, availability in the local pacman sync database.
#
# Read-only. Never refreshes databases, never touches the network.
#
# Exit codes: 0 valid, 1 invalid manifests, 2 usage error.

set -euo pipefail

usage() {
    cat <<'HELP'
Usage:
  scripts/validate-manifests.sh [--check-available] [--help]

Checks every file in packages/arch/*.txt and packages/macos/Brewfile.*:
  - only package names / the restricted Brewfile subset (no code)
  - valid names, no duplicates inside a file or across files of a platform
  - every profile has a manifest and every manifest belongs to a profile

Options:
  --check-available  On Arch, query the LOCAL sync database (pacman -Si,
                     no refresh) for official profiles; AUR names must not
                     shadow an official package. Skipped elsewhere.
  --help             Show this help
HELP
}

script_path="${BASH_SOURCE[0]}"
REPO=$(cd -P "$(dirname "$script_path")/.." && pwd -P)
# shellcheck source=scripts/lib/common.sh
. "$REPO/scripts/lib/common.sh"

check_available=0
while [ $# -gt 0 ]; do
    case "$1" in
        --check-available) check_available=1 ;;
        --help|-h) usage; exit "$EXIT_OK" ;;
        *) dot_err "Unknown option: $1"; usage >&2; exit "$EXIT_USAGE" ;;
    esac
    shift
done

errors=0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-validate.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fail() {
    dot_err "INVALID: $*"
    errors=$((errors + 1))
}

# ---------------------------------------------------------------- Arch ----

: > "$tmp/arch-all"
for f in "$REPO"/packages/arch/*.txt; do
    [ -e "$f" ] || { fail "no Arch manifests found"; break; }
    base=$(basename "$f")
    if ! dot_manifest_read "$f" > "$tmp/list" 2> "$tmp/err"; then
        while IFS= read -r l; do fail "$l"; done < "$tmp/err"
    fi
    dups=$(LC_ALL=C sort "$tmp/list" | uniq -d)
    [ -z "$dups" ] || fail "$base: duplicate entries: $(printf '%s' "$dups" | tr '\n' ' ')"
    [ -s "$tmp/list" ] || fail "$base: no packages"
    sed "s|\$| $base|" "$tmp/list" >> "$tmp/arch-all"
done
cross=$(awk '{print $1}' "$tmp/arch-all" | LC_ALL=C sort | uniq -d)
if [ -n "$cross" ]; then
    for p in $cross; do
        fail "package '$p' is listed in more than one Arch manifest: $(awk -v p="$p" '$1==p{print $2}' "$tmp/arch-all" | tr '\n' ' ')"
    done
fi

# Every Arch profile has a manifest; every manifest is a profile or install-base.
for profile in $(dot_profiles_for_os arch); do
    m=$(dot_profile_manifest "$REPO" arch "$profile")
    [ -f "$m" ] || fail "profile arch:$profile has no manifest ($m)"
done
for f in "$REPO"/packages/arch/*.txt; do
    [ -e "$f" ] || break
    base=$(basename "$f" .txt)
    case "$base" in
        install-base) continue ;;
        hardware-intel) base=intel ;;
    esac
    found=0
    for profile in $(dot_profiles_for_os arch); do
        [ "$profile" = "$base" ] && found=1
    done
    [ "$found" -eq 1 ] || fail "manifest $(basename "$f") does not belong to any profile"
done

# --------------------------------------------------------------- macOS ----

: > "$tmp/mac-all"
for f in "$REPO"/packages/macos/Brewfile.*; do
    [ -e "$f" ] || { fail "no Brewfiles found"; break; }
    base=$(basename "$f")
    if ! dot_brewfile_read "$f" > "$tmp/list" 2> "$tmp/err"; then
        while IFS= read -r l; do fail "$l"; done < "$tmp/err"
    fi
    dups=$(LC_ALL=C sort "$tmp/list" | uniq -d)
    [ -z "$dups" ] || fail "$base: duplicate entries: $(printf '%s' "$dups" | tr '\n' ' ')"
    grep -Eq '^(brew|cask) ' "$tmp/list" || fail "$base: no formulae or casks"
    grep -E '^(brew|cask) ' "$tmp/list" | sed "s|\$| $base|" >> "$tmp/mac-all" || true
done
cross=$(awk '{print $1" "$2}' "$tmp/mac-all" | LC_ALL=C sort | uniq -d)
if [ -n "$cross" ]; then
    fail "entries listed in more than one Brewfile: $(printf '%s' "$cross" | tr '\n' ';')"
fi
for profile in $(dot_profiles_for_os macos); do
    m=$(dot_profile_manifest "$REPO" macos "$profile")
    [ -f "$m" ] || fail "profile macos:$profile has no Brewfile ($m)"
done
for f in "$REPO"/packages/macos/Brewfile.*; do
    [ -e "$f" ] || break
    base=$(basename "$f")
    base="${base#Brewfile.}"
    found=0
    for profile in $(dot_profiles_for_os macos); do
        [ "$profile" = "$base" ] && found=1
    done
    [ "$found" -eq 1 ] || fail "$(basename "$f") does not belong to any profile"
done

# --------------------------------------------------------- availability ---

if [ "$check_available" -eq 1 ]; then
    dot_detect_platform
    if [ "$DOT_OS" != "arch" ] || ! command -v pacman >/dev/null 2>&1; then
        printf 'SKIP availability: requires native Arch with pacman\n'
    else
        while read -r pkg manifest; do
            case "$manifest" in
                aur.txt)
                    if LC_ALL=C pacman -Si -- "$pkg" >/dev/null 2>&1; then
                        printf 'NOTE %s (aur.txt) is also available in a configured repository\n' "$pkg"
                    fi
                    ;;
                thirdparty.txt)
                    if ! LC_ALL=C pacman -Si -- "$pkg" >/dev/null 2>&1; then
                        printf 'NOTE %s (thirdparty.txt) not in configured repositories (manual repo)\n' "$pkg"
                    fi
                    ;;
                *)
                    if ! LC_ALL=C pacman -Si -- "$pkg" >/dev/null 2>&1; then
                        fail "$pkg ($manifest) not found in the local sync database"
                    fi
                    ;;
            esac
        done < "$tmp/arch-all"
        printf 'Availability checked against the local sync database (not refreshed).\n'
    fi
fi

if [ "$errors" -gt 0 ]; then
    dot_err "$errors problem(s) found."
    exit "$EXIT_FAIL"
fi
printf 'Manifests OK: %s Arch packages, %s Homebrew entries.\n' \
    "$(wc -l < "$tmp/arch-all" | tr -d ' ')" "$(wc -l < "$tmp/mac-all" | tr -d ' ')"
exit "$EXIT_OK"
