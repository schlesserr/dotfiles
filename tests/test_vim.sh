#!/bin/bash
# Real Vim startup with the repository's Vim configuration in a temporary
# HOME (V01): without vim-plug, with vim-plug but no plugins, with some and
# with all plugins. vim-plug and the plugins are local stubs written below:
# nothing is downloaded or installed, and the real ~/.vim is never read.
#
# Both entry points are exercised the way a user starts Vim:
#   init    VIMINIT='source ~/.vim/init.vim' (what .zshrc exports)
#   legacy  no VIMINIT, so Vim reads ~/.vimrc
# Vim runs in normal mode (not a terminal, input from /dev/null): an error
# during startup raises a prompt that cannot be answered, so Vim exits 1.
# A probe then records state and :messages from a VimEnter autocommand
# registered after the configuration's own.

. "$(dirname "$0")/lib/assert.sh"

VIM_FILES="appearance init keymap lsp options plugins"

if ! command -v vim >/dev/null 2>&1 ||
   ! vim -N -es -i NONE -u NONE -c 'if !has("vim9script") | cquit | endif' -c 'qa!' </dev/null >/dev/null 2>&1; then
    if [ "${DOTFILES_TEST_REQUIRE_VIM:-0}" = 1 ]; then
        t_fail "Vim 9 (vim9script) is required here (DOTFILES_TEST_REQUIRE_VIM=1)"
    else
        printf '  skip Vim 9 not available: real startup tests not run\n'
    fi
    t_done
    exit
fi

setup() {
    # Fresh HOME with the configuration linked as Stow does (one symlink per
    # file into the repository, real ~/.vim directory).
    t_sandbox
    local f
    mkdir -p "$HOME/.vim"
    for f in $VIM_FILES; do
        ln -s "$T_REPO/.vim/$f.vim" "$HOME/.vim/$f.vim"
    done
    ln -s "$T_REPO/.vimrc" "$HOME/.vimrc"
    write_probe
}

write_probe() {
    cat > "$T_TMP/probe.vim" <<'PROBE'
function! ProbeFinal(out) abort
    let s = []
    call add(s, 'colors=' . get(g:, 'colors_name', ''))
    call add(s, 'expandtab=' . &expandtab)
    call add(s, 'tabstop=' . &tabstop)
    call add(s, 'colorcolumn=' . &colorcolumn)
    call add(s, 'map_K=' . maparg('K', 'n'))
    call add(s, 'map_gd=' . maparg('gd', 'n'))
    call add(s, 'map_diagprev=' . maparg('[d', 'n'))
    call add(s, 'map_sp_f=' . maparg('<space>f', 'n'))
    call add(s, 'map_sp_t=' . maparg('<space>t', 'n'))
    call add(s, 'map_sp_g=' . maparg('<space>g', 'n'))
    call add(s, 'map_leader_r=' . maparg('<leader>r', 'n'))
    call add(s, 'plug_calls=' . len(get(g:, 'stub_plug_calls', [])))
    call add(s, 'lsp_servers=' . join(map(copy(get(g:, 'stub_lsp_servers', [])), 'v:val.name'), ','))
    call add(s, 'lsp_outline=' . get(get(g:, 'stub_lsp_opts', {}), 'outlineWinSize', ''))
    try
        execute 'edit ' . fnameescape(expand('~/probe.sql'))
        call add(s, 'sql_omnifunc=' . &omnifunc)
        execute 'edit ' . fnameescape(expand('~/probe.py'))
        call setline(1, 'x = 1')
        write
        call add(s, 'py_map_F12=' . maparg('<F12>', 'n'))
    catch
        call add(s, 'runtime_error=' . v:exception)
    endtry
    call add(s, 'black_calls=' . get(g:, 'stub_black_calls', 0))
    call writefile(s, a:out . '.state')
    call writefile(split(execute('messages'), "\n"), a:out . '.messages')
    qa!
endfunction
PROBE
}

