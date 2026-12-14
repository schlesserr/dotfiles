# Registro de validação

Este documento registra o que foi validado, **como** e **por quem**, separando:

- **Automatizado** — suíte `tests/run.sh` (sandbox com `HOME` temporário e mocks) e CI do GitHub Actions; reproduzível por qualquer pessoa.
- **Manual** — execução real feita por uma pessoa, em máquina física ou VM; registrada aqui conforme relatada, não reproduzida pela suíte.

Nada aqui libera o caminho destrutivo do instalador: `DESTRUCTIVE_PATH_VALIDATED` continua `0` no repositório (ver `docs/install-arch.md#liberar-o-apply`).

## Rodada 1 — commit `eb27391` (dezembro de 2026)

### Automatizado

| Verificação | Resultado |
|---|---|
| CI Arch Linux (contêiner, usuário sem privilégios) | aprovado |
| CI macOS ARM64 (`/bin/bash` 3.2, utilitários BSD) | aprovado |
| CI ShellCheck (`-S warning`) | aprovado |
| Suíte `tests/run.sh` (752 verificações) | aprovada |

### Manual — máquinas físicas (validação do usuário)

| Verificação | Resultado |
|---|---|
| `scripts/doctor.sh` | comportamento esperado |
| `scripts/bootstrap.sh` (dry-run) | comportamento esperado |

### Manual — VM descartável (validação do usuário)

Ambiente: QEMU/KVM x86_64, firmware UEFI, disco QCOW2 de 32 GiB com serial `ARCHLAB001`, ISO Arch Linux.

Procedimento: a instalação efetiva foi feita **somente** numa cópia temporária do repositório dentro da VM, alterando apenas `DESTRUCTIVE_PATH_VALIDATED` para `1` nessa cópia. O repositório não foi alterado.

| Verificação | Resultado |
|---|---|
| Bloqueio do `apply` com o repositório original (`DESTRUCTIVE_PATH_VALIDATED=0`) | aprovado |
| Recusa: serial incorreto | aprovado |
| Recusa: caminho não persistente (fora de `/dev/disk/by-id`) | aprovado |
| Recusa: mídia de instalação como alvo | aprovado |
| Recusa: `/mnt` ocupado | aprovado |
| Instalação efetiva (cópia temporária) | concluída |
| Particionamento (ESP + raiz) | aprovado |
| GRUB e primeiro boot | aprovado |
| Login e `sudo` | aprovado |
| Senha do root bloqueada | aprovado |
| DHCP e DNS | aprovado |
| Integridade da base Pacman | aprovado |
| `systemd-networkd-wait-online --any` | aprovado mediante acionamento manual na VM, com Ethernet virtual |
| Bootstrap `essential,development` em instalação limpa | aprovado: 27 OK, 10 WARN, 0 FAIL, 2 SKIP |
| Stow | 15 vínculos criados corretamente |
| Idempotência do planejamento (bootstrap repetido) | aprovada |
| Zsh sem componentes opcionais (Oh My Zsh, plugins) | inicia sem erros |
| Vim sem vim-plug | **falhou — V01** |

**V01 (bloqueante):** o Vim não iniciava corretamente sem o vim-plug: E117 (`plug#begin`, `plug#end`) e E492 (`Plug`) em `.vim/plugins.vim`, embora o doctor classifique a ausência do vim-plug apenas como WARN.

## Rodada 2 — correções após a rodada 1

### Correções

| Item | Correção | Commit |
|---|---|---|
| V01 | Vim inicia sem vim-plug e sem plugins individuais; mapeamentos e `omnifunc` de plugins só com o plugin instalado; `.vimrc` legado com as mesmas proteções | `fix(vim): …` |
| Instalador | Dispositivos montados identificados também por `MAJ:MIN` e por alias `/dev` resolvido | `fix(install-arch): …` |
| Stow | Somente arquivos rastreados pelo Git são vinculados; arquivos locais/ignorados bloqueiam dry-run, apply e geram FAIL no doctor | `fix(bootstrap,doctor): …` |
| CI | Filtros do `pull_request` cobrem dotfiles e docs; job Arch exige os testes reais do Vim | `ci: …` |

