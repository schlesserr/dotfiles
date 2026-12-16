#!/bin/bash
# Real GNU Stow against a temporary HOME, through bootstrap.sh:
# exact link set per platform, administrative files ignored, --no-folding,
# valid links, non-destructive conflicts, idempotence.

. "$(dirname "$0")/lib/assert.sh"
. "$T_REPO/scripts/lib/common.sh"

COMMON_LINKS=".config/ghostty/config
.config/ghostty/themes/merino-dark
.config/ohmyposh/zen.toml
.tmux.conf
.vim/appearance.vim
.vim/init.vim
.vim/keymap.vim
.vim/lsp.vim
.vim/options.vim
.vim/plugins.vim
.vimrc
.zshrc"
ARCH_ONLY=".config/i3/config
.config/i3/latency.sh
.config/i3/lockscreen.sh
.config/i3status/config"
MAC_ONLY=".local/bin/rex-yubikey"

setup() {
    t_sandbox
    REPO="$HOME/.dotfiles"
    t_repo_copy "$REPO"
    # Administrative / metadata files that must never be linked.
    mkdir -p "$REPO/.github/workflows" "$REPO/tests/fixtures/deep"
    touch "$REPO/AGENTS.md" "$REPO/Makefile" "$REPO/.zshrc.bak" "$REPO/.vim/x.swp" \
          "$REPO/.github/workflows/ci.yml" "$REPO/.shellcheckrc" "$REPO/.editorconfig" \
          "$REPO/tests/fixtures/deep/file" "$REPO/.DS_Store" "$REPO/.vimrc.pre-stow"
    t_restrict_path stow git vim zsh
    export SHELL=/bin/zsh
}

as_arch() {
    t_as_arch
    t_arch_complete "$REPO" essential development
}

as_macos() {
    t_as_macos
    t_macos_complete "$REPO" essential development
}

linked_set() {
    # Relative paths of every symlink under HOME, excluding the repo itself.
    (cd "$HOME" && find . -path ./.dotfiles -prune -o -type l -print | sed 's|^\./||' | LC_ALL=C sort)
}

