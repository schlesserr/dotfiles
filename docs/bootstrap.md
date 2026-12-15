# Bootstrap, doctor e manifestos

Para a arquitetura e as decisões, ver `docs/ARCHITECTURE.md`. Para recuperação, `docs/recovery.md`.

## Máquina nova: obter o repositório

| Sistema | Pré-requisito mínimo | Comando |
|---|---|---|
| Arch (recém-instalado) | `git` (`sudo pacman -S --needed git`) | `git clone git@github.com:schlesserr/dotfiles.git ~/.dotfiles` |
| macOS | Command Line Tools (`xcode-select --install`) | idem; ou baixe um tarball do GitHub autenticado |

O clone via SSH exige a YubiKey (PIN + toque). Sem ela, use `gh repo clone` com login HTTPS **apenas para leitura** nessa máquina; não altere o remote do checkout principal.
O checkout estável fica em `~/.dotfiles` (os links apontam para esse caminho). **Não** aplique o Stow a partir de um worktree de desenvolvimento: o bootstrap recusa.

## Sequência recomendada

```sh
cd ~/.dotfiles
scripts/validate-manifests.sh                 # manifestos válidos
scripts/doctor.sh --profile essential,development            # diagnóstico, somente leitura
scripts/bootstrap.sh --profile essential,development         # plano (dry-run)
scripts/bootstrap.sh --profile essential,development --apply # executa após confirmar
```

Estação Arch atual: `--profile essential,development,desktop,system` (acrescente `thirdparty,aur` ao doctor para conferir os itens manuais).

## Perfis

| Perfil | Arch | macOS | Instalação |
|---|---|---|---|
| essential | shell, Vim 9, Git, Stow, CLI do `.zshrc` | idem + OpenSSH Homebrew, gnupg, ykman | automática (padrão) |
| development | linguagens, LSPs, Podman, `npm` | idem | automática (padrão) |
| desktop | Xorg, i3 e tudo que a config gráfica executa | — | automática se selecionado |
| system | rede, firewall, Bluetooth, impressão, zram (só pacotes) | — | automática se selecionado; **serviços nunca** |
| apps / extras | aplicativos e ferramentas opcionais | casks / fórmulas opcionais | automática se selecionado |
| intel | microcode e drivers Intel | — | automática se selecionado |
| thirdparty | `rex`, `chatgpt-bin` (repos pacman externos) | — | **manual** |
| aur | `yay`, `betterlockscreen`, fontes, `oh-my-posh`, `sqls`… | — | **manual** |

`packages/arch/install-base.txt` (kernel, firmware, GRUB, `iwd`, `sudo`) só é usado por `install-arch.sh`.

### Formato dos manifestos

- Arch: um nome por linha; `#` inicia comentário. Nada além de nomes é aceito.
- macOS: subconjunto do Brewfile — somente `tap "u/r"`, `brew "nome"`, `cask "nome"` e comentários. Fórmulas/casks de tap usam o nome completo `u/r/nome`, com o `tap` declarado antes.
- `scripts/validate-manifests.sh [--check-available]` valida sintaxe, nomes, duplicatas (um pacote pertence a um único manifesto por plataforma) e cobertura de perfis; `--check-available` consulta o banco sync **local** do pacman, sem atualizar.

### Política de atualização

- Arch é rolling release: os manifestos expressam intenção, não versões. Faça `sudo pacman -Syu` regularmente. O bootstrap usa `pacman -S --needed` (sem refresh) e nunca `-Sy` seguido de instalação seletiva. `--sync-upgrade` executa uma atualização completa: `pacman -Syu --needed -- <faltantes>` ou, se nada faltar, `pacman -Syu` (a atualização nunca é pulada). Não combina com `--skip-packages`.
- Homebrew: `brew bundle install --no-upgrade --file=…`; atualizações são decisão sua (`brew upgrade`). Nunca `cleanup`, `autoremove` ou `update` implícito pelo script (o próprio `brew` pode fazer auto-update conforme sua configuração).
- `gvim` (Arch) conflita com `vim`: se `vim` estiver instalado, o pacman pergunta se deve substituí-lo.

## doctor.sh

Somente leitura: sem instalar, escrever, atualizar bancos, sudo, rede, alterar serviços ou acionar a YubiKey. Não executa `brew` (consulta `Cellar/` e `Caskroom/`), usa `pacman -T` (banco local), `stow -n` (simulação isolada de `~/.stowrc`, ver `docs/ARCHITECTURE.md` §6), `systemctl is-*` e `loginctl show-user` (consultas). Chaves SSH: apenas existência e permissões; o conteúdo nunca é lido.

`pacman -T`: saída 0 = nada falta; 127 = a lista impressa falta; qualquer outro código (banco ilegível, lock…), 127 sem lista ou nomes não pedidos = **consulta falhou**, reportada como FAIL (nunca como "instalado"). O bootstrap trata o mesmo caso como erro (saída 1) e recusa o apply antes de qualquer mudança.

