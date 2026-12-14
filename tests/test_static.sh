#!/bin/bash
# Static checks: syntax, Bash 3.2 portability of the scripts that must run
# on macOS, dangerous constructs, permissions, whitespace. Complements
# ShellCheck, which is used when available.

. "$(dirname "$0")/lib/assert.sh"

cd "$T_REPO" || exit 1
SCRIPTS="scripts/lib/common.sh scripts/validate-manifests.sh scripts/doctor.sh scripts/bootstrap.sh scripts/install-arch.sh"
MAC_SCRIPTS="scripts/lib/common.sh scripts/validate-manifests.sh scripts/doctor.sh scripts/bootstrap.sh"
ALL_SH="$SCRIPTS $(ls tests/*.sh tests/lib/*.sh tests/mocks/*.sh)"

code_only() {
    # Strip full-line comments (keeps the check focused on code).
    grep -v '^[[:space:]]*#' "$1"
}

for f in $ALL_SH; do
    if bash -n "$f" 2>/dev/null; then t_pass "bash -n $f"; else t_fail "bash -n $f"; fi
done

for f in scripts/validate-manifests.sh scripts/doctor.sh scripts/bootstrap.sh scripts/install-arch.sh tests/run.sh; do
    if [ -x "$f" ]; then t_pass "$f is executable"; else t_fail "$f is executable"; fi
done
if [ -x .local/bin/rex-yubikey ]; then t_pass "rex-yubikey keeps mode 755"; else t_fail "rex-yubikey keeps mode 755"; fi

# Bash 3.2 (macOS /bin/bash): features introduced in Bash 4+.
for f in $MAC_SCRIPTS; do
    hits=$(code_only "$f" | grep -nE 'mapfile|readarray|declare -A|local -A|typeset -A|declare -n|local -n|\$\{[A-Za-z_]+(,,|\^\^|,|\^)\}|\[\[ -v |&>>|\|&|;;&|coproc |\$\{[A-Za-z_]+\[-1\]\}|printf -v [^ ]+ .%\(' || true)
    assert_eq "" "$hits" "Bash 3.2 compatible: $f"
done

# Unguarded "${arr[@]}" under set -u fails on Bash < 4.4 when empty. Every
# array expansion in macOS scripts must be guarded or preceded by a length check.
for f in scripts/doctor.sh scripts/bootstrap.sh; do
    hits=$(code_only "$f" | grep -nE '"\$\{[A-Z_]+\[@\]\}"' | grep -vE '\+"\$\{|for [a-z]+ in "\$\{(PLAN_[A-Z]+)\[@\]\}"' || true)
    assert_eq "" "$hits" "array expansions guarded: $f"
done

# Dangerous constructs.
for f in $SCRIPTS; do
    hits=$(code_only "$f" | grep -nE '(^|[^a-z_])eval |--noconfirm|curl [^|]*\| *(ba)?sh|wget [^|]*\| *(ba)?sh|stow [^#]*--adopt|pacman -Sy[^u]|brew (bundle )?cleanup|brew update|brew autoremove|pacman -R|rm -rf /|sudo pip' || true)
    assert_eq "" "$hits" "no dangerous construct: $f"
done
hits=$(grep -nE '(^|[[:space:]])(source|\.)[[:space:]]+[^ ]*(packages|os-release|Brewfile)' $SCRIPTS || true)
assert_eq "" "$hits" "data files are never sourced"

# sudo only for the package step of bootstrap; doctor and validator never.
assert_eq "" "$(code_only scripts/doctor.sh | grep -n 'sudo ' | grep -v 'sudo\b.*not found' || true)" "doctor never calls sudo"
assert_eq "" "$(code_only scripts/validate-manifests.sh | grep -n 'sudo' || true)" "validator never calls sudo"
sudo_lines=$(code_only scripts/bootstrap.sh | grep -nE '^\s*sudo ' | sed 's/^[0-9]*://' | sed 's/^ *//' | LC_ALL=C sort -u)
assert_eq "sudo pacman -S --needed -- \$PLAN_PKG_ARCH || step_fail \"pacman -S --needed\"
sudo pacman -Syu --needed -- \$PLAN_PKG_ARCH || step_fail \"pacman -Syu --needed\"
sudo pacman -Syu || step_fail \"pacman -Syu\"" "$sudo_lines" "bootstrap: sudo only for pacman -S --needed / -Syu"