### Automatizado (novos testes)

| Arquivo | O que cobre |
|---|---|
| `tests/test_vim.sh` | Vim **real** em `HOME` temporário, pelos dois pontos de entrada (`VIMINIT` → `~/.vim/init.vim`, e `~/.vimrc` sem `VIMINIT`), em modo normal (entrada `/dev/null`: qualquer prompt de erro encerra com código 1) e em modo batch (`vim -es`). Cenários: sem vim-plug; diretórios de plugins sem vim-plug; vim-plug sem plugins; plugins parciais; todos os plugins (stubs locais de vim-plug e dos plugins, nada é baixado). Verifica código de saída, `:messages`, saída de tela, mapeamentos, opções, colorscheme, `omnifunc` de SQL, gravação de arquivo Python e registro dos servidores LSP. Inclui um teste de sanidade que prova que a verificação detecta o padrão da V01. |
| `tests/test_install_arch.sh` | Alias por número de dispositivo (`/dev/root`), btrfs por `/dev/disk/by-uuid` (número anônimo), cadeia de symlinks, mídia de boot e raiz por alias e por número, swap por alias, laço de symlinks, `MAJ:MIN` ausente/malformado/anônimo, e ausência de falso positivo (outros discos, aliases, `8:20` ≠ `8:2`, grafia `MAJ_MIN`). |
| `tests/test_stow.sh` | Stow real: arquivos ignorados e não rastreados (`.env`, `.netrc`, `.config/<app>/…`, `.local/share/…`, `.vim/autoload/plug.vim`, `.vim/plugged/…`) bloqueiam dry-run e apply com `HOME` inalterado e geram FAIL no doctor; novo dotfile passa após `git add`; recusa sem `.git`, sem `git`, com checkout aninhado em outro work tree e com `GIT_DIR`/`GIT_WORK_TREE` hostis. |
| `tests/test_static.sh` | Filtros de caminho do CI e exigência do Vim no job Arch. |

Resultado local ao final da rodada (Arch Linux, Bash 5, Vim 9.2, GNU Stow real, usuário sem privilégios): **936 verificações, 0 falhas** (bootstrap 123, doctor 137, harness 77, install_arch 239, manifests 75, static 60, stow 137, vim 88), também com `VIMINIT` herdado do ambiente.

CI do commit `e3c06a8` (run `49213068694`, GitHub Actions):

| Job | Resultado | Detalhe |
|---|---|---|
| Arch Linux (contêiner, usuário sem privilégios) | aprovado | Vim 9.2, `DOTFILES_TEST_REQUIRE_VIM=1`; 936 verificações, 0 falhas |
| macOS (`/bin/bash` 3.2, utilitários BSD) | aprovado | Vim 9.1 do sistema com `vim9script`: `tests/test_vim.sh` executado (não *skip*); 936 verificações, 0 falhas |
| ShellCheck (`-S warning`) | aprovado | |

### Manual — verificações locais feitas durante a rodada 2

Somente leitura ou em diretórios temporários; nenhum arquivo do `~/.dotfiles` ativo, do `HOME` real ou do sistema foi alterado.