| Código | Significado |
|---|---|
| 0 | nenhum FAIL (pode haver WARN) |
| 1 | pelo menos um FAIL (requisito de perfil selecionado ausente) |
| 2 | erro de uso |
| 3 | plataforma não suportada |

Estados: `OK`, `WARN` (recomendado/opcional ausente ou aviso conhecido), `FAIL`, `SKIP` (não aplicável ou impossível sem efeito colateral). Falha conhecida do `systemd-networkd-wait-online` é `WARN` (ver `docs/recovery.md`).

## bootstrap.sh

| Opção | Efeito |
|---|---|
| (nenhuma) | dry-run: imprime o plano; não escreve, não pede sudo, não consulta rede |
| `--apply` | executa após digitar `apply` (exige terminal) |
| `--yes` | dispensa a confirmação do script (pacman/brew continuam perguntando) |
| `--skip-packages` / `--skip-stow` | pula a fase |
| `--sync-upgrade` | Arch: atualização completa (`pacman -Syu`, com `--needed -- <faltantes>` quando há pacotes faltando); sempre executa |

| Código | Significado |
|---|---|
| 0 | plano impresso / apply concluído **e** doctor final sem FAIL |
| 1 | uma fase falhou, a consulta de pacotes falhou, ou o doctor final reportou FAIL (ambiente incompleto; rode de novo para retomar) |
| 2 | erro de uso |
| 3 | plataforma não suportada |
| 4 | recusado: root, conflitos Stow, `.stowrc` do repositório fora da allowlist, plano Stow com operação diferente de `LINK`/`MKDIR`, plano Stow com arquivo não rastreado pelo Git (ou rastreamento indeterminável), nome de arquivo ambíguo no repositório, worktree vinculado, sem confirmação, pré-requisito bloqueante (também em dry-run) |

Somente arquivos rastreados pelo Git (presentes no índice: `git ls-files`) são vinculados. O Stow vincularia qualquer arquivo do checkout que não esteja na lista de ignore — inclusive arquivos locais ignorados pelo `.gitignore` (`.env`, `.netrc`, `.config/<app>/…`, `.local/share/…`, `.vim/autoload/plug.vim`, `.vim/plugged/…`) ou apenas não rastreados. Se o plano contém algum, dry-run e apply recusam (4) e listam os arquivos; o doctor reporta FAIL. Remova-os do checkout ou, se fizerem parte dos dotfiles, `git add`. Sem `git`, fora de um checkout Git, ou com o checkout aninhado em outro work tree, o rastreamento é indeterminável e o link é recusado. `GIT_DIR`/`GIT_WORK_TREE`/`GIT_INDEX_FILE` do ambiente são ignorados nessa consulta, e cada arquivo é consultado exatamente (pathspec literal, saída separada por NUL).

O Stow relata o plano uma linha por caminho (`LINK: alvo => origem`). Nomes com caractere de controle (quebra de linha, tab, CR, ESC…) ou com ` => ` poderiam forjar ou esconder operações (`.zshrc => x` era lido como `.zshrc`). Se o repositório contém algum (fora de `.git`), dry-run e apply recusam (4) **antes de executar o Stow**, listando os nomes com `?` no lugar dos caracteres de controle; o doctor reporta FAIL.

Fases do apply: pacotes → Stow (revalidado imediatamente antes; conflito aborta sem criar nenhum link) → doctor. Log em `${XDG_STATE_HOME:-~/.local/state}/dotfiles/bootstrap-*.log`. Não há rollback automático de pacotes.

Itens sempre manuais, listados no plano: AUR e repositórios de terceiros, Homebrew, Oh My Zsh e `zsh-syntax-highlighting`, vim-plug e `:PlugInstall` (inclui `:GoInstallBinaries`), tpm, shell de login (`chsh`), serviços (`systemctl enable`), `picom.conf`, wallpaper, config do `sqls`, configuração do AeroSpace, apps fora de cask.

## Testes

```sh
tests/run.sh            # todos
tests/run.sh -v tests/test_stow.sh
```

Bash puro; cada cenário roda numa sandbox `mktemp` com `HOME`/`XDG_*` próprios e `PATH` iniciado por mocks gerados (`pacman`, `brew`, `sudo`, `systemctl`, `ssh*`, `ykman`, `curl`, `lsblk`, `findmnt`, `sgdisk`, `mkfs.*`, `mount`, `pacstrap`, `arch-chroot`…). Os mocks registram chamadas; os testes verificam a ausência de chamadas proibidas e comparam snapshots (tipo, modo, tamanho, mtime, alvo de link, checksum) antes/depois. O Stow é o real, contra HOME temporário. O harness recusa caminhos fora do padrão da sandbox.

