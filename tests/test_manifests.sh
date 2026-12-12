#!/bin/bash
# Manifest parser, Brewfile subset, validator and profile composition.

. "$(dirname "$0")/lib/assert.sh"
. "$T_REPO/scripts/lib/common.sh"

t_sandbox

# --- the real manifests are valid --------------------------------------------
out=$(bash "$T_REPO/scripts/validate-manifests.sh" 2>&1); rc=$?
assert_eq 0 "$rc" "validator accepts repository manifests"
assert_contains "$out" "Manifests OK" "validator prints summary"

# --- parser: comments, blanks, inline comments --------------------------------
cat > "$T_TMP/m.txt" <<'EOF'
# header

zsh
git        # inline comment
   bat
no-newline-at-end
EOF
printf 'last' >> "$T_TMP/m.txt"
out=$(dot_manifest_read "$T_TMP/m.txt" 2>&1); rc=$?
assert_eq 0 "$rc" "parser accepts comments and blank lines"
assert_eq "zsh git bat no-newline-at-end last" "$(printf '%s' "$out" | tr '\n' ' ')" "parser output is ordered names (last line without newline kept)"

# --- parser rejects anything that is not a bare name --------------------------
for bad in 'zsh git' '$(touch PWNED)' '`touch PWNED`' 'foo;bar' 'Foo' '-rf' '../x' 'a|b' '${HOME}'; do
    printf '%s\n' "$bad" > "$T_TMP/bad.txt"
    (cd "$T_TMP" && dot_manifest_read "$T_TMP/bad.txt" >/dev/null 2>&1); rc=$?
    assert_eq 1 "$rc" "parser rejects: $bad"
done
assert_file_absent "$T_TMP/PWNED" "no command substitution is ever evaluated"

out=$(dot_manifest_read "$T_TMP/does-not-exist.txt" 2>&1); rc=$?
assert_eq 1 "$rc" "missing manifest is an error"

# --- Brewfile subset ------------------------------------------------------------
cat > "$T_TMP/Brewfile.ok" <<'EOF'
# c
tap "user/tap"
brew "git"
brew "user/tap/tool"   # comment
cask "user/tap/app"
cask "obsidian"
EOF
out=$(dot_brewfile_read "$T_TMP/Brewfile.ok" 2>&1); rc=$?
assert_eq 0 "$rc" "Brewfile subset accepted"
assert_eq "tap user/tap|brew git|brew user/tap/tool|cask user/tap/app|cask obsidian" "$(printf '%s' "$out" | tr '\n' '|')" "Brewfile parsed to kind/name pairs"

for bad in 'system "touch PWNED"' 'brew "git", args: ["x"]' 'brew "other/tap/x"' 'brew "a/b"' 'tap "single"' "brew 'git'" 'brew "git" ; system "x"' 'if true then end' 'brew "$(x)"'; do
    printf '%s\n' "$bad" > "$T_TMP/Brewfile.bad"
    dot_brewfile_read "$T_TMP/Brewfile.bad" >/dev/null 2>&1; rc=$?
    assert_eq 1 "$rc" "Brewfile rejects: $bad"
done

# --- validator on mutated copies -------------------------------------------------
mutate() {
    # mutate DESCRIPTION SHELL-SNIPPET (run inside the copy)
    local desc="$1" snippet="$2" copy="$T_TMP/copy-$RANDOM"
    t_repo_copy "$copy"
    (cd "$copy" && eval "$snippet")
    out=$(bash "$copy/scripts/validate-manifests.sh" 2>&1); rc=$?
    assert_eq 1 "$rc" "validator fails: $desc"
    rm -rf "$copy"
}
mutate "duplicate inside a file" 'printf "zsh\n" >> packages/arch/essential.txt'
mutate "same package in two Arch manifests" 'printf "zsh\n" >> packages/arch/apps.txt'
mutate "invalid name" 'printf "Bad_Name\n" >> packages/arch/extras.txt'
mutate "code in a manifest" 'printf "\$(id)\n" >> packages/arch/extras.txt'
mutate "orphan manifest" 'printf "foo\n" > packages/arch/unknown.txt'
mutate "missing profile manifest" 'rm packages/arch/system.txt'
mutate "Ruby code in Brewfile" 'printf "system \"id\"\n" >> packages/macos/Brewfile.extras'
mutate "same formula in two Brewfiles" 'printf "brew \"git\"\n" >> packages/macos/Brewfile.extras'
mutate "tap formula without tap" 'printf "brew \"x/y/z\"\n" >> packages/macos/Brewfile.development'
mutate "orphan Brewfile" 'printf "brew \"jq\"\n" > packages/macos/Brewfile.other'