| Verificação | Como | Resultado |
|---|---|---|
| Reprodução da V01 | Vim real com a configuração de `eb27391` em `HOME` temporário | E117/E492 em `plugins.vim`, código 1, prompt `-- More --` |
| Regressão com os plugins reais | cópias do vim-plug e dos 20 diretórios de `~/.vim/plugged` desta máquina em `HOME` temporário; estado completo do Vim (`:map`, `:map!`, `:set all`, `:command`, `:autocmd`, `:let g:`, `:scriptnames`, `:highlight`, `:function`, colorscheme, `runtimepath`) na inicialização e após abrir `.sql` e `.py`, configuração original × nova | caminho `VIMINIT`: idêntico (só a nova função `HasPlugin`); `.vimrc` legado: idêntico exceto o autocmd *Black on save*, não mais criado porque `psf/black` **não está instalado** nesta máquina (antes, salvar um `.py` pelo `.vimrc` legado daria E492) |
| Os novos testes detectam a V01 | `tests/test_vim.sh` contra a configuração de `eb27391` | 32 falhas (esperado); com a correção, 0 |
| Instalador contra o disco real | `install-arch.sh plan` com serial propositalmente errado, sem root (só `lsblk`, `findmnt`, `/proc/swaps`) | recusado (9 problemas): serial, `/boot`, `/`, `/home` montados — inclusive a raiz btrfs `…p2[/@]`, cujo `MAJ:MIN` é anônimo, identificada pelo nome |
| Risco de vínculo de arquivos locais | Stow real (`-n`) numa cópia temporária com `.env`, `.netrc`, `.config/<app>/…`, `.local/share/…`, `.vim/autoload/plug.vim`, `.vim/plugged/…` | todos seriam vinculados antes da correção |
| Arquivos locais no `~/.dotfiles` ativo | `git status --ignored` (somente leitura) | um `.bak` ignorado (já excluído pelo `.stowrc`) e um arquivo sem ponto inicial (excluído); nenhum seria vinculado hoje |

## Rodada 3 — terceira auditoria independente

Dois casos de borda relatados; ambos **confirmados** por reprodução antes da correção.

| Caso | Reprodução | Resultado antes | Correção | Commit |
|---|---|---|---|---|
| Nome de arquivo com ` => ` | Stow real, HOME temporário já vinculado, arquivo não rastreado `.zshrc => x` | plano mostrava `.zshrc` (rastreado); `apply` criou o link `~/.zshrc => x` | nomes ambíguos recusados antes do Stow; parser estrito | `fix(bootstrap,doctor): refuse file names…` |
| Nome com quebra de linha | idem, `.zshrc => x` + quebra de linha + `MKDIR: z` | a segunda linha era descartada como `MKDIR`; link com quebra de linha criado em HOME | idem | idem |
| Tab, CR, ESC, DEL no nome | idem | recusado como não rastreado, mas o nome ia cru para o terminal (`ESC[2J` limpa a tela) | recusado como ambíguo, exibido com `?` | idem |
| Citação do `git ls-files` | `dot_untracked_files` com arquivo rastreado `.a"b` | o nome literal `".a\"b"` (inexistente) passava como rastreado; `.a"b` aparecia como não rastreado. Não explorável ponta a ponta (o `.stowrc` exclui nomes sem ponto inicial) | consulta exata por arquivo, saída separada por NUL | idem |
| Alias quebrado em `canon_dev` | fixtures do instalador | `plan` válido (rc 0) com montagem btrfs por alias quebrado, cadeia terminando em link quebrado, alias para diretório, swap, mídia de boot e `--disk` | alias deve terminar num dispositivo de bloco existente sob `/dev` | `fix(install-arch): refuse /dev aliases…` |

Prova de regressão: os novos testes falham com o código anterior (`test_stow.sh`: 57 falhas; `test_install_arch.sh`: 14) e passam com a correção. Suíte completa local ao final da rodada (Arch Linux, Bash 5, Vim 9.2, GNU Stow 2.4.1 real): **1056 verificações, 0 falhas** (bootstrap 123, doctor 137, harness 77, install_arch 263, manifests 75, static 60, stow 233, vim 88). O CI desta rodada ainda não foi executado (depende do push).

### Pendências desta rodada

| Pendência | Tipo |
|---|---|
| Repetir na VM a V01: Vim sem vim-plug, via zsh (`VIMINIT`) e via `~/.vimrc` | manual |
| Repetir na VM os testes negativos do instalador com a nova identificação por `MAJ:MIN` (o código validado na rodada 1 mudou), incluindo um disco montado por alias (`/dev/disk/by-uuid/…`) | manual |
| `systemd-networkd-wait-online --any` observado no boot sem acionamento manual; máquinas só Wi-Fi e mistas | manual |
| Validação nativa no Mac (`docs/bootstrap.md#validação-nativa-pendente-no-macos`) | manual |
| Liberação do apply: commit dedicado, só após a repetição acima | decisão do usuário |