check_links_valid() {
    local l bad=""
    for l in $(linked_set); do
        if [ ! -e "$HOME/$l" ]; then
            bad="$bad $l"
        else
            case "$(cd -P "$(dirname "$HOME/$l")" && cd -P "$(dirname "$(readlink "$HOME/$l")")" && pwd -P)/" in
                "$REPO"/*) ;;
                *) bad="$bad $l(outside-repo)" ;;
            esac
        fi
    done
    assert_eq "" "$bad" "$1: every link resolves to a file inside the repository"
}

apply_stow() {
    out=$(bash "$REPO/scripts/bootstrap.sh" --skip-packages --apply --yes < /dev/null 2>&1); rc=$?
}

# ---------------------------------------------------------------- Arch ----
setup; as_arch
apply_stow
assert_eq 0 "$rc" "arch: stow apply succeeds"
expected=$(printf '%s\n%s\n' "$COMMON_LINKS" "$ARCH_ONLY" | LC_ALL=C sort)
assert_eq "$expected" "$(linked_set)" "arch: exact set of links (admin files, .bak, .swp, rex-yubikey excluded)"
check_links_valid "arch"
for d in .config .config/i3 .vim .config/ghostty/themes; do
    assert_real_dir "$HOME/$d" "arch: ~/$d is a real directory (--no-folding)"
done
for f in README.md AGENTS.md Makefile docs packages scripts tests base.sh .stowrc .gitignore .github .shellcheckrc .editorconfig .zshrc.bak .vim/x.swp .DS_Store .vimrc.pre-stow; do
    assert_file_absent "$HOME/$f" "arch: $f not linked"
done
assert_file_absent "$HOME/.local/bin/rex-yubikey" "arch: rex-yubikey not linked"

# idempotence
snap=$(t_snapshot "$HOME")
apply_stow
assert_eq 0 "$rc" "arch: second apply succeeds"
assert_contains "$out" "dotfiles already linked" "arch: second apply has nothing to link"
assert_eq "$(printf '%s\n' "$snap" | grep -v "local/state/dotfiles")" "$(t_snapshot "$HOME" | grep -v "local/state/dotfiles")" "arch: second apply changes nothing but its log"

# ---------------------------------------------------------------- macOS ---
setup; as_macos
apply_stow
assert_eq 0 "$rc" "macOS: stow apply succeeds"
expected=$(printf '%s\n%s\n' "$COMMON_LINKS" "$MAC_ONLY" | LC_ALL=C sort)
assert_eq "$expected" "$(linked_set)" "macOS: exact set of links (i3/i3status excluded)"
check_links_valid "macOS"
assert_file_absent "$HOME/.config/i3" "macOS: no ~/.config/i3"
assert_file_absent "$HOME/.config/i3status" "macOS: no ~/.config/i3status"
if [ -x "$HOME/.local/bin/rex-yubikey" ]; then t_pass "macOS: rex-yubikey executable through link"; else t_fail "macOS: rex-yubikey executable through link"; fi
assert_real_dir "$HOME/.local/bin" "macOS: ~/.local/bin is a real directory"

# ------------------------------------------------------------- conflicts --
setup; as_arch
printf 'my own zshrc\n' > "$HOME/.zshrc"
mkdir -p "$T_TMP/other"
printf 'x\n' > "$T_TMP/other/tmux"
ln -s "$T_TMP/other/tmux" "$HOME/.tmux.conf"
mkdir -p "$HOME/.vim"
printf 'local\n' > "$HOME/.vim/init.vim"
snap=$(t_snapshot "$HOME")
apply_stow
assert_eq 4 "$rc" "conflicts: apply refused (exit 4)"
assert_contains "$out" ".zshrc" "conflicts: regular file reported"
assert_contains "$out" ".tmux.conf" "conflicts: foreign symlink reported"
assert_contains "$out" "init.vim" "conflicts: file inside real directory reported"
assert_eq "$snap" "$(t_snapshot "$HOME")" "conflicts: HOME completely unchanged (no partial linking, no log)"
assert_eq "my own zshrc" "$(cat "$HOME/.zshrc")" "conflicts: user file preserved"

# Resolving the conflict manually allows the next run.
t_rm "$HOME/.zshrc" "$HOME/.tmux.conf" "$HOME/.vim/init.vim"
apply_stow
assert_eq 0 "$rc" "after manual resolution apply succeeds"

# Folded directory (symlinked ~/.config) is a conflict, not followed.
setup; as_arch
mkdir -p "$T_TMP/elsewhere"
ln -s "$T_TMP/elsewhere" "$HOME/.config"
apply_stow
assert_eq 4 "$rc" "symlinked ~/.config is refused"
assert_eq "" "$(ls -A "$T_TMP/elsewhere")" "nothing written through the foreign ~/.config link"

# ------------------------------- H03: external Stow options neutralised ---
# GNU Stow applies --adopt, --override, --defer, --dotfiles and --simulate
# from ~/.stowrc. Real Stow, temporary HOME: none of them may take effect.
repo_sum() { (cd "$REPO" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done); }

setup; as_arch
printf -- '--adopt\n' > "$HOME/.stowrc"
printf 'my own zshrc\n' > "$HOME/.zshrc"
before_repo=$(repo_sum)
snap=$(t_snapshot "$HOME")
apply_stow
assert_eq 4 "$rc" "H03 --adopt in ~/.stowrc: conflict still refused"
assert_contains "$out" ".zshrc" "H03 conflict reported instead of adopted"
assert_not_contains "$out" "MV:" "H03 no adoption planned"
assert_eq "my own zshrc" "$(cat "$HOME/.zshrc")" "H03 user file not moved into the repository"
assert_eq "$before_repo" "$(repo_sum)" "H03 repository content unchanged (nothing adopted)"
assert_eq "$snap" "$(t_snapshot "$HOME")" "H03 HOME unchanged"
assert_contains "$out" ".stowrc is ignored by this script" "H03 ~/.stowrc reported as ignored"

setup; as_arch
mkdir -p "$T_TMP/elsewhere" "$T_TMP/otherdir"
printf -- '--adopt\n--override=.*\n--defer=.*\n--dotfiles\n--simulate\n--compat\n-D\n-R\n--target=%s\n--dir=%s\n--verbose=5\n--ignore=zshrc\n' "$T_TMP/elsewhere" "$T_TMP/otherdir" > "$HOME/.stowrc"
printf '^\\.zshrc$\n' > "$HOME/.stow-global-ignore"
export PERL5OPT='-MNonExistent::Module::For::Test' STOW_DIR="$T_TMP/otherdir"
apply_stow
unset PERL5OPT STOW_DIR
assert_eq 0 "$rc" "H03 hostile ~/.stowrc, ~/.stow-global-ignore, PERL5OPT and STOW_DIR: apply succeeds"
expected=$(printf '%s\n%s\n' "$COMMON_LINKS" "$ARCH_ONLY" | LC_ALL=C sort)
assert_eq "$expected" "$(linked_set | grep -vx '.stowrc' | grep -vx '.stow-global-ignore')" "H03 exactly the reviewed link set (no --ignore/--dotfiles/--simulate from ~/.stowrc)"
assert_eq "" "$(find "$T_TMP/elsewhere" "$T_TMP/otherdir" -mindepth 1)" "H03 --target/--dir/STOW_DIR from the environment not used"
check_links_valid "H03 hostile options"
for d in .config .vim .config/i3; do
    assert_real_dir "$HOME/$d" "H03 ~/$d still a real directory (--no-folding kept)"
done

# Repository .stowrc: allowlist only.
for bad in '--adopt' '--override=.*' '--dotfiles' '# comment' '--ignore=\.bak$' "--target=$T_TMP/elsewhere"; do
    setup; as_arch
    printf '%s\n' "$bad" >> "$REPO/.stowrc"
    snap=$(t_snapshot "$HOME")
    out=$(bash "$REPO/scripts/bootstrap.sh" --skip-packages < /dev/null 2>&1); rc=$?
    assert_eq 4 "$rc" "H03 repo .stowrc with '$bad': dry-run BLOCKED"
    assert_contains "$out" "outside the allowlist" "H03 repo .stowrc with '$bad': reason given"
    apply_stow
    assert_eq 4 "$rc" "H03 repo .stowrc with '$bad': apply refused"
    assert_eq "$snap" "$(t_snapshot "$HOME")" "H03 repo .stowrc with '$bad': HOME unchanged"
done
setup; as_arch
grep -vx -- '--no-folding' "$REPO/.stowrc" > "$T_TMP/stowrc" && cp "$T_TMP/stowrc" "$REPO/.stowrc"
apply_stow
assert_eq 4 "$rc" "H03 repo .stowrc without --no-folding refused"

# Any operation other than LINK/MKDIR blocks (fake stow planning MV/UNLINK).
setup; as_arch
t_rm "$T_TMP/sysbin/stow"
printf '#!/bin/bash\nprintf "%%s\\n" "stow $*" >> "$MOCK_LOG"\nprintf "LINK: .zshrc => .dotfiles/.zshrc\\nMV: .vimrc -> .dotfiles/.vimrc\\nUNLINK: .tmux.conf\\n"\n' > "$T_TMP/bin/stow"
chmod 755 "$T_TMP/bin/stow"
snap=$(t_snapshot "$HOME")
apply_stow
assert_eq 4 "$rc" "H03 MV/UNLINK in the Stow plan: apply refused"
assert_contains "$out" "UNSAFE" "H03 unsafe plan shown"
assert_contains "$out" "MV: .vimrc" "H03 unexpected operation listed"
assert_eq "" "$(grep '^stow ' "$MOCK_LOG" | grep -v -- ' -n ' || true)" "H03 stow only ever simulated"
assert_eq "$snap" "$(t_snapshot "$HOME")" "H03 HOME unchanged with an unsafe plan"

# ------------------- only files tracked by Git are ever linked ----------
# Stow links whatever lies in the checkout. Local files there, ignored by
# .gitignore or simply untracked, must never reach HOME.
LOCAL_FILES=".env .netrc .config/secret-app/token .local/share/app/db .vim/autoload/plug.vim .vim/plugged/x/plugin/x.vim"
add_local_files() {
    local f
    for f in $LOCAL_FILES; do
        mkdir -p "$(dirname "$REPO/$f")"
        printf 'local secret\n' > "$REPO/$f"
    done
}

setup; as_arch
add_local_files
assert_eq "" "$(cd "$REPO" && git ls-files -- $LOCAL_FILES)" "untracked: fixtures are not in the Git index"
snap=$(t_snapshot "$HOME")
out=$(bash "$REPO/scripts/bootstrap.sh" --skip-packages < /dev/null 2>&1); rc=$?
assert_eq 4 "$rc" "untracked: dry-run BLOCKED"
assert_contains "$out" "UNTRACKED: Stow would link files Git does not track" "untracked: reported in the plan"
for f in $LOCAL_FILES; do
    assert_contains "$out" "! $f" "untracked: $f listed"
done
apply_stow
assert_eq 4 "$rc" "untracked: apply refused"
assert_eq "$snap" "$(t_snapshot "$HOME")" "untracked: HOME unchanged (no link, no log)"
for f in $LOCAL_FILES; do
    assert_file_absent "$HOME/$f" "untracked: $f not linked"
done
doc=$(bash "$REPO/scripts/doctor.sh" < /dev/null 2>&1); doc_rc=$?
assert_eq 1 "$doc_rc" "untracked: doctor exits 1"
assert_contains "$doc" "[FAIL] Stow would link files Git does not track" "untracked: doctor reports FAIL"
assert_contains "$doc" "- .env" "untracked: doctor lists the files"

# Removing the local files allows the run; nothing else changes.
t_rm "$REPO/.env" "$REPO/.netrc" "$REPO/.config/secret-app" "$REPO/.local/share" "$REPO/.vim/autoload" "$REPO/.vim/plugged"
apply_stow
assert_eq 0 "$rc" "untracked: apply succeeds once the local files are gone"
expected=$(printf '%s\n%s\n' "$COMMON_LINKS" "$ARCH_ONLY" | LC_ALL=C sort)
assert_eq "$expected" "$(linked_set)" "untracked: exactly the reviewed link set"

# A new dotfile added to the index (git add) is tracked and may be linked.
setup; as_arch
printf 'new\n' > "$REPO/.newrc"
apply_stow
assert_eq 4 "$rc" "untracked new dotfile: refused before git add"
assert_contains "$out" ".newrc" "untracked new dotfile: named"
(cd "$REPO" && git add .newrc)
apply_stow
assert_eq 0 "$rc" "tracked new dotfile (git add): apply succeeds"
assert_symlink "$HOME/.newrc" "tracked new dotfile: linked"

# Tracking unknown: fail closed.
setup; as_arch
t_rm "$REPO/.git"
snap=$(t_snapshot "$HOME")
out=$(bash "$REPO/scripts/bootstrap.sh" --skip-packages < /dev/null 2>&1); rc=$?
assert_eq 4 "$rc" "not a Git checkout: dry-run BLOCKED"
assert_contains "$out" "cannot list the files tracked by Git" "not a Git checkout: reason given"
apply_stow
assert_eq 4 "$rc" "not a Git checkout: apply refused"
assert_eq "$snap" "$(t_snapshot "$HOME")" "not a Git checkout: HOME unchanged"
doc=$(bash "$REPO/scripts/doctor.sh" < /dev/null 2>&1)
assert_contains "$doc" "[FAIL] Cannot list the files tracked by Git" "not a Git checkout: doctor reports FAIL"

setup; as_arch
t_rm "$T_TMP/bin/git" "$T_TMP/sysbin/git"
apply_stow
assert_eq 4 "$rc" "git missing: apply refused"
assert_contains "$out" "cannot list the files tracked by Git" "git missing: reason given"

# Checkout without its own .git inside another work tree (here: HOME):
# the enclosing repository's index says nothing about the checkout.
setup; as_arch
t_rm "$REPO/.git"
t_repo_git_index "$HOME"
apply_stow
assert_eq 4 "$rc" "checkout nested in another Git work tree: apply refused"
assert_contains "$out" "cannot list the files tracked by Git" "nested checkout: reason given"

# GIT_DIR/GIT_WORK_TREE/GIT_INDEX_FILE from the environment are ignored:
# an index that does track the local files cannot whitelist them.
setup; as_arch
add_local_files
(cd "$REPO" && git --git-dir="$T_TMP/other.git" init -q && git --git-dir="$T_TMP/other.git" --work-tree="$REPO" add -A -f .) >/dev/null 2>&1
export GIT_DIR="$T_TMP/other.git" GIT_WORK_TREE="$REPO"
apply_stow
unset GIT_DIR GIT_WORK_TREE
assert_eq 4 "$rc" "hostile GIT_DIR/GIT_WORK_TREE: apply still refused"
assert_contains "$out" ".env" "hostile GIT_DIR: local files still reported"
for f in $LOCAL_FILES; do
    assert_file_absent "$HOME/$f" "hostile GIT_DIR: $f not linked"
done

# ------------------ ambiguous file names: refused before Stow runs --------
# Stow reports one line per path ("LINK: target => source"). Reproduced with
# real Stow before the fix: an untracked ".zshrc => x" was planned as the
# tracked ".zshrc" and linked; a name with a newline forged a harmless
# "MKDIR:" line. Every such name now blocks dry-run and apply, with HOME
# untouched (fresh and already linked), and doctor reports FAIL.
ESC=$(printf '\033')
for name in '.zshrc => x' "$(printf '.zshrc => x\nMKDIR: z')" "$(printf '.tab\tname')" "$(printf '.cr\rname')" "$(printf '.esc\033[2Jname')" "$(printf '.del\177name')"; do
    label=$(printf '%s' "$name" | LC_ALL=C tr '\001-\037\177' '?')
    for state in fresh linked; do
        setup; as_arch
        if [ "$state" = linked ]; then apply_stow; fi
        # Record every Stow call from here on, then run the real Stow.
        printf '#!/bin/bash\nprintf "%%s\\n" "stow $*" >> "$MOCK_LOG"\nexec %q "$@"\n' "$(PATH="$T_ORIG_PATH" command -v stow)" > "$T_TMP/bin/stow"
        chmod 755 "$T_TMP/bin/stow"
        : > "$MOCK_LOG"
        printf 'local\n' > "$REPO/$name"
        snap=$(t_snapshot "$HOME" .dotfiles)
        out=$(bash "$REPO/scripts/bootstrap.sh" --skip-packages < /dev/null 2>&1); rc=$?
        assert_eq 4 "$rc" "ambiguous '$label' ($state): dry-run BLOCKED"
        assert_contains "$out" "AMBIGUOUS: file names Stow cannot report unambiguously" "ambiguous '$label' ($state): reported"
        assert_contains "$out" "! $label" "ambiguous '$label' ($state): listed with control characters as ?"
        apply_stow
        assert_eq 4 "$rc" "ambiguous '$label' ($state): apply refused"
        assert_not_contains "$out" "$ESC" "ambiguous '$label' ($state): no raw escape sequence printed"
        assert_eq "$snap" "$(t_snapshot "$HOME" .dotfiles)" "ambiguous '$label' ($state): HOME unchanged (repository excluded)"
        assert_eq "" "$(grep '^stow ' "$MOCK_LOG" || true)" "ambiguous '$label' ($state): Stow never ran, not even simulated"
    done
done
# Control for the recorder above: with an ordinary untracked name Stow is
# simulated (and the untracked check refuses), so the log is not vacuous.
printf '#!/bin/bash\nprintf "%%s\\n" "stow $*" >> "$MOCK_LOG"\nexec %q "$@"\n' "$(PATH="$T_ORIG_PATH" command -v stow)" > "$T_TMP/bin/stow"
chmod 755 "$T_TMP/bin/stow"
t_rm "$REPO/$name"
printf 'local\n' > "$REPO/.ordinary"
: > "$MOCK_LOG"
apply_stow
assert_eq 4 "$rc" "recorder control: ordinary untracked name refused by the untracked check"
assert_contains "$(grep '^stow ' "$MOCK_LOG" || true)" "stow" "recorder control: Stow calls are recorded"

setup; as_arch
mkdir -p "$REPO/.config/a => b"
printf 'local\n' > "$REPO/.config/a => b/c"
apply_stow
assert_eq 4 "$rc" "ambiguous directory name: apply refused"
assert_contains "$out" "! .config/a => b" "ambiguous directory name: listed"
doc=$(bash "$REPO/scripts/doctor.sh" < /dev/null 2>&1)
assert_contains "$doc" "[FAIL] File names with control characters or ' => '" "ambiguous names: doctor reports FAIL"

# Tracked check is exact: git ls-files quotes names with '"', '\' or control
# characters, so a quoted listing must never match a different literal name,
# and a tracked directory is not a tracked file.
setup
. "$T_REPO/scripts/lib/common.sh"
printf 'x\n' > "$REPO/.q\"uote"
mkdir -p "$REPO/.dir"; printf 'x\n' > "$REPO/.dir/f"
(cd "$REPO" && git add -f -- '.q"uote' .dir/f)
res=$(dot_untracked_files "$REPO" "$(printf '%s\n' '.q"uote' '".q\"uote"' '.dir' '.dir/f' '.zshrc')"); rc=$?
assert_eq 0 "$rc" "exact tracked check: query succeeds"
assert_eq "$(printf '%s\n' '".q\"uote"' '.dir')" "$res" "exact tracked check: only the quoted look-alike and the directory are untracked"

. "$T_REPO/scripts/lib/common.sh"
dot_stow_classify "$(printf 'MKDIR: .config/i3\nLINK: .zshrc => .dotfiles/.zshrc\nWARNING: in simulation mode so not modifying filesystem.\n')"
assert_eq ".zshrc" "$DOT_STOW_PENDING" "H03 classify: LINK targets"
assert_eq "" "$DOT_STOW_UNEXPECTED" "H03 classify: LINK/MKDIR are expected"
for op in "MV: .zshrc -> .dotfiles/.zshrc" "UNLINK: .zshrc" "RMDIR: .config" "something new" \
          "LINK: .zshrc => x => .dotfiles/.zshrc => x" "LINK: .zshrc => x" "LINK: .zshrc => .dotfiles/.zshrc.bak" \
          "MKDIR: z => .dotfiles/.zshrc => x" "z => .dotfiles/x"; do
    dot_stow_classify "$op"
    assert_eq "$op" "$DOT_STOW_UNEXPECTED" "H03 classify: '$op' is unexpected"
done

t_done
