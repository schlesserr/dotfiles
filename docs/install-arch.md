# Instalador Arch (`scripts/install-arch.sh`)

Substitui o antigo `base.sh` para **instalações novas**. Não serve para manter o sistema existente (use `scripts/bootstrap.sh`).

> **Status: caminho destrutivo LIBERADO** no commit `5573e55` (`DESTRUCTIVE_PATH_VALIDATED=1`), após validação em VM x86_64 descartável do código de `99a4c97` (ver "Liberar o apply" e `docs/validation.md`).
> `apply` executa todas as verificações, revalida tudo imediatamente antes de destruir e exige a confirmação digitada `ERASE <serial>` num terminal interativo, no live ISO, como root. Não há flag nem variável de ambiente que pule essas verificações.
> Validado somente em VM. Nunca foi executado em hardware físico, nem em instalação nova com rede só Wi-Fi ou mista.
> O cabeçalho, os comentários e o `--help` do script descrevem o estado liberado: `apply` é marcado como destrutivo e o texto explica a confirmação interativa. Essa correção é só de texto (ver "Alterações após a liberação").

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
| Trava de validação em VM (`DESTRUCTIVE_PATH_VALIDATED`) | — | liberada em `5573e55`; com `SYSROOT` de teste definido (sandbox da suíte) continua **recusa (4)** |
| Fora do live ISO ou sem terminal interativo | — | recusa (4) |
| Confirmação digitada `ERASE <serial>` | — | obrigatória |
| Revalidação (tabela de montagens, disco e `/mnt`) imediatamente antes de destruir | — | obrigatória |

Gravações de arquivo no modo apply só são permitidas sob `/mnt` (verificado no código).

## Validação em VM descartável

Executada pelo usuário em três rodadas, sempre com a instalação efetiva feita apenas numa cópia temporária do instalador com `DESTRUCTIVE_PATH_VALIDATED=1` (resultados em `docs/validation.md`):

- rodada 1, commit `eb27391`, VM `ARCHLAB001` (QEMU/KVM x86_64, UEFI, QCOW2 32 GiB);
- rodada 4, commit `99a4c97`, VM `ARCHLAB002` (x86_64, UEFI 64 bits, ISO live real): plano válido; alias quebrado, serial incorreto, `/dev/vda`, DVD-ROM e `/mnt` não vazio recusados; disco montado por UUID identificado pelo caminho resolvido e por `MAJ:MIN`; instalação completa, boot, rede e sistema aprovados;
- rodada 5, instalador de `99a4c97`, VM `ARCHLAB003` (QEMU/KVM x86_64, UEFI 64 bits, disco de 24 GiB), trava em `0`: disco-alvo com LUKS2 fechado e swap ativa no disco-alvo recusados.

As três VMs usaram a ISO Arch Linux 2026.12.01; validações em 14/12/2026.

Roteiro usado na validação e exigido de novo depois de qualquer mudança no código validado. Somente numa VM x86_64 descartável, com disco virtual vazio, sem dados do usuário, **nunca no host**. Exemplo com QEMU/OVMF (num host x86_64; emulação em Apple Silicon deve ser identificada como emulação):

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

**Liberado** no commit `5573e55`, autorizado pelo usuário em 14/12/2026 depois de atendidos os oito critérios abaixo. A liberação é uma decisão do usuário, feita por um commit dedicado revisado em PR. Nada a automatiza.

### Critérios

| # | Critério | Estado (14/12/2026, após a rodada 5) |
|---|---|---|
| 1 | Suíte completa e CI (Arch, macOS Bash 3.2, ShellCheck) verdes no commit validado | atendido: run `49217300531` em `99a4c97` |
| 2 | Auditoria independente sem bloqueador aberto | atendido: quarta auditoria |
| 3 | Instalação completa numa VM x86_64 UEFI descartável, a partir de ISO live real, com o **mesmo** código do instalador, alterando só a trava numa cópia temporária | atendido: `ARCHLAB002`, `99a4c97` |
| 4 | Sistema instalado: boot pelo GRUB, montagens por UUID, rede (DHCP, gateway, DNS), drop-in `--any`, `pacman -Dk`, usuário em `wheel` com `sudo`, root bloqueado, nenhum serviço com falha | atendido: `ARCHLAB002` |
| 5 | Recusas em VM: serial incorreto, caminho fora de `/dev/disk/by-id`, mídia de instalação, `/mnt` ocupado, alias quebrado, disco montado por alias, trava em `0` | atendido: `ARCHLAB001` e `ARCHLAB002` |
| 6 | Recusas em VM: disco-alvo com LUKS; swap ativa no disco-alvo | atendido: `ARCHLAB003` (LUKS2 fechado; swap de 24 GiB ativa) |
| 7 | Registro da VM: versão da ISO, data, resultados | atendido: ISO 2026.12.01, 14/12/2026, `docs/validation.md` (rodadas 4 e 5) e corpo do commit de liberação |
| 8 | Nenhuma mudança no código validado entre `99a4c97` e a liberação, exceto a trava | atendido: blobs idênticos em `137746b`; conferido de novo no commit de liberação |

