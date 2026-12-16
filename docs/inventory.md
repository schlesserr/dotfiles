# Inventário classificado

Levantamento de 12/12/2026 (handoff) conferido no Arch em 12/12/2026 com consultas somente leitura
(`pacman -Qqen`, `pacman -Qqem`, `pacman -Si` no banco sync local, existência de arquivos).
O inventário do macOS **não** foi reconferido nativamente: os nomes foram validados na API pública
`formulae.brew.sh`; taps e origem dos apps precisam de conferência no Mac (ver `docs/bootstrap.md`).

Inventário observado ≠ manifesto aprovado. Cada item abaixo indica o destino no manifesto.

## Arch — divergências que afetam a implementação

| Item | Observação | Decisão |
|---|---|---|
| `xss-lock` | executado pelo i3 no startup, por `.config/i3/lockscreen.sh start`; ausente no levantamento de 12/12/2026, **instalado** desde então (`xss-lock 0.4.0-1`, conferido no Arch físico em 14/12/2026). Inicia o bloqueador em todos os eventos: inatividade, `loginctl lock-session`, atalho manual e suspensão, supervisionado pelo script (que usa também `flock`/`logger` do `util-linux` e `busctl` do `systemd`, do grupo `base`) (`docs/lockscreen.md`) | `desktop.txt` (obrigatório) |
| `imagemagick` (`import`) | atalho de screenshot do i3; instalado só como dependência | `desktop.txt` |
| `psmisc` (`killall`) | `$refresh_i3status`; instalado só como dependência | `desktop.txt` |
| `i3lock` | fornecido por `i3lock-color` (`2.13.c.5-3`, instalado como dependência AUR de `betterlockscreen` `4.4.0-1`). Desde a D26 é o bloqueador executado por `.config/i3/lockscreen.sh locker` (opções de tema do i3lock-color e `XSS_SLEEP_LOCK_FD`) | `aur.txt`: `i3lock-color` explícito, pois a config usa o pacote diretamente |
| `betterlockscreen` | AUR, explícito (`4.4.0-1`). Desde a D26 só gera as imagens (`-u`) e define o papel de parede (`-w dim`). Não bloqueia mais a tela. O serviço `betterlockscreen@<usuário>.service` deve ser desabilitado depois da validação manual (`docs/lockscreen.md#migração`); no Arch físico, desabilitado em 16/12/2026, com a unidade e o override local preservados em disco | `aur.txt` |
| `FiraCode Nerd Font Mono` | fonte do i3; vem de `nerd-fonts-complete-mono-glyphs` (AUR) | `aur.txt`; alternativa oficial `ttf-firacode-nerd` documentada |
| `npm` | instalado via pacman como dependência | `development.txt` (explícito) |
| `nvm` | explícito, mas não inicializado pelo `.zshrc` | `extras.txt` |
| `rex` | repositório pacman de terceiros `[rex]` | `thirdparty.txt` (manual) |
| `chatgpt-bin` | repositório pacman de terceiros `[openai-chatgpt]` | `thirdparty.txt` (manual) |
| `ttf-0xproto` (AUR) | redundante com `ttf-0xproto-nerd` (oficial, usada pelo Ghostty) | `aur.txt` como opcional; não remover |
| `python-pyqt5` | uso direto não identificado na configuração | `extras.txt` (preservado, sem justificar como requisito) |
| `lazydocker` | Docker removido; funciona com socket Podman só se configurado | `extras.txt` |
| `iwd` | necessário para Wi-Fi no primeiro boot de uma instalação nova | `install-base.txt` |
| `sudo` | só dependência de `base-devel` no host | `install-base.txt` (explícito para instalação nova) |

Inventário de pacotes nativos explícitos: 133 itens, idêntico ao handoff (nenhuma divergência).
Origem: 13 `core`, 118 `extra`, 1 `[rex]`, 1 `[openai-chatgpt]`.

## Arch — arquivos não versionados usados pela configuração

| Caminho | Uso | Classificação |
|---|---|---|
| `~/Pictures/ascii.jpg` | wallpaper (feh) | manual, opcional (doctor: WARN) |
| `~/.config/picom.conf` | picom | manual, opcional |
| `~/.config/sqls/config.yml` | LSP sqls | manual, opcional (pode conter dados de conexão; não versionar) |
| `~/.vim/autoload/plug.vim` | vim-plug | manual (fonte oficial `junegunn/vim-plug`, revisar) |
| `~/.oh-my-zsh` + `custom/plugins/zsh-syntax-highlighting` | Zsh | manual; `.zshrc` tem fallback sem OMZ |
| `~/.tmux/plugins/tpm` | tmux | manual, opcional |

Configuração com caminho/hardware fixo, preservada sem mudança: `status_command` do i3 aponta para
`/home/<usuário>/.config/i3/latency.sh`; saídas `xrandr` `DP-1`/`HDMI-2`; device de volume do i3status.
`latency.sh` faz `ping` para a internet a cada atualização do i3bar (comportamento existente).

## Vim

`VIMINIT` aponta para `~/.vim/init.vim`, então `~/.vimrc` (legado) não é carregado quando o `.zshrc` está ativo.
`lsp.vim` usa `vim9script` → **Vim ≥ 9.0** (Arch: `gvim`, que fornece `vim` com clipboard; macOS: fórmula `vim`).

