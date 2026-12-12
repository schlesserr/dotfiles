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
log_dir="$HOME/.local/state/dotfiles"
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
assert_eq "" "$(ls -A "$T_TMP/elsewhere" "$T_TMP/otherdir" | grep -v ':$' | sed '/^$/d')" "H03 --target/--dir/STOW_DIR from the environment not used"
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

. "$T_REPO/scripts/lib/common.sh"
dot_stow_classify "$(printf 'MKDIR: .config/i3\nLINK: .zshrc => .dotfiles/.zshrc\nWARNING: in simulation mode so not modifying filesystem.\n')"
assert_eq ".zshrc" "$DOT_STOW_PENDING" "H03 classify: LINK targets"
assert_eq "" "$DOT_STOW_UNEXPECTED" "H03 classify: LINK/MKDIR are expected"
for op in "MV: .zshrc -> .dotfiles/.zshrc" "UNLINK: .zshrc" "RMDIR: .config" "something new"; do
    dot_stow_classify "$op"
    assert_eq "$op" "$DOT_STOW_UNEXPECTED" "H03 classify: '$op' is unexpected"
done

t_done
