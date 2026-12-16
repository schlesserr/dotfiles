# dotfiles

Ambiente pessoal reproduzível para Arch Linux (Xorg/i3) e macOS (Apple Silicon), vinculado com GNU Stow (`--no-folding`).

```sh
git clone git@github.com:schlesserr/dotfiles.git ~/.dotfiles
cd ~/.dotfiles
scripts/doctor.sh                 # diagnóstico somente leitura
scripts/bootstrap.sh              # plano (dry-run)
scripts/bootstrap.sh --apply      # pacotes + links, após confirmação
```

Prefira o bootstrap a um `stow .` manual: ele aplica as exclusões por plataforma (i3 só no Arch, `rex-yubikey` só no macOS), recusa conflitos e recusa vincular arquivos que o Git não rastreia (um `stow .` manual vincularia também arquivos locais ignorados, como `.env` ou `.vim/plugged/`).

| Documento | Conteúdo |
|---|---|
| `docs/bootstrap.md` | perfis, manifestos, doctor, bootstrap, testes, matriz de validação |
| `docs/ARCHITECTURE.md` | objetivos, layout, fronteiras de confiança, decisões |
| `docs/inventory.md` | inventário classificado e divergências |
| `docs/validation.md` | registro das validações: automatizadas (suíte, CI) e manuais (máquinas físicas, VM) |
| `docs/install-arch.md` | instalador Arch (caminho destrutivo liberado após validação em VM; só para disco dedicado no live ISO) |
| `docs/recovery.md` | rollback, falhas, reconciliação, `base.sh` |
| `docs/lockscreen.md` | política de bloqueio de tela no Arch/i3 (`xss-lock` supervisionado por `.config/i3/lockscreen.sh`; `check`/`preflight`; validação pelo worktree, migração e rollback) |
| `docs/rex-yubikey.md` | encaminhamento de YubiKey via Rex (macOS) |
| `docs/roadmap.md` | PRs concluídas e escopo das próximas (ambiente gráfico, pacotes, sistema, segurança, CI condicional) |

`base.sh` é obsoleto e inseguro: não execute (ver `docs/recovery.md`).