vim-plug e os plugins são instalados manualmente. Sem eles o Vim inicia sem erros (`init.vim` e `.vimrc` legado): a lista de plugins só é declarada com o vim-plug presente, e mapeamentos (`K`, `gd`, `[d`, `]d`, `<space>f/b/r/t/g`, `<leader>r/e`, `<F10>`–`<F12>` em Python), o `omnifunc` de SQL, o *Black on save* e o colorscheme `gruvbox` do `.vimrc` legado só são aplicados quando o plugin correspondente está em `~/.vim/plugged`. Coberto por `tests/test_vim.sh`.

| Plugin (`plugins.vim`) | Pré-requisito |
|---|---|
| tpope/vim-surround, vim-commentary, vim-fugitive, vim-dadbod | git |
| kristijanhusak/vim-dadbod-completion, vim-dadbod-ui | — |
| airblade/vim-gitgutter | git |
| yegappan/lsp | Vim 9; LSPs abaixo |
| itchyny/lightline.vim, morhetz/gruvbox | — (tema ativo: `habamax`) |
| junegunn/fzf, fzf.vim | fzf, ripgrep (`:Rg`), bat (preview) |
| vim-python/python-syntax | — |
| fatih/vim-go | go; `:GoInstallBinaries` baixa binários (manual) |
| sillybun/vim-repl | ipython |

LSPs: `gopls`, `pyright-langserver` (pacote `pyright`), `ruff`, `sqls` (AUR no Arch; sem fórmula Homebrew — no macOS, instalação manual opcional).

## macOS — fórmulas (instaladas sob solicitação)

| Fórmula | Destino |
|---|---|
| git, stow, vim, openssh, fzf, fd, ripgrep, bat, eza, zoxide, oh-my-posh, gnupg, pinentry-mac, ykman | `Brewfile.essential` |
| gh, lazygit, node, uv, rust, ruff, pyright, podman, podman-compose, poppler, superfile, hunk | `Brewfile.development` |
| libimobiledevice, `bjarneo/cliamp/cliamp` (tap `bjarneo/cliamp`) | `Brewfile.extras` |
| ffmpeg, yt-dlp (hoje dependências; uso direto proposto) | `Brewfile.extras` |
| atuin, tmux, jq, go, gopls (presentes na config/Arch, ausentes no Mac) | `Brewfile.extras` (proposta) |
| curl | não incluído (nativo basta) |
| deno, llvm, pkgconf, python@3.15 | não incluídos (dependências não solicitadas) |

`openssh` do Homebrew é **obrigatório** para o fluxo FIDO/`rex-yubikey`; o doctor verifica `$HOMEBREW_PREFIX/bin/ssh`.

## macOS — casks e aplicativos

Casks verificados na API pública (`homebrew/cask`, 12/12/2026):

| App | Categoria | Origem verificada | Destino |
|---|---|---|---|
| AeroSpace | dev/infra | tap oficial `nikitabobko/tap` (não está em `homebrew/cask`) | `Brewfile.apps` — confirmar tap no Mac |
| Postico 2 | dev/infra | cask `postico` | `Brewfile.apps` |
| Obsidian | produtividade | cask `obsidian` | `Brewfile.apps` |
| Yubico Authenticator | segurança | cask `yubico-authenticator` | `Brewfile.apps` |
| VoiceStudio | produtividade | **sem cask em `homebrew/cask`** | manual; conferir origem no Mac |
| Rex | dev/infra | **sem cask** | manual (fonte oficial superlogical.com) |
| Ghostty | dev/infra | cask `ghostty` existe; instalação atual não é cask | manual; não migrar |
| Tailscale | dev/infra | cask `tailscale-app` existe | manual; não migrar |
| Bitwarden | segurança | cask `bitwarden` existe | manual; não migrar |
| ChatGPT, Claude, Granola, Handy | produtividade/IA | casks `chatgpt`, `claude`, `granola`, `handy` existem | manual; não migrar |
| Discord, Telegram, WhatsApp, LocalSend | pessoal | casks `discord`, `telegram`, `whatsapp`, `localsend` existem | manual; não migrar |
| Arc | pessoal | cask `arc` **deprecated** | manual |
| Dia | pessoal | sem cask em `homebrew/cask` | manual |
| GarageBand, iMovie, Keynote, Numbers, Pages | Apple | App Store | manual (sem automação de App Store) |
| Safari | sistema | sistema | nunca gerenciado |

Casks existentes não incluídos em `Brewfile.apps` aparecem acima apenas como referência para uma instalação nova; a migração de apps já instalados por DMG/App Store exige aprovação explícita.

## NPM e UV

- Nenhum pacote npm global entra nos manifestos. Mac: `@openai/codex` observado — candidato opcional, não pré-requisito; `npm` vem com `node`.
- Arch: pacotes npm globais observados pertencem a pacotes pacman (`npm`, `pyright`, `node-gyp`, `semver`, `nodejs-nopt`); não duplicar via npm. `evidence` não incluído.
- `uv tool list` vazio nos dois hosts. Dependências de projeto via `uv sync`/`uv.lock`; CLIs Python via `uv tool` quando necessário; nunca `sudo pip`.

## Arquivo legado `base.sh`

Rastreado pelo Git (3 commits no histórico). Contém **1 linha** que corresponde a um padrão de atribuição/pipe de senha; o conteúdo **não foi exibido** nem copiado. Ver decisão D9 em `ARCHITECTURE.md` e `docs/recovery.md#basesh`.
