# Próximas PRs

Pendências registradas no encerramento da PR #2 (16/12/2026). Cada PR parte da `main` em um worktree isolado, com branch própria. Nenhum item altera serviços, temporizadores ou configurações do sistema automaticamente: o que for do sistema continua manual e documentado. Estado das validações: `docs/validation.md#pendências-consolidadas`.

## Concluídas

| PR | Escopo | Merge |
|---|---|---|
| #1 | ambiente reproduzível Arch + macOS (doctor, bootstrap, instalador) | `1c74dbd` |
| #2 | bloqueio de tela centralizado no `xss-lock` (D26, `docs/lockscreen.md`) | `efef071`; migração concluída em 16/12/2026 |

## PR #3 — Ambiente gráfico

- Auditar e versionar a configuração do `picom` (hoje manual; a `opacity-rule` foi corrigida à mão, ver `docs/validation.md`, rodada 9).
- Auditar e versionar a configuração do `dunst`.
- Integração entre i3, `picom`, `dunst` e o bloqueio de tela (por exemplo, notificações sobre a tela bloqueada, `docs/lockscreen.md#riscos-residuais`).
- Mensagem do supervisor sobreposta à interface do Ly no logout. Hipótese: o stderr do supervisor vai para um destino inadequado no fim da sessão. **Investigar a causa antes de alterar** o script ou a linha `exec` do i3.
- Revisar as configurações do Xorg e do DPMS, **sem alterar os temporizadores automaticamente** (hoje 600 s para o protetor de tela e o DPMS).
- Causa do problema visual ao despertar o monitor, ainda não isolada (`docs/lockscreen.md#riscos-residuais`).

## PR #4 — Gerenciamento de pacotes

`pacman.conf`, `reflector.conf`, `mirrorlist`, timers e cache.

## PR #5 — Configurações do sistema

systemd e seus overrides, Ly, `systemd-networkd`, `iwd` e `systemd-resolved`, entre outros. Inclui os overrides manuais já existentes no Arch físico (por exemplo, o `--any` do `systemd-networkd-wait-online`, `docs/recovery.md`).

## PR #6 — Segurança e manutenção

Escopo a detalhar.

## Melhoria transversal: CI condicional

Hoje o filtro de caminhos do `.github/workflows/tests.yml` decide só se o workflow inteiro roda (`pull_request.paths`, conferido por `tests/test_static.sh`); quando roda, os três jobs rodam. Avaliar a execução condicional **por job** conforme os arquivos modificados (por exemplo, dispensar o job do macOS numa PR só de i3), **preservando os testes multiplataforma** para os componentes compartilhados (`scripts/`, `scripts/lib/`, manifestos, `tests/`, dotfiles comuns aos dois sistemas). Ainda não decidido; uma mudança no workflow exige ajustar `tests/test_static.sh`.