run_vim() {
    # run_vim init|legacy -> rc, STATE, MSGS (:messages), TTY (screen output)
    local out="$T_TMP/probe"
    t_rm "$out.state" "$out.messages" "$out.tty"
    (
        cd "$HOME" || exit 99
        unset MYVIMRC EXINIT GVIMINIT VIM VIMRUNTIME
        if [ "$1" = init ]; then
            export VIMINIT='source ~/.vim/init.vim'
        else
            unset VIMINIT
        fi
        exec vim -X -n -i NONE --not-a-term -T dumb \
            -c "source $T_TMP/probe.vim" \
            -c "autocmd VimEnter * ++nested call ProbeFinal('$out')" \
            < /dev/null > "$out.tty" 2>&1
    ) && rc=0 || rc=$?
    STATE=$(cat "$out.state" 2>/dev/null || printf 'NO STATE')
    MSGS=$(cat "$out.messages" 2>/dev/null || printf 'NO MESSAGES')
    TTY=$(cat "$out.tty" 2>/dev/null)
}

run_batch() {
    # run_batch FILE -> rc of `vim -es -u FILE` (silent Ex mode prints no
    # error but exits 1 when any was given) and out (its :messages).
    local msgs="$T_TMP/batch.messages"
    t_rm "$msgs"
    (cd "$HOME" && env -u VIMINIT -u MYVIMRC vim -N -es -i NONE -u "$1" \
        -c "redir! > $msgs" -c 'silent messages' -c 'redir END' -c 'qa!' < /dev/null > /dev/null 2>&1) && rc=0 || rc=$?
    out=$(cat "$msgs" 2>/dev/null || printf 'NO MESSAGES')
}

batch_errors() {
    printf '%s\n' "$out" | grep -E 'E[0-9]+:|Error detected|NO MESSAGES' || true
}

state() {
    printf '%s\n' "$STATE" | sed -n "s/^$1=//p"
}

assert_clean_start() {
    # assert_clean_start LABEL -> exit code 0, probe ran, no error anywhere
    assert_eq 0 "$rc" "$1: Vim exits 0"
    assert_not_contains "$STATE" "NO STATE" "$1: startup completed (probe ran)"
    assert_not_contains "$STATE" "runtime_error=" "$1: opening and writing files raises no error"
    assert_eq "" "$(printf '%s\n%s\n' "$MSGS" "$TTY" | grep -E 'E[0-9]+:|Error detected' || true)" "$1: no error message"
}

# ----------------------------------------------------------- stubs ------

stub_vim_plug() {
    # Local stand-in for vim-plug: Plug records the call; plug#end puts the
    # installed plugin directories on 'runtimepath', as vim-plug does.
    mkdir -p "$HOME/.vim/autoload"
    cat > "$HOME/.vim/autoload/plug.vim" <<'PLUG'
function! plug#begin(...) abort
    let s:home = a:0 ? expand(a:1) : expand(split(&runtimepath, ',')[0] . '/plugged')
    let g:plugs = {}
    let g:stub_plug_calls = []
    command! -nargs=+ -bar Plug call s:plug(<args>)
endfunction
function! s:plug(repo, ...) abort
    let name = fnamemodify(a:repo, ':t')
    let g:plugs[name] = {'dir': s:home . '/' . name}
    call add(g:stub_plug_calls, a:repo)
endfunction
function! plug#end() abort
    delcommand Plug
    for p in values(g:plugs)
        if isdirectory(p.dir)
            execute 'set runtimepath^=' . fnameescape(p.dir)
        endif
    endfor
    filetype plugin indent on
    syntax enable
endfunction
PLUG
}

stub_plugin() {
    # stub_plugin NAME -> ~/.vim/plugged/NAME with the commands, functions
    # and side effects the configuration relies on.
    local d="$HOME/.vim/plugged/$1"
    mkdir -p "$d/plugin"
    case "$1" in
        lsp)
            cat > "$d/plugin/lsp.vim" <<'STUB'
let g:stub_lsp_servers = []
function! LspAddServer(servers) abort
    call extend(g:stub_lsp_servers, a:servers)
endfunction
function! LspOptionsSet(opts) abort
    let g:stub_lsp_opts = a:opts
endfunction
command! LspHover echo 'hover'
command! LspGotoDefinition echo 'definition'
command! LspDiagPrev echo 'prev'
command! LspDiagNext echo 'next'
if exists('#User#LspSetup')
    doautocmd <nomodeline> User LspSetup
