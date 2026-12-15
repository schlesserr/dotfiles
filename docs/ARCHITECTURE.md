# Arquitetura — ambiente reproduzível Arch Linux + macOS

Status: implementado na branch `feat/reproducible-environment`, a partir do baseline `504d2d4`.
Validação nativa: ver a seção "Matriz de validação" em `docs/bootstrap.md` e o relatório do PR.

## 1. Objetivos

1. Reproduzir o ambiente pessoal de desenvolvimento em Arch Linux (Xorg/i3) e macOS (Apple Silicon) a partir deste repositório.
2. Expressar a **intenção** (perfis e manifestos revisados), não a identidade binária: Arch e Homebrew são rolling release.
3. Ter um diagnóstico **estritamente somente leitura** (`scripts/doctor.sh`).
4. Ter um bootstrap **idempotente**, em dry-run por padrão (`scripts/bootstrap.sh`).
5. Substituir o antigo `base.sh` por um instalador Arch **seguro**, cujo caminho destrutivo ficou bloqueado até a validação em VM e foi liberado em `5573e55` (`scripts/install-arch.sh`).
6. Preservar o comportamento atual (Stow `--no-folding`, `.zshrc` compartilhado, Vim, `rex-yubikey`).

## 2. Fora de escopo

- Gerenciar serviços, rede, firewall, discos, chaves ou credenciais do host existente.
- Instalar AUR, repositórios de terceiros, App Store, agentes de IA ou plugins Vim/Zsh automaticamente.
- Fixar versões de pacotes, ou prometer rollback de pacotes.
- Limpeza de pacotes (`pacman -R*`, `yay -Yc`, `brew autoremove`, `brew bundle cleanup`), prune de containers ou caches.
- Supabase/containers de projetos.

## 3. Layout

```text
.dotfiles/
├── .stowrc                      # opções Stow (regex entre aspas simples, ver §6)
├── .gitignore                   # allowlists existentes, inalteradas
├── .config/ .vim/ .local/ .zshrc .vimrc .tmux.conf   # dotfiles existentes
├── packages/
│   ├── arch/
│   │   ├── essential.txt        # shell, Vim, Git, Stow, CLI usados pela config
│   │   ├── development.txt      # linguagens, LSPs, Podman
│   │   ├── desktop.txt          # Xorg/i3 e dependências reais da config gráfica
│   │   ├── system.txt           # rede, firewall, Bluetooth, impressão (pacotes, nunca serviços)
│   │   ├── apps.txt             # aplicativos opcionais
│   │   ├── extras.txt           # ferramentas opcionais/diagnóstico
│   │   ├── hardware-intel.txt   # microcode/drivers Intel (seleção explícita)
│   │   ├── install-base.txt     # base/kernel/bootloader/iwd/sudo: SOMENTE install-arch.sh
│   │   ├── thirdparty.txt       # repositórios pacman de terceiros (manual)
│   │   └── aur.txt              # AUR (manual, opt-in)
│   └── macos/
│       ├── Brewfile.essential
│       ├── Brewfile.development
│       ├── Brewfile.extras
│       └── Brewfile.apps
├── scripts/
│   ├── lib/common.sh            # funções compartilhadas (código, não dados)
│   ├── validate-manifests.sh
│   ├── doctor.sh
│   ├── bootstrap.sh
│   └── install-arch.sh
├── tests/
│   ├── run.sh                   # executor sem dependências externas
│   ├── lib/                     # asserts e helpers de sandbox
│   ├── mocks/bin/               # pacman, brew, sudo, systemctl, lsblk, sgdisk… simulados
│   └── test_*.sh
└── docs/
    ├── ARCHITECTURE.md          # este documento
    ├── inventory.md             # inventário classificado (sem segredos)
    ├── bootstrap.md             # uso, perfis, validação
    ├── install-arch.md          # instalador Arch
    ├── recovery.md              # recuperação e rollback
    ├── lockscreen.md            # política de bloqueio de tela (Arch/i3)
    └── rex-yubikey.md           # existente
```

