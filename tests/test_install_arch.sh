#!/bin/bash
# install-arch.sh on fixtures and mocks only. No real disk is ever read
# beyond mocked lsblk/findmnt; every destructive command is a recording mock
# and must never be called — not even when every check passes.

. "$(dirname "$0")/lib/assert.sh"

DESTRUCTIVE="wipefs sgdisk sfdisk fdisk parted partprobe udevadm dd mkfs.fat mkfs.ext4 mkfs.btrfs mkswap mount umount pacstrap genfstab arch-chroot grub-install efibootmgr cryptsetup timedatectl hwclock"
ID="ata-TESTDISK_SN123"
DISKARG="/dev/disk/by-id/$ID"

setup_live() {
    t_sandbox
    t_restrict_path
    SR="$T_TMP/sysroot"
    mkdir -p "$SR/run/archiso" "$SR/sys/firmware/efi" "$SR/proc" "$SR/dev/disk/by-id" \
             "$SR/usr/share/zoneinfo/America" "$SR/mnt" "$MOCK_FIX/lsblk" "$MOCK_FIX/findmnt"
    printf '64\n' > "$SR/sys/firmware/efi/fw_platform_size"
    touch "$SR/usr/share/zoneinfo/America/Sao_Paulo"
    printf 'Filename\tType\tSize\tUsed\tPriority\n' > "$SR/proc/swaps"
    touch "$SR/dev/sda"
    ln -s ../../sda "$SR/dev/disk/by-id/$ID"
    mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt'
    disk_fixture disk 256060514304 SN123 0
    printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\nNAME="/dev/sda1" TYPE="part" MOUNTPOINT="" FSTYPE="vfat" MAJ:MIN="8:1"\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="ext4" MAJ:MIN="8:2"\n' > "$MOCK_FIX/lsblk/sda.tree"
    export INSTALL_ARCH_TEST_SYSROOT="$SR"
    INST="$T_REPO/scripts/install-arch.sh"
}

mounts() {
    # mounts "MAJ:MIN SOURCE TARGET"... -> whole mount table seen by findmnt
    printf '%s\n' "$@" > "$MOCK_FIX/findmnt/all"
}

disk_fixture() {
    # disk_fixture TYPE SIZE SERIAL RO
    printf 'NAME="sda" TYPE="%s" SIZE="%s" SERIAL="%s" RO="%s" RM="0" MODEL="Test Disk"\n' "$1" "$2" "$3" "$4" > "$MOCK_FIX/lsblk/sda.disk"
}

ARGS="--disk $DISKARG --confirm-serial SN123 --hostname testhost --username tester --timezone America/Sao_Paulo"

run_inst() {
    # The installer only ever runs against a fixture SYSROOT inside the
    # sandbox: with it set, apply refuses even with the gate released.
    t_within_sandbox "${INSTALL_ARCH_TEST_SYSROOT:-}" || t_abort "installer run without a sandbox SYSROOT"
    # shellcheck disable=SC2086
    out=$(bash "$INST" "$@" < /dev/null 2>&1); rc=$?
}

no_destructive() {
    # shellcheck disable=SC2086
    calls=$(t_forbidden_calls $DESTRUCTIVE sudo)
    assert_eq "" "$calls" "$1: no destructive command called"
}

# --------------------------------------------------------------- usage ---
setup_live
run_inst --help
assert_eq 0 "$rc" "--help exits 0"
assert_contains "$out" "DESTRUCTIVE: erases --disk" "--help marks apply as destructive"
assert_contains "$out" "apply is DESTRUCTIVE: it erases the whole disk" "--help explains what apply erases"
assert_contains "$out" "interactive terminal" "--help states apply needs an interactive terminal"
assert_contains "$out" 'type "ERASE <serial>" exactly' "--help states the typed confirmation"
assert_contains "$out" "plan is read-only" "--help states plan changes nothing"
assert_not_contains "$out" "BLOCKED" "--help no longer describes apply as blocked"
run_inst
assert_eq 2 "$rc" "no command is a usage error"
run_inst install $ARGS
assert_eq 2 "$rc" "unknown command is a usage error"

