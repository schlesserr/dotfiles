" Plugin mappings exist only when the plugin is installed: otherwise they
" would replace Vim's own K and gd with commands that do not exist.
if HasPlugin('lsp')
    nnoremap <s-k> <Cmd>LspHover<CR>
    nnoremap gd <Cmd>LspGotoDefinition<CR>
    nnoremap [d <Cmd>LspDiagPrev<CR>
    nnoremap ]d <Cmd>LspDiagNext<CR>
endif
if HasPlugin('fzf') && HasPlugin('fzf.vim')
    :nmap <space>f :Files<CR>
    :nmap <space>b :Buffers<CR>
    :nmap <space>r :Rg<CR>
    :nmap <space>t :BTags<CR>
endif
if HasPlugin('vim-fugitive')
    :nmap <space>g :vertical Git<CR>
endif
