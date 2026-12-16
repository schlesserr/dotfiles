# Recuperação e rollback

Nenhum script deste repositório apaga arquivos do usuário, remove pacotes ou reescreve histórico. Tudo abaixo são passos **manuais**, com o efeito descrito antes.

## Dotfiles (Stow)

- **Desfazer os links** criados a partir de um checkout (remove apenas links que apontam para ele; arquivos reais não são tocados). Os comandos abaixo isolam o Stow de `~/.stowrc`/`~/.stow-global-ignore` como os scripts fazem (`HOME=/dev/null`, executado a partir de `/`, alvo explícito):
  ```sh
  D="$HOME/.dotfiles" T="$HOME"
  (cd / && HOME=/dev/null stow -n -v -D --no-folding --dir="$D" --target="$T" .)   # simular primeiro
  (cd / && HOME=/dev/null stow -D --no-folding --dir="$D" --target="$T" .)
  ```
  Em Arch acrescente `--ignore='^\.local/bin/rex-yubikey$'`; no macOS `--ignore='^\.config/i3(/.*)?$' --ignore='^\.config/i3status(/.*)?$'`, para espelhar o bootstrap. Se preferir rodar `stow` sem isolamento, confira antes se `~/.stowrc` existe e não contém `--adopt`.
- **Conflitos**: o bootstrap aborta sem criar nenhum link e lista os caminhos. Resolva movendo o arquivo para um backup seu (ex.: `mv ~/.zshrc ~/.zshrc.pre-stow`; sufixos `.pre-stow` e `.bak` são ignorados pelo Stow) e rode o bootstrap de novo. Nunca use `--adopt`: ele copia o arquivo local para dentro do repositório.
- `~/.config`, `~/.vim` e `~/.local/bin` devem ser diretórios reais (`--no-folding`). Se algum virou symlink, o doctor reporta FAIL; substitua o link por um diretório real antes de reaplicar.

## Falha durante `bootstrap.sh --apply`

- Saída diferente de zero e mensagem `Step failed`. O log fica em `~/.local/state/dotfiles/bootstrap-*.log`.
- Saída 1 com "final doctor reported FAIL": as fases rodaram, mas o ambiente ainda não está completo (ex.: pacote AUR pendente). Corrija os itens `[FAIL]` impressos e rode de novo.
- Saída 1 com "package query failed": o `pacman -T` não respondeu (banco ilegível, lock). Nada foi alterado; resolva o pacman (ex.: outra instância em execução) e rode de novo.
- Corrija a causa e rode o mesmo comando: pacotes já instalados são pulados (`--needed` / `brew bundle`), links já corretos não mudam.
- Não há rollback automático de pacotes. Para remover algo instalado, consulte o log e decida manualmente; no Arch, prefira não remover dependências compartilhadas sem revisar `pacman -Qi`.

## Reconciliar o checkout ativo do Arch com este PR

Estado encontrado em 12/12/2026 no `~/.dotfiles` do Arch (não alterado por este trabalho):

- branch local `feat/reproducible-environment` em `504d2d4`, igual à `main`;
- `.stowrc` modificado e não commitado (as duas regras `packages/` e `scripts/`, já incluídas — e entre aspas — neste PR);
- `dotfiles-handoff.md` não rastreado no topo do repositório.

**Cuidado até o merge:** com o `.stowrc` atual do checkout ativo, um `stow .` vincularia `~/dotfiles-handoff.md` (simulado em cópia temporária). Não rode `stow` lá antes do merge, ou mova o arquivo para fora do repositório.

Depois do merge do PR, um passo por vez:

1. Guardar a alteração local como patch (cópia de segurança, nada é descartado):
   `git -C ~/.dotfiles diff .stowrc > ~/stowrc-local.patch`
2. Atualizar a referência remota antes de consultá-la (o `origin/main` local fica desatualizado até um fetch; pede a YubiKey, pois o remote é SSH):
   `git -C ~/.dotfiles fetch origin`
   Conferir que a `main` remota já contém o merge e que as duas regras locais estão no `.stowrc` (com aspas):
   `git -C ~/.dotfiles log --oneline -3 origin/main`
   `git -C ~/.dotfiles show origin/main:.stowrc | grep -E 'packages|scripts'`
3. Descartar a versão local de `.stowrc` (o conteúdo já está no PR e no patch):
   `git -C ~/.dotfiles restore .stowrc`