usage_case() {
    # usage_case DESCRIPTION ARGS...
    local d="$1"; shift
    run_inst plan "$@"
    assert_eq 2 "$rc" "usage: $d"
}
usage_case "missing --disk" --confirm-serial SN123 --hostname h --username u --timezone America/Sao_Paulo
usage_case "missing --confirm-serial" --disk "$DISKARG" --hostname h --username u --timezone America/Sao_Paulo
usage_case "missing --timezone" --disk "$DISKARG" --confirm-serial SN123 --hostname h --username u
usage_case "raw /dev/sda refused" --disk /dev/sda --confirm-serial SN123 --hostname h --username u --timezone America/Sao_Paulo
usage_case "raw /dev/nvme0n1 refused" --disk /dev/nvme0n1 --confirm-serial SN123 --hostname h --username u --timezone America/Sao_Paulo
usage_case "partition id refused" --disk "$DISKARG-part1" --confirm-serial SN123 --hostname h --username u --timezone America/Sao_Paulo
usage_case "path traversal refused" --disk "/dev/disk/by-id/../../sda" --confirm-serial SN123 --hostname h --username u --timezone America/Sao_Paulo
usage_case "password argument refused" $ARGS --password secret
usage_case "root password argument refused" $ARGS --root-password=secret
usage_case "invalid hostname" --disk "$DISKARG" --confirm-serial SN123 --hostname "Bad_Host" --username u --timezone America/Sao_Paulo
usage_case "username root" --disk "$DISKARG" --confirm-serial SN123 --hostname h --username root --timezone America/Sao_Paulo
usage_case "invalid username" --disk "$DISKARG" --confirm-serial SN123 --hostname h --username 'u;id' --timezone America/Sao_Paulo
usage_case "invalid timezone" --disk "$DISKARG" --confirm-serial SN123 --hostname h --username u --timezone 'UTC;id'
usage_case "invalid locale" $ARGS --locale 'en_US'
usage_case "invalid hardware" $ARGS --hardware amd
usage_case "unknown option" $ARGS --force
assert_not_contains "$(t_log)" "secret" "password values never reach any command"
no_destructive "usage errors"

export MOCK_UNAME_S=Darwin
run_inst plan $ARGS
assert_eq 3 "$rc" "macOS host refused"
export MOCK_UNAME_S=Linux MOCK_UNAME_M=aarch64
run_inst plan $ARGS
assert_eq 3 "$rc" "aarch64 refused (ARM VM does not validate x86_64)"
unset MOCK_UNAME_S MOCK_UNAME_M

# ----------------------------------------------------------- valid plan ---
setup_live
run_inst plan $ARGS
assert_eq 0 "$rc" "valid plan exits 0"
assert_contains "$out" "PLAN ONLY" "plan mode labelled"
assert_contains "$out" "wipefs --all $DISKARG" "plan targets the by-id path"
assert_contains "$out" "sgdisk --zap-all $DISKARG" "partitioning uses the by-id path"
assert_contains "$out" "mkfs.fat -F 32 -n EFI $DISKARG-part1" "ESP by-id partition"
assert_contains "$out" "mkfs.ext4 -L archroot $DISKARG-part2" "root by-id partition"
assert_not_contains "$out" "mkfs.ext4 -L archroot /dev/sda" "no raw device names in destructive commands"
assert_contains "$out" "pacstrap -K /mnt base linux linux-firmware grub" "pacstrap uses install-base"
assert_contains "$out" " zsh git stow gvim" "pacstrap includes essential"
assert_not_contains "$out" "intel-ucode" "no Intel packages unless selected"
assert_contains "$out" "/dev/sda1 /dev/sda2" "partitions to be destroyed are listed"
assert_contains "$out" "passwd tester" "user password is interactive"
assert_contains "$out" "passwd --lock root" "root locked"
assert_contains "$out" "visudo --check" "sudoers drop-in validated"
assert_contains "$out" "grub-install --target=x86_64-efi" "GRUB UEFI"
assert_not_contains "$out" "RequiredForOnline=no" "Ethernet required by default"
assert_contains "$out" "Plan only: nothing was changed." "plan states no change"
assert_not_contains "$out" "Notes:" "no environment notes in a valid live fixture"
no_destructive "valid plan"

run_inst plan $ARGS --hardware intel
assert_contains "$out" "intel-ucode" "--hardware intel adds microcode"
no_destructive "plan with options"