endif
STUB
            ;;
        fzf)
            printf 'let g:stub_fzf = 1\n' > "$d/plugin/fzf.vim"
            ;;
        fzf.vim)
            printf 'command! Files echo 1\ncommand! Buffers echo 1\ncommand! Rg echo 1\ncommand! BTags echo 1\n' > "$d/plugin/fzf.vim"
            ;;
        vim-fugitive)
            printf "command! -nargs=* Git echo 1\nfunction! FugitiveHead(...) abort\n    return 'main'\nendfunction\n" > "$d/plugin/fugitive.vim"
            ;;
        vim-dadbod-completion)
            mkdir -p "$d/autoload"
            printf 'function! vim_dadbod_completion#omni(findstart, base) abort\n    return -1\nendfunction\n' > "$d/autoload/vim_dadbod_completion.vim"
            ;;
        vim-repl)
            printf 'command! REPLToggle echo 1\ncommand! REPLSendSession echo 1\ncommand! REPLDebugStopAtCurrentLine echo 1\ncommand! REPLPDBN echo 1\ncommand! REPLPDBS echo 1\n' > "$d/plugin/repl.vim"
            ;;
        gruvbox)
            mkdir -p "$d/colors"
            printf "highlight clear\nlet g:colors_name = 'gruvbox'\n" > "$d/colors/gruvbox.vim"
            ;;
        black)
            printf 'let g:stub_black_calls = 0\ncommand! Black let g:stub_black_calls += 1\n' > "$d/plugin/black.vim"
            ;;
        *)
            t_abort "no stub for plugin $1"
            ;;
    esac
}

ALL_STUBS="lsp fzf fzf.vim vim-fugitive vim-dadbod-completion vim-repl gruvbox black"

# ------------------------------------- the check itself catches V01 ------
# A plugin list without the guard must be detected as a failed start.
setup
t_rm "$HOME/.vim/plugins.vim"
printf "call plug#begin()\n    Plug 'tpope/vim-surround'\ncall plug#end()\n" > "$HOME/.vim/plugins.vim"
run_vim init
if [ "$rc" -ne 0 ]; then t_pass "sanity: unguarded plugins.vim makes Vim exit non-zero ($rc)"; else t_fail "sanity: unguarded plugins.vim makes Vim exit non-zero"; fi
assert_contains "$TTY" "E117" "sanity: E117 (plug#begin) is visible to the check"
run_batch "$HOME/.vim/init.vim"
assert_eq 1 "$rc" "sanity: batch mode exits 1 on the same error"
assert_contains "$out" "E492" "sanity: E492 (Plug) is visible to the check"

# ------------------------------------------ no vim-plug, no plugins ------
setup
run_vim init
assert_clean_start "no vim-plug, init.vim"
assert_eq "habamax" "$(state colors)" "no vim-plug: built-in colorscheme applied"
assert_eq "1" "$(state expandtab)" "no vim-plug: options.vim applied (expandtab)"
assert_eq "4" "$(state tabstop)" "no vim-plug: options.vim applied (tabstop)"
assert_eq "80" "$(state colorcolumn)" "no vim-plug: options.vim applied (colorcolumn)"
assert_eq "" "$(state map_K)" "no vim-plug: Vim's own K is kept (no LspHover mapping)"
assert_eq "" "$(state map_gd)" "no vim-plug: Vim's own gd is kept"
assert_eq "" "$(state map_diagprev)" "no vim-plug: no [d mapping to a missing command"
assert_eq "" "$(state map_sp_f)" "no vim-plug: no <space>f mapping to :Files"
assert_eq "" "$(state map_sp_g)" "no vim-plug: no <space>g mapping to :Git"
assert_eq "" "$(state map_leader_r)" "no vim-plug: no <leader>r mapping to :REPLToggle"
assert_eq "" "$(state py_map_F12)" "no vim-plug: no Python <F12> mapping to vim-repl"
assert_not_contains "$(state sql_omnifunc)" "vim_dadbod_completion" "no vim-plug: SQL keeps Vim's omnifunc"
assert_eq "0" "$(state plug_calls)" "no vim-plug: Plug never called"

run_vim legacy
assert_clean_start "no vim-plug, legacy ~/.vimrc"
assert_eq "4" "$(state tabstop)" "legacy without plugins: options applied"
assert_eq "" "$(state map_sp_f)" "legacy without plugins: no <space>f mapping"

run_batch "$HOME/.vim/init.vim"
assert_eq 0 "$rc" "no vim-plug: batch mode (vim -es -u init.vim) exits 0"
assert_eq "" "$(batch_errors)" "no vim-plug: batch mode reports no error"
run_batch "$HOME/.vimrc"
assert_eq 0 "$rc" "no vim-plug: batch mode (vim -es -u ~/.vimrc) exits 0"
assert_eq "" "$(batch_errors)" "no vim-plug: batch mode on ~/.vimrc reports no error"

