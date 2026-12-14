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
  [--locale en_US.UTF-8] [--keymap us] [--hardware intel]
```

O plano imprime todos os comandos, na ordem exata, sempre com o caminho `by-id`:

1. `timedatectl set-ntp true` (live)
2. `wipefs --all`, `sgdisk --zap-all`, GPT com ESP de 1 GiB (`ef00`) e raiz (`8304`), `partprobe`, `udevadm settle`
3. `mkfs.fat -F 32` (ESP), `mkfs.ext4` (raiz)
4. montagem em `/mnt` e `/mnt/boot` (`fmask/dmask=0077`)
5. `pacstrap -K /mnt` com `install-base.txt` + `essential.txt` (+ `hardware-intel.txt`)
6. `genfstab -U`
7. timezone, `hwclock`, `locale.gen`/`locale.conf`, `vconsole.conf`, `hostname`
8. rede **somente no alvo**: `20-ethernet.network`, `25-wireless.network`, drop-in `systemd-networkd-wait-online.service.d/10-any.conf`, `resolv.conf` stub, `systemctl enable` de networkd/resolved/timesyncd/iwd
9. usuário no grupo `wheel` com zsh, `/etc/sudoers.d/10-wheel` validado por `visudo --check`, `passwd` **interativo**, root bloqueado
10. GRUB `x86_64-efi` e `grub-mkconfig` (microcode Intel detectado automaticamente)
11. `umount -R /mnt`

Senhas nunca são argumentos (`--password*` é recusado). Não há disco padrão, nem heurística de "primeiro disco", nem nomes `/dev/sdX`.

### Política de rede (`network-online.target`)

Comportamento do `systemd-networkd-wait-online` (conferido no código do systemd): sem opções, espera **todos** os links gerenciados com `RequiredForOnline` diferente de `no` e exige pelo menos um online; links com `RequiredForOnline=no` são ignorados e, se **todos** forem `no`, não sobra link para esperar e o serviço expira (120 s). Com `--any`, basta **um** link exigido ficar online.

Política gravada no alvo:

| Arquivo | Conteúdo relevante |
|---|---|
| `20-ethernet.network` (`en*`, `eth*`) | `RequiredForOnline=routable` |
| `25-wireless.network` (`wl*`) | `RequiredForOnline=routable` |
| `systemd-networkd-wait-online.service.d/10-any.conf` | `ExecStart=` vazio + `ExecStart=/usr/lib/systemd/systemd-networkd-wait-online --any` |

| Máquina | Resultado |
|---|---|
| Só cabo (sem Wi-Fi ou sem credenciais) | online quando a Ethernet fica roteável |
| Laptop só Wi-Fi (cabo desconectado) | online quando o Wi-Fi fica roteável; Ethernet sem carrier não bloqueia |
| Ambos | o primeiro link roteável libera `network-online.target` |

A antiga opção `--ethernet-optional` (Ethernet `RequiredForOnline=no`) foi removida: numa máquina só cabeada ela não deixava nenhum link exigido e o wait-online expirava. Serviços que dependem de uma interface específica devem declarar isso no próprio serviço.

## Proteções

| Verificação | plan | apply |
|---|---|---|
| Linux x86_64 | recusa (3) | recusa (3) |
| ISO live (`/run/archiso` + raiz `airootfs`) | nota | recusa (4) |
| UEFI 64-bit | nota | recusa (4) |
| `/dev/disk/by-id`, disco inteiro, serial confere, ≥ 20 GiB, RW | recusa (1) | recusa (4) |
| Montado (lsblk **e** findmnt, inclusive subvolumes `dev[/subvol]`), swap, mídia de boot, raiz em uso — cada nó do disco é comparado pelo nome do kernel, pelo alias `/dev` resolvido (`/dev/disk/by-*`, cadeias de symlinks) **e** pelo `MAJ:MIN` | recusa (1) | recusa (4) |
| Alias (`--disk`, origem de montagem, mídia de boot ou swap) que não termina num dispositivo de bloco existente sob `/dev`: link quebrado, cadeia terminando em link quebrado, destino diretório ou fora de `/dev`, laço, > 16 saltos; `MAJ:MIN` ausente ou malformado no `findmnt` ou no `lsblk` | recusa (1) | recusa (4) |
| Consulta de segurança falhou ou devolveu dados inutilizáveis (`lsblk` do disco ou da árvore, `findmnt`, tabela sem `/`, `/proc/swaps`) | recusa (1) | recusa (4) |
| ISO live sem `/run/archiso/bootmnt` montado (mídia de boot não identificável, ex.: `copytoram`) | nota | recusa (4) |
| `/mnt` inexistente, symlink, não vazio, ou com algo montado em `/mnt` ou abaixo | recusa (1) | recusa (4) |
| Cada manifesto (`install-base`, `essential`, `hardware-intel`) lido e validado separadamente; vazio ou inválido | recusa (1) | recusa (1) |
| LVM/RAID/LUKS/multipath/dm | recusa (1) | recusa (4) |
| root | — | recusa (4) |
| Bloqueio de validação em VM | — | **recusa (4)** |
| Confirmação digitada `ERASE <serial>` | — | (após desbloqueio) |
| Revalidação (tabela de montagens, disco e `/mnt`) imediatamente antes de destruir | — | (após desbloqueio) |

Gravações de arquivo no modo apply só são permitidas sob `/mnt` (verificado no código).

## Validação em VM descartável

Rodada 1 executada pelo usuário sobre o commit `eb27391` (QEMU/KVM x86_64, UEFI, QCOW2 32 GiB, serial `ARCHLAB001`), com a instalação efetiva feita apenas numa cópia temporária com `DESTRUCTIVE_PATH_VALIDATED=1`: resultados em `docs/validation.md`. A identificação de dispositivos montados mudou depois dela (`MAJ:MIN` e aliases resolvidos): repita os testes negativos — inclusive um disco montado por `/dev/disk/by-uuid/…` — antes de liberar o apply.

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
4. Testes negativos na VM: segundo disco montado (pelo nome e por alias `/dev/disk/by-*`), disco com LUKS, swap ativa, serial errado, caminho fora de `/dev/disk/by-id`, mídia de instalação, `/mnt` ocupado.

## Liberar o apply

Somente depois do roteiro acima ter sucesso: um commit dedicado que muda `readonly DESTRUCTIVE_PATH_VALIDATED=0` para `1`, com o registro da VM (versão da ISO, data, resultados) no corpo do commit, revisado em PR. Os testes continuam provando que a sandbox de testes nunca libera o apply.

## Recuperação de falha parcial

Ver `docs/recovery.md#instalador`. Como o alvo é um disco dedicado e vazio, a recuperação é reiniciar a partir do passo de partição, ou montar o que existe (`mount /dev/disk/by-id/…-part2 /mnt; mount …-part1 /mnt/boot`) e retomar do passo que falhou.