# Plan outside the live ISO: informational notes, still no change.
t_rm "$SR/run/archiso"
t_rm "$SR/sys/firmware/efi/fw_platform_size"
run_inst plan $ARGS
assert_eq 0 "$rc" "plan outside live ISO still prints"
assert_contains "$out" "apply would refuse: not running from the Arch Linux live ISO" "not-live noted"
assert_contains "$out" "apply would refuse: not booted in 64-bit UEFI" "non-UEFI noted"
run_inst apply $ARGS
assert_eq 4 "$rc" "apply outside live ISO refused"
assert_contains "$out" "not running from the Arch Linux live ISO" "apply refusal explains live requirement"
no_destructive "outside live"

# ------------------------------------------------------ disk refusals ---
refuse() {
    # refuse DESCRIPTION EXPECTED-TEXT (fixtures prepared by the caller)
    run_inst plan $ARGS
    assert_eq 1 "$rc" "refuses: $1"
    assert_contains "$out" "$2" "reason: $1"
    no_destructive "$1"
}

setup_live; t_rm "$SR/dev/disk/by-id/$ID"
refuse "unknown disk id" "disk identifier not found"

setup_live; disk_fixture disk 256060514304 OTHER 0
refuse "serial mismatch" "serial mismatch"

setup_live; disk_fixture disk 256060514304 "" 0
refuse "disk without serial" "reports no serial"

setup_live; disk_fixture part 256060514304 SN123 0
refuse "partition instead of disk" "not a whole disk"

setup_live; disk_fixture loop 256060514304 SN123 0
refuse "loop device" "not a whole disk"

setup_live; disk_fixture disk 256060514304 SN123 1
refuse "read-only disk" "read-only"

setup_live; disk_fixture disk 8589934592 SN123 0
refuse "disk smaller than 20 GiB" "smaller than 20 GiB"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="/home" FSTYPE="ext4" MAJ:MIN="8:2"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "mounted partition (lsblk)" "is mounted at /home"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:2 /dev/sda2 /home'
refuse "mounted partition (findmnt)" "/dev/sda2 is mounted"

setup_live; printf '/dev/sda2 partition 8G 0 -2\n' >> "$SR/proc/swaps"
refuse "active swap" "active swap"

setup_live; mounts '0:20 airootfs /' '8:1 /dev/sda1 /run/archiso/bootmnt'
refuse "live boot medium" "live boot medium"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="LVM2_member" MAJ:MIN="8:2"\nNAME="/dev/mapper/vg-root" TYPE="lvm" MOUNTPOINT="" FSTYPE="ext4" MAJ:MIN="254:0"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "LVM" "not supported"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="crypto_LUKS" MAJ:MIN="8:2"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "LUKS" "crypto_LUKS"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\nNAME="/dev/md0" TYPE="raid1" MOUNTPOINT="" FSTYPE="" MAJ:MIN="9:0"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "RAID" "raid1"

setup_live; t_rm "$SR/dev/disk/by-id/$ID"; touch "$SR/dev/dm-0"; ln -s ../../dm-0 "$SR/dev/disk/by-id/$ID"
refuse "device-mapper target" "unexpected device"

setup_live; t_rm "$MOCK_FIX/lsblk/sda.disk"
refuse "unreadable device" "lsblk cannot read"

setup_live; t_rm "$SR/usr/share/zoneinfo/America/Sao_Paulo"
refuse "unknown timezone" "unknown timezone"

# ----------------------------------------------------------------- apply ---
setup_live
run_inst apply $ARGS
assert_eq 4 "$rc" "apply as non-root refused"
assert_contains "$out" "must run as root" "non-root refusal explained"
no_destructive "apply non-root"

t_fake_cmd id 0
run_inst apply $ARGS
assert_eq 4 "$rc" "apply with every check passing is still refused (test SYSROOT)"
assert_contains "$out" "destructive path is BLOCKED" "block reason printed"
assert_contains "$out" "Nothing was changed" "block states no change"
no_destructive "apply fully valid"

