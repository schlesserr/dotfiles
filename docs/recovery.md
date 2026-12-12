# Recuperação e rollback

Nenhum script deste repositório apaga arquivos do usuário, remove pacotes ou reescreve histórico. Tudo abaixo são passos **manuais**, com o efeito descrito antes.

## Dotfiles (Stow)

- **Desfazer os links** criados a partir de um checkout (remove apenas links que apontam para ele; arquivos reais não são tocados):
  ```sh
  cd ~/.dotfiles
  stow -n -v -D --dir="$PWD" --target="$HOME" .   # simular primeiro
  stow -D --dir="$PWD" --target="$HOME" .
  ```
  Em Arch acrescente `--ignore='^\.local/bin/rex-yubikey$'`; no macOS `--ignore='^\.config/i3(/.*)?$' --ignore='^\.config/i3status(/.*)?$'`, para espelhar o bootstrap.
- **Conflitos**: o bootstrap aborta sem criar nenhum link e lista os caminhos. Resolva movendo o arquivo para um backup seu (ex.: `mv ~/.zshrc ~/.zshrc.pre-stow`; sufixos `.pre-stow` e `.bak` são ignorados pelo Stow) e rode o bootstrap de novo. Nunca use `--adopt`: ele copia o arquivo local para dentro do repositório.
- `~/.config`, `~/.vim` e `~/.local/bin` devem ser diretórios reais (`--no-folding`). Se algum virou symlink, o doctor reporta FAIL; substitua o link por um diretório real antes de reaplicar.

## Falha durante `bootstrap.sh --apply`

- Saída diferente de zero e mensagem `Step failed`. O log fica em `~/.local/state/dotfiles/bootstrap-*.log`.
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
2. Conferir que as duas regras locais estão no `.stowrc` do PR (com aspas):
   `git -C ~/.dotfiles show origin/main:.stowrc | grep -E 'packages|scripts'`
3. Descartar a versão local de `.stowrc` (o conteúdo já está no PR e no patch):
   `git -C ~/.dotfiles restore .stowrc`
4. Atualizar: `git -C ~/.dotfiles switch main && git -C ~/.dotfiles pull --ff-only`
5. Verificar: `cd ~/.dotfiles && scripts/doctor.sh --profile essential,development,desktop,system` e `scripts/bootstrap.sh --profile essential,development,desktop,system` (dry-run; esperado: nada a vincular, apenas `xss-lock` a instalar).
6. Opcional, após conferir: remover o worktree de desenvolvimento (`git -C ~/.dotfiles worktree remove ~/Projects/dotfiles-reproducible`) e as branches locais `feat/reproducible-environment` e `feat/reproducible-environment-wt` (`git branch -d`, que recusa se não estiverem mescladas).

## `systemd-networkd-wait-online` (Arch)

Situação conhecida: Ethernet `enp0s31f6` sem carrier e `RequiredForOnline=yes`; Wi-Fi roteável; Tailscale funcional. O drop-in criado manualmente `/etc/systemd/network/20-ethernet.network.d/10-optional.conf` (`[Link]` / `RequiredForOnline=no`) ainda **não foi testado após reboot**. O doctor trata a falha como WARN.

Validação (usuário, no próximo reboot, somente leitura):

```sh
systemctl status systemd-networkd-wait-online.service --no-pager
networkctl status enp0s31f6 --no-pager | grep -iE 'state|required'
networkctl list --no-pager
```

Reverter (se necessário): remover o drop-in, `sudo networkctl reload`. A política "Ethernet opcional" é contextual (laptop com Wi-Fi como alternativa); não é aplicada automaticamente em lugar nenhum — no instalador é a opção `--ethernet-optional`.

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
