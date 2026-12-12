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
setup; t_as_arch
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
setup; t_as_macos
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
setup; t_as_arch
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
rm "$HOME/.zshrc" "$HOME/.tmux.conf" "$HOME/.vim/init.vim"
apply_stow
assert_eq 0 "$rc" "after manual resolution apply succeeds"

# Folded directory (symlinked ~/.config) is a conflict, not followed.
setup; t_as_arch
mkdir -p "$T_TMP/elsewhere"
ln -s "$T_TMP/elsewhere" "$HOME/.config"
apply_stow
assert_eq 4 "$rc" "symlinked ~/.config is refused"
assert_eq "" "$(ls -A "$T_TMP/elsewhere")" "nothing written through the foreign ~/.config link"

t_done