# The block is code, not configuration.
# Released after the VM validation recorded in docs/validation.md (rounds
# 4 and 5, code of 99a4c97). A fixture SYSROOT keeps apply refused, so no
# test can reach the destructive path.
assert_contains "$(grep -n 'readonly DESTRUCTIVE_PATH_VALIDATED=' "$INST")" "DESTRUCTIVE_PATH_VALIDATED=1" "gate constant is 1 (released after VM validation)"
assert_eq 1 "$(grep -cxF 'if [ "$DESTRUCTIVE_PATH_VALIDATED" != "1" ] || [ -n "$SYSROOT" ]; then' "$INST")" "apply check refuses whenever a test SYSROOT is set"
gates=$(grep -v '^ *#' "$INST" | grep -c 'DESTRUCTIVE_PATH_VALIDATED')
assert_eq 2 "$gates" "gate used only by its readonly definition and the apply check"
assert_eq "" "$(grep -nE -- '--noconfirm|curl |wget |/dev/sd[a-z]\b|/dev/nvme[0-9]' "$INST" | grep -v '^ *#' | grep -v 'never /dev/sdX' | grep -v 'raw /dev' || true)" "no --noconfirm, downloads or hard-coded raw devices"

# ------------------------------------------- H01: failed safety queries ---
# Missing or unusable information is never read as "no risk".
setup_live; t_rm "$MOCK_FIX/lsblk/sda.tree"
refuse "H01 lsblk tree query fails" "cannot list partitions and holders"

setup_live; : > "$MOCK_FIX/lsblk/sda.tree"
refuse "H01 lsblk tree empty" "no device tree"

setup_live; printf 'NAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="ext4" MAJ:MIN="8:2"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "H01 lsblk tree without the disk line" "does not start with the disk itself"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\ngarbage\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "H01 lsblk tree unparseable" "unparseable lsblk output"

setup_live; printf 'NAME="sdb" TYPE="disk" SIZE="256060514304" SERIAL="SN123" RO="0" RM="0" MODEL="x"\n' > "$MOCK_FIX/lsblk/sda.disk"
refuse "H01 lsblk disk answer names another device" "unexpected data"

setup_live; t_rm "$MOCK_FIX/findmnt/all"
refuse "H01 findmnt fails" "findmnt failed"

setup_live; : > "$MOCK_FIX/findmnt/all"
refuse "H01 findmnt empty" "empty mount table"

setup_live; mounts '8:17 /dev/sdb1 /run/archiso/bootmnt'
refuse "H01 mount table without root" "no root (/) entry"

setup_live; mounts '0:20 airootfs /' 'garbage'
refuse "H01 findmnt unparseable" "unparseable findmnt output"

setup_live; t_rm "$SR/proc/swaps"
refuse "H01 /proc/swaps unreadable" "cannot read /proc/swaps"

setup_live; printf 'something else\n/dev/sda2 partition 8G 0 -2\n' > "$SR/proc/swaps"
refuse "H01 /proc/swaps malformed" "cannot read /proc/swaps"

setup_live; : > "$SR/proc/swaps"
refuse "H01 /proc/swaps empty" "cannot read /proc/swaps"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:45 /dev/sda2[/@home] /home'
refuse "H01 btrfs subvolume mount of a target partition" "/dev/sda2 is mounted"

# ------------------- device identity: major:minor and resolved aliases ---
# Mount sources may be aliases of the target's partitions; the device number
# (findmnt MAJ:MIN) and the resolved /dev symlink both identify them.
alias_link() {
    # alias_link by-uuid/NAME TARGET-NODE -> $SR/dev/disk/by-uuid/NAME -> ../../NODE
    mkdir -p "$SR/dev/disk/${1%/*}"
    touch "$SR/dev/$2"
    ln -s "../../$2" "$SR/dev/disk/$1"
}

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:2 /dev/root /home'
refuse "devno: partition mounted under an alias name (/dev/root)" "/dev/sda2 is mounted at /home (device 8:2)"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:0 /dev/whole /srv'
refuse "devno: whole disk mounted under another name" "/dev/sda is mounted at /srv (device 8:0)"

setup_live; alias_link by-uuid/abcd sda2
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:45 /dev/disk/by-uuid/abcd[/@home] /home'
refuse "alias: btrfs subvolume through /dev/disk/by-uuid (anonymous devno)" "/dev/sda2 is mounted at /home"