# Plugin directories without vim-plug are not on 'runtimepath': still no
# plugin mapping.
for p in $ALL_STUBS; do stub_plugin "$p"; done
run_vim init
assert_clean_start "plugins present but no vim-plug"
assert_eq "" "$(state map_K)" "plugins without vim-plug: no LspHover mapping"
run_vim legacy
assert_clean_start "plugins present but no vim-plug, legacy"

# --------------------------------------- vim-plug, no plugin installed ----
setup
stub_vim_plug
run_vim init
assert_clean_start "vim-plug without plugins, init.vim"
assert_eq "15" "$(state plug_calls)" "vim-plug without plugins: the plugin list is still declared"
assert_eq "" "$(state map_K)" "vim-plug without plugins: no LspHover mapping"
assert_eq "" "$(state map_sp_f)" "vim-plug without plugins: no :Files mapping"
assert_not_contains "$(state sql_omnifunc)" "vim_dadbod_completion" "vim-plug without plugins: SQL keeps Vim's omnifunc"
run_vim legacy
assert_clean_start "vim-plug without plugins, legacy"
assert_eq "13" "$(state plug_calls)" "legacy: the plugin list is still declared"
assert_eq "0" "$(state black_calls)" "legacy: no Black on save without the plugin"

# ------------------------------------------- some plugins installed -------
setup
stub_vim_plug
stub_plugin vim-fugitive
stub_plugin fzf.vim
run_vim init
assert_clean_start "only vim-fugitive and fzf.vim"
assert_contains "$(state map_sp_g)" "vertical Git" "partial: <space>g mapped (vim-fugitive installed)"
assert_eq "" "$(state map_sp_f)" "partial: no :Files mapping while the fzf base plugin is missing"
assert_eq "" "$(state map_K)" "partial: K untouched while lsp is missing"

# ---------------------------------------------- every plugin installed ----
# Regression: with the plugins available the configuration behaves as before.
setup
stub_vim_plug
for p in $ALL_STUBS; do stub_plugin "$p"; done
run_vim init
assert_clean_start "all plugins, init.vim"
assert_eq "habamax" "$(state colors)" "all plugins: colorscheme unchanged (habamax)"
assert_contains "$(state map_K)" "LspHover" "all plugins: K -> LspHover"
assert_contains "$(state map_gd)" "LspGotoDefinition" "all plugins: gd -> LspGotoDefinition"
assert_contains "$(state map_diagprev)" "LspDiagPrev" "all plugins: [d -> LspDiagPrev"
assert_contains "$(state map_sp_f)" ":Files" "all plugins: <space>f -> :Files"
assert_contains "$(state map_sp_t)" ":BTags" "all plugins: <space>t -> :BTags"
assert_contains "$(state map_sp_g)" ":vertical Git" "all plugins: <space>g -> :vertical Git"
assert_contains "$(state map_leader_r)" "REPLToggle" "all plugins: <leader>r -> :REPLToggle"
assert_contains "$(state py_map_F12)" "REPLDebugStopAtCurrentLine" "all plugins: Python <F12> -> vim-repl"
assert_eq "vim_dadbod_completion#omni" "$(state sql_omnifunc)" "all plugins: SQL omnifunc from vim-dadbod-completion"
assert_eq "golang,pyright,ruff,sqls" "$(state lsp_servers)" "all plugins: lsp.vim registers its four servers on LspSetup"
assert_eq "30" "$(state lsp_outline)" "all plugins: lsp.vim options applied on LspSetup"
assert_eq "15" "$(state plug_calls)" "all plugins: 15 plugins declared"

run_vim legacy
assert_clean_start "all plugins, legacy ~/.vimrc"
assert_eq "gruvbox" "$(state colors)" "legacy with plugins: gruvbox colorscheme"
assert_eq "1" "$(state black_calls)" "legacy with plugins: Black runs on save"
assert_eq "pyright" "$(state lsp_servers)" "legacy with plugins: pyright registered on VimEnter"
assert_contains "$(state map_sp_f)" ":Files" "legacy with plugins: <space>f -> :Files"

run_batch "$HOME/.vim/init.vim"
assert_eq 0 "$rc" "all plugins: batch mode exits 0"
assert_eq "" "$(batch_errors)" "all plugins: batch mode reports no error"

t_done
