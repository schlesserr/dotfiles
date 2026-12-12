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
             "$SR/usr/share/zoneinfo/America" "$MOCK_FIX/lsblk" "$MOCK_FIX/findmnt"
    printf '64\n' > "$SR/sys/firmware/efi/fw_platform_size"
    touch "$SR/usr/share/zoneinfo/America/Sao_Paulo"
    printf 'Filename\tType\tSize\tUsed\tPriority\n' > "$SR/proc/swaps"
    touch "$SR/dev/sda"
    ln -s ../../sda "$SR/dev/disk/by-id/$ID"
    printf 'airootfs\n' > "$MOCK_FIX/findmnt/_"
    printf 'airootfs\n/dev/sdb1\n' > "$MOCK_FIX/findmnt/all"
    printf '/dev/sdb1\n' > "$MOCK_FIX/findmnt/_run_archiso_bootmnt"
    disk_fixture disk 256060514304 SN123 0
    printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE=""\nNAME="/dev/sda1" TYPE="part" MOUNTPOINT="" FSTYPE="vfat"\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="ext4"\n' > "$MOCK_FIX/lsblk/sda.tree"
    export INSTALL_ARCH_TEST_SYSROOT="$SR"
    INST="$T_REPO/scripts/install-arch.sh"
}

disk_fixture() {
    # disk_fixture TYPE SIZE SERIAL RO
    printf 'NAME="sda" TYPE="%s" SIZE="%s" SERIAL="%s" RO="%s" RM="0" MODEL="Test Disk"\n' "$1" "$2" "$3" "$4" > "$MOCK_FIX/lsblk/sda.disk"
}

ARGS="--disk $DISKARG --confirm-serial SN123 --hostname testhost --username tester --timezone America/Sao_Paulo"

run_inst() {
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
assert_contains "$out" "BLOCKED" "--help states the blocked apply"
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

run_inst plan $ARGS --hardware intel --ethernet-optional
assert_contains "$out" "intel-ucode" "--hardware intel adds microcode"
assert_contains "$out" "RequiredForOnline=no" "--ethernet-optional writes the optional policy"
no_destructive "plan with options"

# Plan outside the live ISO: informational notes, still no change.
rm -rf "$SR/run/archiso"
rm -f "$SR/sys/firmware/efi/fw_platform_size"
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

setup_live; rm "$SR/dev/disk/by-id/$ID"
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

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE=""\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="/home" FSTYPE="ext4"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "mounted partition (lsblk)" "is mounted at /home"

setup_live; printf 'airootfs\n/dev/sda2\n' > "$MOCK_FIX/findmnt/all"
refuse "mounted partition (findmnt)" "/dev/sda2 is mounted"

setup_live; printf '/dev/sda2 partition 8G 0 -2\n' >> "$SR/proc/swaps"
refuse "active swap" "active swap"

setup_live; printf '/dev/sda1\n' > "$MOCK_FIX/findmnt/_run_archiso_bootmnt"
refuse "live boot medium" "live boot medium"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE=""\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="LVM2_member"\nNAME="/dev/mapper/vg-root" TYPE="lvm" MOUNTPOINT="" FSTYPE="ext4"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "LVM" "not supported"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE=""\nNAME="/dev/sda2" TYPE="part" MOUNTPOINT="" FSTYPE="crypto_LUKS"\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "LUKS" "crypto_LUKS"

setup_live; printf 'NAME="/dev/sda" TYPE="disk" MOUNTPOINT="" FSTYPE=""\nNAME="/dev/md0" TYPE="raid1" MOUNTPOINT="" FSTYPE=""\n' > "$MOCK_FIX/lsblk/sda.tree"
refuse "RAID" "raid1"

setup_live; rm "$SR/dev/disk/by-id/$ID"; touch "$SR/dev/dm-0"; ln -s ../../dm-0 "$SR/dev/disk/by-id/$ID"
refuse "device-mapper target" "unexpected device"

setup_live; rm -f "$MOCK_FIX/lsblk/sda.disk"
refuse "unreadable device" "lsblk cannot read"

setup_live; rm -f "$SR/usr/share/zoneinfo/America/Sao_Paulo"
refuse "unknown timezone" "unknown timezone"

# ----------------------------------------------------------------- apply ---
setup_live
run_inst apply $ARGS
assert_eq 4 "$rc" "apply as non-root refused"
assert_contains "$out" "must run as root" "non-root refusal explained"
no_destructive "apply non-root"

t_fake_cmd id 0
run_inst apply $ARGS
assert_eq 4 "$rc" "apply with every check passing is still refused"
assert_contains "$out" "destructive path is BLOCKED" "block reason printed"
assert_contains "$out" "Nothing was changed" "block states no change"
no_destructive "apply fully valid"

# The block is code, not configuration.
assert_contains "$(grep -n 'readonly DESTRUCTIVE_PATH_VALIDATED=' "$INST")" "DESTRUCTIVE_PATH_VALIDATED=0" "gate constant is 0"
gates=$(grep -v '^ *#' "$INST" | grep -c 'DESTRUCTIVE_PATH_VALIDATED')
assert_eq 2 "$gates" "gate used only by its readonly definition and the apply check"
assert_eq "" "$(grep -nE -- '--noconfirm|curl |wget |/dev/sd[a-z]\b|/dev/nvme[0-9]' "$INST" | grep -v '^ *#' | grep -v 'never /dev/sdX' | grep -v 'raw /dev' || true)" "no --noconfirm, downloads or hard-coded raw devices"

t_done
