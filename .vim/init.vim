let g:vim_config_path = '~/.vim/'

" vim-plug and the plugins are installed by hand (docs/bootstrap.md), never
" by this configuration. Vim must start cleanly without them: settings that
" need a plugin are guarded with HasPlugin().
let s:plug_available = !empty(globpath(&runtimepath, 'autoload/plug.vim'))
" Directory plug#begin() uses when given no argument (as vim-plug computes it).
let s:plug_home = expand(get(g:, 'plug_home', get(split(&runtimepath, ','), 0, '~/.vim') . '/plugged'))

" HasPlugin('lsp') -> true when vim-plug is available and the plugin's
" directory (the last part of its repository name) is installed.
function! HasPlugin(name) abort
    return s:plug_available && isdirectory(s:plug_home . '/' . a:name)
endfunction

function! SourceConfigFile(file)
    exec 'source ' . g:vim_config_path . a:file . '.vim'
endfunction

call SourceConfigFile('keymap')
call SourceConfigFile('plugins')
" lsp.vim is Vim9 script (Vim 9.0 or later).
if has('vim9script')
    call SourceConfigFile('lsp')
endif
call SourceConfigFile('appearance')
call SourceConfigFile('options')
call SourceConfigFile('plugins')