setup_live; alias_link by-partlabel/root sda2; mkdir -p "$SR/dev/mapper"; ln -s ../disk/by-partlabel/root "$SR/dev/mapper/chain"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:46 /dev/mapper/chain /data'
refuse "alias: chain of symlinks resolved to the kernel name" "/dev/sda2 is mounted at /data"

setup_live; alias_link by-label/ARCH_202612 sda1
mounts '0:20 airootfs /' '0:50 /dev/disk/by-label/ARCH_202612 /run/archiso/bootmnt'
refuse "alias: boot medium mounted through /dev/disk/by-label" "/dev/sda1 is the live boot medium"

setup_live; mounts '0:20 airootfs /' '8:1 /dev/sr9 /run/archiso/bootmnt'
refuse "devno: boot medium with the same device number" "/dev/sda1 is the live boot medium"

setup_live; mounts '8:2 /dev/root /' '8:17 /dev/sdb1 /run/archiso/bootmnt'
refuse "devno: running root on a target partition" "/dev/sda2 holds the running root filesystem"

setup_live; alias_link by-uuid/swp sda2; printf '/dev/disk/by-uuid/swp partition 8G 0 -2\n' >> "$SR/proc/swaps"
refuse "alias: swap listed through a /dev/disk alias" "/dev/sda2 is active swap"

setup_live; mkdir -p "$SR/dev/disk/by-uuid"; ln -s swq "$SR/dev/disk/by-uuid/swp"; ln -s swp "$SR/dev/disk/by-uuid/swq"
printf '/dev/disk/by-uuid/swp partition 8G 0 -2\n' >> "$SR/proc/swaps"
refuse "alias: unresolvable swap device" "cannot resolve the swap device /dev/disk/by-uuid/swp"

setup_live; mkdir -p "$SR/dev/disk/by-uuid"; ln -s loop2 "$SR/dev/disk/by-uuid/loop1"; ln -s loop1 "$SR/dev/disk/by-uuid/loop2"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:47 /dev/disk/by-uuid/loop1 /data'
refuse "alias: unresolvable symlink loop" "cannot resolve the mounted device /dev/disk/by-uuid/loop1"

# Broken aliases: an alias whose final destination is missing (or is not a
# device under /dev) is never taken for an unrelated device.
setup_live; mkdir -p "$SR/dev/disk/by-uuid"; ln -s ../../sdz9 "$SR/dev/disk/by-uuid/gone"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:45 /dev/disk/by-uuid/gone[/@home] /home'
refuse "broken alias: mount source pointing to a missing node" "cannot resolve the mounted device /dev/disk/by-uuid/gone"

setup_live; mkdir -p "$SR/dev/disk/by-uuid"; ln -s gone2 "$SR/dev/disk/by-uuid/mid"; ln -s ../../nothere "$SR/dev/disk/by-uuid/gone2"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:46 /dev/disk/by-uuid/mid /data'
refuse "broken alias: chain ending in a dangling link" "cannot resolve the mounted device /dev/disk/by-uuid/mid"

setup_live; mkdir -p "$SR/dev/disk/by-uuid"; ln -s ../../ "$SR/dev/disk/by-uuid/dir"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:47 /dev/disk/by-uuid/dir /data'
refuse "broken alias: alias pointing to a directory" "cannot resolve the mounted device /dev/disk/by-uuid/dir"

setup_live; mkdir -p "$SR/dev/disk/by-uuid" "$SR/run"; touch "$SR/run/fake"; ln -s /run/fake "$SR/dev/disk/by-uuid/outside"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:48 /dev/disk/by-uuid/outside /data'
refuse "broken alias: absolute target outside /dev" "cannot resolve the mounted device /dev/disk/by-uuid/outside"

setup_live; mkdir -p "$SR/dev/disk/by-uuid"; ln -s ../../sdz9 "$SR/dev/disk/by-uuid/swapgone"
printf '/dev/disk/by-uuid/swapgone partition 8G 0 -2\n' >> "$SR/proc/swaps"
refuse "broken alias: swap entry" "cannot resolve the swap device /dev/disk/by-uuid/swapgone"

setup_live; mkdir -p "$SR/dev/disk/by-label"; ln -s ../../sr9 "$SR/dev/disk/by-label/ARCH_GONE"
mounts '0:20 airootfs /' '0:50 /dev/disk/by-label/ARCH_GONE /run/archiso/bootmnt'
refuse "broken alias: live boot medium" "cannot resolve the mounted device /dev/disk/by-label/ARCH_GONE"

