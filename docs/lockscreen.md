# Política de bloqueio de tela (Arch, i3)

Escopo: sessão X com i3 no Arch. O macOS não é afetado. Decisão: D26 em `docs/ARCHITECTURE.md`, que substitui a D25. Os achados das auditorias independentes dos commits `ab10ec0` (H01 a H03, M01 a M03) e `12525bd` (H04, M04, M05) estão tratados nas seções indicadas em [Auditorias](#auditorias). A quarta auditoria e a validação presencial pelo worktree aprovaram o commit `5214332` em 16/12/2026 ([Validação](#validação)). A PR #2 foi integrada à `main` pelo merge `efef071`; a migração no Arch físico foi concluída e aprovada presencialmente no mesmo dia ([Registro da migração](#registro-da-migração-16122026)).

Versões conferidas no Arch físico em 15/12/2026: `xss-lock 0.4.0-1` (fork `wavexx/xss-lock`), `i3lock-color 2.13.c.5-3` (fornece `/usr/bin/i3lock`), `betterlockscreen 4.4.0-1`, `i3-wm 4.25.1-1`, `systemd 262`. O script usa também `flock` e `logger` (`util-linux`) e `busctl` (`systemd`), todos do grupo `base`.

Fontes do comportamento descrito abaixo:
- código do `xss-lock` 0.4.0 (`src/xss-lock.c`, tag `v0.4.0` de `wavexx/xss-lock`, a URL do pacote instalado);
- código do `i3lock-color` 2.13.c.5 (`i3lock.c` e `xcb.c`);
- script `/usr/bin/betterlockscreen` 4.4.0 instalado;
- testes presenciais do usuário (seção [Validação](#validação)).

Onde o manual do `xss-lock` diverge do código 0.4.0, vale o código. A divergência está indicada em cada caso.

## Arquitetura

Um único `xss-lock` por sessão, associado explicitamente à sessão logind e supervisionado por `lockscreen.sh start`, inicia o bloqueador em **todos** os eventos. Nada mais bloqueia a tela, exceto a contingência do bloqueio manual quando nenhum `xss-lock` serve a sessão.

| Gatilho | Caminho | Resultado |
|---|---|---|
| Inatividade: o protetor de tela do X ativa (600 s) | X → `xss-lock` | `lockscreen.sh locker` → `exec i3lock` |
| `xset s activate` | X (ativação forçada) → `xss-lock` | idem |
| `loginctl lock-session` | logind `Lock` → `xss-lock` | idem |
| Manual: `$mod+Shift+comma` | `lockscreen.sh lock` → `loginctl lock-session <id>` → `xss-lock`; depois confirma o *grab* | idem |
| Suspensão (`systemctl suspend`, `$mod+Shift+period`, logind) | logind `PrepareForSleep` → `xss-lock --transfer-sleep-lock` | idem, com o *delay lock* do logind entregue ao `i3lock` |

O `betterlockscreen` continua a gerar as imagens (`betterlockscreen -u <imagem>`) e a definir o papel de parede (`exec --no-startup-id betterlockscreen -w dim` no i3). Ele não bloqueia mais a tela.

O serviço `betterlockscreen@<usuário>.service` sai da arquitetura. Ele deve ser desabilitado **somente depois** da validação presencial (ver [Migração](#migração)). No Arch físico, isso foi feito em 16/12/2026: `systemctl is-enabled` mostra `disabled` depois do reboot. A unidade e o override local continuam em disco, sem efeito.

### Linhas do i3

```
exec --no-startup-id ~/.config/i3/lockscreen.sh start || i3-nagbar -t error -m 'Screen lock is NOT active: xss-lock did not start or stopped. Run ~/.config/i3/lockscreen.sh check'
bindsym $mod+Shift+comma exec --no-startup-id ~/.config/i3/lockscreen.sh lock
```

- **`exec`, não `exec_always`:** roda uma vez por sessão. `reload` e `restart` do i3 não iniciam um segundo supervisor, e o supervisor sobrevive a `restart` porque o i3 o desacopla com fork duplo e `setsid`.
- **Nagbar:** o `sh` do i3 espera o supervisor, que dura a sessão inteira. A barra de erro aparece quando `start` recusa (sessão inválida, ferramenta ausente, outro supervisor ou outro `xss-lock` para a sessão), quando `~/.config/i3/lockscreen.sh` não existe e quando o supervisor desiste depois de 3 reinícios ([Supervisão](#supervisão-h03)). Não aparece no logout nem depois de `lockscreen.sh stop`, que terminam com 0.
- Nenhum `;` ou `,` nas linhas: o i3 os trataria como separadores de comando.

### `.config/i3/lockscreen.sh`

Versionado, vinculado pelo Stow em `~/.config/i3/lockscreen.sh`. Subcomandos:

| Subcomando | Quem chama | O que faz |
|---|---|---|
| `start` | i3, no login | valida a sessão, toma a trava da sessão e supervisiona `xss-lock --verbose --session <id> --transfer-sleep-lock -- <script> locker` |
| `stop` | usuário | encerra de propósito o supervisor da sessão e o seu `xss-lock`; sai 0 só quando vê a trava da sessão livre. Ausência de supervisor e erro ao consultar a trava são mensagens distintas, ambas com saída 1 ([M05](#parada-pedida-m05)) |
| `locker` | `xss-lock` | faz `exec i3lock <aparência do betterlockscreen> --nofork` |
| `lock` | atalho manual | `loginctl lock-session <id>` quando exatamente um `xss-lock` serve a sessão, e confirma o *grab* do bloqueador; senão bloqueia diretamente e confere a saída do `i3lock` |
| `check` | usuário | verificação **operacional**: sai 0 só se a sessão está protegida agora (supervisor, um `xss-lock` filho dele servindo a sessão, inibidor `sleep`/`delay` desse processo, aparência completa). Não bloqueia, não inicia nada |
| `preflight` | usuário | diagnóstico **pré-instalação**: sessão, ferramentas, variante do `i3lock`, imagem e o comando completo. Não exige nem comprova um `xss-lock` em execução |

O caminho do script passado ao `xss-lock` é o caminho absoluto com que ele foi chamado (`/home/<usuário>/.config/i3/lockscreen.sh`, o link do Stow, ou o caminho no worktree durante a [validação antes do merge](#validação-presencial-pelo-worktree-antes-do-merge-m03)). Ele não é resolvido até o checkout, então continua válido se o checkout mudar de lugar e o Stow refizer o link.

## Sessão: identificação dinâmica e validada

Nada fica fixo: nem `c1`, nem UID, nem `DISPLAY`. O id vem de `XDG_SESSION_ID`. Esse valor é definido pelo `pam_systemd` na sessão aberta pelo display manager (ly) e herdado pelo i3. Conferido no Arch físico em 15/12/2026: o ambiente do processo `i3` contém `XDG_SESSION_ID=c1`, `DISPLAY=:0`, `XDG_SESSION_TYPE=x11`, e o processo está em `session-c1.scope`.

`start`, `stop`, `lock`, `check` e `preflight` aceitam o id só quando:

| Verificação | Motivo |
|---|---|
| `XDG_SESSION_ID` definido e só com `[A-Za-z0-9]` | ids do logind (`c1`, `18`); um valor malformado nunca chega ao `loginctl` |
| `DISPLAY` definido | o `xss-lock` se conecta ao X por ele |
| `loginctl show-session <id>` responde, com `Id` igual ao pedido | a sessão existe |
| `User` = UID do processo | não é sessão de outro usuário |
| `Type=x11` | não é tty, Wayland nem ssh (a sessão `18` do host é `tty`/`sshd`) |
| `Class=user` | não é greeter nem a sessão do gerenciador |
| `Remote=no` | sessão local |
| `State` `active` ou `online` | não é uma sessão encerrando (`closing`) |
| `Display` do logind igual a `DISPLAY`, quando o logind o conhece | o ly não registra o display (`Display=` vazio no host), então a comparação só vale quando ele existe |

**Por que `--session` explícito e validado.** Sem `--session`, o `xss-lock` procura a sessão pelo próprio PID (`GetSessionByPID`). A busca falha quando o processo não está no escopo da sessão: um `xss-lock` iniciado num terminal do Ghostty fica em `user@1000.service/app.slice` (conferido no host). No 0.4.0, `logind_session_set_idle_hint` e `logind_session_set_locked_hint` fazem `assert(logind_session)`, e o binário do Arch mantém os asserts (`__assert_fail` importado). Uma sessão que não se resolve derruba o `xss-lock` no primeiro evento de bloqueio. Por isso o script recusa em vez de tentar, e a recusa aparece no nagbar.

### Um supervisor por sessão (M01)

`start` abre `$XDG_RUNTIME_DIR/lockscreen-session-<id>.lock` e toma um `flock -n` exclusivo no descritor 9, que fica com o supervisor até ele terminar. O kernel libera a trava se o supervisor morrer, mesmo por SIGKILL. De dois `start` simultâneos para a mesma sessão, só um obtém a trava; o outro sai com 1 (nagbar). Com a trava tomada, o supervisor grava seu PID no arquivo, que `check` e `stop` leem.

- **Atômico e por sessão:** a decisão é do `flock`, não de uma busca de processos. Duas sessões gráficas do mesmo usuário têm travas e supervisores independentes.
- **`XDG_RUNTIME_DIR`** precisa ser um diretório do próprio usuário e não um link (`/run/user/<uid>`, modo 700, criado pelo logind). Caso contrário `start` recusa.
- **O descritor da trava não chega ao `xss-lock`** (`9>&-` na linha que o inicia), portanto nem ao bloqueador. O `XSS_SLEEP_LOCK_FD` é outro descriptor, alocado pelo próprio `xss-lock`; os dois nunca se cruzam.
- **`xss-lock` de fora do script:** depois de obter a trava, `start` ainda recusa se um `xss-lock` do usuário serve a sessão (`--session <id>` ou `--session=<id>`) ou não diz qual sessão serve (sem `--session`: pode ser esta). Um `xss-lock` com `--session` de outra sessão não bloqueia. Essa verificação usa `pgrep` e não é atômica, mas só cobre processos iniciados fora desta configuração (por exemplo, o `xss-lock` temporário de teste); entre supervisores, a trava decide.

## Supervisão (H03)

O `xss-lock` 0.4.0 sai com **0** em SIGTERM, SIGINT e SIGHUP (e antes mata o bloqueador), com **1** quando a conexão com o X cai (logout) e com status de sinal quando é morto (SIGKILL, falha de asserção). O status sozinho não distingue um encerramento inesperado de um logout, então o supervisor decide pelo estado da sessão:

| Situação | Como é reconhecida | O que o supervisor faz |
|---|---|---|
| Logout (fim do X, sessão encerrando) | depois que o `xss-lock` sai, espera 2 s e o logind **comprova** o fim: `State=closing`, ou uma lista de sessões obtida com sucesso não contém o id ([M04](#logout-comprovado-m04)) | sai com 0, em silêncio |
| O logind não responde ou não consegue ler a sessão | `show-session` falha e `list-sessions` falha ou ainda lista o id | registra "logind cannot tell … not taken for a logout" e trata como encerramento inesperado (conta no limite de 3) |
| Encerramento pedido: `lockscreen.sh stop`, `loginctl terminate-session`, SIGTERM/SIGINT/SIGHUP ao supervisor | o *trap* do supervisor | envia SIGTERM ao `xss-lock` (nenhum fica sem supervisão), espera e sai com 0 |
| `xss-lock` encerrado inesperadamente (sinal, crash, `pkill`) com a sessão ativa | a sessão continua válida | registra no journal e reinicia o `xss-lock`, no máximo **3 vezes por sessão** |
| 4º encerramento inesperado | contador | registra "giving up", sai com 1: o i3 mostra o nagbar |
| O `xss-lock` encerrado podia estar com a tela bloqueada | `LockedHint` diferente de `no` (`yes`, ou desconhecido porque o logind não respondeu) | depois de reiniciar, pede novo bloqueio e registra só o que a confirmação comprova ([H04](#novo-bloqueio-depois-do-reinício-h04)) |

- **Sem reinício infinito:** o limite é fixo (3). Um `xss-lock` que falha logo ao iniciar (X ausente, outro protetor de tela registrado) esgota o limite em segundos e o nagbar aparece.
- **Registro:** cada reinício, a desistência e o novo bloqueio vão para o journal (`journalctl -t lockscreen`) e para o stderr do i3. Um reinício bem-sucedido não abre nagbar: a sessão volta a estar protegida em cerca de 2 s.
- **Novo bloqueio depois de reiniciar:** ver [H04](#novo-bloqueio-depois-do-reinício-h04).
- **Por que reiniciar em vez de só avisar:** o encerramento por sinal desbloqueia a tela (o `xss-lock` mata o bloqueador) e deixa a sessão sem bloqueio automático. Reiniciar e bloquear de novo fecha os dois efeitos; o limite evita lutar contra um encerramento deliberado. Para desligar de propósito, use `lockscreen.sh stop`, que nunca reinicia.

### Novo bloqueio depois do reinício (H04)

**O que o `LockedHint` prova depois que o `xss-lock` sai** (código do fork `wavexx`, `wavexx.c`):
- o `xss-lock` marca `yes` a cada evento de bloqueio (inatividade, `Lock`, `PrepareForSleep`) logo depois de pedir o início do bloqueador: antes de qualquer *grab*, mesmo quando o bloqueador já rodava e mesmo quando a criação do processo falhou;
- marca `no` só quando vê o bloqueador terminar. Ao sair por SIGTERM/SIGINT/SIGHUP ele manda SIGTERM ao bloqueador e encerra o laço sem esperar essa saída; num SIGKILL ou crash nem isso. Nos dois casos o `yes` fica;
- um `xss-lock` novo não zera o valor ao iniciar: um `yes` deixado por um anterior continua até o próximo bloqueador terminar.

Portanto `LockedHint=yes` depois da saída indica "havia um bloqueador iniciado (ou tentado) cujo fim o `xss-lock` não viu", não "a tela estava bloqueada". `no` indica que nenhum bloqueador dele estava em execução. O supervisor usa o valor só para decidir **tentar** de novo: bloqueia quando ele não é `no` (inclusive quando o logind não respondeu). O erro possível é bloquear uma tela que não estava bloqueada, o lado seguro; a mensagem diz "LockedHint yes: locking again" (ou "unknown"), nunca "estava bloqueada".

**Como o novo bloqueio é pedido e registrado:**

| Etapa | Resultado | Registro (journal `-t lockscreen`) |
|---|---|---|
| Espera o inibidor `sleep`/`delay` do novo `xss-lock` (até 5 s) | não apareceu (não pronto, ou logind sem resposta) | "shows no sleep delay lock within 5 s … screen NOT locked again"; **nenhum** `lock-session` é pedido |
| 1 s depois do inibidor, `loginctl lock-session` | falhou | "lock-session … failed after the restart: screen NOT locked again" |
| Confirmação pelo filho `raise_loop` do `i3lock` (a mesma do [bloqueio manual](#bloqueio-manual-e-confirmação-m02)) | *grab* confirmado | "screen locked again in session … (the locker grabbed the keyboard)" |
| | nenhum bloqueador em 3 s | "started no locker within 3 s: screen NOT locked again" |
| | o bloqueador saiu antes do *grab* | "screen NOT confirmed locked … (an i3lock left by the old xss-lock may still hold it)": depois de um SIGKILL, o `i3lock` antigo continua órfão com o *grab*, e o novo não consegue capturar; o script não tem como distinguir esse caso de uma falha |
| | sem confirmação em 15 s | "the screen may NOT be locked" |

O supervisor não bloqueia diretamente nem abre nagbar nesses casos: ele continua supervisionando o novo `xss-lock` (os próximos eventos de inatividade e suspensão funcionam), e quem volta à máquina vê a tela desbloqueada e o motivo no journal.

### Logout comprovado (M04)

Depois que o `xss-lock` sai, só um fim comprovado da sessão encerra o supervisor em silêncio:
- `loginctl show-session <id> -p State` responde `closing`; ou
- `show-session` falha **e** `loginctl list-sessions` responde com sucesso sem o id.

Qualquer outra resposta (`State` vazio, `list-sessions` com falha, id ainda listado mas ilegível) é "o logind não sabe dizer". O supervisor registra isso e trata como encerramento inesperado: reinicia dentro do limite de 3 e, se o logind continuar sem resposta, sai com 1 (nagbar, se ainda houver X). Antes, qualquer falha da validação completa da sessão era tomada por logout, inclusive uma falha temporária do D-Bus.

### Parada pedida (M05)

`stop` distingue os três resultados da consulta à trava da sessão (`flock -n` no descritor 8 e leitura do PID):

| Consulta | Antes do SIGTERM | Depois do SIGTERM |
|---|---|---|
| trava ocupada, PID legível | envia SIGTERM ao PID | continua esperando (até 5 s); depois, "still holds", saída 1 |
| trava livre | "no lockscreen.sh start supervises", saída 1 | "stopped", saída **0** |
| erro (diretório, `flock` ou PID inválido) | "cannot probe the session lock … nothing stopped", saída 1 | "stop NOT confirmed", saída 1 |

`check` mostra a mesma distinção ("cannot probe the session lock: supervisor unknown").

## Bloqueador

### Aparência

O `locker` reproduz `betterlockscreen -l dim`: as mesmas opções do `i3lock-color`, na mesma ordem, de `lock()` em `/usr/bin/betterlockscreen` 4.4.0. Os valores são os de `~/.config/betterlockscreen/betterlockscreenrc`, que não é versionado e ficam no script com os mesmos nomes do arquivo. Em 15/12/2026 o tema desse arquivo era idêntico aos padrões do betterlockscreen 4.4.0 (conferido com o comando abaixo). As únicas diferenças de grafia são `--image=` e `--nofork` no lugar de `-i` e `-n`.

Para conferir depois de mudar o `betterlockscreenrc` (saída vazia = igual aos padrões, logo igual ao script):

```bash
diff <(sed -n '/# default theme/,/bgcolor=/p' /usr/bin/betterlockscreen | sed 's/^ *//') \
     <(sed -n '/# default theme/,/bgcolor=/p' ~/.config/betterlockscreen/betterlockscreenrc)
grep -E '^(display_on|time_format|font)=' ~/.config/betterlockscreen/betterlockscreenrc
```

Se o tema mudar, atualize as variáveis no topo de `lockscreen.sh`. O script não lê o `betterlockscreenrc`: carregá-lo com `source` executaria código arbitrário dentro do bloqueador, entre a entrega do descritor de suspensão e o `exec`.

Imagem: `${XDG_CACHE_HOME:-$HOME/.cache}/betterlockscreen/current/lock_dim.png`, o mesmo caminho do betterlockscreen.

### Fundo preto (imagem ausente ou inválida)

A imagem só é passada quando é um arquivo regular, legível, não vazio e começa com a assinatura PNG. Só builtins do Bash são usados, sem processo extra. Caso contrário, o `i3lock` roda sem `--image`, com `--color 000000ff` (preto, o `bgcolor`), e o motivo vai para o stderr do `xss-lock`.

O `i3lock-color` já ignora um PNG corrompido (`load_image` retorna `NULL` e ele usa a cor), mas não estes casos, que o script barra antes:
- **diretório** no lugar da imagem: o i3lock entra em modo slideshow e sai com erro se não houver imagens. Seria bloqueio que não acontece;
- **FIFO**: o i3lock bloqueia no `open` antes de desenhar a tela.

### Processo, `--nofork` e `XSS_SLEEP_LOCK_FD`

- `locker` termina com `exec i3lock … --nofork`. O PID que o `xss-lock` acompanha é o próprio `i3lock`: o `xss-lock` espera por ele, envia SIGTERM a ele no desbloqueio forçado e não inicia outro enquanto ele existe (`start_child` retorna se `child->pid` está definido).
- Na suspensão, o `xss-lock` define `XSS_SLEEP_LOCK_FD` e deixa o descritor do *delay lock* aberto no filho. O script não lê, não fecha e não redireciona esse descritor, e não deixa nenhum processo em segundo plano que o herde. O `i3lock-color` o fecha no `MapNotify` da janela de bloqueio, e o filho `raise_loop` também o fecha. A suspensão só prossegue depois que a tela está desenhada.
- Antes do `exec`, apenas `i3lock --version` roda como processo curto e herda o descritor por alguns milissegundos. O logind espera no máximo `InhibitDelayMaxSec` (5 s por padrão).

### Sem verificação de processo (H01)

Até `ab10ec0`, o `locker` saía com 0 se encontrasse qualquer `i3lock` do usuário. Um processo não prova bloqueio: ele pode estar iniciando (ainda sem *grab*), terminando (logo após um desbloqueio), em outro display, ou prestes a falhar o *grab*. Nesses casos o `locker` relatava sucesso sem bloquear e, antes da suspensão, liberava o *delay lock* na hora.

Agora o `locker` sempre executa o próprio `i3lock`. Quem decide é o servidor X: o *grab* do teclado é exclusivo. Com dois bloqueadores no mesmo display, um captura o teclado e o outro não consegue, mostra "lock failed" por 1 s e sai com 1 (`i3lock.c`: até 1000 + 9000 tentativas de *grab*, 50 µs entre elas, alguns segundos no total). A tela continua bloqueada pelo primeiro. Antes da suspensão, o segundo segura o *delay lock* até sair, dentro do limite de 5 s do logind. Em outro display, cada um bloqueia o seu.

Dentro desta configuração não há segundo bloqueador: o `xss-lock` não inicia outro enquanto o seu existe, e o bloqueio manual só bloqueia diretamente quando nenhum `xss-lock` serve a sessão. O caso de dois só ocorre com uma fonte externa (o serviço antigo ainda habilitado, `betterlockscreen -l` manual).

### Variante do i3lock

O `locker` confere `i3lock --version`. O `i3lock-color` responde `version 2.13.c.5`; o i3lock original responde `version 2.15`. Se o binário não for o `i3lock-color`, as opções de tema seriam rejeitadas e o i3lock sairia **sem bloquear**. Nesse caso o script usa `i3lock [--image=…] --color=000000 --nofork`, que o i3lock original aceita. O i3lock original também trata `XSS_SLEEP_LOCK_FD`. Por isso `i3lock-color` passou a constar explicitamente em `packages/arch/aur.txt`.

### Diferenças em relação a `betterlockscreen -l`

O `locker` não executa `prelock`/`postlock` do betterlockscreen, porque `exec` não deixa código depois do `i3lock` e o requisito é não mexer em temporizadores:

| `betterlockscreen -l` | `lockscreen.sh locker` |
|---|---|
| `xset dpms 300` durante o bloqueio e restaura depois (`lock_timeout=300`) | DPMS inalterado: monitor desliga pelo valor do X (600 s) também com a tela bloqueada |
| pausa o `dunst` durante o bloqueio, se ele estiver rodando | não pausa (ver [Riscos residuais](#riscos-residuais)) |
| executa `custom-pre.sh` / `custom-post.sh` em `~/.config/betterlockscreen/` | não executa (não existem no host) |
| recusa com `i3lock already running` (saída 1) se existe qualquer `i3lock` | sempre executa o `i3lock`; o *grab* exclusivo do X decide (H01) |

## Bloqueio manual e confirmação (M02)

`loginctl lock-session` só emite o sinal `Lock` da sessão: sai com 0 mesmo que ninguém o atenda. O `LockedHint` também não prova nada: o `xss-lock` o marca `yes` ao **iniciar** o bloqueador, antes de qualquer *grab*, e ele fica `yes` se o `xss-lock` morrer. Por isso `lock` confirma pelo próprio `i3lock`:

1. **O bloqueador começou:** em até 3 s aparece um `i3lock` filho do `xss-lock` que serve a sessão (o `locker` depois do `exec`).
2. **O *grab* aconteceu:** em até 15 s esse `i3lock` tem um filho `i3lock`. O `i3lock-color` 2.13.c.5 só faz esse `fork` (o processo `raise_loop`, que mantém a janela no topo) **depois** de capturar teclado e ponteiro (`main()` em `i3lock.c`). Com `--nofork` não há outro `fork`.

| Resultado | Ação |
|---|---|
| Confirmado | sai com 0 |
| Nenhum bloqueador em 3 s (o `xss-lock` não reagiu) | registra e bloqueia diretamente |
| O bloqueador saiu antes do *grab* | nagbar de aviso: "se você não desbloqueou, a tela NÃO foi bloqueada"; sai com 1. Não tenta outro bloqueador: um *grab* que falhou (menu aberto, outro bloqueador) falharia de novo |
| Sem confirmação em 15 s | nagbar de aviso: "a tela pode NÃO estar bloqueada"; sai com 1 |
| `lock-session` falhou, nenhum ou mais de um `xss-lock` serve a sessão, ou sessão inválida | registra e bloqueia diretamente |

O bloqueio direto executa o `locker` como processo filho (não `exec`) e confere a saída do `i3lock --nofork`: 0 só depois de um desbloqueio com senha; qualquer outro status abre um nagbar de erro.

A confirmação depende de um detalhe de implementação do `i3lock-color`, não de uma interface. Se uma versão futura deixar de criar o filho, ou se o `fork` falhar (o `i3lock` ignora essa falha), o resultado é "sem confirmação": um aviso falso, nunca um sucesso falso.

## Diagnóstico: `check` e `preflight` (H02)

Até `ab10ec0`, `check` saía com 0 mesmo sem `xss-lock`. Agora são dois comandos:

- **`preflight`** responde "`start` pode funcionar nesta sessão?": sessão válida, `XDG_SESSION_ID`/`XDG_RUNTIME_DIR`, ferramentas (`xss-lock`, `i3lock`, `loginctl`, `pgrep`, `flock`, `busctl`, `logger`, `i3-nagbar`), `i3lock-color`, imagem e o comando completo do bloqueador. Um `xss-lock` já em execução aparece como nota (`start` recusaria enquanto ele existir) e não reprova. A última linha lembra que `preflight` não comprova proteção.
- **`check`** responde "esta sessão está protegida agora?". Além do que `preflight` verifica, exige:
  - um supervisor vivo segurando a trava da sessão (sondagem `flock -n` em outro descritor: se a trava puder ser obtida, não há supervisor);
  - exatamente um `xss-lock` servindo a sessão, filho desse supervisor, e nenhum outro que possa servi-la;
  - o inibidor desse processo no logind: `ListInhibitors` (via `busctl --json=short`) contém `what=sleep`, `mode=delay`, o UID do usuário e o **PID desse `xss-lock`**. O `xss-lock` toma o inibidor ao iniciar e o refaz a cada retorno da suspensão (`PrepareForSleep(false)`).

Cada linha começa com `ok`, `FAIL` ou `note`. Qualquer `FAIL` dá saída 1, inclusive o fundo preto e o i3lock original, que desviam da configuração aprovada.

O que `check` **não** pode comprovar: que o temporizador do protetor de tela do X vai disparar, que o `i3lock` vai conseguir o *grab* no próximo bloqueio e a aparência na tela. Isso só a [validação presencial](#validação-presencial-pelo-worktree-antes-do-merge-m03) mostra. Logo depois de um reinício pelo supervisor (cerca de 2 s), `check` pode reprovar por um instante.

## Temporizadores

Os valores são os padrões do servidor X. Nada no repositório os define: não há `xset` nos dotfiles nem no script (verificado pela suíte). Valores conferidos com `xset q` no Arch físico e mantidos:

| Temporizador | Valor |
|---|---|
| Protetor de tela do X (`timeout` / `cycle`) | 600 s / 600 s |
| DPMS (`Standby` / `Suspend` / `Off`) | 600 s / 600 s / 600 s |

Sem notificador (`-n`), o `xss-lock` inicia o bloqueador assim que o protetor de tela ativa. Aos 10 minutos de inatividade a tela bloqueia e o DPMS desliga o monitor.

## Concorrência

| Situação | Resultado |
|---|---|
| Dois `start` para a mesma sessão (por exemplo, `exec` duplicado ou manual) | o `flock` decide; o segundo sai com 1 (M01) |
| Bloqueio manual e depois 10 min de inatividade | o `xss-lock` já tem um bloqueador: nada novo |
| Bloqueio por inatividade e depois suspensão | `PrepareForSleep`: nenhum bloqueador novo; o `xss-lock` libera o *delay lock* na hora; suspende bloqueada (validado presencialmente com o comando equivalente) |
| Suspensão com a tela desbloqueada | o `xss-lock` inicia o bloqueador com o descritor; a suspensão espera a tela ser desenhada (validado presencialmente com o comando equivalente) |
| Retomar e ficar 10 min sem desbloquear | o bloqueador da suspensão continua; nada novo |
| `$mod+Shift+comma` com a tela já bloqueada | impossível pelo teclado (o `i3lock` capturou o teclado); via `lockscreen.sh lock` por outro meio: `lock-session` não inicia outro e a confirmação vê o bloqueador existente |
| Serviço antigo ainda habilitado (depois de um reboot, a máscara `--runtime` some) | na suspensão, dois bloqueadores no mesmo display: um captura o teclado; o outro sai com 1 (o serviço como `failed`, ou o `xss-lock` registra saída anormal). A tela fica bloqueada; o serviço deve ser desabilitado (ver [Migração](#migração)) |

## Sinais e eventos

Comportamento do `xss-lock` 0.4.0 (código) com `locker` = `exec i3lock`, sob o supervisor:

| Evento | O que o `xss-lock` faz | Efeito |
|---|---|---|
| Protetor de tela ativa (inatividade, `xset s activate`) | inicia o bloqueador; `IdleHint` e `LockedHint` = yes | bloqueia |
| Protetor de tela desativa (atividade, `xset s reset`, `xdg-screensaver reset`) | só encerra o notificador (não há) e marca `IdleHint=no` | **nenhum**: o bloqueador continua. O manual diz que a desativação forçada mata o bloqueador; o código 0.4.0 não faz isso |
| logind `Lock` (`loginctl lock-session`) | inicia o bloqueador, se não houver | bloqueia |
| logind `Unlock` (`loginctl unlock-session`) | SIGTERM ao bloqueador | o `i3lock` termina: **desbloqueia sem senha**. Mesmo comportamento da configuração original do i3. Exige poder sobre a sessão no logind (o próprio usuário ou root), que já pode matar o `i3lock` diretamente |
| `PrepareForSleep(true)` | inicia o bloqueador com `XSS_SLEEP_LOCK_FD`, fecha a própria cópia do descritor | suspende depois de a tela estar desenhada |
| `PrepareForSleep(false)` | obtém um novo *delay lock* | — |
| SIGTERM, SIGINT ou **SIGHUP** ao `xss-lock` | SIGTERM ao bloqueador e sai com 0 | desbloqueia; o supervisor reinicia o `xss-lock` e, com `LockedHint` diferente de `no`, pede novo bloqueio em cerca de 3 a 4 s e registra o resultado confirmado ([H04](#novo-bloqueio-depois-do-reinício-h04)). O manual descreve SIGHUP como "reinicia o protetor de tela"; no 0.4.0 SIGHUP encerra o `xss-lock`. Não use a receita do manual `killall -HUP xss-lock` |
| SIGKILL ou falha de asserção no `xss-lock` | não toca no bloqueador (que continua, órfão) | o supervisor reinicia o `xss-lock`; com `LockedHint=yes`, pede um bloqueio, cujo `i3lock` não obtém o *grab* enquanto o órfão bloqueia e sai; o journal diz "NOT confirmed locked", sem afirmar que a tela está aberta |
| SIGTERM, SIGINT ou SIGHUP ao supervisor (`stop`, `terminate-session`) | recebe SIGTERM do supervisor | encerramento pedido: sem reinício, sem nagbar |
| Fim da sessão X | sai com 1 ("X connection lost") | o supervisor confirma no logind o fim da sessão e sai com 0; sem confirmação, trata como inesperado ([M04](#logout-comprovado-m04)) |
| Bloqueador termina (desbloqueio, erro, sinal) | `LockedHint=no`; registra saída anormal | — |
| SIGTERM entregue ao `locker` antes do `exec` (janela de milissegundos) | — | o script morre sem bloquear; só ocorre num desbloqueio forçado, que pediria desbloqueio de qualquer forma |

## Falhas do bloqueador

| Falha | Sinal visível | Mitigação |
|---|---|---|
| O `i3lock` não consegue capturar teclado/ponteiro (menu ou outro programa com *grab*) | "lock failed" na tela por 1 s; sai com 1 depois de alguns segundos; o `xss-lock` registra saída anormal | no bloqueio manual, nagbar ([M02](#bloqueio-manual-e-confirmação-m02)); por inatividade ou suspensão, nenhuma: limitação do `i3lock`, igual com o betterlockscreen |
| `i3lock` ausente | `lockscreen: i3lock not found … screen NOT locked` (saída 127) | `preflight`/`check` reprovam; `i3lock-color` explícito no `aur.txt` |
| Opção rejeitada por uma versão futura do `i3lock-color` | o `i3lock` sai imediatamente | teste de paridade com o `lock()` do betterlockscreen instalado; no bloqueio manual, nagbar; repetir `tests/run.sh` e o bloqueio manual depois de atualizar `i3lock-color` ou `betterlockscreen` |
| `xss-lock` ausente, sessão inválida, outro supervisor ou `xss-lock` para a sessão, script não vinculado | nagbar no login | `preflight`/`check`; `lock` ainda bloqueia diretamente |
| `xss-lock` encerrado inesperadamente | journal; nagbar só depois de 3 reinícios | supervisor ([H03](#supervisão-h03)) |
| Novo bloqueio depois do reinício não confirmado | journal ("NOT locked again", "NOT confirmed locked", "may NOT be locked") | nenhuma automática; o próximo evento bloqueia normalmente ([H04](#novo-bloqueio-depois-do-reinício-h04)) |
| Supervisor morto por SIGKILL | nenhum imediato; `check` reprova (sem supervisor) | o `xss-lock` continua protegendo, sem supervisão até o próximo login |

## Condições de corrida

- **Início da sessão e reinício.** O `xss-lock` obtém a sessão do logind de forma assíncrona. Um evento que chegue antes disso (suspensão nos primeiros milissegundos) aciona o `assert` e o derruba; o supervisor o reinicia. No novo bloqueio depois de um reinício, o supervisor espera o inibidor e mais 1 s antes do `lock-session`.
- **Trava da sessão** é atômica entre supervisores (`flock`). A busca por `xss-lock` iniciados fora do script não é atômica: um `xss-lock` manual iniciado no mesmo instante que `start` pode coexistir. Os dois receberiam os mesmos eventos; os dois bloqueadores disputariam o *grab* e um sairia com 1.
- **Sinal ao supervisor no instante em que ele volta a esperar o `xss-lock`.** Se SIGTERM chegar entre a verificação do pedido de parada e o `wait`, o supervisor só nota na próxima saída do `xss-lock`. A janela é de microssegundos; um segundo `stop` resolve.
- **logind sem resposta logo depois da saída do `xss-lock`.** Não é tomado por logout ([M04](#logout-comprovado-m04)); se o logind voltar, o reinício seguinte já vê o estado real.
- **Logout lento.** Se o logind ainda mostrar a sessão `active` 2 s depois de o X cair, o supervisor tenta reiniciar o `xss-lock`, que falha sem X; esgota os 3 reinícios e sai com 1, e o nagbar não aparece porque não há X. Sem efeito visível, só linhas no journal.
- **Suspensão lenta para desenhar.** Se o `i3lock` levar mais que `InhibitDelayMaxSec` (5 s) para mapear a janela, o logind suspende mesmo assim. O bloqueio termina ao retomar, mas o conteúdo da tela pode aparecer por um instante. Não observado; com a imagem em cache o mapeamento é imediato.
- **Bloqueio manual e desbloqueio rápido.** Se o usuário desbloquear antes da confirmação do *grab* (menos de um segundo, na prática impossível com senha), o aviso "saiu antes do *grab*" é falso.

## Auditorias

### `ab10ec0`

| Achado | Natureza | Tratamento |
|---|---|---|
| H01: `locker` tomava qualquer `i3lock` como prova de bloqueio | defeito nosso | verificação removida; o *grab* exclusivo do X decide ([H01](#sem-verificação-de-processo-h01)) |
| H02: `check` saía com 0 sem `xss-lock` | defeito nosso | `check` operacional (supervisor, `xss-lock` filho, inibidor do PID) e `preflight` separado ([H02](#diagnóstico-check-e-preflight-h02)) |
| H03: SIGTERM/SIGINT/SIGHUP encerram o `xss-lock` com 0, sem nagbar | comportamento do `xss-lock` (upstream) que nossa configuração não tratava | supervisor com reinício limitado, novo bloqueio e distinção de logout ([Supervisão](#supervisão-h03)) |
| M01: `pgrep` não atômico no `start` | defeito nosso | `flock` por sessão ([M01](#um-supervisor-por-sessão-m01)) |
| M02: `lock-session` com sucesso não prova bloqueio | limitação do logind (o sinal não tem resposta) e do `xss-lock` (`LockedHint` antes do *grab*) | confirmação pelo filho `raise_loop` do `i3lock` e nagbar ([M02](#bloqueio-manual-e-confirmação-m02)) |
| M03: migração validada só depois do merge | defeito do procedimento | [validação pelo worktree antes do merge](#validação-presencial-pelo-worktree-antes-do-merge-m03) |

### `12525bd`

H01, H02, M01, M02 e M03 aprovados; ajustes na supervisão (H03):

| Achado | Natureza | Tratamento |
|---|---|---|
| H04: o novo bloqueio era registrado como feito só porque `lock-session` saiu com 0; era pedido mesmo quando a espera pelo inibidor expirava; `LockedHint` tratado como prova | defeito nosso; o `LockedHint` e a ausência de sinal de prontidão são limitações do `xss-lock` | confirmação pelo `raise_loop`, nenhum pedido sem o inibidor, `LockedHint` documentado e usado só como gatilho ([H04](#novo-bloqueio-depois-do-reinício-h04)) |
| M04: qualquer falha de `session_id` depois da saída era logout | defeito nosso | fim comprovado (`closing` ou ausência numa lista bem-sucedida); falha de consulta conta como encerramento inesperado ([M04](#logout-comprovado-m04)) |
| M05: erro ao consultar a trava contava como supervisor parado | defeito nosso | três resultados distintos em `stop` e `check` ([M05](#parada-pedida-m05)) |

Limitações que permanecem por serem do `xss-lock`, do `i3lock` ou do logind estão em [Riscos residuais](#riscos-residuais), com a justificativa.

## Validação

**Automatizada** (`tests/test_lockscreen.sh`, com fakes de `loginctl`, `pgrep`, `busctl`, `flock`, `logger`, `sleep`, `xss-lock`, `i3lock` e `i3-nagbar` no sandbox; o `pgrep` falso lê uma tabela de processos com tempo simulado; nada é bloqueado):
- linhas do i3: `start` uma vez por sessão (sem `exec_always`), nagbar, atalho manual via `lock`, papel de parede pelo betterlockscreen, suspensão preservada, nenhum `xss-lock`/`i3lock`/`betterlockscreen -l` direto, nenhum `xset`;
- estático: `exec i3lock` único; a única linha em segundo plano e o único descritor fechado são os do `xss-lock` no supervisor; nada de `XSS_SLEEP_LOCK_FD`, `nohup`, `setsid` ou `disown`; o `locker` não consulta processos (H01); o *trap* cobre TERM, INT e HUP;
- `start`: argumentos exatos, id de `XDG_SESSION_ID`, trava por sessão, descritor 9 não herdado pelo `xss-lock`, 12 recusas de sessão, recusas por outro supervisor (M01), `xss-lock` de fora servindo a sessão (com e sem `--session`), `pgrep` com falha, `XDG_RUNTIME_DIR` ausente ou link, `xss-lock` e `flock` ausentes; aceita `xss-lock` de outra sessão ou de outro usuário e trava órfã;
- supervisão (H03): desistência depois de exatamente 3 reinícios, com journal; logout silencioso; reinício depois de SIGKILL e de SIGTERM ao `xss-lock`; SIGTERM e SIGHUP ao supervisor encerram também o `xss-lock`, sem reinício; `stop`;
- novo bloqueio (H04): "locked again" só com o *grab* confirmado; os três resultados negativos da confirmação registrados como tais; nenhum `lock-session` quando o inibidor não aparece (espera limitada a 25 consultas); falha do `lock-session`; `LockedHint=no` não bloqueia; `LockedHint` desconhecido bloqueia;
- logout (M04): `State=closing` e sessão ausente da lista são logout; logind sem resposta e sessão listada mas ilegível não são (reinício limitado, saída 1); logind que volta depois de um reinício;
- `stop` (M05): erro de consulta antes do SIGTERM, PID ilegível e erro de consulta depois do SIGTERM saem com 1 e mensagem própria, nunca "stopped"; `check` também distingue o erro;
- concorrência real (M01, só no Linux, com o `flock` do sistema): dois `start` simultâneos, um único `xss-lock`;
- `locker`: argumentos completos, `exec` (mesmo PID e mesmo código de saída), descritor de suspensão aberto no `i3lock`, fundo preto em oito casos (incluindo diretório e FIFO), link simbólico, `XDG_CACHE_HOME`, caminho com espaço, i3lock original, i3lock ausente; com outro `i3lock` existente ainda executa o seu e entrega o *delay lock* (H01);
- `lock` (M02): confirmação pelo filho do bloqueador, inclusive atrasada; saída antes do *grab* e falta de confirmação com nagbar; `LockedHint=yes` e `i3lock` alheio não contam como prova; bloqueio direto nos casos sem `xss-lock` único, com nagbar se o `i3lock` falhar;
- `check` (H02): 0 só com supervisor, `xss-lock` filho e inibidor `sleep`/`delay` do PID e UID certos; 14 casos de reprovação; nunca bloqueia nem inicia nada. `preflight`: aprova a instalação sem `xss-lock`, anota conflito, reprova sessão, imagem ou ferramenta;
- **paridade de aparência:** executa `init_config` e `lock()` do `/usr/bin/betterlockscreen` instalado no sandbox e compara os argumentos com os do `locker`. É pulada sem betterlockscreen, como no CI;
- `i3 -C` aceita a configuração e rejeita uma diretiva inválida (teste de sanidade). É pulado sem i3.

Testes de mutação (fora da suíte, em cópias descartáveis): as 20 alterações dirigidas aos achados (por exemplo, recolocar a verificação de processo no `locker`, `check` sempre 0, ignorar o inibidor ou o supervisor, desistir sem reiniciar ou reiniciar sem limite, não distinguir logout, remover o *trap*, o novo bloqueio ou o `flock`, vazar o descritor 9, aceitar `lock-session` ou `LockedHint` como prova, ignorar a saída do bloqueio direto, remover o nagbar) foram detectadas. Das 17 da rodada anterior, as 12 que ainda se aplicam foram reaplicadas: 11 detectadas; a restante (`-f` trocado por `-e` na verificação da imagem) é equivalente, porque `-s` e a leitura da assinatura PNG já excluem diretório e FIFO (um FIFO tem tamanho 0).

Rodada de `12525bd`: 11 mutações dirigidas a H04, M04 e M05 (registrar sucesso sem confirmar, pedir bloqueio sem o inibidor, voltar ao registro antigo, só bloquear com `yes`, tomar falha do logind ou sessão listada por logout, ignorar `closing`, voltar à validação completa como critério, contar erro de consulta como parada ou como ausência, inclusive no `check`) foram todas detectadas. Das 20 da rodada anterior, 19 continuam detectadas; a do critério antigo de logout não se aplica mais (o trecho foi substituído e é coberto pelas mutações de M04).

**Presencial, relatado pelo usuário em 15/12/2026.** Foi testado o comando equivalente executado manualmente, não o script versionado: `xss-lock --verbose --session "$XDG_SESSION_ID" --transfer-sleep-lock -- i3lock --nofork --image=…/lock_dim.png`, com o serviço antigo mascarado via `systemctl mask --runtime`. Resultados: associação à sessão, bloqueio via `loginctl` e via `xset s activate`, inibidor `sleep`/`delay`, suspensão com a tela desbloqueada e já bloqueada, desbloqueio e autenticação, e protetor de tela e DPMS mantidos em 600 s. Todos OK. Registro em `docs/validation.md`.

**Presencial, relatado pelo usuário depois da auditoria de `12525bd`:** inatividade real de 600 s aprovada. Ao despertar o monitor apareceu um problema visual. O `picom` não estava em execução, por causa de uma sintaxe inválida nas `opacity-rule` do Bitwarden e do TablePlus. Depois de corrigida a regra, adicionado `no-fading-openclose = true` e iniciado o `picom` com GLX, o despertar por DPMS forçado e a inatividade real foram aprovados. A causa visual específica não foi isolada. A configuração do `picom` não faz parte desta PR: o versionamento e a revisão do `picom` e do `dunst` ficam para a PR #3.

**Presencial pelo worktree, commit `5214332`, relatado pelo usuário em 16/12/2026:** os 15 passos da [tabela abaixo](#validação-presencial-pelo-worktree-antes-do-merge-m03) foram aprovados. Inclui: `preflight`; `check` negativo antes da troca, apontando o `xss-lock` temporário não supervisionado; troca controlada e início pelo i3; `check` operacional positivo; `flock`; bloqueio manual com a aparência original e autenticação; inatividade real de 600 s e despertar do monitor; suspensão com a tela desbloqueada e já bloqueada; fundo preto; recuperação automática do `xss-lock`; recuperação com a tela bloqueada, com a confirmação da captura do teclado no journal; três reinícios e o nagbar no quarto encerramento; `stop` e a segunda tentativa; e restabelecimento da proteção. Estado final: sessão `c1`, supervisor PID 3346632, `xss-lock` PID 3346659, inibidor `sleep`/`delay` ativo, serviço antigo `masked-runtime`. Detalhes e o CI em `docs/validation.md` (rodada 10).

**Presencial depois do merge (`efef071`), relatado pelo usuário em 16/12/2026:** migração concluída ([registro](#registro-da-migração-16122026)). Aprovados: `preflight` pelo link do Stow, início automático do supervisor pelo login no Ly, atalho `$mod+Shift+comma`, persistência depois do reboot, suspensão e despertar, inatividade real, aparência e autenticação. No logout, uma mensagem do supervisor apareceu sobreposta à interface do Ly (pendência da etapa do ambiente gráfico, `docs/roadmap.md`; ver [Riscos residuais](#riscos-residuais)). Detalhes em `docs/validation.md` (rodada 11).

### Validação presencial pelo worktree, antes do merge (M03)

Valida o script versionado na sessão atual, a partir do worktree isolado, sem merge, Stow, bootstrap ou reboot. O `~/.dotfiles` e o i3 config ativo não mudam; o atalho `$mod+Shift+comma` da sessão continua o antigo até o merge, então o bloqueio manual é testado pelo comando. Não altere o worktree durante o teste: o `xss-lock` executa o `locker` desse caminho a cada bloqueio.

Num terminal da sessão gráfica (ele herda `XDG_SESSION_ID` e `DISPLAY` do i3):

```bash
W=~/Projects/dotfiles-xss-lock/.config/i3/lockscreen.sh
echo "$XDG_SESSION_ID $DISPLAY"                      # esperado: c1 :0 (ou o id desta sessão)
systemctl is-enabled betterlockscreen@"$USER".service  # esperado: masked-runtime
pgrep -a -u "$USER" -x xss-lock                       # esperado: só o xss-lock temporário, ou nenhum
```

Troca controlada (passo 3 da tabela). A tela fica sem bloqueio automático entre o `kill` e o `i3-msg`, com você diante dela. O `i3-msg exec` faz o i3 iniciar o supervisor como na linha `exec` do login: filho do i3, com o ambiente da sessão e desacoplado do terminal (fechar o terminal não o encerra):

```bash
old=$(pgrep -u "$USER" -x xss-lock)   # um único PID (o xss-lock temporário) ou vazio
[ -z "$old" ] || kill -TERM "$old"    # vazio: a sessão já está sem bloqueio automático
i3-msg "exec --no-startup-id $W start || i3-nagbar -t error -m 'Screen lock (worktree) is NOT active'"
```

Se o serviço antigo aparecer como `enabled` (houve reboot e a máscara `--runtime` sumiu), cada suspensão terá um segundo bloqueador vindo dele. Mascará-lo de novo, como na rodada anterior, é decisão sua; sem isso, os passos de suspensão continuam seguros, mas não isolam o caminho novo.

| # | Passo | Comando / ação | Esperado |
|---|---|---|---|
| 1 | Diagnóstico pré-instalação | `"$W" preflight; echo $?` | todas as linhas `ok`, nota sobre o `xss-lock` temporário, saída 0 |
| 2 | Verificação operacional antes da troca (H02) | `"$W" check; echo $?` | `FAIL` "no lockscreen.sh start supervises" e "not supervised" (ou "no xss-lock serves", sem o temporário); saída 1 |
| 3 | Troca controlada | o bloco acima | o temporário sai; o i3 inicia o supervisor; nenhum nagbar |
| 4 | Verificação operacional | `sleep 1; "$W" check; echo $?`; `pgrep -a -u "$USER" -x xss-lock` | tudo `ok`, saída 0; um único `xss-lock … --session <id> … $W locker` |
| 5 | Concorrência (M01) | `"$W" start; echo $?` | "another lockscreen.sh start supervises session …", saída 1; ainda um `xss-lock` |
| 6 | Aparência e bloqueio manual (M02) | `"$W" lock; echo $?`, desbloquear | mesma tela de `betterlockscreen -l dim` (relógio, texto, cores, indicador, imagem); saída 0 depois do desbloqueio; `journalctl -t lockscreen --since -5min` sem linhas |
| 7 | Inatividade real | 10 min sem tocar em teclado e mouse | bloqueia; depois do desbloqueio, `xset q` mostra 600/600 e DPMS 600/600/600 |
| 8 | Suspensão desbloqueada | `systemctl suspend`, retomar | tela bloqueada ao retomar; um único pedido de senha; depois `"$W" check` = 0 (inibidor refeito) |
| 9 | Suspensão já bloqueada | `sleep 30 && systemctl suspend &`, depois `"$W" lock` | suspende bloqueada; ao retomar, uma única senha |
| 10 | Fundo preto | `XDG_CACHE_HOME=$(mktemp -d) "$W" preflight; echo $?`, depois `XDG_CACHE_HOME=$(mktemp -d) "$W" locker` (bloqueio direto, fora do `xss-lock`) | `preflight`: `FAIL image missing … black background`, saída 1; `locker`: tela preta com o tema, desbloqueio normal. O cache real não é tocado |
| 11 | Supervisão (H03) | `kill -TERM "$(pgrep -u "$USER" -x xss-lock)"`; `sleep 3; "$W" check; journalctl -t lockscreen -n 3` | novo PID de `xss-lock`, `check` = 0, journal "ended unexpectedly (status 0) … restart 1 of 3" |
| 12 | Supervisão com a tela bloqueada (opcional) | `(sleep 20; kill -TERM "$(pgrep -u "$USER" -x xss-lock)") &`, depois `"$W" lock` | a tela desbloqueia por um instante e volta a bloquear em ~3 a 4 s; journal "LockedHint yes: locking again" e "screen locked again in session … (the locker grabbed the keyboard)" |
| 13 | Desistência | repita o `kill` do passo 11, esperando 3 s entre um e outro, até o nagbar "Screen lock (worktree) is NOT active" (4º encerramento desde o passo 3) | nagbar; `"$W" check` = 1; reinicie com a linha `i3-msg` do bloco acima |
| 14 | Parada pedida (M05) | `"$W" stop; echo $?`; depois, de novo `"$W" stop; echo $?` | primeiro: "stopped", saída 0, nenhum nagbar, nenhum `xss-lock`; segundo: "no lockscreen.sh start supervises", saída 1; `"$W" check` = 1 |
| 15 | Recuperação | a linha `i3-msg` do bloco acima e o passo 4 | supervisor de volta, `check` = 0 |

**Rollback durante a validação:** `"$W" stop` e, para voltar ao estado anterior ao teste, o comando temporário pelo i3 (desacoplado do terminal):

```bash
i3-msg "exec --no-startup-id xss-lock --verbose --session $XDG_SESSION_ID --transfer-sleep-lock -- i3lock --nofork --image=$HOME/.cache/betterlockscreen/current/lock_dim.png"
```

Um novo login também restaura tudo: o i3 config ativo continua o do `~/.dotfiles`.

Itens que só podem ser validados depois do merge: o atalho `$mod+Shift+comma` chamando `lock`, o início pelo próprio login (linha `exec` do i3), o logout silencioso e a persistência após reboot (ver [Migração](#migração)). Atalho, início pelo login e persistência foram aprovados em 16/12/2026; o logout mostrou uma mensagem do supervisor sobre a interface do Ly ([Registro da migração](#registro-da-migração-16122026)).

## Migração

Só depois de aprovados todos os passos da [validação pelo worktree](#validação-presencial-pelo-worktree-antes-do-merge-m03) (aprovados em 16/12/2026).

**Estado:** concluída no Arch físico em 16/12/2026 ([registro](#registro-da-migração-16122026)). Os passos abaixo ficam como procedimento para outra máquina com o serviço antigo habilitado. O passo 6 foi corrigido depois da migração: `systemctl disable` não remove os links quando a unidade está `masked-runtime`.

**Não remova nem mova o worktree enquanto o supervisor dele estiver rodando.** O `xss-lock` desse supervisor executa `~/Projects/dotfiles-xss-lock/.config/i3/lockscreen.sh locker` a cada bloqueio. Sem esse arquivo, nenhum bloqueador inicia: a tela não bloqueia por inatividade, suspensão ou `lock-session`. Remova o worktree só depois do novo login do passo 3, quando o `check` mostrar o `xss-lock` com o caminho `/home/<usuário>/.config/i3/lockscreen.sh`.

A configuração nova depende do arquivo novo `~/.config/i3/lockscreen.sh`. O link de `~/.config/i3/config` aponta para o checkout, então o `git merge` muda a configuração imediatamente, mas o script só existe em `~` depois do Stow. Faça o merge e a vinculação no mesmo passo, antes de qualquer `reload` do i3 ou novo login:

1. Em `~/.dotfiles`, atualize `main` (`git merge --ff-only origin/main`) e rode `scripts/bootstrap.sh --profile essential,development,desktop,system` (dry-run). Esperado: um vínculo novo, `.config/i3/lockscreen.sh`, e nenhum conflito. Aplique só o Stow: a mesma linha com `--apply --skip-packages`.
2. `~/.config/i3/lockscreen.sh preflight`: saída 0.
3. Encerre a sessão e entre de novo. O supervisor do worktree (se ainda estiver rodando) termina com a sessão X; o novo é iniciado pelo i3. O encerramento pode não ser visualmente silencioso: na migração de 16/12/2026, uma mensagem do supervisor apareceu sobreposta à interface do Ly no logout (causa não investigada, ver [Riscos residuais](#riscos-residuais)). Não há indício de que ela afete o bloqueio; se aparecer, siga para o login. Deixe o serviço antigo como está: mascarado em runtime até o reboot e habilitado em disco.
4. `~/.config/i3/lockscreen.sh check`: saída 0, com `xss-lock … /home/<usuário>/.config/i3/lockscreen.sh locker`. Nenhum nagbar no login.
5. `$mod+Shift+comma`: bloqueia com a aparência do passo 6 da validação; `journalctl -t lockscreen --since -5min` sem linhas.
6. **Só depois**, desabilite o serviço antigo, que passa a ser redundante. Primeiro confira o estado e os links permanentes:
   ```bash
   u=betterlockscreen@"$USER".service
   systemctl is-enabled "$u"                                  # enabled, ou masked-runtime se a máscara da validação continua
   find /etc/systemd/system -path '*.wants/*' -name "$u" -exec ls -l {} +
   # esperado: dois links, em sleep.target.wants e suspend.target.wants, para a unidade betterlockscreen@.service
   ```
   - **`enabled`:** `sudo systemctl disable "$u"` remove os dois links. Esperado em seguida: `systemctl is-enabled "$u"` = `disabled` e o `find` acima sem saída.
   - **`masked-runtime`:** **`systemctl disable` não remove os links.** A máscara em `/run/systemd/system` encobre a unidade real, e o comando não apaga os links em `*.wants` (observado no Arch físico em 16/12/2026). Como a máscara `--runtime` some no reboot, o serviço voltaria a ser iniciado em cada suspensão. Não conte com o `disable` aqui: remova os dois links explicitamente, conferindo que cada caminho é um link antes de apagá-lo (foi o procedimento aplicado e validado):
     ```bash
     for t in sleep suspend; do
       l=/etc/systemd/system/$t.target.wants/$u
       if test -L "$l"; then sudo rm -- "$l"; else echo "não é link ou não existe: $l"; fi
     done
     sudo systemctl daemon-reload
     sudo systemctl reset-failed "$u"
     find /etc/systemd/system -path '*.wants/*' -name "$u"   # esperado: nenhuma saída
     systemctl is-enabled "$u"                               # ainda masked-runtime até o reboot
     ```
     Não apague a unidade (`/usr/lib/systemd/system/betterlockscreen@.service`, do pacote) nem o drop-in local: os dois ficam em disco, sem efeito, e servem ao [rollback](#rollback). Alternativa **não validada** neste host: `sudo systemctl unmask --runtime "$u"` seguido de `sudo systemctl disable "$u"`; entre os dois comandos o serviço antigo volta a responder a uma suspensão.

   O drop-in local `/etc/systemd/system/betterlockscreen@<usuário>.service.d/` (o `XAUTHORITY` da correção temporária) fica sem efeito com o serviço desabilitado. Removê-lo é opcional e manual.
7. Reboot. Depois do login: `check` = 0, nenhum nagbar, `systemctl is-enabled betterlockscreen@"$USER".service` = `disabled`, `systemctl --failed` não lista `betterlockscreen@…`, e uma suspensão bloqueia a tela.
8. Só então, se quiser, remova o worktree da validação sem `--force` (`git -C ~/.dotfiles worktree remove <caminho>`) e a branch local com `git branch -d`, que recusa uma branch não mesclada.

Por que não desabilitar antes: se a configuração nova falhar no primeiro login, o serviço antigo continua bloqueando na suspensão depois de um reboot. Sem ele, e com o `xss-lock` fora do ar, nada bloquearia.

Nada disso é feito pelo bootstrap nem pelo instalador: serviços do sistema continuam manuais (`docs/ARCHITECTURE.md`).

### Registro da migração (16/12/2026)

Executada pelo usuário no Arch físico e aprovada presencialmente. Registro completo em `docs/validation.md` (rodada 11).

| Passo | Resultado |
|---|---|
| Merge da PR #2 | `efef071`; CI 49844320485 (commit `b2c82cc`, cabeça da PR) aprovado em Arch Linux, macOS e ShellCheck |
| 1. `main` por fast-forward; bootstrap | dry-run com um único vínculo novo (`.config/i3/lockscreen.sh`); `--apply --skip-packages` com 57 OK, 1 WARN, 0 FAIL, 1 SKIP; link `~/.config/i3/lockscreen.sh` confirmado |
| 2. `preflight` | aprovado |
| 3. Novo login pelo Ly | início automático do supervisor pelo i3 aprovado |
| 5. `$mod+Shift+comma` | aprovado |
| 6. Serviço antigo | estava `masked-runtime`; `systemctl disable` não removeu os links. Os dois links permanentes, em `suspend.target.wants` e `sleep.target.wants`, foram identificados e removidos explicitamente; depois, `daemon-reload` e `reset-failed`. A unidade original e o override de `XAUTHORITY` foram preservados |
| 7. Reboot | `systemctl is-enabled` = `disabled`; inicialização normal, Wi-Fi conectado, sem alertas; sessão `c1`, supervisor PID 1068, `xss-lock` PID 1082, inibidor `sleep`/`delay` ativo; nenhum serviço com falha; suspensão, despertar, inatividade real, aparência e autenticação aprovados |
| 8. Limpeza | worktree `~/Projects/dotfiles-xss-lock` removido sem `--force`; branch local removida com `git branch -d`; branch remota `feat/xss-lock-betterlockscreen` preservada |

Observação do logout: uma mensagem do supervisor apareceu sobreposta à interface do Ly. Hipótese a investigar antes de qualquer alteração: o stderr do supervisor vai para um destino inadequado no fim da sessão. Fica para a etapa do ambiente gráfico (`docs/roadmap.md`; [Riscos residuais](#riscos-residuais)).

## Rollback

- **Sessão atual sem bloqueio** (nagbar no login ou depois da desistência): `~/.config/i3/lockscreen.sh check` mostra o motivo; `journalctl -t lockscreen` mostra os reinícios. Para voltar a proteger a sessão, `i3-msg 'exec --no-startup-id ~/.config/i3/lockscreen.sh start || i3-nagbar -t error -m "Screen lock is NOT active"'` ou o comando validado manualmente (ver [rollback durante a validação](#validação-presencial-pelo-worktree-antes-do-merge-m03)). O bloqueio manual continua funcionando sem `xss-lock`: `lock` bloqueia diretamente.
- **Voltar à configuração anterior:** em `~/.dotfiles`, `git revert <commits desta PR>` (ou merge de um revert) e novo login. O link `~/.config/i3/lockscreen.sh` fica órfão e não é usado. Para removê-lo, confira que é um link (`test -L ~/.config/i3/lockscreen.sh`) e apague só o link com `rm`. O arquivo `$XDG_RUNTIME_DIR/lockscreen-session-<id>.lock` some no logout (tmpfs). Se o serviço já foi desabilitado: `sudo systemctl enable betterlockscreen@"$USER".service` (a unidade e o drop-in continuam em disco). Se `systemctl is-enabled` ainda mostrar `masked-runtime`, a máscara também encobre a unidade no `enable`: remova-a antes com `sudo systemctl unmask --runtime betterlockscreen@"$USER".service` (não validado neste host). Ele depende do drop-in com `XAUTHORITY` para acessar o X e falha com `i3lock already running` quando a tela já está bloqueada (os dois defeitos que motivaram esta mudança).

## Riscos residuais

Cada risco abaixo ficou porque eliminá-lo exigiria mudar o `xss-lock`, o `i3lock`, o logind ou um requisito aprovado.

| Risco | Origem | Por que permanece |
|---|---|---|
| **Falha aberta se o `i3lock` não capturar o teclado** (menu com *grab*) por inatividade ou suspensão | `i3lock` (sai com 1) e `xss-lock` (não tenta de novo) | nenhum componente acima do `i3lock` consegue tomar o *grab* por ele; tentar de novo em laço disputaria com o programa que o segura. No bloqueio manual há nagbar; nos outros caminhos, o `xss-lock` só registra. Igual com o betterlockscreen |
| **Desbloqueio forçado sem senha** por `loginctl unlock-session` ou sinal ao `xss-lock` | logind e `xss-lock` | exige o mesmo usuário ou root, que já pode matar o `i3lock`. Depois de um sinal ao `xss-lock`, o supervisor tenta bloquear de novo (~3 a 4 s de tela aberta) e só registra sucesso com o *grab* confirmado; `unlock-session` é intencional |
| **`LockedHint` não prova que a tela estava bloqueada** quando o `xss-lock` saiu | `xss-lock` (marca `yes` antes do *grab*, não limpa ao sair nem ao iniciar) | não há outra fonte depois que o processo morreu. O supervisor o usa só como gatilho e no sentido seguro: pode bloquear uma tela que estava aberta (um `yes` velho), nunca deixa de tentar quando o valor não é `no` |
| **Novo bloqueio depois do reinício pode não acontecer** (novo `xss-lock` não pronto em 5 s, `lock-session` falha, *grab* não confirmado) | `xss-lock` sem sinal de prontidão; *grab* do `i3lock` | pedir sem prontidão arriscaria o `assert`; bloquear diretamente criaria um bloqueador fora do `xss-lock`, sem o descritor de suspensão. O resultado vai para o journal; a tela fica aberta até o próximo evento ou o bloqueio manual |
| **Depois de um SIGKILL do `xss-lock`, "NOT confirmed locked" pode ser falso** | o `i3lock` órfão mantém o *grab* | o script não consegue saber se o órfão bloqueia de fato (H01: processo não é prova); a mensagem não afirma nem nega |
| **logind indisponível no fim da sessão** | logind/D-Bus | sem resposta não há prova de logout; o supervisor tenta reiniciar e pode sair com 1. Sem X, o nagbar não aparece; com X, o aviso é o comportamento desejado |
| **Janela do `assert` do `xss-lock` 0.4.0** (evento antes do proxy da sessão) | `xss-lock` | sem sinal de prontidão; o supervisor espera o inibidor mais 1 s antes de pedir bloqueio e reinicia o `xss-lock` se ele morrer |
| **Confirmação do bloqueio manual depende do filho `raise_loop`** | detalhe de implementação do `i3lock-color` 2.13.c.5 | não há interface que exponha o *grab*. Se mudar, o efeito é um aviso falso, nunca sucesso falso; os testes e o passo 6 da validação o detectam |
| **`check` não comprova o próximo bloqueio** (temporizador do X, *grab*, aparência) | X e `i3lock` | só observável no evento; coberto pela validação presencial |
| **Supervisor morto por SIGKILL** | sinal não tratável | o `xss-lock` continua protegendo sem supervisão até o próximo login; `check` reprova |
| **Notificações sobre a tela bloqueada:** o `dunst` não é pausado | requisito de `exec` direto | pausar exigiria código depois do `i3lock`. Hoje o `dunst` não roda no host |
| **DPMS durante o bloqueio** fica em 600 s, não 300 s | requisito: temporizadores inalterados | aplicar 300 s mudaria o DPMS |
| **Tema duplicado** do `betterlockscreenrc` no script | decisão de segurança (não executar `source` dentro do bloqueador) | comando de comparação acima e teste de paridade |
| **`xss-lock` de fora iniciado no mesmo instante que `start`** | busca de processos não atômica | só processos fora desta configuração; entre supervisores, o `flock` é atômico |
| **Itens validáveis só depois do merge** (atalho, início pelo login, logout silencioso, reboot) | dependem da linha `exec` e do Stow em `~/.dotfiles` | passos 1 a 15 pelo worktree aprovados em 16/12/2026; o restante é coberto pelos passos 4, 5 e 7 da [migração](#migração). **Atualização (16/12/2026):** atalho, início pelo login e reboot aprovados depois do merge; o logout tem a pendência abaixo |
| **Causa do problema visual ao despertar o monitor não isolada** | composição (`picom`), fora desta PR | não se repetiu depois da correção do `picom`, mas a causa não foi identificada; revisão do `picom` e do `dunst` na PR #3 |
| **Mensagem do supervisor sobreposta à interface do Ly no logout** (observada em 16/12/2026) | destino do stderr do supervisor no fim da sessão (hipótese, não investigada) | aparece no fim da sessão, depois do bloqueio deixar de ser necessário; nenhum indício de efeito sobre o bloqueio. Investigar a causa antes de alterar o script ou a linha `exec`; fica para a etapa do ambiente gráfico (`docs/roadmap.md`) |

## Fora do escopo

Esta configuração não mexe em:
- temporizadores do X e do DPMS;
- serviços systemd (a desabilitação do serviço antigo é manual, passo 6 da migração);
- `betterlockscreenrc`;
- instalador Arch.
