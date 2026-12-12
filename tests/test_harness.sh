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

# ------------------------------------------- never as root (audit extra) ---
ids_refused() {
    # ids_refused EUID UID
    if t_ids_unprivileged "$1" "$2"; then
        t_fail "root/unknown ids refused: '$1' '$2'"
    else
        t_pass "root/unknown ids refused: '$1' '$2'"
    fi
}
ids_refused 0 1000
ids_refused 1000 0
ids_refused 0 0
ids_refused "" 1000
ids_refused 1000 ""
ids_refused x 1000
ids_refused -1 1000
if t_ids_unprivileged 1000 1000; then t_pass "regular user accepted"; else t_fail "regular user accepted"; fi
first_cmd=$(grep -vE '^[[:space:]]*(#|$)' "$T_REPO/tests/run.sh" | sed -n '1,3p')
assert_contains "$first_cmd" 'EUID' "run.sh checks for root before running anything"
guard_line=$(grep -n 't_ids_unprivileged "\${EUID' "$T_REPO/tests/lib/assert.sh" | cut -d: -f1)
tmp_line=$(grep -n '^T_ORIG_TMPDIR=' "$T_REPO/tests/lib/assert.sh" | cut -d: -f1)
if [ -n "$guard_line" ] && [ "$guard_line" -lt "$tmp_line" ]; then t_pass "assert.sh refuses root before creating anything"; else t_fail "assert.sh refuses root before creating anything"; fi

# --------------------------- canonical paths, traversal, symlinks (extra) ---
t_sandbox
mkdir -p "$T_TMP/home/real"
ln -s / "$T_TMP/home/escape"
ln -s /nonexistent-dotfiles-test-target "$T_TMP/home/dangling"
ln -s "$T_TMP/home/real" "$T_TMP/home/inner-link"
touch "$T_TMP/home/real/file"
ln -s "$T_TMP/home/real/file" "$T_TMP/home/file-link"
for bad in "relative/path" "$T_TMP" "$T_TMP/" "$T_TMP/home/../../etc" "$T_TMP/home/./x" "$T_TMP/.." \
           "$T_TMP/home/escape/etc" "$T_TMP/home/dangling/x" "$T_TMP/home/escape" "$T_TMP/home/file-link" \
           "/etc/hostname" "$T_ORIG_HOME/.zshrc" "${T_TMP}x/file"; do
    if t_within_sandbox "$bad"; then t_fail "t_within_sandbox rejects '$bad'"; else t_pass "t_within_sandbox rejects '$bad'"; fi
done
for good in "$T_TMP/home/real/file" "$T_TMP/home/real/new/deeper" "$T_TMP/home/inner-link/x"; do
    if t_within_sandbox "$good"; then t_pass "t_within_sandbox accepts '$good'"; else t_fail "t_within_sandbox accepts '$good'"; fi
done
if t_within_sandbox "$T_TMP/home/escape" allow-link; then t_pass "a link itself may be removed"; else t_fail "a link itself may be removed"; fi

# t_rm aborts (in a child shell) before removing anything outside.
rm_refused() {
    # rm_refused DESCRIPTION SNIPPET (run after t_sandbox in a child shell)
    out=$(bash -c ". '$T_REPO/tests/lib/assert.sh'; t_sandbox; ln -s / \"\$HOME/escape\"; $2" 2>&1); rc=$?
    assert_eq 1 "$rc" "t_rm aborts: $1"
    assert_contains "$out" "refusing to remove outside the sandbox" "t_rm explains: $1"
}
rm_refused "absolute path outside" 't_rm /etc/hostname'
rm_refused "traversal" 't_rm "$HOME/../../x"'
rm_refused "through a symlink to /" 't_rm "$HOME/escape/etc"'
rm_refused "the sandbox root" 't_rm "$T_TMP"'
rm_refused "relative path" 't_rm home'
t_rm "$T_TMP/home/escape"
if [ -L "$T_TMP/home/escape" ]; then t_fail "t_rm removes the link itself"; else t_pass "t_rm removes the link itself"; fi

for bad in "../x" "a/b" "." ".." "" 'x;id'; do
    out=$(bash -c ". '$T_REPO/tests/lib/assert.sh'; t_sandbox; t_mock '$bad'" 2>&1); rc=$?
    assert_eq 1 "$rc" "t_mock rejects name '$bad'"
done
out=$(bash -c ". '$T_REPO/tests/lib/assert.sh'; t_sandbox; t_repo_copy \"\$T_TMP/../copy\"" 2>&1); rc=$?
assert_eq 1 "$rc" "t_repo_copy rejects traversal"
out=$(bash -c ". '$T_REPO/tests/lib/assert.sh'; t_sandbox; ln -s / \"\$T_TMP/out\"; t_repo_copy \"\$T_TMP/out/copy\"" 2>&1); rc=$?
assert_eq 1 "$rc" "t_repo_copy rejects a destination through a symlink"

# Sandbox name check: no "/" or "." in the random part, canonical, ours.
for bad in "$T_ORIG_TMPDIR/dotfiles-test./../.." "$T_ORIG_TMPDIR/dotfiles-test.ab/cde" "$T_ORIG_TMPDIR//dotfiles-test.ABCDEF"; do
    if t_is_sandbox_path "$bad"; then t_fail "t_is_sandbox_path rejects '$bad'"; else t_pass "t_is_sandbox_path rejects '$bad'"; fi
done
link_sb="$T_TMP/home/sb-link"
ln -s "$T_TMP" "$link_sb"
if t_is_sandbox_path "$link_sb"; then t_fail "t_is_sandbox_path rejects a link to a sandbox"; else t_pass "t_is_sandbox_path rejects a link to a sandbox"; fi

t_done