### Ajustes em relação à proposta do handoff (justificativa)

- **Manifestos em subdiretórios `arch/` e `macos/`**, com um arquivo por perfil, em vez de `arch-*.txt` + `Brewfile` único. Perfis viram composição de arquivos, sem DSL nem tags; Homebrew exige um Brewfile por invocação de `brew bundle`, logo um Brewfile por perfil evita gerar arquivos temporários.
- **`install-base.txt` separado**: kernel, firmware e bootloader nunca entram no bootstrap de um sistema existente.
- **`system.txt`, `extras.txt`, `thirdparty.txt`**: separam o que exige decisão do usuário (serviços, repositórios externos) do que a configuração realmente usa.
- **`scripts/lib/common.sh`**: evita duplicar detecção de plataforma, parser de manifesto e relatórios entre os três scripts. É código revisado, não dado.
- **`validate-manifests.sh`** como script próprio: usado nos testes e utilizável antes de qualquer PR.
- **Sem bats/ShellCheck obrigatórios**: os testes rodam com Bash puro; ShellCheck é usado quando disponível.

## 4. Requisitos mínimos

| Fase | Arch | macOS |
|---|---|---|
| Obter o repositório | `git` (ou tarball verificado) | `git` das Command Line Tools (`xcode-select --install`) ou tarball |
| doctor / bootstrap (dry-run) | Bash ≥ 3.2, coreutils | `/bin/bash` 3.2 do sistema |
| Plano Stow | `stow` (perfil essential) | `stow` (Homebrew) |
| Instalação de pacotes | `sudo` + `pacman` | Homebrew já instalado (o bootstrap **não** instala Homebrew) |
| install-arch.sh | ISO Arch oficial em UEFI x86_64 | não suportado |

Os scripts não assumem Python, Homebrew, Git nem AUR helper antes da fase correspondente; cada ausência vira um diagnóstico claro.

Portabilidade: scripts em Bash compatível com **3.2** (sem arrays associativos, `mapfile`, `${x,,}`, `declare -n`, `[[ -v ]]`; arrays vazios protegidos sob `set -u`). Diferenças GNU/BSD tratadas em helpers: `stat` (`-c` vs `-f`), `readlink -f` (substituído por `cd -P`/`pwd -P`), nada de `sed -i`, `realpath`, `mktemp` com template explícito, `LC_ALL=C sort`.

## 5. Fronteiras de confiança

| Elemento | Confiança | Tratamento |
|---|---|---|
| Scripts e `scripts/lib/common.sh` | revisados no PR | únicos arquivos executados |
| Manifestos `.txt` | dados | parser linha a linha; nomes validados por regex; sem `eval`/`source`/interpolação |
| Brewfiles | dados no subconjunto `tap/brew/cask "nome"` | o validador rejeita qualquer outra construção Ruby antes de `brew bundle` |
| `/etc/os-release` | dados do sistema | lido com `grep`, nunca `source` |
| AUR, repositórios de terceiros, casks fora do `homebrew/cask` | não confiáveis por padrão | somente instruções manuais com revisão de PKGBUILD/assinatura |
| HOME do usuário, `~/.ssh` | sensível | doctor verifica existência/permissões, nunca lê conteúdo |
| `base.sh` (legado) | inseguro | nunca executado, excluído do Stow, retirada planejada (ver §10) |

## 6. Stow