# --disk alias to a missing node: refused before lsblk is even asked, even
# if lsblk would answer for that name.
setup_live; t_rm "$SR/dev/disk/by-id/$ID"; ln -s ../../sdz "$SR/dev/disk/by-id/$ID"
sed 's/"sda"/"sdz"/' "$MOCK_FIX/lsblk/sda.disk" > "$MOCK_FIX/lsblk/sdz.disk"
sed 's|/dev/sda|/dev/sdz|g' "$MOCK_FIX/lsblk/sda.tree" > "$MOCK_FIX/lsblk/sdz.tree"
refuse "broken alias: --disk pointing to a missing node" "cannot resolve $DISKARG to an existing block device"

# Valid chains still resolve: relative and absolute hops, several levels.
setup_live; mkdir -p "$SR/dev/disk/by-uuid" "$SR/dev/disk/by-path"; touch "$SR/dev/sda2"
ln -s ../by-path/p2 "$SR/dev/disk/by-uuid/hop1"; ln -s /dev/disk/by-path/p2b "$SR/dev/disk/by-path/p2"; ln -s ../../sda2 "$SR/dev/disk/by-path/p2b"
mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '0:49 /dev/disk/by-uuid/hop1 /data'
refuse "valid chain (relative, absolute, relative) resolves to the target" "/dev/sda2 is mounted at /data"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:x /dev/sdc1 /data'
refuse "findmnt MAJ:MIN malformed" "unparseable findmnt output"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '/dev/sdc1 /data'
refuse "findmnt line without MAJ:MIN" "unparseable findmnt output"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="8:0"\nNAME="/dev/sda1" TYPE="part" MOUNTPOINT="" FSTYPE="vfat"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "lsblk tree without MAJ:MIN" "unparseable lsblk output"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ:MIN="0:5"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "lsblk tree with an anonymous (major 0) device number" "unparseable lsblk output"

# No false positive: other devices, their aliases, numbers that only share a
# prefix (8:20 is not 8:2), and the --shell spelling MAJ_MIN.
setup_live; alias_link by-uuid/other sdb4; alias_link by-label/ARCH sr0
mounts '0:20 airootfs /' '11:0 /dev/disk/by-label/ARCH /run/archiso/bootmnt' '8:20 /dev/disk/by-uuid/other /data' '0:48 /dev/sdb4[/@x] /x' '8:21 /dev/sdb5 /y'
printf 'Filename\tType\tSize\tUsed\tPriority\n/dev/zram0 partition 8G 0 100\n' > "$SR/proc/swaps"
printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE="" MAJ_MIN="8:0"\nNAME="/dev/sda1" TYPE="part" MOUNTPOINT="" FSTYPE="vfat" MAJ_MIN="8:1"\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="ext4" MAJ_MIN="8:2"\n' > "$MOCK_FIX/lsblk/sda.tree"
run_inst plan $ARGS
assert_eq 0 "$rc" "devno/alias: other devices and their aliases are not the target"
assert_not_contains "$out" "is mounted" "devno/alias: no false mount report"
no_destructive "devno/alias: unrelated mounts"

setup_live; mounts '0:20 airootfs /'
run_inst plan $ARGS
assert_eq 0 "$rc" "H01 live without boot medium mount: plan still prints"
assert_contains "$out" "apply would refuse: live boot medium not found" "H01 unknown boot medium noted in plan"
t_fake_cmd id 0
run_inst apply $ARGS
assert_eq 4 "$rc" "H01 live without boot medium mount: apply refused"
assert_contains "$out" "live boot medium not found" "H01 apply refusal names the unknown boot medium"
no_destructive "H01 unknown boot medium"

setup_live; t_mock id
run_inst apply $ARGS
assert_eq 4 "$rc" "H01 apply refused when the user id cannot be read"
assert_contains "$out" "must run as root" "H01 unknown uid is not root"
no_destructive "H01 unknown uid"

# --------------------------------------------- H02: busy /mnt target ---
setup_live; touch "$SR/mnt/leftover"
refuse "H02 /mnt not empty" "/mnt is not empty"

