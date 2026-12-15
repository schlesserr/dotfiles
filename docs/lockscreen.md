# Política de bloqueio de tela (Arch, i3)

Escopo: sessão X com i3 no Arch. O macOS não é afetado. Decisão: D26 em `docs/ARCHITECTURE.md`, que substitui a D25.

Versões conferidas no Arch físico em 15/12/2026: `xss-lock 0.4.0-1` (fork `wavexx/xss-lock`), `i3lock-color 2.13.c.5-3` (fornece `/usr/bin/i3lock`), `betterlockscreen 4.4.0-1`, `i3-wm 4.25.1-1`, `systemd 262`.

Fontes do comportamento descrito abaixo:
- código do `xss-lock` 0.4.0 (`src/xss-lock.c`, tag `v0.4.0` de `wavexx/xss-lock`, a URL do pacote instalado);
- código do `i3lock-color` 2.13.c.5 (`i3lock.c`);
- script `/usr/bin/betterlockscreen` 4.4.0 instalado;
- testes presenciais do usuário (seção [Validação](#validação)).

Onde o manual do `xss-lock` diverge do código 0.4.0, vale o código. A divergência está indicada em cada caso.

## Arquitetura

Um único `xss-lock` por sessão, associado explicitamente à sessão logind, inicia o bloqueador em **todos** os eventos. Nada mais bloqueia a tela.

| Gatilho | Caminho | Resultado |
|---|---|---|
| Inatividade: o protetor de tela do X ativa (600 s) | X → `xss-lock` | `lockscreen.sh locker` → `exec i3lock` |
| `xset s activate` | X (ativação forçada) → `xss-lock` | idem |
| `loginctl lock-session` | logind `Lock` → `xss-lock` | idem |
| Manual: `$mod+Shift+comma` | `lockscreen.sh lock` → `loginctl lock-session <id>` → `xss-lock` | idem |
| Suspensão (`systemctl suspend`, `$mod+Shift+period`, logind) | logind `PrepareForSleep` → `xss-lock --transfer-sleep-lock` | idem, com o *delay lock* do logind entregue ao `i3lock` |

O `betterlockscreen` continua a gerar as imagens (`betterlockscreen -u <imagem>`) e a definir o papel de parede (`exec --no-startup-id betterlockscreen -w dim` no i3). Ele não bloqueia mais a tela.

O serviço `betterlockscreen@<usuário>.service` sai da arquitetura. Ele deve ser desabilitado **somente depois** da validação presencial (ver [Migração](#migração)).

### Linhas do i3

```
exec --no-startup-id ~/.config/i3/lockscreen.sh start || i3-nagbar -t error -m 'Screen lock is NOT active: xss-lock did not start or stopped. Run ~/.config/i3/lockscreen.sh check'
bindsym $mod+Shift+comma exec --no-startup-id ~/.config/i3/lockscreen.sh lock
```

- **`exec`, não `exec_always`:** roda uma vez por sessão. `reload` e `restart` do i3 não iniciam um segundo `xss-lock`. O `xss-lock` sobrevive a `restart` porque o i3 o desacopla com fork duplo.
- **Nagbar:** o script troca de processo com `exec xss-lock`, então o `sh` do i3 espera o próprio `xss-lock`. A barra de erro aparece quando o script recusa iniciar (sessão inválida, `xss-lock` ausente ou já em execução), quando `~/.config/i3/lockscreen.sh` não existe e quando o `xss-lock` termina com erro (por exemplo, a falha de asserção descrita em [Corridas](#condições-de-corrida)). Não aparece quando o `xss-lock` termina por SIGTERM, SIGINT ou SIGHUP (saída 0) nem no logout.
- Nenhum `;` ou `,` nas linhas: o i3 os trataria como separadores de comando.

### `.config/i3/lockscreen.sh`

Versionado, vinculado pelo Stow em `~/.config/i3/lockscreen.sh`. Subcomandos:

| Subcomando | Quem chama | O que faz |
|---|---|---|
| `start` | i3, no login | valida a sessão e faz `exec xss-lock --verbose --session <id> --transfer-sleep-lock -- <script> locker` |
| `locker` | `xss-lock` | faz `exec i3lock <aparência do betterlockscreen> --nofork` |
| `lock` | atalho manual | `loginctl lock-session <id>` quando há `xss-lock` servindo a sessão; senão bloqueia diretamente (mesmo `locker`) |
| `check` | usuário | diagnóstico: sessão, `xss-lock`, variante do `i3lock`, imagem e o comando completo. Não bloqueia, não inicia nada |

O caminho do script passado ao `xss-lock` é o caminho absoluto com que o i3 o chamou (`/home/<usuário>/.config/i3/lockscreen.sh`, o link do Stow). Ele não é resolvido até o checkout, então continua válido se o checkout mudar de lugar e o Stow refizer o link.

## Sessão: identificação dinâmica e validada

Nada fica fixo: nem `c1`, nem UID, nem `DISPLAY`. O id vem de `XDG_SESSION_ID`. Esse valor é definido pelo `pam_systemd` na sessão aberta pelo display manager (ly) e herdado pelo i3. Conferido no Arch físico em 15/12/2026: o ambiente do processo `i3` contém `XDG_SESSION_ID=c1`, `DISPLAY=:0`, `XDG_SESSION_TYPE=x11`, e o processo está em `session-c1.scope`.

`start` e `lock` aceitam o id só quando:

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

**Um `xss-lock` por usuário.** `start` recusa se já existe um processo `xss-lock` do mesmo UID (`pgrep -u UID -x xss-lock`). Dois receberiam os mesmos eventos e iniciariam dois bloqueadores. Na máquina de um único seat, isso equivale a um por sessão. Consequência: enquanto o `xss-lock` de teste iniciado manualmente estiver rodando, `start` recusa, o que é o desejado.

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
- Antes do `exec`, apenas `pgrep` e `i3lock --version` rodam como processos curtos e herdam o descritor por alguns milissegundos. O logind espera no máximo `InhibitDelayMaxSec` (5 s por padrão).

### Variante do i3lock

O `locker` confere `i3lock --version`. O `i3lock-color` responde `version 2.13.c.5`; o i3lock original responde `version 2.15`. Se o binário não for o `i3lock-color`, as opções de tema seriam rejeitadas e o i3lock sairia **sem bloquear**. Nesse caso o script usa `i3lock [--image=…] --color=000000 --nofork`, que o i3lock original aceita. O i3lock original também trata `XSS_SLEEP_LOCK_FD`. Por isso `i3lock-color` passou a constar explicitamente em `packages/arch/aur.txt`.

### Diferenças em relação a `betterlockscreen -l`

O `locker` não executa `prelock`/`postlock` do betterlockscreen, porque `exec` não deixa código depois do `i3lock` e o requisito é não mexer em temporizadores:

| `betterlockscreen -l` | `lockscreen.sh locker` |
|---|---|
| `xset dpms 300` durante o bloqueio e restaura depois (`lock_timeout=300`) | DPMS inalterado: monitor desliga pelo valor do X (600 s) também com a tela bloqueada |
| pausa o `dunst` durante o bloqueio, se ele estiver rodando | não pausa (ver [Riscos residuais](#riscos-residuais)) |
| executa `custom-pre.sh` / `custom-post.sh` em `~/.config/betterlockscreen/` | não executa (não existem no host) |
| recusa com `i3lock already running` (saída 1) | recusa com saída 0 (a tela já está bloqueada; na suspensão, libera o *delay lock* imediatamente) |

## Temporizadores

Os valores são os padrões do servidor X. Nada no repositório os define: não há `xset` nos dotfiles nem no script (verificado pela suíte). Valores conferidos com `xset q` no Arch físico e mantidos:

| Temporizador | Valor |
|---|---|
| Protetor de tela do X (`timeout` / `cycle`) | 600 s / 600 s |
| DPMS (`Standby` / `Suspend` / `Off`) | 600 s / 600 s / 600 s |

Sem notificador (`-n`), o `xss-lock` inicia o bloqueador assim que o protetor de tela ativa. Aos 10 minutos de inatividade a tela bloqueia e o DPMS desliga o monitor.

## Concorrência

Nenhum caminho da configuração inicia um bloqueador fora do `xss-lock`, exceto a contingência de `lock` quando não há `xss-lock` servindo a sessão. Dupla proteção:

1. **No `xss-lock`:** um único processo bloqueador por vez. Eventos com um bloqueador ativo não iniciam outro.
2. **No `locker`:** se já existe um `i3lock` do usuário (de fora do `xss-lock`, por exemplo `betterlockscreen -l` manual ou o serviço antigo ainda habilitado), sai 0 sem iniciar outro. Se o `pgrep` falhar, bloqueia assim mesmo (falha segura).

| Situação | Resultado |
|---|---|
| Bloqueio manual e depois 10 min de inatividade | o `xss-lock` já tem um bloqueador: nada novo |
| Bloqueio por inatividade e depois suspensão | `PrepareForSleep`: nenhum bloqueador novo; o `xss-lock` libera o *delay lock* na hora; suspende bloqueada (validado presencialmente) |
| Suspensão com a tela desbloqueada | o `xss-lock` inicia o bloqueador com o descritor; a suspensão espera a tela ser desenhada (validado presencialmente) |
| Retomar e ficar 10 min sem desbloquear | o bloqueador da suspensão continua; nada novo |
| `$mod+Shift+comma` com a tela já bloqueada | impossível pelo teclado (o `i3lock` capturou o teclado); via `loginctl lock-session`: nada novo |
| Serviço antigo ainda habilitado (depois de um reboot, a máscara `--runtime` some) | o serviço roda depois que o `xss-lock` libera o *delay lock*, encontra o `i3lock` e falha com `i3lock already running` (estado `failed`). Não há segundo bloqueio, mas o serviço deve ser desabilitado (ver [Migração](#migração)) |

## Sinais e eventos

Comportamento do `xss-lock` 0.4.0 (código) com `locker` = `exec i3lock`:

| Evento | O que o `xss-lock` faz | Efeito |
|---|---|---|
| Protetor de tela ativa (inatividade, `xset s activate`) | inicia o bloqueador; `IdleHint` e `LockedHint` = yes | bloqueia |
| Protetor de tela desativa (atividade, `xset s reset`, `xdg-screensaver reset`) | só encerra o notificador (não há) e marca `IdleHint=no` | **nenhum**: o bloqueador continua. O manual diz que a desativação forçada mata o bloqueador; o código 0.4.0 não faz isso. A versão anterior deste documento afirmava o contrário |
| logind `Lock` (`loginctl lock-session`) | inicia o bloqueador, se não houver | bloqueia |
| logind `Unlock` (`loginctl unlock-session`) | SIGTERM ao bloqueador | o `i3lock` termina: **desbloqueia sem senha**. Mesmo comportamento da configuração original do i3 (`xss-lock -- i3lock --nofork`). Exige poder sobre a sessão no logind (o próprio usuário ou root), que já pode matar o `i3lock` diretamente; não é uma fronteira de privilégio nova |
| `PrepareForSleep(true)` | inicia o bloqueador com `XSS_SLEEP_LOCK_FD`, fecha a própria cópia do descritor | suspende depois de a tela estar desenhada |
| `PrepareForSleep(false)` | obtém um novo *delay lock* | — |
| SIGTERM, SIGINT ou **SIGHUP** ao `xss-lock` | SIGTERM ao bloqueador e sai com 0 | **desbloqueia** e deixa a sessão sem bloqueio automático até o próximo login, sem nagbar. O manual descreve SIGHUP como "reinicia o protetor de tela"; no 0.4.0 SIGHUP encerra o `xss-lock`. Não use a receita do manual `killall -HUP xss-lock` (MPlayer) |
| SIGKILL ou falha de asserção no `xss-lock` | não toca no bloqueador | tela continua como estava; sem bloqueio automático daí em diante; o nagbar aparece |
| Fim da sessão X | o `xss-lock` sai ("X connection lost") | normal |
| Bloqueador termina (desbloqueio, erro, sinal) | `LockedHint=no`; registra saída anormal | — |
| SIGTERM entregue ao `locker` antes do `exec` (janela de milissegundos) | — | o script morre sem bloquear; só ocorre num desbloqueio forçado, que pediria desbloqueio de qualquer forma |

## Falhas do bloqueador

O bloqueio falha aberto (a tela fica desbloqueada) nestes casos. Todos existiam também com o betterlockscreen:

| Falha | Sinal visível | Mitigação |
|---|---|---|
| O `i3lock` não consegue capturar teclado/ponteiro (menu ou outro programa com *grab*) | mensagem "Cannot grab pointer/keyboard" na tela; sai com 1 depois de ~10 s; o `xss-lock` registra saída anormal | nenhuma no script; acontece igual com o betterlockscreen |
| `i3lock` ausente | `lockscreen: i3lock not found … screen NOT locked` (saída 127) | `check` mostra `i3lock: NOT INSTALLED`; `i3lock-color` explícito no `aur.txt` |
| Opção rejeitada por uma versão futura do `i3lock-color` | o `i3lock` sai imediatamente | teste de paridade com o `lock()` do betterlockscreen instalado; repetir `tests/run.sh` e o bloqueio manual depois de atualizar `i3lock-color` ou `betterlockscreen` |
| `xss-lock` ausente, sessão inválida, `xss-lock` duplicado, script não vinculado | nagbar no login | `check`; `lock` ainda bloqueia diretamente |
| `xss-lock` morre de forma anormal | nagbar | novo login |

## Condições de corrida

- **Início da sessão.** O `xss-lock` obtém a sessão do logind de forma assíncrona. Um evento que chegue antes disso (suspensão nos primeiros milissegundos do login) aciona o `assert` e derruba o `xss-lock`. O nagbar aparece. A janela é de milissegundos; o protetor de tela só ativa após 600 s.
- **Verificação `pgrep` do `locker`** não é atômica. Dois bloqueadores de fontes diferentes iniciados no mesmo instante podem passar os dois. O segundo não captura o teclado e sai depois de ~10 s, e a tela fica bloqueada pelo primeiro. Só é possível com uma fonte externa ao `xss-lock`, como o serviço antigo ou `betterlockscreen -l` manual.
- **`i3lock` terminando.** Logo após um desbloqueio, o processo `i3lock` (ou seu filho `raise_loop`) pode existir por alguns milissegundos. Um pedido de bloqueio nesse intervalo é recusado como duplicado.
- **Suspensão lenta para desenhar.** Se o `i3lock` levar mais que `InhibitDelayMaxSec` (5 s) para mapear a janela, o logind suspende mesmo assim. O bloqueio termina ao retomar, mas o conteúdo da tela pode aparecer por um instante. Não observado; com a imagem em cache o mapeamento é imediato.
- **`lock` com `xss-lock` travado.** Se `loginctl lock-session` funcionar mas o `xss-lock` não reagir (travado, não morto), o atalho não bloqueia. Não há verificação posterior de `LockedHint`.

## Validação

**Automatizada** (`tests/test_lockscreen.sh`, com fakes de `loginctl`, `pgrep`, `xss-lock` e `i3lock` no sandbox; nada é bloqueado):
- linhas do i3: `start` uma vez por sessão (sem `exec_always`), nagbar, atalho manual via `lock`, papel de parede pelo betterlockscreen, suspensão preservada, nenhum `xss-lock`/`i3lock`/`betterlockscreen -l` direto, nenhum `xset`;
- `start`: argumentos exatos do `xss-lock`, `exec` (mesmo PID), id vindo de `XDG_SESSION_ID`, 12 recusas, uma para cada verificação da tabela de sessão, mais as recusas por `xss-lock` duplicado e ausente;
- `locker`: argumentos completos, `exec` (mesmo PID e mesmo código de saída), descritor de suspensão aberto no `i3lock` e igual ao recebido, fundo preto em oito casos de imagem inválida (incluindo diretório e FIFO), link simbólico e `XDG_CACHE_HOME`, caminho com espaço, recusa de duplicado só para o mesmo usuário, `pgrep` com falha, i3lock original, i3lock ausente;
- `lock`: logind só quando um `xss-lock` serve a sessão; bloqueio direto nos demais casos; nunca um segundo `i3lock`;
- `check` nunca bloqueia; uso inválido sai com 2;
- **paridade de aparência:** executa `init_config` e `lock()` do `/usr/bin/betterlockscreen` instalado no sandbox (i3lock e xset falsos, tema padrão) e compara os argumentos com os do `locker`. É pulado sem betterlockscreen, como no CI;
- `i3 -C` aceita a configuração e rejeita uma diretiva inválida (teste de sanidade). É pulado sem i3.

Testes de mutação (fora da suíte, em cópias descartáveis): 17 alterações no script e na configuração foram detectadas, entre elas remover o `exec`, a recusa de duplicado, a verificação de arquivo regular, a assinatura PNG, a validação de usuário ou de tipo, o `--transfer-sleep-lock` e a sessão dinâmica, além de fechar o descritor de suspensão, mudar uma cor, voltar às linhas antigas e usar `exec_always`.

**Presencial, relatado pelo usuário em 15/12/2026.** Foi testado o comando equivalente executado manualmente, não o script versionado: `xss-lock --verbose --session "$XDG_SESSION_ID" --transfer-sleep-lock -- i3lock --nofork --image=…/lock_dim.png`, com o serviço antigo mascarado via `systemctl mask --runtime`. Resultados: associação à sessão, bloqueio via `loginctl` e via `xset s activate`, inibidor `sleep`/`delay`, suspensão com a tela desbloqueada e já bloqueada, desbloqueio e autenticação, e protetor de tela e DPMS mantidos em 600 s. Todos OK. Registro em `docs/validation.md`.

**Pendente (presencial, depois da auditoria independente):**
1. `~/.config/i3/lockscreen.sh check` sai com 0 e mostra a sessão, `i3lock-color` e a imagem.
2. Depois de um novo login: `pgrep -a xss-lock` mostra exatamente um processo `xss-lock --verbose --session <id> --transfer-sleep-lock -- /home/<usuário>/.config/i3/lockscreen.sh locker`, e nenhum nagbar apareceu.
3. Aparência: `$mod+Shift+comma` mostra a mesma tela de `betterlockscreen -l dim` (relógio, texto, cores, indicador).
4. Inatividade real de 10 min bloqueia; `xset q` continua com 600/600 e DPMS 600 durante e depois.
5. `systemd-inhibit --list` mostra o `xss-lock` com `sleep`/`delay`; suspender desbloqueado e já bloqueado; em ambos, um único `i3lock` (`pgrep -a i3lock`) depois de retomar.
6. `loginctl show-session <id> -p LockedHint` = `yes` bloqueado e `no` depois do desbloqueio.
7. Fundo preto: com `XDG_CACHE_HOME` apontando para um diretório vazio, `lockscreen.sh check` informa `black background`. O cache real não é tocado.
8. Persistência após reboot, já com o serviço antigo desabilitado.

## Migração

A configuração nova depende do arquivo novo `~/.config/i3/lockscreen.sh`. O link de `~/.config/i3/config` aponta para o checkout, então o `git merge` muda a configuração imediatamente, mas o script só existe em `~` depois do Stow. Faça o merge e a vinculação no mesmo passo, antes de qualquer `reload` do i3 ou novo login:

1. Em `~/.dotfiles`, atualize `main` (`git merge --ff-only origin/main`) e rode `scripts/bootstrap.sh --profile essential,development,desktop,system` (dry-run). Esperado: um vínculo novo, `.config/i3/lockscreen.sh`, e nenhum conflito. Aplique só o Stow: a mesma linha com `--apply --skip-packages`.
2. `~/.config/i3/lockscreen.sh check`: saída 0. Enquanto o `xss-lock` de teste estiver rodando, ele aparece como `running for session …`.
3. Encerre a sessão e entre de novo. O `xss-lock` de teste termina com a sessão X; o novo é iniciado pelo i3. Antes do próximo login, deixe o serviço antigo como está: mascarado em runtime até o reboot e habilitado em disco.
4. Faça os passos pendentes 1 a 7 da [Validação](#validação).
5. **Só depois de todos aprovados**, desabilite o serviço antigo, que passa a ser redundante:
   ```bash
   sudo systemctl disable betterlockscreen@"$USER".service   # remove os links de sleep.target.wants e suspend.target.wants
   systemctl is-enabled betterlockscreen@"$USER".service       # esperado: disabled (ou masked-runtime até o reboot)
   ```
   O drop-in local `/etc/systemd/system/betterlockscreen@<usuário>.service.d/` (o `XAUTHORITY` da correção temporária) fica sem efeito com o serviço desabilitado. Removê-lo é opcional e manual.
6. Reboot e passo pendente 8. Depois do reboot, `systemctl --failed` não deve listar `betterlockscreen@…`.

Por que não desabilitar antes: se a configuração nova falhar no primeiro login, o serviço antigo continua bloqueando na suspensão depois de um reboot. Sem ele, e com o `xss-lock` fora do ar, nada bloquearia.

Nada disso é feito pelo bootstrap nem pelo instalador: serviços do sistema continuam manuais (`docs/ARCHITECTURE.md`).

## Rollback

- **Sessão atual sem bloqueio** (nagbar no login): inicie o comando validado manualmente:
  ```bash
  xss-lock --session "$XDG_SESSION_ID" --transfer-sleep-lock -- i3lock --nofork --image="$HOME/.cache/betterlockscreen/current/lock_dim.png" &
  ```
  O bloqueio manual por `$mod+Shift+comma` continua funcionando sem `xss-lock`: o `lock` bloqueia diretamente.
- **Voltar à configuração anterior:** em `~/.dotfiles`, `git revert <commit desta PR>` (ou merge de um revert) e novo login. O link `~/.config/i3/lockscreen.sh` fica órfão e não é usado. Para removê-lo, confira que é um link (`test -L ~/.config/i3/lockscreen.sh`) e apague só o link com `rm`. Se o serviço já foi desabilitado: `sudo systemctl enable betterlockscreen@"$USER".service`. Ele depende do drop-in com `XAUTHORITY` para acessar o X e falha com `i3lock already running` quando a tela já está bloqueada (os dois defeitos que motivaram esta mudança).

## Riscos residuais

- **Notificações sobre a tela bloqueada:** o `dunst` não é pausado. Hoje ele não roda no host; se passar a rodar, notificações podem aparecer sobre o `i3lock`.
- **DPMS durante o bloqueio** fica em 600 s, em vez dos 300 s que o betterlockscreen aplicava.
- **Tema duplicado:** os valores do `betterlockscreenrc` estão copiados no script. Uma mudança no arquivo não se propaga; use o comando de comparação acima.
- **Desbloqueio forçado** por `loginctl unlock-session` ou por um sinal ao `xss-lock` (incluindo SIGHUP) desbloqueia sem senha, como na configuração padrão do i3. Exige o mesmo usuário ou root.
- **Falha aberta** se o `i3lock` não capturar o teclado, se o `xss-lock` morrer ou se uma atualização do `i3lock-color` rejeitar uma opção (ver [Falhas](#falhas-do-bloqueador)).
- **Asserção do `xss-lock` 0.4.0** num evento durante os primeiros milissegundos da sessão.
- **Um `xss-lock` por usuário:** num segundo seat ou display X do mesmo usuário, `start` recusaria.
- **Validação presencial** foi do comando equivalente, não do script versionado; os itens pendentes acima cobrem a diferença (aparência completa, `check`, atalho via logind, reboot).

## Fora do escopo

Esta configuração não mexe em:
- temporizadores do X e do DPMS;
- serviços systemd (a desabilitação do serviço antigo é manual, passo 5 da migração);
- `betterlockscreenrc`;
- instalador Arch.
