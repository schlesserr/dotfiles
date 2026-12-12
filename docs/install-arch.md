# Instalador Arch (`scripts/install-arch.sh`)

Substitui o antigo `base.sh` para **instalações novas**. Não serve para manter o sistema existente (use `scripts/bootstrap.sh`).

> **Status: caminho destrutivo BLOQUEADO.** `plan` funciona; `apply` executa todas as verificações e recusa.
> Não há flag nem variável de ambiente que libere o bloqueio. Liberar exige um commit revisado após validação numa VM x86_64 descartável (ver "Liberar o apply").

## Requisitos do alvo

- ISO oficial do Arch Linux (verifique a assinatura da ISO), boot em **UEFI 64-bit**, arquitetura **x86_64**.
- Um disco inteiro dedicado, identificado por `/dev/disk/by-id/…` e com número de série legível (`lsblk -o NAME,SERIAL,SIZE,MODEL`).
- Rede no ambiente live (cabo, ou `iwctl` para Wi-Fi). Credenciais de Wi-Fi nunca são gravadas pelo script.
- Não suportado (recusado): Apple Silicon/ARM, BIOS legado, LVM, RAID, LUKS, multipath, device-mapper, discos com algo montado, swap ativa, mídia de boot do live, disco do sistema em execução, discos < 20 GiB.

## Uso

```sh
lsblk -o NAME,SIZE,SERIAL,MODEL,TYPE,MOUNTPOINTS
ls -l /dev/disk/by-id/ | grep -v part
scripts/install-arch.sh plan \
  --disk /dev/disk/by-id/nvme-EXEMPLO_SERIAL \
  --confirm-serial SERIAL \
  --hostname archlinux --username usuario --timezone America/Sao_Paulo \
  [--locale en_US.UTF-8] [--keymap us] [--hardware intel] [--ethernet-optional]
```

O plano imprime todos os comandos, na ordem exata, sempre com o caminho `by-id`:

1. `timedatectl set-ntp true` (live)
2. `wipefs --all`, `sgdisk --zap-all`, GPT com ESP de 1 GiB (`ef00`) e raiz (`8304`), `partprobe`, `udevadm settle`
3. `mkfs.fat -F 32` (ESP), `mkfs.ext4` (raiz)
4. montagem em `/mnt` e `/mnt/boot` (`fmask/dmask=0077`)
5. `pacstrap -K /mnt` com `install-base.txt` + `essential.txt` (+ `hardware-intel.txt`)
6. `genfstab -U`
7. timezone, `hwclock`, `locale.gen`/`locale.conf`, `vconsole.conf`, `hostname`
8. rede **somente no alvo**: `20-ethernet.network`, `25-wireless.network`, `resolv.conf` stub, `systemctl enable` de networkd/resolved/timesyncd/iwd
9. usuário no grupo `wheel` com zsh, `/etc/sudoers.d/10-wheel` validado por `visudo --check`, `passwd` **interativo**, root bloqueado
10. GRUB `x86_64-efi` e `grub-mkconfig` (microcode Intel detectado automaticamente)
11. `umount -R /mnt`

Senhas nunca são argumentos (`--password*` é recusado). Não há disco padrão, nem heurística de "primeiro disco", nem nomes `/dev/sdX`.

### Política de Ethernet opcional

`--ethernet-optional` grava `[Link] RequiredForOnline=no` no perfil Ethernet: útil quando o Wi-Fi é a conexão principal e o cabo pode estar desconectado (evita a falha do `systemd-networkd-wait-online`). Não é o padrão: em desktops cabeados, `network-online.target` deve continuar esperando a Ethernet. Alternativas para outros perfis: `RequiredForOnline=routable` só na interface principal, ou `systemd-networkd-wait-online --any` via drop-in do serviço.

## Proteções

| Verificação | plan | apply |
|---|---|---|
| Linux x86_64 | recusa (3) | recusa (3) |
| ISO live (`/run/archiso` + raiz `airootfs`) | nota | recusa (4) |
| UEFI 64-bit | nota | recusa (4) |
| `/dev/disk/by-id`, disco inteiro, serial confere, ≥ 20 GiB, RW | recusa (1) | recusa (4) |
| Montado (lsblk **e** findmnt), swap, mídia de boot, raiz em uso | recusa (1) | recusa (4) |
| LVM/RAID/LUKS/multipath/dm | recusa (1) | recusa (4) |
| root | — | recusa (4) |
| Bloqueio de validação em VM | — | **recusa (4)** |
| Confirmação digitada `ERASE <serial>` | — | (após desbloqueio) |
| Revalidação do disco imediatamente antes de destruir | — | (após desbloqueio) |

Gravações de arquivo no modo apply só são permitidas sob `/mnt` (verificado no código).

## Validação em VM descartável (pendente)

Somente numa VM x86_64 descartável, com disco virtual vazio, sem dados do usuário, **nunca no host**. Exemplo com QEMU/OVMF (num host x86_64; emulação em Apple Silicon deve ser identificada como emulação):

```sh
qemu-img create -f qcow2 disposable.qcow2 32G
qemu-system-x86_64 -enable-kvm -m 4G -cpu host \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
  -drive if=pflash,format=raw,file=OVMF_VARS.copy.fd \
  -drive file=disposable.qcow2,if=none,id=d0 -device nvme,drive=d0,serial=VMTEST001 \
  -cdrom archlinux-x86_64.iso -boot d
```

O `serial=` dá ao disco virtual um `/dev/disk/by-id/nvme-…_VMTEST001`. Roteiro:

1. No live da VM: copiar o repositório (ex.: `git clone` HTTPS só leitura ou `scp`), rodar `plan` e conferir cada comando.
2. Executar os comandos do plano manualmente, em ordem, anotando divergências.
3. Reiniciar a VM, conferir boot, rede (`networkctl`, `resolvectl`), login, `sudo`, `scripts/doctor.sh`, `scripts/bootstrap.sh` (dry-run e apply).
4. Testes negativos na VM: segundo disco montado, disco com LUKS, swap ativa, serial errado.

## Liberar o apply

Somente depois do roteiro acima ter sucesso: um commit dedicado que muda `readonly DESTRUCTIVE_PATH_VALIDATED=0` para `1`, com o registro da VM (versão da ISO, data, resultados) no corpo do commit, revisado em PR. Os testes continuam provando que a sandbox de testes nunca libera o apply.

## Recuperação de falha parcial

Ver `docs/recovery.md#instalador`. Como o alvo é um disco dedicado e vazio, a recuperação é reiniciar a partir do passo de partição, ou montar o que existe (`mount /dev/disk/by-id/…-part2 /mnt; mount …-part1 /mnt/boot`) e retomar do passo que falhou.