setup_live; t_rm "$SR/mnt"
refuse "H02 /mnt missing" "/mnt does not exist"

setup_live; t_rm "$SR/mnt"; mkdir -p "$T_TMP/elsewhere"; ln -s "$T_TMP/elsewhere" "$SR/mnt"
refuse "H02 /mnt is a symlink" "/mnt is a symlink"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:33 /dev/sdc1 /mnt'
refuse "H02 something mounted on /mnt" "mounted at /mnt or below: /mnt"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:33 /dev/sdc1 /mnt/boot'
refuse "H02 submount below /mnt" "mounted at /mnt or below: /mnt/boot"

setup_live; mounts '0:20 airootfs /' '8:17 /dev/sdb1 /run/archiso/bootmnt' '8:33 /dev/sdc1 /mnt2' '8:34 /dev/sdc2 /media/mnt'
run_inst plan $ARGS
assert_eq 0 "$rc" "H02 /mnt2 and /media/mnt are not /mnt"
no_destructive "H02 similar paths"

reval=$(sed -n '/^# Re-validate immediately before the first destructive command./,/^fi$/p' "$INST")
assert_contains "$reval" "read_mounts" "H01/H02 re-validation re-reads the mount table"
assert_contains "$reval" "validate_disk" "H01/H02 re-validation re-checks the disk"
assert_contains "$reval" "validate_target" "H02 re-validation re-checks /mnt"

# ------------------------------- M03: every manifest checked on its own ---
setup_live
t_repo_copy "$T_TMP/repo"
INST="$T_TMP/repo/scripts/install-arch.sh"
printf 'Bad_Name\n' >> "$T_TMP/repo/packages/arch/install-base.txt"
run_inst plan $ARGS
assert_eq 1 "$rc" "M03 invalid install-base.txt fails although essential.txt is valid"
assert_contains "$out" "invalid manifest $T_TMP/repo/packages/arch/install-base.txt" "M03 failing manifest named"
assert_not_contains "$out" "pacstrap" "M03 no plan printed with an invalid manifest"
cp "$T_REPO/packages/arch/install-base.txt" "$T_TMP/repo/packages/arch/install-base.txt"
printf '# only a comment\n' > "$T_TMP/repo/packages/arch/essential.txt"
run_inst plan $ARGS
assert_eq 1 "$rc" "M03 empty essential.txt fails"
assert_contains "$out" "empty manifest" "M03 empty manifest named"
cp "$T_REPO/packages/arch/essential.txt" "$T_TMP/repo/packages/arch/essential.txt"
printf 'Bad_Name\n' >> "$T_TMP/repo/packages/arch/hardware-intel.txt"
run_inst plan $ARGS
assert_eq 0 "$rc" "M03 hardware-intel.txt not read without --hardware intel"
run_inst plan $ARGS --hardware intel
assert_eq 1 "$rc" "M03 invalid hardware-intel.txt fails with --hardware intel"
no_destructive "M03 manifests"

# ----------------------------------------- M04: network-online policy ---
setup_live
run_inst plan $ARGS
eth=$(printf '%s\n' "$out" | sed -n '/write \/mnt\/etc\/systemd\/network\/20-ethernet.network/,/write /p')
wifi=$(printf '%s\n' "$out" | sed -n '/write \/mnt\/etc\/systemd\/network\/25-wireless.network/,/write /p')
assert_contains "$eth" "RequiredForOnline=routable" "M04 Ethernet counts for network-online (routable)"
assert_contains "$wifi" "RequiredForOnline=routable" "M04 Wi-Fi counts for network-online (routable)"
assert_contains "$out" "write /mnt/etc/systemd/system/systemd-networkd-wait-online.service.d/10-any.conf" "M04 wait-online drop-in written in the target"
assert_contains "$out" "| ExecStart=/usr/lib/systemd/systemd-networkd-wait-online --any" "M04 wait-online succeeds when any link is routable"
assert_not_contains "$out" "RequiredForOnline=no" "M04 no link is excluded (all-excluded makes wait-online time out)"
run_inst plan $ARGS --ethernet-optional
assert_eq 2 "$rc" "M04 --ethernet-optional removed (it broke wired-only machines)"
no_destructive "M04 network"

t_done