- Execução sempre com `--dir=<repo>` e `--target=<HOME>` explícitos e **isolada de opções externas** (`dot_stow_exec` em `scripts/lib/common.sh`): o Stow aplica `--adopt`, `--override`, `--defer`, `--dotfiles`, `--compat` e `--simulate` vindos de `~/.stowrc` ou `./.stowrc` (só `-D`/`-R`/`-S` e nomes de pacote são ignorados ali). Por isso doctor e bootstrap rodam o Stow com `HOME=/dev/null` (nenhum arquivo pode existir abaixo de um dispositivo de caractere: nem `~/.stowrc` nem `~/.stow-global-ignore` são lidos), a partir de `/` (sem `./.stowrc`) e sem `PERL5OPT`/`PERL5LIB`/`PERLLIB`/`PERL5DB`/`STOW_DIR`; as opções do repositório são passadas explicitamente.
- O `.stowrc` do repositório só aceita linhas `--no-folding` (obrigatória) e `--ignore='REGEX'`; qualquer outra linha (inclusive comentários, `--adopt`, `--target`, `--dotfiles`) bloqueia doctor (FAIL) e bootstrap (recusa).
- A simulação só pode conter operações `LINK`/`MKDIR`; `MV` (adoção), `UNLINK`, `RMDIR` ou linhas desconhecidas bloqueiam o apply. A execução real é verificada da mesma forma e, em seguida, revalidada por nova simulação.
- `--no-folding` mantém `.config`, `.vim` e `.local/bin` como diretórios reais.
- `.stowrc` é lido com `shellwords`: fora de aspas, `\.` vira `.`. Todas as regex agora estão entre **aspas simples**, o que torna exatas regras como `\.bak$` (antes efetivamente `.bak$`).
- Regra estrutural `^[^.][^/]*(/.*)?$`: todo item legítimo de topo é um dotfile, então qualquer item de topo sem ponto (README, docs, packages, scripts, tests, base.sh, futuros AGENTS.md/Makefile) é ignorado. As regras nominais foram mantidas como documentação explícita.
- A lista padrão do Stow (`.git`, `.gitignore`, README…) só se aplica se **não** existir `.stow-local-ignore` no repositório (o doctor avisa). `~/.stow-global-ignore` e `~/.stowrc` são ignorados pelos scripts, mas continuam valendo para execuções manuais do `stow`: doctor e bootstrap avisam quando existem.
- Exclusões por plataforma (passadas pelo bootstrap na linha de comando):
  - macOS: `^\.config/i3(/.*)?$`, `^\.config/i3status(/.*)?$`
  - Arch: `^\.local/bin/rex-yubikey$`
- Conflitos: o bootstrap roda `stow -n -v` antes; qualquer conflito aborta sem alterar nada. Nunca `--adopt`, nunca sobrescrita.
- O bootstrap recusa aplicar o Stow a partir de um **worktree Git vinculado** (o worktree de desenvolvimento) e avisa se o repositório não está em `~/.dotfiles`, porque os links apontam para o caminho do checkout.

## 7. Perfis

| Perfil | Arch | macOS | Padrão |
|---|---|---|---|
| essential | `arch/essential.txt` | `Brewfile.essential` | sim |
| development | `arch/development.txt` | `Brewfile.development` | sim |
| desktop | `arch/desktop.txt` | — (apps via `apps`) | não |
| system | `arch/system.txt` | — | não |
| apps | `arch/apps.txt` | `Brewfile.apps` | não |
| extras | `arch/extras.txt` | `Brewfile.extras` | não |
| intel | `arch/hardware-intel.txt` | — | não |
| thirdparty | `arch/thirdparty.txt` (manual) | — | não |
| aur | `arch/aur.txt` (manual) | — | não |

Padrão: `essential,development` nas duas plataformas. Exemplo da estação Arch atual: `--profile essential,development,desktop,system`. Perfis inexistentes para a plataforma são erro de argumento. `install-base.txt` não é perfil do bootstrap.

## 8. Fluxos

### doctor.sh (somente leitura)
plataforma → Bash/ferramentas → pacotes do perfil (consulta local: `pacman -T`; macOS: `Cellar/`/`Caskroom/`, sem executar `brew`) → Stow (simulação) e invariantes de links → configuração específica da plataforma → Git/SSH (existência/permissões) → serviços (Arch, perfil `system`/`thirdparty`) → resumo.