# .stowrc: every regex quoted (stow parses it with shellwords).
unquoted=$(grep -vE "^--no-folding$|^--ignore='[^']+'$" .stowrc || true)
assert_eq "" "$unquoted" ".stowrc: only --no-folding and single-quoted --ignore lines"

# Audit regressions (PR #1): single, isolated entry points.
stow_calls=$(grep -nE '(^|[;&|( ])stow +-' $SCRIPTS | grep -vE ':[0-9]+:[[:space:]]*#' | grep -vE 'dot_(report|err|die)|add_(warning|blocker|manual)|printf|step_fail|log ' || true)
assert_eq "scripts/lib/common.sh" "$(printf '%s\n' "$stow_calls" | cut -d: -f1 | sort -u)" "H03 stow is executed only by dot_stow_exec (common.sh)"
assert_contains "$(sed -n '/^dot_stow_exec()/,/^}/p' scripts/lib/common.sh)" "HOME=/dev/null" "H03 dot_stow_exec neutralises ~/.stowrc"
assert_contains "$(sed -n '/^dot_stow_exec()/,/^}/p' scripts/lib/common.sh)" "cd / " "H03 dot_stow_exec avoids ./.stowrc"
pt_calls=$(grep -nE 'pacman -T' $SCRIPTS | grep -vE ':[0-9]+:[[:space:]]*#' | grep -vE 'dot_(report|err)|add_blocker|printf' || true)
assert_eq "scripts/lib/common.sh" "$(printf '%s\n' "$pt_calls" | cut -d: -f1 | sort -u)" "H04 pacman -T is executed only by dot_pacman_missing"
assert_eq "" "$(for f in scripts/doctor.sh scripts/bootstrap.sh scripts/lib/common.sh; do code_only "$f"; done | grep -nE 'pacman -T[^|]*\|\| *true' || true)" "H04 no pacman -T result masked with || true"

# CI workflow: read-only token, pinned actions, no secrets, unprivileged
# Arch run, /bin/bash 3.2 on macOS, ShellCheck.
WF=.github/workflows/tests.yml
if [ -f "$WF" ]; then t_pass "CI workflow present"; else t_fail "CI workflow present"; fi
wf=$(cat "$WF" 2>/dev/null)
assert_contains "$wf" "permissions:
  contents: read" "CI token is read-only"
assert_eq "" "$(grep -nE 'uses: ' "$WF" | grep -vE 'uses: [A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40}( |$)' || true)" "CI actions pinned by full commit SHA"
assert_eq "" "$(grep -nE 'secrets\.|pull_request_target' "$WF" || true)" "CI uses no secrets and no pull_request_target"
assert_contains "$wf" "runuser -u tester" "CI runs the Arch suite as an unprivileged user"
assert_contains "$wf" 'ln -s /bin/bash' "CI runs the macOS suite with /bin/bash"
assert_contains "$wf" 'BASH_VERSINFO[0]}" -eq 3' "CI asserts Bash 3.2 on macOS"
assert_contains "$wf" "shellcheck -x" "CI runs ShellCheck"
# Path filters: dotfile changes (top-level dotfiles and anything below a
# top-level dot directory) must run the suite, not only scripts/tests.
for pat in '"scripts/**"' '"tests/**"' '"packages/**"' '"docs/**"' '".*"' '".*/**"'; do
    assert_contains "$(sed -n '/^  pull_request:/,/^  workflow_dispatch:/p' "$WF")" "      - $pat" "CI pull_request paths include $pat"
done
assert_contains "$wf" "DOTFILES_TEST_REQUIRE_VIM=1 bash tests/run.sh" "CI Arch job requires the real Vim startup tests"

# Whitespace and secrets hygiene in this change.
assert_eq "" "$(git -C "$T_REPO" diff --check 504d2d4 -- . 2>/dev/null || true)" "git diff --check against baseline"
hits=$(grep -rnE 'BEGIN (OPENSSH|RSA|EC|PGP) PRIVATE|ghp_[A-Za-z0-9]{20,}|github_pat_|AKIA[0-9A-Z]{16}|xox[bp]-' scripts tests packages docs .stowrc 2>/dev/null | grep -v 'tests/test_static.sh' || true)
assert_eq "" "$hits" "no private keys or tokens in new files"

t_done