4. Atualizar sem nova consulta à rede (usa o que o passo 2 trouxe): `git -C ~/.dotfiles switch main && git -C ~/.dotfiles merge --ff-only origin/main`
5. Verificar: `cd ~/.dotfiles && scripts/doctor.sh --profile essential,development,desktop,system` e `scripts/bootstrap.sh --profile essential,development,desktop,system` (dry-run; esperado: nada a vincular e nada a instalar; o `xss-lock` já está instalado desde 14/12/2026).
6. Opcional, após conferir: remover o worktree de desenvolvimento (`git -C ~/.dotfiles worktree remove ~/Projects/dotfiles-reproducible`) e as branches locais `feat/reproducible-environment` e `feat/reproducible-environment-wt` (`git branch -d`, que recusa se não estiverem mescladas).

## `systemd-networkd-wait-online` (Arch)

Situação conhecida: Ethernet `enp0s31f6` sem carrier; Wi-Fi roteável; Tailscale funcional. O wait-online original falhava após o timeout de 120 s. O doctor trata a falha como WARN.

Estado em 14/12/2026 (alteração manual do usuário, fora do repositório; registro em `docs/validation.md`, rodada 4): `systemd-networkd-wait-online --any --timeout=10` retornou 0; um override do serviço com `ExecStart` usando `--any` foi instalado; o serviço, iniciado isoladamente, ficou `active (exited)` com `status=0/SUCCESS`, sem serviços com falha e com a conexão remota preservada. O comportamento **após reboot físico não foi validado**. O estado do drop-in anterior `/etc/systemd/network/20-ethernet.network.d/10-optional.conf` (`RequiredForOnline=no`) não foi relatado: com o override `--any` ele deixa de ser necessário.

Estado em 16/12/2026 (registro em `docs/validation.md`, rodada 11): depois de um reboot físico, o serviço com o override `--any` concluiu em 4 s com `status=0/SUCCESS`, o Wi-Fi conectou e nenhum serviço ficou com falha. O estado do drop-in `10-optional.conf` continua não relatado.

Validação (usuário, depois de um reboot, somente leitura; feita em 16/12/2026):

```sh
systemctl cat systemd-networkd-wait-online.service --no-pager    # override --any efetivo
systemctl status systemd-networkd-wait-online.service --no-pager
systemctl --failed --no-pager
networkctl status enp0s31f6 --no-pager | grep -iE 'state|required'
networkctl list --no-pager
```

Reverter (se necessário): remover o drop-in, `sudo networkctl reload`.

Análise da política (auditoria M04, conferida no código do systemd): o wait-online ignora links com `RequiredForOnline=no` e, se todos forem `no`, expira. Neste laptop o drop-in deixa o Wi-Fi (`RequiredForOnline=routable`) como único link exigido, o que é correto **enquanto houver Wi-Fi configurado**; numa máquina só cabeada a mesma receita faria o wait-online expirar. Alternativa robusta para os dois casos, usada pelo instalador em instalações novas (manual aqui, nada é aplicado automaticamente neste host):

```ini
# /etc/systemd/system/systemd-networkd-wait-online.service.d/10-any.conf
[Service]
ExecStart=
ExecStart=/usr/lib/systemd/systemd-networkd-wait-online --any
```

Com ela, o drop-in `RequiredForOnline=no` da Ethernet deixa de ser necessário (Ethernet e Wi-Fi exigidos, basta um roteável). Aplicar exige `sudo systemctl daemon-reload` e validação após reboot com os comandos acima.

## `base.sh`

- Rastreado pelo Git em 3 commits; contém **1 linha** com padrão de senha (atribuição ou pipe para `passwd`/`chpasswd`). O conteúdo não foi exibido nem copiado neste trabalho; a confirmação de que é um segredo real cabe ao usuário.
- Já é ignorado pelo Stow e não é usado por nenhum script novo. Nunca execute.
- Plano recomendado, em etapas separadas desta PR:
  1. Se a senha for real, **trocá-la** em todo lugar onde tenha sido usada (rotação é o que neutraliza o vazamento).
  2. PR separada com `git rm base.sh` (o fluxo foi substituído por `scripts/install-arch.sh`).
  3. O histórico continua contendo o arquivo (repositório privado). Reescrever histórico/force-push **não** está planejado; se desejado, é uma decisão à parte, coordenada com todos os clones (Mac e Arch).

## Instalador

Falha parcial numa instalação nova (após a liberação do apply): o disco-alvo é dedicado, então é seguro recomeçar do passo de partição; ou montar `…-part2` em `/mnt` e `…-part1` em `/mnt/boot` e retomar do passo que falhou, conferindo o plano. Sem boot: inicie a ISO, monte como acima, `arch-chroot /mnt` e refaça `grub-install`/`grub-mkconfig`.

## Reverter este PR

`git revert -m 1 <merge>` na `main` restaura o estado anterior dos arquivos. Os links existentes continuam válidos, porque este PR não renomeia nem move dotfiles.