### bootstrap.sh
1. **Preflight**: argumentos, plataforma, usuário não root, repositório, ferramentas.
2. **Plano**: pacotes faltantes por gerenciador, simulação Stow, conflitos, passos manuais.
3. **Dry-run** (padrão): imprime o plano e sai. Não escreve, não consulta rede, não pede sudo.
4. **Apply** (`--apply`): confirmação interativa (ou `--yes`), pacotes (pacman/brew pedem sua própria confirmação; nunca `--noconfirm`), revalidação Stow, aplicação Stow, doctor final.
5. **Retomada**: todas as fases são idempotentes; rodar novamente retoma do ponto de falha. Log de apply em `${XDG_STATE_HOME:-~/.local/state}/dotfiles/`.

### install-arch.sh
`plan` (padrão) → validação do ambiente live, arquitetura, UEFI, disco por `/dev/disk/by-id`, serial confirmado, sem montagens/swap/boot/LVM/RAID/crypt → plano completo de comandos → `apply` (constante no código, sem flag de contorno; bloqueado até a validação em VM, liberado em `5573e55`), com revalidação imediata e confirmação `ERASE <serial>`.

## 9. Rollback

- Dotfiles: `stow -D` a partir do mesmo checkout remove só os links criados pelo Stow (ver `docs/recovery.md`).
- Pacotes: não há rollback automático; o log de apply lista exatamente o que foi pedido ao gerenciador. Remoção é decisão manual do usuário.
- Git: alterações chegam por PR; reverter um commit é suficiente. Nenhum histórico é reescrito.

## 10. Decisões registradas

