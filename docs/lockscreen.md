# Política de bloqueio de tela (Arch, i3)

Escopo: sessão X com i3 no Arch. O macOS não é afetado.

Versões conferidas no Arch físico em 14/12/2026: `xss-lock 0.4.0-1`, `betterlockscreen 4.4.0-1`, `i3lock-color 2.13.c.5-3` (fornece `/usr/bin/i3lock`), `i3-wm 4.25.1-1`. O comportamento descrito abaixo vem do manual instalado do `xss-lock`, do script `/usr/bin/betterlockscreen` 4.4.0 e da unidade `betterlockscreen@.service` instalada.

## Quem bloqueia, e quando

| Gatilho | Quem inicia | Comando | Imagem (cache do betterlockscreen) |
|---|---|---|---|
| Inatividade: o protetor de tela do X ativa (timeout 600 s) | `xss-lock`, iniciado pelo i3 | `betterlockscreen -l dim` | `lock_dim.png` |
| `loginctl lock-session` | `xss-lock` | `betterlockscreen -l dim` | `lock_dim.png` |
| Manual: `$mod+Shift+comma` | i3 | `betterlockscreen -l dim` | `lock_dim.png` |
| Suspensão (`systemctl suspend`, `$mod+Shift+period`, ou suspensão pelo logind) | `betterlockscreen@<usuário>.service` (`Before=sleep.target`, habilitado) | `betterlockscreen --lock` | `lock_resize.png` (sem efeito) |

A tela personalizada é a mesma no bloqueio manual e no por inatividade: o efeito `dim` mais as opções de `~/.config/betterlockscreen/betterlockscreenrc`, que não é versionado. O serviço de suspensão é do pacote e usa `--lock` sem efeito, por isso mostra a imagem sem `dim`. Isso já era assim e esta configuração não altera o serviço.

## Linha do i3

```
exec --no-startup-id xss-lock --ignore-sleep -- betterlockscreen -l dim
```

- **Sem `--transfer-sleep-lock`, com `--ignore-sleep`:** o `xss-lock` não bloqueia antes de suspender. Quem bloqueia é o serviço `betterlockscreen@<usuário>`. O comando anterior (`--transfer-sleep-lock -- i3lock --nofork`) também bloqueava na suspensão. Com o serviço habilitado, isso iniciaria dois bloqueadores a cada suspensão, e o do `xss-lock` era um `i3lock` sem a tela personalizada.
- **Sem notificador (`-n`):** o `xss-lock` inicia o bloqueador assim que o protetor de tela ativa. O `cycle` do protetor de tela só importa quando há notificador.
- **`exec`, não `exec_always`:** a linha só roda quando o i3 inicia. `reload` e `restart` do i3 não a executam de novo. A mudança vale a partir do próximo login.

## Temporizadores

Os valores atuais são os padrões do servidor X. Nada no repositório os define, e não há `xset` nos dotfiles. Valores conferidos com `xset q` no Arch físico:

| Temporizador | Valor |
|---|---|
| Protetor de tela do X (`timeout` / `cycle`) | 600 s / 600 s |
| DPMS (`Standby` / `Suspend` / `Off`) | 600 s / 600 s / 600 s |

O bloqueio automático acontece aos 10 minutos de inatividade, no mesmo momento em que o DPMS desliga o monitor.

Enquanto a tela está bloqueada, o próprio betterlockscreen muda o DPMS:

- antes de bloquear (`prelock`), roda `xset dpms <lock_timeout>`, com `lock_timeout=300` no `betterlockscreenrc`;
- depois do desbloqueio (`postlock`), restaura o valor lido antes de bloquear (600).

Esse comportamento já existia no bloqueio manual. Esta mudança não altera nenhum temporizador.

## Processo bloqueador

- **O bloqueador não se separa do terminal:** `betterlockscreen -l` (sem `--suspend`) executa o `i3lock` em primeiro plano, com `lockargs=(-n)`, o mesmo que `--nofork`. O script só termina depois do desbloqueio. É o que o `xss-lock` exige ("the command should not fork"): ele espera o bloqueador terminar e não inicia outro enquanto o primeiro existe.
- **Recusa de bloqueio duplicado:** antes de bloquear, o `betterlockscreen` procura um processo `i3lock` do usuário (`pgrep -u "$USER" i3lock`). Se encontrar, imprime `i3lock already running` e sai com código 1, sem tocar no DPMS.

