# Registro de validação

Este documento registra o que foi validado, **como** e **por quem**, separando:

- **Automatizado** — suíte `tests/run.sh` (sandbox com `HOME` temporário e mocks) e CI do GitHub Actions; reproduzível por qualquer pessoa.
- **Manual** — execução real feita por uma pessoa, em máquina física ou VM; registrada aqui conforme relatada, não reproduzida pela suíte.
- **Pendente** — ainda não executado. Um cenário só aparece como validado se foi efetivamente executado; o que não foi relatado continua pendente.

Estado consolidado: [Pendências consolidadas](#pendências-consolidadas) e critérios de liberação do instalador em `docs/install-arch.md#liberar-o-apply`.

O caminho destrutivo do instalador foi liberado no commit `5573e55` (`DESTRUCTIVE_PATH_VALIDATED=1`), depois das rodadas 1, 4 e 5 e com autorização do usuário (critérios em `docs/install-arch.md#liberar-o-apply`). Até lá a trava ficou em `0` no repositório; as instalações efetivas das VMs usaram cópias temporárias.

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

Ambiente: QEMU/KVM x86_64, firmware UEFI, disco QCOW2 de 32 GiB com serial `ARCHLAB001`, ISO Arch Linux 2026.12.01.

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

Prova de regressão: os novos testes falham com o código anterior (`test_stow.sh`: 57 falhas; `test_install_arch.sh`: 14) e passam com a correção. Suíte completa local ao final da rodada (Arch Linux, Bash 5, Vim 9.2, GNU Stow 2.4.1 real): **1056 verificações, 0 falhas** (bootstrap 123, doctor 137, harness 77, install_arch 263, manifests 75, static 60, stow 233, vim 88). CI desta rodada: ver rodada 4 (run `49217300531`).

### Pendências da rodada 3

Todas tratadas na rodada 4, exceto as listadas em [Pendências consolidadas](#pendências-consolidadas).

## Rodada 4 — validação final do commit `99a4c97` (relatada em 14/12/2026)

Commit validado: `99a4c97` (o código de `scripts/`, `.vim/`, `.vimrc` e `packages/` é o mesmo de `42eb251`; `99a4c97` só altera documentação). Resultados relatados pelo usuário; nenhum deles foi reproduzido por esta documentação.

### Automatizado

| Verificação | Resultado |
|---|---|
| CI run `49217300531` — Arch Linux (contêiner, usuário sem privilégios, `DOTFILES_TEST_REQUIRE_VIM=1`) | aprovado |
| CI run `49217300531` — macOS (`/bin/bash` 3.2, utilitários BSD) | aprovado |
| CI run `49217300531` — ShellCheck (`-S warning`) | aprovado |
| Suíte local (Arch, rodada 3) | 1056 verificações, 0 falhas |

### Revisão independente

| Verificação | Resultado |
|---|---|
| Quarta auditoria independente do código publicado | nenhum novo bloqueador identificado |

### Manual — VM `ARCHLAB001` (sistema instalado na rodada 1)

| Verificação | Resultado |
|---|---|
| Vim modular (`VIMINIT` → `~/.vim/init.vim`) sem vim-plug | inicia sem erros (V01 resolvida) |
| `.vimrc` legado sem vim-plug | inicia sem erros |
| Bootstrap com o código atualizado | nenhum pacote pendente |
| Arquivo não rastreado no repositório | recusado |
| Nome de arquivo com ` => ` | recusado |
| Doctor com o nome ambíguo presente | FAIL (esperado) |
| Doctor após remover o arquivo | 27 OK, 10 WARN, 0 FAIL, 2 SKIP |
| `systemd-networkd-wait-online --any` | aprovado **automaticamente durante o boot**, com Ethernet virtual |

### Manual — VM `ARCHLAB002` (instalador de `99a4c97` em ISO live real)

Ambiente: x86_64, UEFI 64 bits, ISO live real do Arch Linux 2026.12.01, executado em 14/12/2026. Instalação efetiva feita **somente** numa cópia temporária do instalador, alterando apenas a trava para `1`; o repositório continua com `DESTRUCTIVE_PATH_VALIDATED=0`.

| Verificação | Resultado |
|---|---|
| `plan` com disco e serial corretos | plano válido |
| Recusa: alias quebrado | aprovado |
| Recusa: serial incorreto | aprovado |
| Recusa: caminho direto `/dev/vda` (fora de `/dev/disk/by-id`) | aprovado |
| Recusa: DVD-ROM | aprovado |
| Recusa: `/mnt` não vazio | aprovado |
| `apply` com a trava em `0` | bloqueado |
| Disco montado por UUID | identificado pelo caminho resolvido e pelo `MAJ:MIN` `254:0` |
| Instalação completa (cópia temporária, trava em `1`) | concluída |
| Boot pelo GRUB | aprovado |
| Partições EFI e ext4 montadas por UUID | aprovado |
| DHCP, gateway, internet e DNS | aprovado |
| Serviços de rede ativos | 4 |
| Drop-in `systemd-networkd-wait-online --any` | presente |
| `pacman -Dk` | sem erros |
| Usuário `labuser` no grupo `wheel`, `sudo` funcional, senha do root bloqueada | aprovado |
| `systemctl --failed` | nenhum serviço com falha |

Versão da ISO e data registradas na rodada 5.

### Manual — MacBook (validação nativa de `99a4c97`, worktree isolado)

| Verificação | Resultado |
|---|---|
| `/bin/bash tests/run.sh` (Bash 3.2, utilitários BSD) | ALL TEST FILES PASSED |
| Doctor | 41 OK, 7 WARN, 1 FAIL, 2 SKIP |
| O FAIL do doctor | 13 conflitos do Stow, esperados: o worktree isolado não é o `~/.dotfiles` vinculado |
| Bootstrap (dry-run) | nenhum pacote pendente |
| Bootstrap `--apply` | bloqueado pelos conflitos e pelo uso de worktree (esperado) |

### Manual — Arch físico (alteração de sistema feita pelo usuário, fora do repositório)

Situação: Ethernet sem carrier, Wi-Fi roteável, Tailscale funcional. O `systemd-networkd-wait-online` original falhava após o timeout de 120 s.

| Verificação | Resultado |
|---|---|
| `systemd-networkd-wait-online --any --timeout=10` executado diretamente | código 0 |
| Override manual do serviço com `ExecStart` usando `--any` | instalado |
| Serviço iniciado isoladamente (sem reiniciar o gerenciador de rede) | `active (exited)`, `status=0/SUCCESS` |
| `systemctl --failed` | nenhum serviço com falha |
| Conexão remota | preservada |
| Comportamento **após reboot físico** | **não validado** (pendente) |

### Não validado (nenhuma rodada)

| Cenário | Cobertura existente |
|---|---|
| Wait-online no boot de uma máquina física (mista: Ethernet sem carrier + Wi-Fi) | só início manual do serviço, sem reboot |
| Instalação nova em máquina só Wi-Fi ou mista | nenhuma (as VMs só têm Ethernet virtual) |
| Instalador: disco com partição montada pelo nome do kernel | fixtures; e o `plan` só-leitura contra o disco do Arch físico (rodada 2), não em VM |
| Instalador em hardware físico | nenhuma |
| `bootstrap --apply` real no Mac e no Arch físico a partir do checkout estável | nenhuma (depende do merge) |

Atualização (rodada 11, 16/12/2026): o wait-online no boot do Arch físico misto foi aprovado (4 s, `status=0/SUCCESS`), e o `bootstrap --apply --skip-packages` foi executado no checkout estável do Arch físico. A tabela acima fica como o estado da rodada 4.

## Rodada 5 — recusas restantes em VM e critérios de liberação (relatada em 14/12/2026)

### Manual — VM `ARCHLAB003`

Ambiente: QEMU/KVM x86_64, UEFI 64 bits, disco virtual descartável de 24 GiB, ISO Arch Linux 2026.12.01, executado em 14/12/2026. Instalador idêntico ao de `99a4c97`, com `DESTRUCTIVE_PATH_VALIDATED=0` durante todos os testes (somente `plan`).

| Verificação | Saída do instalador | Resultado |
|---|---|---|
| Disco-alvo com volume LUKS2, mantido fechado | `x /dev/vda holds crypto_LUKS (not supported)` | recusado |
| Swap de 24 GiB criada e ativada no disco-alvo | `x /dev/vda is mounted at [SWAP]` e `x /dev/vda is active swap` | recusado |

Depois dos testes a swap foi desativada e a VM desligada. As três VMs (`ARCHLAB001`, `ARCHLAB002`, `ARCHLAB003`) usaram a mesma ISO 2026.12.01; validações realizadas em 14/12/2026, conforme relatado pelo usuário.

### Automatizado

| Verificação | Resultado |
|---|---|
| CI run `49246874510` (commit `137746b`) — Arch Linux, Vim 9.2 | 1056 verificações, 0 falhas |
| CI run `49246874510` — macOS (`/bin/bash` 3.2, utilitários BSD), Vim 9.1 | 1056 verificações, 0 falhas |
| CI run `49246874510` — ShellCheck (`-S warning`) | aprovado |

### Conferência do código validado

Em `137746b`, os blobs de `scripts/install-arch.sh`, `scripts/lib/common.sh`, `packages/arch/install-base.txt`, `packages/arch/essential.txt` e `packages/arch/hardware-intel.txt` são idênticos aos de `99a4c97` (no commit, no índice e no worktree). Nenhum arquivo fora de `docs/` mudou entre `99a4c97` e `137746b`.

Com isso os oito critérios de `docs/install-arch.md#liberar-o-apply` estão atendidos, e o usuário autorizou a liberação da trava.

### Liberação — commit `5573e55`

| Verificação | Resultado |
|---|---|
| Diff funcional contra `99a4c97` (instalador, `common.sh`, três manifestos Arch) | só a linha `readonly DESTRUCTIVE_PATH_VALIDATED=0` → `1` |
| Suíte completa local (Arch, Bash 5, Vim 9.2, GNU Stow 2.4.1) | **1057 verificações, 0 falhas** (install_arch 264: nova asserção da linha exata da trava) |
| Mutação: trava sem a condição `SYSROOT` | 3 falhas detectadas; o `apply` ainda recusou (sem terminal interativo) e nenhum comando destrutivo foi chamado |
| Mutação: `SYSROOT` de teste não exportado | arquivo de teste abortado pelo guarda de `run_inst` |
| `scripts/validate-manifests.sh` e `--check-available` (banco local, não atualizado) | OK: 150 pacotes Arch, 39 entradas Homebrew |
| `bash -n` em todos os scripts e testes | limpo |
| ShellCheck | não executado localmente (não instalado no host); aprovado no CI run `49382565736` |

### Automatizado — CI do commit `2abec99` (liberação publicada)

| Job (run `49382565736`) | Resultado |
|---|---|
| Arch Linux (contêiner, usuário sem privilégios) | 1057 verificações, 0 falhas |
| macOS (`/bin/bash` 3.2, utilitários BSD) | 1057 verificações, 0 falhas |
| ShellCheck (`-S warning`) | aprovado |

### Revisão independente

| Verificação | Resultado |
|---|---|
| Quinta auditoria independente do commit `2abec99` | aprovada |

## Rodada 6 — correção dos textos do instalador (exclusivamente textual)

Autorizada pelo usuário após a quinta auditoria. Altera apenas o cabeçalho e os comentários de `scripts/install-arch.sh` e o texto do `--help`, que ainda descreviam o caminho destrutivo como bloqueado. O `--help` agora marca `apply` como destrutivo e explica a confirmação interativa. A mensagem de recusa efetiva, a condição da trava (incluindo `SYSROOT`) e os códigos de saída não mudaram. Classificação e método: `docs/install-arch.md#alterações-após-a-liberação`.

| Verificação | Resultado |
|---|---|
| Script sem comentários e sem o corpo do `--help`: `2abec99` × nova versão | idêntico |
| Mesmo método: `99a4c97` × nova versão | só a linha da trava (0 → 1) |
| Linhas não comentadas alteradas (`git diff -U0`) | todas dentro do heredoc `HELP` |
| Linhas iniciadas por `#` em outros heredocs (`FINDMNT`, `LSBLK`, `SWAPS`, `NODES`) | nenhuma |
| `common.sh` e manifestos Arch contra `99a4c97` | idênticos |
| Teste do `--help` | deixou de exigir `BLOCKED`. Agora exige a marcação destrutiva, o terminal interativo, `ERASE <serial>` e o `plan` só leitura, e a ausência de `BLOCKED` |
| Asserções de segurança | nenhuma removida ou enfraquecida: a recusa efetiva (`destructive path is BLOCKED`, `Nothing was changed`), a linha exata da trava e o guarda de `SYSROOT` seguem iguais |

Nova VM: não exigida (alteração exclusivamente textual).

## Rodada 7 — bloqueio de tela centralizado no `xss-lock` (PR #2, relatada em 15/12/2026)

Contexto: a configuração da D25 (`xss-lock --ignore-sleep -- betterlockscreen -l dim` + `betterlockscreen@<usuário>.service`) falhou no Arch físico. O serviço não tinha acesso ao Xorg sem `XAUTHORITY`, corrigido temporariamente por um drop-in local apontando para `/run/user/1000/lyxauth`. Além disso, ao suspender com a tela já bloqueada, o serviço falhava com `i3lock already running` (status 1). Política e decisões: `docs/lockscreen.md`, D26.

### Manual — Arch físico (validação do usuário)

Comando testado (iniciado manualmente, com `betterlockscreen@<usuário>.service` mascarado via `systemctl mask --runtime`): `xss-lock --verbose --session "$XDG_SESSION_ID" --transfer-sleep-lock -- i3lock --nofork --image="$HOME/.cache/betterlockscreen/current/lock_dim.png"`.

| Verificação | Resultado |
|---|---|
| Associação explícita à sessão logind | aprovado |
| Bloqueio via `loginctl lock-session` | aprovado |
| Bloqueio via `xset s activate` | aprovado |
| Inibidor `sleep`/`delay` do `xss-lock` | aprovado |
| Suspensão com a tela desbloqueada | aprovado |
| Suspensão com a tela previamente bloqueada | aprovado |
| Desbloqueio e autenticação | aprovado |
| Protetor de tela e DPMS mantidos em 600 s | aprovado |

O script versionado (`.config/i3/lockscreen.sh`), com a aparência completa do betterlockscreen, o atalho via logind e a persistência após reboot **ainda não** foram validados presencialmente: ver os passos pendentes em `docs/lockscreen.md#validação`.

### Automatizado

| Verificação | Resultado |
|---|---|
| `tests/test_lockscreen.sh` no Arch físico (com `i3 -C` e paridade com o `lock()` do betterlockscreen 4.4.0 instalado) | 154 verificações, 0 falhas; suíte completa: 9 arquivos, 1217 verificações, 0 falhas |
| Testes de mutação (17 alterações no script e na configuração, em cópias descartáveis) | todas detectadas |
| `lockscreen.sh check` no ambiente real (somente leitura: logind, `pgrep`, `i3lock --version`) | sessão `c1` validada, `i3lock-color`, imagem válida |
| CI (Arch, macOS, ShellCheck com `lockscreen.sh`), execução `49629130769` | aprovado: Arch, ShellCheck e macOS (o macOS na 2ª tentativa; a 1ª foi cancelada pelo GitHub sem obter runner, nenhum passo executado) |

## Rodada 8 — auditoria independente de `ab10ec0` (PR #2, 15/12/2026)

Achados H01 (falso sucesso do `locker` com um `i3lock` existente), H02 (`check` com saída 0 sem `xss-lock`), H03 (encerramento silencioso do `xss-lock` por sinal), M01 (`pgrep` não atômico no `start`), M02 (`lock-session` sem confirmação) e M03 (migração validada só depois do merge). Tratamento, limitações upstream e riscos residuais: `docs/lockscreen.md#auditorias`.

### Automatizado

| Verificação | Resultado |
|---|---|
| `tests/test_lockscreen.sh` no Arch físico (com `i3 -C`, paridade com o `lock()` do betterlockscreen 4.4.0 e disputa real de `flock`) | 281 verificações, 0 falhas |
| Suíte completa (`tests/run.sh`) | 9 arquivos, 1344 verificações, 0 falhas |
| Testes de mutação dirigidos aos achados (20 alterações, em cópias descartáveis) | todas detectadas; as que antes travariam o teste (sem `flock`, `stop` sem sinal, reinício sem limite) falham por tempo limite interno |
| Mutações da rodada 7 ainda aplicáveis (12) | 11 detectadas; 1 equivalente (`-f` → `-e` na imagem: `-s` e a assinatura PNG já excluem diretório e FIFO) |
| `i3 -C -c .config/i3/config` | aceito |
| `lockscreen.sh preflight` no ambiente real (somente leitura) | saída 0; nota sobre o `xss-lock` temporário |
| `lockscreen.sh check` no ambiente real (somente leitura) | saída 1: o `xss-lock` temporário não é supervisionado (o comportamento correto de H02); inibidor `sleep`/`delay` do PID dele reconhecido |
| CI (run 49655667892, commit `12525bd`) | aprovado: Arch, macOS (bash 3.2) e ShellCheck |

### Manual

Validação pelo worktree feita na rodada 10, com o commit `5214332`.

## Rodada 9 — terceira auditoria independente, de `12525bd` (PR #2, 15/12/2026)

H01, H02, M01, M02 e M03 aprovados. Ajustes pedidos na supervisão (H03): H04 (novo bloqueio registrado como feito sem confirmação, pedido mesmo sem prontidão do `xss-lock`, `LockedHint` como prova), M04 (falha temporária do logind tomada por logout) e M05 (erro de consulta da trava tomado por parada). Tratamento e riscos: `docs/lockscreen.md#auditorias`.

### Manual — Arch físico (relatado pelo usuário)

| Item | Resultado |
|---|---|
| Inatividade real de 600 s | aprovada |
| Despertar do monitor | problema visual detectado |
| `picom` | não estava em execução: sintaxe inválida nas `opacity-rule` do Bitwarden e do TablePlus |
| Correção (fora do repositório) | regra corrigida e `no-fading-openclose = true` adicionado; `picom` iniciado corretamente com GLX |
| Despertar por DPMS forçado, depois da correção | aprovado |
| Inatividade real, depois da correção | aprovada |
| Causa visual específica | não isolada |

A configuração do `picom` não entra nesta PR. O versionamento e a revisão completa do `picom` e do `dunst` ficam para a PR #3.

### Automatizado

| Verificação | Resultado |
|---|---|
| `tests/test_lockscreen.sh` no Arch físico | 320 verificações, 0 falhas |
| Estabilidade dos novos testes (8 execuções simultâneas) | 8 de 8 sem falhas |
| Suíte completa (`tests/run.sh`) | 9 arquivos, 1383 verificações, 0 falhas |
| Testes de mutação dirigidos a H04, M04 e M05 (11 alterações, em cópias descartáveis) | todas detectadas |
| Mutações da rodada 8 (20) | 19 detectadas; 1 não se aplica mais (o critério antigo de logout foi substituído; coberto pelas mutações de M04) |
| `i3 -C -c .config/i3/config` | aceito |
| CI | ver rodada 10 (run 49832537774) |

Os passos 1 a 15 com o script versionado foram feitos na rodada 10 (os itens de inatividade e despertar acima usaram o comando temporário).

## Rodada 10 — quarta auditoria independente e validação presencial de `5214332` (PR #2, 16/12/2026)

A quarta auditoria independente aprovou o commit `5214332` (H04, M04 e M05). Os testes presenciais foram feitos pelo usuário no Arch físico, com o script do worktree (`~/Projects/dotfiles-xss-lock/.config/i3/lockscreen.sh`), seguindo `docs/lockscreen.md#validação-presencial-pelo-worktree-antes-do-merge-m03`. Abaixo, só os resultados relatados; códigos de saída que não foram coletados não estão registrados.

### Manual — Arch físico, pelo worktree (relatado pelo usuário)

| Passo | Item | Resultado |
|---|---|---|
| 1 | `preflight` | aprovado |
| 2 | `check` antes da troca | negativo, como esperado: identificou o `xss-lock` temporário como não supervisionado |
| 3 | Troca controlada e início do supervisor pelo i3 (`i3-msg exec`) a partir do worktree | aprovados |
| 4 | `check` operacional | positivo |
| 5 | Exclusão mútua por `flock` (segundo `start`) | aprovada |
| 6 | Bloqueio manual, aparência original do betterlockscreen e autenticação | aprovados |
| 7 | Inatividade real de 600 s e despertar do monitor | aprovados |
| 8 | Suspensão com a tela desbloqueada | aprovada |
| 9 | Suspensão com a tela já bloqueada | aprovada |
| 10 | Fundo preto sem imagem válida | aprovado |
| 11 | Recuperação automática do `xss-lock` (supervisão, H03) | aprovada |
| 12 | Recuperação com a tela bloqueada (H04) | aprovada, com a confirmação da captura do teclado no journal |
| 13 | Três reinícios automáticos e alerta visual (nagbar) depois do quarto encerramento | aprovados |
| 14 | Parada controlada (`stop`) e segunda tentativa de parada (M05) | aprovadas |
| 15 | Restabelecimento da proteção | aprovado |

### Estado operacional final (relatado pelo usuário)

| Item | Estado |
|---|---|
| Sessão | `c1` |
| Supervisor (`lockscreen.sh start` do worktree) | PID 3346632 |
| `xss-lock` | PID 3346659 |
| Inibidor `sleep`/`delay` | ativo |
| `betterlockscreen@<usuário>.service` | `masked-runtime` |

A sessão fica protegida pelo supervisor do worktree até o logout. O serviço antigo continua só mascarado em runtime: desabilitá-lo é o passo 6 da migração, depois do merge.

### Automatizado

| Verificação | Resultado |
|---|---|
| CI (run 49832537774, commit `5214332`) | Arch Linux e ShellCheck aprovados; **macOS cancelado**: o job não foi atribuído a nenhuma máquina ("The job was not acquired by Runner of type hosted even after multiple attempts"), então a suíte não rodou em bash 3.2 nesse commit |

Pendente: o job do macOS do `5214332` (rodar de novo: `gh run rerun 49832537774 --failed`); depois do merge, a migração (`docs/lockscreen.md#migração`). **Atualização:** as duas pendências foram resolvidas na rodada 11.

## Rodada 11 — merge da PR #2 e migração no Arch físico (16/12/2026)

A PR #2 foi integrada à `main` e a migração foi concluída e aprovada presencialmente pelo usuário no Arch físico, seguindo `docs/lockscreen.md#migração`. Abaixo, só os resultados relatados. Resumo do procedimento e correção do passo 6: `docs/lockscreen.md#registro-da-migração-16122026`.

### Automatizado

| Verificação | Resultado |
|---|---|
| CI (run 49844320485, evento `pull_request`, commit `b2c82cc`, cabeça da PR #2) | Arch Linux, macOS (`/bin/bash` 3.2) e ShellCheck aprovados. `b2c82cc` só muda documentação sobre `5214332`, então este run cobre também o job do macOS cancelado na rodada 10 |
| Merge | commit `efef07181318bf1013024148a147b81d6d585b9e` na `main` |

### Manual — Arch físico, checkout estável (relatado pelo usuário)

| Item | Resultado |
|---|---|
| `~/.dotfiles` atualizado | por fast-forward |
| `scripts/bootstrap.sh` (dry-run) | um único vínculo novo (`.config/i3/lockscreen.sh`) |
| `scripts/bootstrap.sh --apply --skip-packages` | aprovado: 57 OK, 1 WARN, 0 FAIL, 1 SKIP |
| Link `~/.config/i3/lockscreen.sh` | confirmado |
| `lockscreen.sh preflight` | aprovado |
| Novo login pelo Ly e início automático do supervisor | aprovados |
| Atalho `$mod+Shift+comma` | aprovado |

### Manual — desabilitação do serviço antigo (relatado pelo usuário)

| Item | Resultado |
|---|---|
| Estado inicial de `betterlockscreen@<usuário>.service` | `masked-runtime` (máscara `--runtime` da validação) e habilitado em disco |
| `systemctl disable` | **não removeu os links**: a unidade estava `masked-runtime` |
| Links permanentes em `suspend.target.wants` e `sleep.target.wants` | identificados e removidos explicitamente |
| `systemctl daemon-reload` e `systemctl reset-failed` | executados |
| Unidade original e override de `XAUTHORITY` | preservados |
| `systemctl is-enabled` depois do reboot | `disabled` |

A instrução anterior do passo 6 (`systemctl disable`, "esperado: disabled ou masked-runtime até o reboot") estava errada para uma unidade `masked-runtime`: o serviço voltaria a ser habilitado no reboot. O passo foi corrigido em `docs/lockscreen.md#migração`.

### Manual — depois do reboot (relatado pelo usuário)

| Item | Resultado |
|---|---|
| Inicialização | normal, Wi-Fi conectado, sem alertas |
| Sessão | `c1` |
| Supervisor (`~/.config/i3/lockscreen.sh start`) | PID 1068 |
| `xss-lock` | PID 1082 |
| Inibidor `sleep`/`delay` | ativo |
| `systemd-networkd-wait-online` com o override `--any` | aprovado em 4 s, `status=0/SUCCESS` (primeiro reboot físico com o override; ver rodada 4) |
| `systemctl --failed` | nenhum serviço com falha |
| Suspensão e despertar | aprovados |
| Inatividade real | aprovada |
| Aparência e autenticação | aprovadas |
| Logout | uma mensagem do supervisor apareceu sobreposta à interface do Ly; causa não investigada (etapa do ambiente gráfico, `docs/roadmap.md`) |

### Manual — limpeza do Git (relatada pelo usuário)

| Item | Resultado |
|---|---|
| Worktree `~/Projects/dotfiles-xss-lock` | removido sem `--force`, depois do novo login |
| Branch local `feat/xss-lock-betterlockscreen` | removida com `git branch -d` |
| Branch remota `feat/xss-lock-betterlockscreen` | preservada |
| Checkout `~/.dotfiles` | limpo, exceto `dotfiles-handoff.md` (não rastreado, preservado de propósito) |

Não relatados nesta rodada: `scripts/doctor.sh` no checkout estável do Arch, qual item gerou o WARN e o SKIP do bootstrap, e o bootstrap no Mac.

## Pendências consolidadas

| Pendência | Tipo | Bloqueia a liberação do instalador? |
|---|---|---|
| Commit de liberação | feito em `5573e55` | — |
| Corrigir no script os textos que ainda diziam `BLOCKED` | feito na rodada 6 | — |
| Instalador em hardware físico | manual | não; nunca executado fora de VM |
| Reboot do Arch físico com o override `--any` | feito na rodada 11 (4 s, `status=0/SUCCESS`) | — |
| Instalação nova só Wi-Fi ou mista | manual | não; risco residual documentado |
| Mac: `brew info` do AeroSpace e do VoiceStudio, `brew tap`, `scripts/validate-manifests.sh` nativo (`docs/bootstrap.md`) | manual | não; não relatados nesta rodada |
| Após o merge: doctor e bootstrap (dry-run, depois apply) no checkout estável do Mac e do Arch | manual; no Arch, bootstrap dry-run e `--apply --skip-packages` feitos na rodada 11; faltam o doctor no Arch e tudo no Mac | não |
| Bloqueio de tela (PR #2): validação pelo worktree antes do merge | feita na rodada 10 (16/12/2026) | — |
| Bloqueio de tela (PR #2): job do macOS do CI de `5214332` (cancelado sem atribuição de máquina) | resolvido na rodada 11 (run 49844320485, commit `b2c82cc`) | — |
| Bloqueio de tela (PR #2): migração depois do merge (Stow, novo login, atalho, reboot) e só então desabilitar `betterlockscreen@<usuário>.service` | feita na rodada 11 (16/12/2026) | — |
| Versionamento e revisão completa do `picom` e do `dunst` (causa do problema visual ao despertar o monitor não isolada) | etapa do ambiente gráfico (citada antes como PR #3) | não |
| Mensagem do supervisor sobreposta à interface do Ly no logout (hipótese: destino do stderr; investigar antes de alterar) | etapa do ambiente gráfico | não |
| Demais itens das próximas PRs (ambiente gráfico, pacotes, sistema, segurança, CI condicional) | `docs/roadmap.md` | não |
