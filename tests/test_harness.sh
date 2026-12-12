#!/bin/bash
# Self-test of the sandbox helpers: a broken sandbox must abort, never fall
# back to real paths (regression: a stale TMPDIR once produced an empty
# sandbox path during development; writes were denied, nothing changed).

. "$(dirname "$0")/lib/assert.sh"

for bad in "" "/" "/tmp" "$T_ORIG_HOME" "$T_ORIG_TMPDIR" "$T_ORIG_TMPDIR/dotfiles-test.X" "$T_ORIG_TMPDIR/other.ABCDEF"; do
    if t_is_sandbox_path "$bad"; then
        t_fail "t_is_sandbox_path rejects '$bad'"
    else
        t_pass "t_is_sandbox_path rejects '$bad'"
    fi
done

t_sandbox
first="$T_TMP"
case "$HOME" in "$first"/*) t_pass "HOME is inside the sandbox" ;; *) t_fail "HOME is inside the sandbox" ;; esac
case "$TMPDIR" in "$first"/*) t_pass "TMPDIR is inside the sandbox" ;; *) t_fail "TMPDIR is inside the sandbox" ;; esac

# Second sandbox after the first was deleted (TMPDIR now points to it).
t_sandbox
assert_file_absent "$first" "previous sandbox removed"
if t_is_sandbox_path "$T_TMP" && [ "$T_TMP" != "$first" ]; then
    t_pass "new sandbox created although TMPDIR pointed to a deleted directory"
else
    t_fail "new sandbox created although TMPDIR pointed to a deleted directory"
fi

# Guards abort instead of touching real paths.
out=$(T_TMP="" bash -c ". '$T_REPO/tests/lib/assert.sh'; t_mock ls" 2>&1); rc=$?
assert_eq 1 "$rc" "t_mock without sandbox aborts"
assert_contains "$out" "no active sandbox" "abort message explains why"
out=$(bash -c ". '$T_REPO/tests/lib/assert.sh'; t_sandbox; HOME=/nonexistent-home; t_mock ls" 2>&1); rc=$?
assert_eq 1 "$rc" "t_mock with HOME outside the sandbox aborts"

# Default mocks shadow every dangerous command.
for c in sudo pacman brew systemctl curl ssh ssh-add ykman mount sgdisk mkfs.ext4 pacstrap arch-chroot; do
    resolved=$(command -v "$c")
    case "$resolved" in
        "$T_TMP/bin/$c") t_pass "$c resolves to the mock" ;;
        *) t_fail "$c resolves to the mock (got $resolved)" ;;
    esac
done

t_done