| # | Decisão | Motivo |
|---|---|---|
| D1 | Worktree em `~/Projects/dotfiles-reproducible`, branch local `feat/reproducible-environment-wt`, publicada como `feat/reproducible-environment` | a branch homônima está em checkout no `~/.dotfiles` ativo; criar outro worktree nela exigiria `--force` |
| D2 | Pacman: `sudo pacman -S --needed -- …` sem `-y`; `--sync-upgrade` usa `-Syu --needed` | nunca `-Sy` + instalação seletiva (atualização parcial). Recomenda-se `pacman -Syu` antes |
| D3 | Homebrew: `brew bundle install --no-upgrade --file=…` | `brew bundle` faz upgrade por padrão; nunca cleanup |
| D4 | AUR e repositórios de terceiros apenas como passos manuais | PKGBUILD/chaves exigem revisão humana |
| D5 | `nodejs` + `npm` do sistema no Arch; `nvm` movido para `extras` | `.zshrc` não inicializa nvm; pyright depende de nodejs |
| D6 | `xss-lock`, `imagemagick`, `psmisc` explícitos em `desktop`; `i3lock-color` explícito em `aur` (D26) | usados diretamente pelo i3; `xss-lock` estava ausente no host no levantamento e foi instalado depois (`0.4.0-1`) |
| D7 | Casks fora do `homebrew/cask` (AeroSpace via tap oficial `nikitabobko/tap`; VoiceStudio, Rex sem cask verificado) | não inventar identificadores; VoiceStudio/Rex ficam manuais |
| D8 | Instalador com caminho destrutivo bloqueado até validação em VM; liberado em `5573e55` | sem VM x86_64 descartável disponível na etapa inicial; liberado após as VMs `ARCHLAB001`–`003` e os oito critérios de `docs/install-arch.md` |
| D9 | `base.sh` permanece no repositório nesta PR, ignorado pelo Stow; retirada em PR separada após rotação | contém 1 linha com padrão de senha (conteúdo não exibido); remover o arquivo não remove do histórico, a ação real é rotação |
| D10 | Testes em Bash puro com mocks no `PATH` | ShellCheck/bats ausentes no host; não instalar ferramentas sem autorização |
| D11 | `iwd` em `install-base.txt` (não em `system.txt`) | instalação nova precisa de Wi-Fi no primeiro boot; no host existente já está instalado |
| D12 | Instalador: ESP de 1 GiB em `/boot`, raiz ext4 única, sem swap em disco | layout simples e verificável; zram fica no perfil `system`; `/home` separado pode ser adicionado após validação em VM |
| D13 | Harness de testes recusa qualquer caminho fora de `$TMPDIR/dotfiles-test.XXXXXX`, recusa rodar como root e valida caminhos canônicos (sem `.`/`..`, sem symlink no caminho, ancestral existente resolvido dentro da sandbox) em toda escrita/remoção (`t_within_sandbox`, `t_rm`) | regressão: um `TMPDIR` obsoleto gerou caminho de sandbox vazio durante o desenvolvimento; todas as escritas foram negadas por permissão e nada mudou, mas a classe de erro foi eliminada. Endurecido após a auditoria do PR #1 |
| D14 | Stow isolado: `HOME=/dev/null`, diretório `/`, ambiente Perl/Stow limpo, allowlist do `.stowrc` do repositório, plano só `LINK`/`MKDIR` | auditoria H03: `--adopt` em `~/.stowrc` é aplicado pelo Stow e moveria arquivos do usuário para dentro do repositório (reproduzido com Stow 2.4.1 em HOME temporário) |
| D15 | Consultas de segurança falham fechado: `pacman -T` (0 = nada falta, 127 = lista, outro = erro), `lsblk`, `findmnt`, `/proc/swaps`, mídia de boot, `/mnt` | auditoria H01/H02/H04: ausência de informação nunca é interpretada como ausência de risco |
| D16 | Rede do instalador: Ethernet e Wi-Fi com `RequiredForOnline=routable` e drop-in `systemd-networkd-wait-online --any`; `--ethernet-optional` removido | auditoria M04: com `RequiredForOnline=no` em todos os links o wait-online não tem link para esperar e expira; `--any` atende máquinas só cabeadas, só Wi-Fi e mistas |
| D17 | Bootstrap sai com 1 quando o doctor final reporta FAIL; `--sync-upgrade` sempre executa `pacman -Syu` (com `--needed -- pacotes` se faltar algo) | auditoria M01/M02 |
| D18 | CI no GitHub Actions: Arch (contêiner, usuário sem privilégios), macOS com `/bin/bash` 3.2 e ShellCheck; ações fixadas por SHA, `permissions: contents: read`, sem segredos | auditoria: cobrir o que não pode ser executado neste host. Aprovado em `eb27391` (`docs/validation.md`) |
| D19 | Vim inicia sem vim-plug e sem plugins: `plugins.vim` só declara a lista se `plug.vim` estiver no `runtimepath`; `HasPlugin()` (vim-plug presente e `~/.vim/plugged/<nome>` instalado) protege mapeamentos, `omnifunc` e o `.vimrc` legado; nada é baixado | V01 (validação em VM): E117/E492 sem vim-plug, embora o doctor o trate como WARN. Mapeamentos de plugin ausente também substituíam `K` e `gd` nativos por comandos inexistentes |
| D20 | Instalador compara cada nó do disco com montagens, raiz e mídia de boot pelo nome do kernel, pelo alias `/dev` resolvido e pelo `MAJ:MIN`; alias irresolúvel ou `MAJ:MIN` inválido recusa | a comparação textual não reconhecia partições montadas por alias (`/dev/root`, `/dev/disk/by-*`); `MAJ:MIN` do `findmnt` é anônimo em btrfs/overlay, por isso o nome resolvido continua necessário |
| D21 | Só arquivos no índice Git (`git ls-files`) são vinculados; tracking indeterminável (sem `git`, sem `.git`, checkout aninhado) recusa; `GIT_DIR`/`GIT_WORK_TREE` do ambiente ignorados | o Stow vincularia arquivos locais ignorados pelo `.gitignore` (`.env`, `.netrc`, `.config/<app>`, `.vim/plugged`…), reproduzido com Stow real em cópia temporária |
| D23 | Nomes com caractere de controle ou ` => ` no repositório recusam o Stow antes de executá-lo; parser do plano estrito (um ` => ` por `LINK`, origem terminando em `/<alvo>`); verificação de rastreamento exata por arquivo | terceira auditoria: `.zshrc => x` não rastreado era planejado como `.zshrc` e vinculado; um nome com quebra de linha forjava uma linha `MKDIR:` (reproduzido com Stow real). `git ls-files` cita nomes com `"`/`\`/controle, tornando a comparação ambígua |
| D24 | Alias de dispositivo só é aceito se terminar num dispositivo de bloco existente sob `/dev` | terceira auditoria: alias quebrado era tratado como dispositivo distinto (plano válido com montagem btrfs por alias quebrado, swap, mídia de boot e `--disk`) |
| D25 | *(substituída pela D26)* Bloqueio de tela: inatividade por `xss-lock --ignore-sleep -- betterlockscreen -l dim`; suspensão só por `betterlockscreen@<usuário>.service`; manual por `$mod+Shift+comma` com o mesmo efeito | o comando anterior (`--transfer-sleep-lock -- i3lock --nofork`) usava um `i3lock` sem a tela personalizada e, com o serviço de suspensão habilitado, iniciaria dois bloqueadores a cada suspensão. Falhou no Arch físico: o serviço não tinha `XAUTHORITY` e falhava com `i3lock already running` ao suspender com a tela bloqueada |
| D26 | Bloqueio de tela centralizado no `xss-lock`: `.config/i3/lockscreen.sh start` valida a sessão logind de `XDG_SESSION_ID`, toma uma trava `flock` por sessão e supervisiona `xss-lock --session <id> --transfer-sleep-lock -- lockscreen.sh locker` (reinício limitado a 3; novo bloqueio quando `LockedHint` não é `no`, pedido só com o inibidor do novo `xss-lock` e registrado só com o *grab* confirmado; saída silenciosa só em logout comprovado pelo logind e em `stop`, que distingue erro de consulta de ausência); o `locker` faz `exec i3lock … --nofork` com a aparência de `betterlockscreen -l dim` e fundo preto se a imagem for inválida, sem consultar processos; o atalho manual usa `loginctl lock-session <id>` e confirma o *grab* pelo filho `raise_loop` do `i3lock`; `check` (operacional: supervisor, `xss-lock` e inibidor do PID) e `preflight` (pré-instalação) separados; o betterlockscreen fica só com imagens e papel de parede; o serviço `betterlockscreen@` é desabilitado manualmente depois da validação | arquitetura validada presencialmente pelo usuário (comando equivalente, 15/12/2026); `--session` explícito porque o `xss-lock` 0.4.0 aborta (`assert`) quando a sessão não se resolve; `exec` preserva o PID acompanhado pelo `xss-lock` e o descritor `XSS_SLEEP_LOCK_FD`; supervisor, trava, confirmação e diagnósticos respondem às auditorias de `ab10ec0` (H01 a M03) e `12525bd` (H04, M04, M05). Política, sinais, falhas, corridas, validação pelo worktree, migração e rollback em `docs/lockscreen.md` |
| D22 | Filtro `pull_request` do CI inclui `docs/**`, `.*` e `.*/**`; job Arch exige os testes do Vim (`DOTFILES_TEST_REQUIRE_VIM=1`) | alterações em dotfiles (`.vim/`, `.zshrc`, `.gitignore`…) não disparavam a suíte |

## 11. Critérios de aceitação

Ver matriz em `docs/bootstrap.md#matriz-de-validação`. Resumo: `bash -n` em todos os scripts; validador de manifestos limpo; doctor sem escrita (snapshot + chamadas proibidas registradas pelos mocks); bootstrap dry-run sem efeito; Stow em HOME temporário nos dois perfis, com conflitos e idempotência; instalador recusa todos os cenários negativos e nunca chama operações destrutivas; `git diff --check` limpo; `main` intacta. Liberação do caminho destrutivo do instalador: critérios e estado em `docs/install-arch.md#liberar-o-apply`; registro das validações em `docs/validation.md`.
