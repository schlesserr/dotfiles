# Próximas PRs

Pendências registradas no encerramento da PR #2 (16/12/2026). Cada PR parte da `main` em um worktree isolado, com branch própria. Nenhum item altera serviços, temporizadores ou configurações do sistema automaticamente: o que for do sistema continua manual e documentado. Estado das validações: `docs/validation.md#pendências-consolidadas`.

**Numeração indicativa.** Os números abaixo são uma previsão, não o número que o GitHub vai atribuir. A própria PR deste encerramento documental (branch `docs/pr2-closeout`) pode ocupar o número #3, e as etapas seguintes recebem o número disponível quando forem abertas. Registros anteriores que citam "PR #3" para `picom`, `dunst` ou o logout no Ly referem-se à etapa do ambiente gráfico.

## Concluídas

| PR | Escopo | Merge |
|---|---|---|
| #1 | ambiente reproduzível Arch + macOS (doctor, bootstrap, instalador) | `1c74dbd` |
| #2 | bloqueio de tela centralizado no `xss-lock` (D26, `docs/lockscreen.md`) | `efef071`; migração concluída em 16/12/2026 |

## Ambiente gráfico (indicada como PR #3)

- Auditar e versionar a configuração do `picom` (hoje manual; a `opacity-rule` foi corrigida à mão, ver `docs/validation.md`, rodada 9).
- Auditar e versionar a configuração do `dunst`.
- Integração entre i3, `picom`, `dunst` e o bloqueio de tela (por exemplo, notificações sobre a tela bloqueada, `docs/lockscreen.md#riscos-residuais`).
- Mensagem do supervisor sobreposta à interface do Ly no logout. Hipótese: o stderr do supervisor vai para um destino inadequado no fim da sessão. **Investigar a causa antes de alterar** o script ou a linha `exec` do i3.
- Revisar as configurações do Xorg e do DPMS, **sem alterar os temporizadores automaticamente** (hoje 600 s para o protetor de tela e o DPMS).
- Causa do problema visual ao despertar o monitor, ainda não isolada (`docs/lockscreen.md#riscos-residuais`).
- Avaliar a eliminação completa da dependência do Betterlockscreen. Desde a D26 ele só gera o cache da imagem de bloqueio (`betterlockscreen -u`) e aplica o papel de parede (`betterlockscreen -w dim`); o tema do `i3lock` já está no `lockscreen.sh`.
  - Avaliar `feh` ou `xwallpaper` para aplicar o papel de parede, e ImageMagick para gerar o cache da imagem de bloqueio.
  - Critérios: simplicidade, segurança e reprodutibilidade.
  - Manter o Betterlockscreen instalado e nos manifestos (`packages/arch/aur.txt`) até que **todas** as suas responsabilidades tenham sido substituídas e validadas presencialmente.

## Gerenciamento de pacotes (indicada como PR #4)

`pacman.conf`, `reflector.conf`, `mirrorlist`, timers e cache.

## Configurações do sistema (indicada como PR #5)

systemd e seus overrides, Ly, `systemd-networkd`, `iwd` e `systemd-resolved`, entre outros. Inclui os overrides manuais já existentes no Arch físico (por exemplo, o `--any` do `systemd-networkd-wait-online`, `docs/recovery.md`).

## Segurança e manutenção (indicada como PR #6)

Escopo a detalhar.

## Melhoria transversal: CI condicional

Hoje o filtro de caminhos do `.github/workflows/tests.yml` decide só se o workflow inteiro roda (`pull_request.paths`, conferido por `tests/test_static.sh`); quando roda, os três jobs rodam. Avaliar a execução condicional **por job** conforme os arquivos modificados (por exemplo, dispensar o job do macOS numa PR só de i3), **preservando os testes multiplataforma** para os componentes compartilhados (`scripts/`, `scripts/lib/`, manifestos, `tests/`, dotfiles comuns aos dois sistemas). Ainda não decidido; uma mudança no workflow exige ajustar `tests/test_static.sh`.