### Concorrência

| Situação | Resultado |
|---|---|
| Bloqueio manual e depois 10 min de inatividade | o `xss-lock` inicia `betterlockscreen`, que encontra o `i3lock` e sai (1); continua um único bloqueio |
| Bloqueio por inatividade e depois suspensão | o serviço inicia `betterlockscreen --lock`, que encontra o `i3lock` e sai (1). A tela continua bloqueada e a suspensão segue (`sleep.target` só *quer* o serviço). O serviço fica em estado `failed` até a próxima suspensão (aparece em `systemctl --failed`) |
| Suspensão e, depois de retomar, 10 min sem desbloquear | o `xss-lock` inicia `betterlockscreen`, que sai (1) |
| Suspensão com a tela desbloqueada | só o serviço bloqueia (o `xss-lock` ignora a suspensão) |
| Dois disparos no mesmo instante | a verificação com `pgrep` não é atômica. O segundo `i3lock` não consegue capturar o teclado e termina com erro, e a tela continua bloqueada pelo primeiro. É improvável, e nesse caso o `postlock` do segundo restaura o DPMS antes da hora |

Todas as linhas da tabela são análise do código instalado. Nenhuma foi observada no Arch físico; os passos manuais abaixo cobrem as quatro primeiras.

### Interrupção pelo xss-lock

O `xss-lock` mata o bloqueador quando a desativação do protetor de tela é forçada ou quando o desbloqueio da sessão é forçado. A desativação forçada vem, por exemplo, de `xset s reset` ou do `xdg-screensaver reset` de um player de vídeo; o desbloqueio forçado vem de `loginctl unlock-session`.

Ele mata o script `betterlockscreen`, não o `i3lock` filho. Pela análise do código:

- a tela continua bloqueada, o que é o lado seguro;
- o `postlock` não roda, então o DPMS fica em 300 s até o próximo desbloqueio normal;
- se o dunst estiver em execução, ele fica pausado. Hoje ele não está rodando no host.

## Validação

**Automatizada:** `tests/test_lockscreen.sh` verifica:
- que há uma única linha `xss-lock` no i3, com `--ignore-sleep`, sem transferência do bloqueio de suspensão e chamando `betterlockscreen -l dim`;
- que o i3 não chama o `i3lock` diretamente;
- que o atalho manual foi preservado, com o mesmo efeito;
- que nenhum `xset` define temporizadores no repositório;
- que `i3 -C` aceita a configuração, quando o i3 está instalado; senão o teste é pulado (o contêiner do CI não tem i3);
- que `i3 -C` rejeita uma diretiva inválida. Esse teste de sanidade prova que a verificação detecta erro. O `i3 -C` valida as diretivas, não o conteúdo dos comandos `exec`/`bindsym`.

**Manual, pendente:** depois do merge e de um novo login no i3. Não é feito pela suíte.

1. `pgrep -a xss-lock` mostra `xss-lock --ignore-sleep -- betterlockscreen -l dim`.
2. Ficar 10 min sem usar: a tela bloqueia com a imagem `dim`; desbloquear; `xset q` volta a mostrar DPMS 600.
3. `$mod+Shift+comma` bloqueia como antes.
4. Suspender com a tela desbloqueada: um único `i3lock` (`pgrep -a i3lock`) após retomar.
5. Bloquear por inatividade e depois suspender: a tela continua bloqueada. Confira `systemctl --failed`: se aparecer `betterlockscreen@<usuário>.service`, é o caso descrito em Concorrência.

## Fora do escopo

Esta configuração não mexe em:
- temporizadores do X e do DPMS;
- serviço `betterlockscreen@.service`;
- `betterlockscreenrc`;
- instalador Arch.

Para a imagem da suspensão ficar igual à das outras, seria preciso um drop-in local no serviço com `-l dim`. Fazer isso é decisão do usuário, fora do repositório.