## Matriz de validação

Legenda: **N** = executado nativamente; **M** = mocks/fixtures; **CI** = GitHub Actions; **V** = manual em VM; **P** = pendente. Registro detalhado, com a separação entre testes automatizados e manuais: `docs/validation.md`.

| Área | Arch (este host) | macOS | Evidência |
|---|---|---|---|
| Sintaxe `bash -n` | N | CI | `tests/test_static.sh` |
| ShellCheck | CI (não instalado no host) | — | job `shellcheck` |
| Compatibilidade Bash 3.2 | M (análise estática) | CI + N (`/bin/bash tests/run.sh`, `99a4c97`) | `tests/test_static.sh`; job `macos` |
| Manifestos | N (`--check-available` no banco local) | M (API pública Homebrew) | `tests/test_manifests.sh` |
| Doctor | N (strace: 0 escritas) + M + V | M + N (`99a4c97`) | `tests/test_doctor.sh` |
| Bootstrap dry-run | N (strace: 0 escritas) + M + V | M + N (`99a4c97`) | `tests/test_bootstrap.sh` |
| Bootstrap apply | M (sandbox) | M (sandbox) | idem; apply real pendente |
| Stow | M (Stow real em HOME temporário) + V (15 links; não rastreado e nome ambíguo recusados) | M (simulando Darwin) + CI + N (conflitos no worktree detectados) | `tests/test_stow.sh` |
| Vim (inicialização real, com e sem plugins) | N (Vim real em HOME temporário) + V (sem vim-plug, `ARCHLAB001`) | CI + N (suíte nativa) | `tests/test_vim.sh` |
| Bloqueio de tela (i3: `xss-lock` + `lockscreen.sh` + i3lock-color) | N (`i3 -C` real, paridade com o `lock()` do betterlockscreen instalado, disputa real de `flock` no Linux) + M (`lockscreen.sh` com fakes de `loginctl`, `pgrep`, `busctl`, `flock`, `logger`, `sleep`, `xss-lock`, `i3lock`, `i3-nagbar`) + P (comando equivalente validado; script pendente: validação pelo worktree antes do merge) | M + CI | `tests/test_lockscreen.sh` (no CI, `i3 -C` e a paridade são pulados: o contêiner não tem i3 nem betterlockscreen; no macOS, também a disputa real de `flock`); `docs/lockscreen.md#validação` |
| Instalador | N (recusa do disco real, só leitura) + M + V (`eb27391`, `99a4c97`: `ARCHLAB001`–`003`) | n/a | `tests/test_install_arch.sh`; LUKS e swap ativa em VM (`ARCHLAB003`); critérios em `docs/install-arch.md#liberar-o-apply` |
| Segredos | N (`gitleaks`, padrões) | — | `tests/test_static.sh` |

### Validação nativa no macOS

Executada em `99a4c97` (registro em `docs/validation.md`, rodada 4): suíte completa com `/bin/bash` 3.2 aprovada; doctor 41 OK, 7 WARN, 1 FAIL (13 conflitos do Stow, esperados no worktree isolado), 2 SKIP; bootstrap sem pacotes pendentes e apply bloqueado. **Não relatados**, ainda pendentes: `scripts/validate-manifests.sh` nativo e as consultas `brew info`/`brew tap` abaixo.

Roteiro, no Mac, a partir de um checkout da branch **fora** de `~/.dotfiles` (por exemplo um worktree), nada aqui altera o sistema:

```sh
/bin/bash --version                      # confirmar 3.2.x
/bin/bash tests/run.sh                   # suíte completa no Bash 3.2 e utilitários BSD
/bin/bash scripts/validate-manifests.sh
/bin/bash scripts/doctor.sh --profile essential,development,extras,apps
/bin/bash scripts/bootstrap.sh --profile essential,development   # dry-run; espere BLOCKED por worktree
brew info --cask --json=v2 aerospace | grep '"tap"'               # confirmar nikitabobko/tap
brew info --cask voicestudio 2>&1 | head -3                       # origem do VoiceStudio
brew tap                                                           # taps realmente em uso
```

Depois do merge, no checkout estável: `scripts/doctor.sh` e `scripts/bootstrap.sh` (dry-run) antes de qualquer `--apply`.

### Validação nativa pendente no Arch (após o merge)

```sh
cd ~/.dotfiles
scripts/doctor.sh --profile essential,development,desktop,system,thirdparty,aur
scripts/bootstrap.sh --profile essential,development,desktop,system     # dry-run
```

Resultado relatado no Arch físico em 14/12/2026, depois do merge do PR #1 e da instalação do `xss-lock`: bootstrap aprovado com 57 OK, 1 WARN, 0 FAIL, 1 SKIP. Esperado: nenhum pacote a instalar e nenhum conflito Stow.