O comportamento de rede em instalações só Wi-Fi ou mistas não foi validado; não bloqueia a liberação, mas é um risco residual (`docs/validation.md`).

### Commit de liberação

Arquivos lidos pelo instalador e blobs validados em `99a4c97`:

| Arquivo | Blob |
|---|---|
| `scripts/install-arch.sh` | `505424b4640b6524de4c10306cfda8aeecc74181` (antes da troca da trava) |
| `scripts/lib/common.sh` | `1621dd0d8eaeb9f05552807082f4b40a4b9d3e97` |
| `packages/arch/install-base.txt` | `25e3f6d9e5e66db7304f8b66c4ed8d678de653be` |
| `packages/arch/essential.txt` | `648c9e00f8e854257a6fb70223ca4b73764f23e8` |
| `packages/arch/hardware-intel.txt` | `4b6e4e515f8f1c9d4c1dbd183091945dec2ee1d8` |

Blob de `scripts/install-arch.sh` depois da liberação (`5573e55`): `b7aa4fadaaa9954bcda032f03408ab40bb884b26`. Os outros quatro arquivos não mudaram.

O commit de liberação (`5573e55`):

1. muda apenas `readonly DESTRUCTIVE_PATH_VALIDATED=0` para `1` em `scripts/install-arch.sh`;
2. atualiza a asserção da constante em `tests/test_install_arch.sh` (agora `gate constant is 1`). Os demais testes continuam provando que a sandbox nunca executa o apply: a linha exata da trava exige `SYSROOT` vazio, e `run_inst` aborta se o `SYSROOT` de teste não estiver dentro da sandbox;
3. traz no corpo o registro da VM (ISO, data, resultados) e a referência a `docs/validation.md`.

Conferência antes do commit: `git diff 99a4c97 -- scripts/install-arch.sh scripts/lib/common.sh packages/arch/install-base.txt packages/arch/essential.txt packages/arch/hardware-intel.txt` deve mostrar só a linha da trava. Qualquer outra diferença invalida os critérios 3 a 6 e exige nova validação em VM.

## Alterações após a liberação

A validação em VM vale para a **lógica** do instalador de `99a4c97`. Toda mudança futura se encaixa numa de duas classes.

### Exclusivamente textual: não exige nova VM

São só estas:

- linhas de comentário de `scripts/install-arch.sh` (começam com `#`, fora de heredocs de dados);
- o conteúdo do heredoc `HELP` de `usage()`, que é o texto do `--help`;
- documentação (`docs/`, `README.md`).

Exige suíte completa e CI verdes. Também exige provar que a parte executável não mudou, comparando o script sem comentários e sem o corpo do `--help`:

```sh
strip() { git show "${1}:scripts/install-arch.sh" | awk '/^    cat <<.HELP.$/{print; h=1; next} h && /^HELP$/{h=0} !h && !/^[[:space:]]*#/'; }
diff <(strip 99a4c97) <(strip HEAD)    # só a linha da trava (0 -> 1)
git diff 99a4c97 HEAD -- scripts/lib/common.sh packages/arch/install-base.txt packages/arch/essential.txt packages/arch/hardware-intel.txt    # vazio
```

O `strip` só é confiável enquanto nenhum outro heredoc do script tiver linhas iniciadas por `#`. Hoje os heredocs `FINDMNT`, `LSBLK`, `SWAPS` e `NODES` não têm nenhuma; confira com `git diff -U0` se as linhas alteradas fora de comentários estão todas no `HELP`.

### Funcional: exige nova validação em VM

É qualquer outra alteração. Isso inclui:

- condições, comandos executados ou impressos no plano, códigos de saída;
- mensagens de erro e de recusa (`err`, `dot_die`, `printf` fora do `--help`), que os testes verificam e o usuário lê para decidir;
- arquivos gravados no alvo;
- `scripts/lib/common.sh` e os três manifestos Arch;
- a própria trava.

Uma mudança funcional invalida os critérios 3 a 6 e exige repetir o roteiro em VM antes de publicar. Se a VM falhar, volte a trava para `0` num commit dedicado.

### Histórico

| Commit | Classe | Blob de `scripts/install-arch.sh` | Verificação |
|---|---|---|---|
| `99a4c97` | validado em VM | `505424b4640b6524de4c10306cfda8aeecc74181` | `ARCHLAB002`, `ARCHLAB003` |
| `5573e55` | liberação (só a trava) | `b7aa4fadaaa9954bcda032f03408ab40bb884b26` | diff de uma linha contra `99a4c97` |
| commit seguinte a `2abec99` | exclusivamente textual (cabeçalho, comentários, `--help`) | `4bc867157c9af3daacb9b6a882548a33e9a7e1c1` | `strip` idêntico ao de `5573e55`; linhas não comentadas alteradas só no `HELP` |

## Recuperação de falha parcial

Ver `docs/recovery.md#instalador`. Como o alvo é um disco dedicado e vazio, a recuperação é reiniciar a partir do passo de partição, ou montar o que existe (`mount /dev/disk/by-id/…-part2 /mnt; mount …-part1 /mnt/boot`) e retomar do passo que falhou.