out=$(bash "$T_REPO/scripts/validate-manifests.sh" --bogus 2>&1); rc=$?
assert_eq 2 "$rc" "validator: unknown option is a usage error"

# --- profiles ---------------------------------------------------------------------
dot_parse_profiles arch "essential,development,essential"; rc=$?
assert_eq 0 "$rc" "profiles: duplicates allowed"
assert_eq "essential development" "$DOT_PROFILES" "profiles: de-duplicated, order kept"

mkdir -p "$T_TMP/globdir" && touch "$T_TMP/globdir/essential"
(cd "$T_TMP/globdir" && dot_parse_profiles arch '*' 2>/dev/null); rc=$?
assert_eq 1 "$rc" "profiles: '*' is not glob-expanded (file named essential ignored)"

printf 'NAME="NoId"\n' > "$T_TMP/os-release-noid"
out=$(DOTFILES_OS_RELEASE="$T_TMP/os-release-noid" MOCK_UNAME_S=Linux bash -c 'set -euo pipefail; . "$1"; dot_detect_platform; printf "%s" "$DOT_OS"' _ "$T_REPO/scripts/lib/common.sh" 2>&1); rc=$?
assert_eq "0:unsupported" "$rc:$out" "os-release without ID= is unsupported, not a silent exit"

dot_parse_profiles macos "desktop" 2>/dev/null; rc=$?
assert_eq 1 "$rc" "profiles: desktop does not exist on macOS"
for bad in "" "essential," ",essential" "a,,b" "essential;id" "ESSENTIAL" "nope"; do
    dot_parse_profiles arch "$bad" 2>/dev/null; rc=$?
    assert_eq 1 "$rc" "profiles: rejects '$bad'"
done
assert_eq "$T_REPO/packages/arch/hardware-intel.txt" "$(dot_profile_manifest "$T_REPO" arch intel)" "profile intel maps to hardware-intel.txt"
assert_eq "$T_REPO/packages/macos/Brewfile.apps" "$(dot_profile_manifest "$T_REPO" macos apps)" "macOS profile maps to Brewfile"

# install-base is never a bootstrap profile
dot_parse_profiles arch "install-base" 2>/dev/null; rc=$?
assert_eq 1 "$rc" "install-base is not selectable as a profile"

# Essential packages required by the configuration are present.
ess=$(dot_manifest_read "$T_REPO/packages/arch/essential.txt" | tr '\n' ' ')
for p in zsh git stow gvim fzf; do
    assert_contains " $ess" " $p " "arch essential includes $p"
done
desk=$(dot_manifest_read "$T_REPO/packages/arch/desktop.txt" | tr '\n' ' ')
for p in i3-wm i3status xss-lock imagemagick psmisc feh rofi picom ghostty libpulse; do
    assert_contains " $desk" " $p " "arch desktop includes $p (used by i3 config)"
done
dev=$(dot_manifest_read "$T_REPO/packages/arch/development.txt" | tr '\n' ' ')
assert_contains " $dev" " npm " "arch development lists npm explicitly"
base=$(dot_manifest_read "$T_REPO/packages/arch/install-base.txt" | tr '\n' ' ')
for p in linux linux-firmware grub; do
    assert_not_contains " $ess $dev $desk" " $p " "$p is not in bootstrap profiles"
    assert_contains " $base" " $p " "$p is in install-base"
done
mac=$(dot_brewfile_read "$T_REPO/packages/macos/Brewfile.essential" | tr '\n' ' ')
assert_contains "$mac" "brew openssh" "macOS essential keeps Homebrew OpenSSH"

t_done
