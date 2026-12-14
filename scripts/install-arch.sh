#!/bin/bash
# install-arch.sh — plan and perform a FRESH Arch Linux installation from
# the official live ISO. Replaces the obsolete base.sh.
#
# STATUS: the destructive path is released (DESTRUCTIVE_PATH_VALIDATED=1)
# after validation in disposable x86_64 VMs (docs/validation.md). `plan` is
# read-only. `apply` ERASES the whole target disk: it runs every safety check,
# then requires the live ISO, root, an interactive terminal and the typed
# confirmation "ERASE <serial>", and re-validates right before the first
# destructive command. No flag or environment variable skips any of this.
# With a test SYSROOT set (the test suite), apply always refuses.
#
# Not for maintaining an existing system: use scripts/bootstrap.sh.
#
# Exit codes:
#   0  plan printed
#   1  validation failed (disk, environment or arguments content)
#   2  usage error
#   3  unsupported platform (not Linux x86_64)
#   4  refused (validation lock or test SYSROOT, not root, not live, no
#      interactive terminal, not confirmed, disk state changed)

set -euo pipefail

# Set to 1 in a reviewed commit after a successful run in a disposable
# x86_64 VM (docs/install-arch.md, "Liberar o apply"). Any change to the
# installer's logic needs a new VM run; set it back to 0 if that run fails.
readonly DESTRUCTIVE_PATH_VALIDATED=1

readonly MIN_DISK_BYTES=$((20 * 1024 * 1024 * 1024))
readonly ESP_SIZE="+1G"

usage() {
    cat <<'HELP'
Usage:
  scripts/install-arch.sh plan  --disk /dev/disk/by-id/ID --confirm-serial SERIAL \
                                --hostname NAME --username NAME --timezone Area/City \
                                [--locale en_US.UTF-8] [--keymap us] \
                                [--hardware intel|none]
  scripts/install-arch.sh apply ...same options...   (DESTRUCTIVE: erases --disk)
  scripts/install-arch.sh --help

plan is read-only: it validates everything and prints every command.

apply is DESTRUCTIVE: it erases the whole disk given by --disk. It runs only
from the official live ISO, as root, on an interactive terminal. It prints
the plan, asks you to type "ERASE <serial>" exactly, re-validates the disk,
the mounts and /mnt, and only then runs the commands. There is no option to
skip the confirmation or any check.

The whole disk given by --disk is erased: GPT, 1 GiB EFI system partition
(FAT32, /boot), ext4 root on the rest, GRUB (x86_64-efi), systemd-networkd +
iwd + systemd-resolved, user in group wheel with zsh. Passwords are never
accepted as arguments: they are typed interactively in passwd.

Network: Ethernet and Wi-Fi both RequiredForOnline=routable, and
systemd-networkd-wait-online runs with --any: network-online is reached as
soon as either link is routable (wired-only, Wi-Fi-only and mixed machines).

Disk rules: only /dev/disk/by-id paths; the whole disk (not a partition);
serial must match --confirm-serial; refused when anything on it is mounted,
used as swap, is the live boot medium, or holds LVM/RAID/LUKS/multipath.
Mounted devices are matched by kernel name, by resolved /dev alias
(/dev/disk/by-*) and by major:minor number, never by path text alone.
Refused as well when any safety query (lsblk, findmnt, /proc/swaps) fails or
returns unusable data, and when /mnt is not an empty, unmounted directory.

Options:
  --disk PATH             stable disk identifier under /dev/disk/by-id
  --confirm-serial SERIAL serial number as reported by lsblk -o SERIAL
  --hostname NAME         lowercase hostname (RFC 1123 label)
  --username NAME         login to create (not root)
  --timezone Area/City    zoneinfo name
  --locale LOCALE         default en_US.UTF-8
  --keymap KEYMAP         console keymap, default us
  --hardware intel|none   add packages/arch/hardware-intel.txt (default none)
HELP
}

script_path="${BASH_SOURCE[0]}"
REPO=$(cd -P "$(dirname "$script_path")/.." && pwd -P)
# shellcheck source=scripts/lib/common.sh
. "$REPO/scripts/lib/common.sh"

# Test fixtures only: prefix for /run, /sys, /proc, /dev and zoneinfo reads.
# When set, apply is unconditionally refused (no way to fake a live system
# into a destructive run).
SYSROOT="${INSTALL_ARCH_TEST_SYSROOT:-}"

# ------------------------------------------------------------ arguments ---

[ $# -ge 1 ] || { usage >&2; exit "$EXIT_USAGE"; }
case "$1" in
    --help|-h) usage; exit "$EXIT_OK" ;;
    plan|apply) MODE="$1"; shift ;;
    *) dot_err "Unknown command: $1"; usage >&2; exit "$EXIT_USAGE" ;;
esac

DISK="" SERIAL="" HOSTNAME_ARG="" USERNAME="" TIMEZONE=""
LOCALE="en_US.UTF-8" KEYMAP="us" HARDWARE="none"

need_value() {
    [ $# -ge 2 ] && [ -n "$2" ] || dot_die "$EXIT_USAGE" "missing value for $1"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --disk)            need_value "$@"; DISK="$2"; shift 2 ;;
        --confirm-serial)  need_value "$@"; SERIAL="$2"; shift 2 ;;
        --hostname)        need_value "$@"; HOSTNAME_ARG="$2"; shift 2 ;;
        --username)        need_value "$@"; USERNAME="$2"; shift 2 ;;
        --timezone)        need_value "$@"; TIMEZONE="$2"; shift 2 ;;
        --locale)          need_value "$@"; LOCALE="$2"; shift 2 ;;
        --keymap)          need_value "$@"; KEYMAP="$2"; shift 2 ;;
        --hardware)        need_value "$@"; HARDWARE="$2"; shift 2 ;;
        --password*|--passwd*|--root-password*)
            dot_die "$EXIT_USAGE" "passwords are never accepted as arguments; passwd asks interactively"
            ;;
        --help|-h) usage; exit "$EXIT_OK" ;;
        *) dot_die "$EXIT_USAGE" "unknown option: $1" ;;
    esac
done

for pair in "--disk:$DISK" "--confirm-serial:$SERIAL" "--hostname:$HOSTNAME_ARG" "--username:$USERNAME" "--timezone:$TIMEZONE"; do
    [ -n "${pair#*:}" ] || dot_die "$EXIT_USAGE" "${pair%%:*} is required (there are no defaults for disks or identities)"
done

matches() { printf '%s\n' "$1" | grep -Eq "$2"; }

matches "$HOSTNAME_ARG" '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' || dot_die "$EXIT_USAGE" "invalid hostname"
matches "$USERNAME" '^[a-z_][a-z0-9_-]{0,31}$' || dot_die "$EXIT_USAGE" "invalid username"
[ "$USERNAME" != "root" ] || dot_die "$EXIT_USAGE" "username must not be root"
matches "$TIMEZONE" '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){1,2}$' || dot_die "$EXIT_USAGE" "invalid timezone (expected Area/City)"
matches "$LOCALE" '^[a-z]{2,3}_[A-Z]{2}\.UTF-8$' || dot_die "$EXIT_USAGE" "invalid locale (expected e.g. en_US.UTF-8)"
matches "$KEYMAP" '^[a-z0-9][a-z0-9_-]{0,31}$' || dot_die "$EXIT_USAGE" "invalid keymap"
matches "$SERIAL" '^[A-Za-z0-9._:-]{1,64}$' || dot_die "$EXIT_USAGE" "invalid serial"
case "$HARDWARE" in intel|none) ;; *) dot_die "$EXIT_USAGE" "--hardware must be intel or none" ;; esac
case "$DISK" in
    /dev/disk/by-id/*) ;;
    *) dot_die "$EXIT_USAGE" "--disk must be a /dev/disk/by-id/ path (never /dev/sdX or /dev/nvmeXnY)" ;;
esac
matches "${DISK#/dev/disk/by-id/}" '^[A-Za-z0-9._:+-]+$' || dot_die "$EXIT_USAGE" "invalid characters in --disk"
case "$DISK" in
    *-part[0-9]*) dot_die "$EXIT_USAGE" "--disk names a partition; give the whole disk" ;;
esac

# ---------------------------------------------------------- environment ---

ERRORS=()
NOTES=()
err()  { ERRORS+=("$*"); }
note() { NOTES+=("$*"); }

kernel=$(uname -s 2>/dev/null || echo unknown)
machine=$(uname -m 2>/dev/null || echo unknown)
[ "$kernel" = "Linux" ] || dot_die "$EXIT_UNSUPPORTED" "unsupported platform $kernel: run from the Arch Linux live ISO"
[ "$machine" = "x86_64" ] || dot_die "$EXIT_UNSUPPORTED" "unsupported architecture $machine: only x86_64 is supported (ARM VMs do not validate this installer)"

env_problem() {
    # Fatal in apply, informational in plan.
    if [ "$MODE" = "apply" ]; then err "$*"; else note "apply would refuse: $*"; fi
}

# ------------------------------------------------------------ mounts ---
# One read of the whole mount table feeds every mount-based check. A failed
# or empty read is an error in every mode: missing information is never
# taken as "nothing mounted".

MOUNTS=""        # lines "MAJ:MIN SOURCE TARGET" (findmnt -r escapes spaces as \x20)
ROOT_SRC=""
ROOT_DEVNO=""
BOOT_SRC=""
BOOT_DEVNO=""
MOUNTS_OK=0

mount_source() {
    # Strip a bind/subvolume suffix: /dev/sda2[/@home] -> /dev/sda2
    printf '%s\n' "${1%%\[*}"
}

valid_devno() {
    # valid_devno MAJ:MIN -> 0 for two decimal numbers separated by ":"
    case "$1" in
        ''|*[!0-9:]*|:*|*:|*:*:*) return 1 ;;
        *:*) return 0 ;;
    esac
    return 1
}

canon_dev() {
    # canon_dev PATH -> PATH with every symlink hop resolved (inside SYSROOT
    # for the tests), e.g. /dev/disk/by-uuid/X -> /dev/sda2. A path that is
    # not a symlink is printed unchanged (e.g. /dev/root, compared by device
    # number instead). 1 when a hop cannot be resolved, leaves SYSROOT, the
    # chain is longer than 16 links, or an alias does not end at an existing
    # block device under /dev: a broken alias is never taken for another,
    # unrelated device. (Test SYSROOT: regular files stand in for devices.)
    local p="$1" hops=0 target dir root=""
    if [ -n "$SYSROOT" ]; then
        root=$(cd -P "$SYSROOT" 2>/dev/null && pwd -P) || return 1
    fi
    while [ -L "$SYSROOT$p" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 16 ] || return 1
        target=$(readlink "$SYSROOT$p") || return 1
        case "$target" in
            '') return 1 ;;
            /*) p="$target" ;;
            *)
                dir=$(cd -P "$SYSROOT$(dirname "$p")/$(dirname "$target")" 2>/dev/null && pwd -P) || return 1
                case "$dir" in
                    "$root"|"$root"/*) ;;
                    *) return 1 ;;
                esac
                p="${dir#"$root"}/$(basename "$target")"
                ;;
        esac
    done
    if [ "$hops" -gt 0 ]; then
        case "$p" in
            /dev/?*) ;;
            *) return 1 ;;
        esac
        if [ -n "$SYSROOT" ]; then
            [ -b "$SYSROOT$p" ] || [ -f "$SYSROOT$p" ] || return 1
        else
            [ -b "$p" ] || return 1
        fi
    fi
    printf '%s\n' "$p"
}

read_mounts() {
    # MAJ:MIN is the device number of the mounted filesystem: it identifies
    # the partition even when SOURCE is an alias such as /dev/root or a
    # /dev/disk/by-* path. It is anonymous (major 0) for btrfs, overlay or
    # tmpfs, so SOURCE is also kept, with /dev symlinks resolved.
    local out line rest devno src raw tgt
    MOUNTS="" ROOT_SRC="" ROOT_DEVNO="" BOOT_SRC="" BOOT_DEVNO="" MOUNTS_OK=0
    if ! out=$(findmnt -rn -o MAJ:MIN,SOURCE,TARGET 2>/dev/null); then
        err "findmnt failed: the mount table is unknown"
        return 0
    fi
    if [ -z "$out" ]; then
        err "findmnt returned an empty mount table"
        return 0
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        devno="${line%% *}"
        rest="${line#* }"
        src="${rest%% *}"
        tgt="${rest#* }"
        if [ "$devno" = "$line" ] || ! valid_devno "$devno" ||
           [ -z "$src" ] || [ "$src" = "$rest" ] || [ -z "$tgt" ]; then
            err "unparseable findmnt output"
            return 0
        fi
        raw=$(mount_source "$src")
        case "$raw" in
            /dev/*)
                if ! src=$(canon_dev "$raw"); then
                    err "cannot resolve the mounted device $raw to an existing block device (mounted at $tgt)"
                    return 0
                fi
                ;;
            *) src="$raw" ;;
        esac
        MOUNTS="${MOUNTS:+$MOUNTS
}$devno $src $tgt"
        case "$tgt" in
            /) ROOT_SRC="$src" ROOT_DEVNO="$devno" ;;
            /run/archiso/bootmnt) BOOT_SRC="$src" BOOT_DEVNO="$devno" ;;
        esac
    done <<FINDMNT
$out
FINDMNT
    if [ -z "$ROOT_SRC" ]; then
        err "the mount table has no root (/) entry"
        return 0
    fi
    MOUNTS_OK=1
}

read_mounts

if [ -d "$SYSROOT/run/archiso" ] && [ "$ROOT_SRC" = "airootfs" ]; then
    LIVE=1
    if [ -z "$BOOT_SRC" ]; then
        # copytoram or an unusual boot: the boot medium cannot be excluded.
        env_problem "live boot medium not found at /run/archiso/bootmnt (boot without copytoram so it can be excluded)"
    fi
else
    LIVE=0
    env_problem "not running from the Arch Linux live ISO (/run/archiso and airootfs root not found)"
fi

fw="$SYSROOT/sys/firmware/efi/fw_platform_size"
if [ -r "$fw" ] && [ "$(cat "$fw")" = "64" ]; then
    :
else
    env_problem "not booted in 64-bit UEFI mode ($fw missing or not 64)"
fi

[ -e "$SYSROOT/usr/share/zoneinfo/$TIMEZONE" ] || err "unknown timezone: $TIMEZONE"

# ----------------------------------------------------------------- disk ---

DEV=""
DISK_SIZE=0
DISK_MODEL=""
PARTS=()

kv() {
    # kv KEY LINE -> value of KEY="value" in an lsblk -P line
    printf '%s\n' "$2" | sed -nE "s/^(.* )?$1=\"([^\"]*)\".*\$/\\2/p"
}

resolve_disk() {
    if [ ! -L "$SYSROOT$DISK" ]; then
        err "disk identifier not found: $DISK"
        return 1
    fi
    if ! DEV=$(canon_dev "$DISK"); then
        err "cannot resolve $DISK to an existing block device"
        return 1
    fi
    if ! matches "$DEV" '^/dev/[a-z]+[a-z0-9]*$'; then
        err "$DISK resolves to an unexpected device: $DEV"
        return 1
    fi
}

validate_disk() {
    # Fills DEV, DISK_SIZE, PARTS; appends to ERRORS. Safe to call repeatedly.
    # Every query must succeed and return parseable data: a failed or empty
    # answer is an error, never "no risk found".
    PARTS=()
    resolve_disk || return 0
    local info type size serial ro rm line name ptype mnt fstype devno src swaps swap swaps_canon="" tree where nodes="" first=1
    info=$(lsblk -bdnP -o NAME,TYPE,SIZE,SERIAL,RO,RM,MODEL "$DEV" 2>/dev/null) || {
        err "lsblk cannot read $DEV"
        return 0
    }
    if [ "$(printf '%s\n' "$info" | sed '/^$/d' | wc -l | tr -d ' ')" != 1 ] ||
       [ "$(kv NAME "$info")" != "${DEV#/dev/}" ]; then
        err "lsblk returned unexpected data for $DEV"
        return 0
    fi
    type=$(kv TYPE "$info")
    size=$(kv SIZE "$info")
    serial=$(kv SERIAL "$info")
    ro=$(kv RO "$info")
    rm=$(kv RM "$info")
    DISK_MODEL=$(kv MODEL "$info")
    [ "$type" = "disk" ] || err "$DEV is of type '${type:-unknown}', not a whole disk"
    [ "$ro" = "0" ] || err "$DEV is read-only"
    case "$size" in
        ''|*[!0-9]*) err "cannot read the size of $DEV" ;;
        *) DISK_SIZE="$size"
           [ "$size" -ge "$MIN_DISK_BYTES" ] || err "$DEV is smaller than 20 GiB" ;;
    esac
    if [ -z "$serial" ]; then
        err "$DEV reports no serial number: cannot confirm identity (VMs: set a disk serial)"
    elif [ "$serial" != "$SERIAL" ]; then
        err "serial mismatch for $DEV: --confirm-serial does not match the device"
    fi
    [ "$rm" != "1" ] || note "$DEV is removable media"

    # Children: partitions and anything stacked on them. The first line
    # must be the disk itself; an unreadable tree is an error.
    if ! tree=$(lsblk -nP -p -o NAME,TYPE,MOUNTPOINT,FSTYPE,MAJ:MIN "$DEV" 2>/dev/null); then
        err "lsblk cannot list partitions and holders of $DEV"
        return 0
    fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        name=$(kv NAME "$line")
        ptype=$(kv TYPE "$line")
        mnt=$(kv MOUNTPOINT "$line")
        fstype=$(kv FSTYPE "$line")
        # lsblk -P names the column MAJ:MIN (MAJ_MIN with --shell).
        devno=$(kv 'MAJ[:_]MIN' "$line")
        if [ -z "$name" ] || [ -z "$ptype" ] || ! valid_devno "$devno" ||
           [ "${devno%%:*}" -eq 0 ]; then
            err "unparseable lsblk output for $DEV"
            return 0
        fi
        if [ "$first" -eq 1 ]; then
            first=0
            if [ "$name" != "$DEV" ] || [ "$ptype" != "disk" ]; then
                err "lsblk tree of $DEV does not start with the disk itself"
                return 0
            fi
        fi
        [ "$name" = "$DEV" ] || PARTS+=("$name")
        nodes="${nodes:+$nodes
}$name $devno"
        case "$ptype" in
            disk|part) ;;
            *) err "$name is of type '$ptype' (LVM/RAID/crypt/multipath/device-mapper are not supported)" ;;
        esac
        case "$fstype" in
            crypto_LUKS|LVM2_member|linux_raid_member|zfs_member|ddf_raid_member|isw_raid_member)
                err "$name holds $fstype (not supported)" ;;
        esac
        [ -z "$mnt" ] || err "$name is mounted at $mnt"
    done <<LSBLK
$tree
LSBLK
    if [ "$first" -eq 1 ]; then
        err "lsblk returned no device tree for $DEV"
        return 0
    fi

    # Double-check mounts, swap and boot medium independently of lsblk. Each
    # node of the disk is compared by kernel name (mount sources and swap
    # paths with /dev aliases resolved) and by major:minor number.
    if [ ! -r "$SYSROOT/proc/swaps" ] ||
       ! swaps=$(awk 'NR == 1 { if ($1 != "Filename") bad = 1; next } { print $1 } END { if (NR == 0 || bad) exit 1 }' "$SYSROOT/proc/swaps" 2>/dev/null); then
        err "cannot read /proc/swaps: active swap unknown"
        swaps=""
    fi
    while IFS= read -r swap; do
        src="$swap"
        case "$swap" in
            /dev/*)
                if ! src=$(canon_dev "$swap"); then
                    err "cannot resolve the swap device $swap to an existing block device"
                    continue
                fi
                ;;
        esac
        swaps_canon="${swaps_canon:+$swaps_canon
}$src"
    done <<SWAPS
$swaps
SWAPS
    while read -r src devno; do
        [ -n "$src" ] || continue
        if [ "$MOUNTS_OK" -eq 1 ]; then
            where=$(printf '%s\n' "$MOUNTS" | awk -v s="$src" -v d="$devno" '$2 == s || $1 == d { print $3 }' | tr '\n' ' ' | sed 's/ $//')
            [ -z "$where" ] || err "$src is mounted at $where (device $devno)"
        fi
        if [ -n "$swaps_canon" ] && printf '%s\n' "$swaps_canon" | grep -Fxq -- "$src"; then
            err "$src is active swap"
        fi
        if { [ -n "$BOOT_SRC" ] && [ "$BOOT_SRC" = "$src" ]; } || [ "$BOOT_DEVNO" = "$devno" ]; then
            err "$src is the live boot medium"
        fi
        if [ "$ROOT_SRC" = "$src" ] || [ "$ROOT_DEVNO" = "$devno" ]; then
            err "$src holds the running root filesystem"
        fi
    done <<NODES
$nodes
NODES
}

validate_target() {
    # /mnt must be a real, empty directory with nothing mounted on it or
    # below it: the installation never writes into a busy tree.
    local mnt="$SYSROOT/mnt" entries
    if [ -L "$mnt" ]; then
        err "/mnt is a symlink"
    elif [ ! -d "$mnt" ]; then
        err "/mnt does not exist or is not a directory"
    elif ! entries=$(ls -A "$mnt" 2>/dev/null); then
        err "cannot list /mnt"
    elif [ -n "$entries" ]; then
        err "/mnt is not empty"
    fi
    if [ "$MOUNTS_OK" -eq 1 ]; then
        local busy
        busy=$(printf '%s\n' "$MOUNTS" | awk '$3 == "/mnt" || index($3, "/mnt/") == 1 { print $3 }')
        if [ -n "$busy" ]; then
            err "something is mounted at /mnt or below: $(printf '%s' "$busy" | tr '\n' ' ')"
        fi
    fi
}

validate_disk
validate_target

if [ "$MODE" = "apply" ]; then
    uid=$(id -u 2>/dev/null) || uid=""
    [ "$uid" = "0" ] || err "apply must run as root inside the live ISO"
fi

if [ "${#ERRORS[@]}" -gt 0 ]; then
    printf 'Refusing (%d problem(s)):\n' "${#ERRORS[@]}" >&2
    for e in "${ERRORS[@]}"; do printf '  x %s\n' "$e" >&2; done
    if [ "$MODE" = "apply" ]; then exit "$EXIT_REFUSED"; fi
    exit "$EXIT_FAIL"
fi

# ----------------------------------------------------------------- plan ---

PART_ESP="${DISK}-part1"
PART_ROOT="${DISK}-part2"

# Each manifest is read and checked on its own: a failure in one can never
# be hidden by the status of another.
PKGS=""
add_manifest() {
    local file="$REPO/packages/arch/$1" list
    if ! list=$(dot_manifest_read "$file"); then
        dot_die "$EXIT_FAIL" "invalid manifest $file (run scripts/validate-manifests.sh)"
    fi
    [ -n "$list" ] || dot_die "$EXIT_FAIL" "empty manifest $file"
    PKGS="${PKGS:+$PKGS }$(printf '%s\n' "$list" | tr '\n' ' ' | sed 's/ $//')"
}
add_manifest install-base.txt
add_manifest essential.txt
if [ "$HARDWARE" = "intel" ]; then
    add_manifest hardware-intel.txt
fi

STEP=0
step() {
    STEP=$((STEP + 1))
    printf '\n[%02d] %s\n' "$STEP" "$*"
}

run() {
    # Plan: print the exact command. Apply: execute it (only after the gate,
    # the typed confirmation and the re-validation below; never with
    # DESTRUCTIVE_PATH_VALIDATED=0 or a test SYSROOT).
    local q="" a
    for a in "$@"; do q="$q $(printf '%q' "$a")"; done
    printf '  $%s\n' "$q"
    if [ "$MODE" = "apply" ] && [ "$EXECUTE" = 1 ]; then
        "$@"
    fi
}

write_file() {
    # write_file PATH MODE  (content on stdin) — inside /mnt only.
    local path="$1" mode="$2" content
    case "$path" in /mnt/*) ;; *) dot_die "$EXIT_FAIL" "internal: refusing to write outside /mnt: $path" ;; esac
    content=$(cat)
    printf '  write %s (mode %s):\n' "$path" "$mode"
    printf '%s\n' "$content" | sed 's/^/    | /'
    if [ "$MODE" = "apply" ] && [ "$EXECUTE" = 1 ]; then
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "$content" > "$path"
        chmod "$mode" "$path"
    fi
}

print_plan() {
    printf 'Arch Linux fresh installation — %s\n' "$([ "$MODE" = apply ] && echo APPLY || echo PLAN ONLY)"
    printf 'target disk: %s -> %s (%s GiB, %s)\n' "$DISK" "$DEV" "$((DISK_SIZE / 1024 / 1024 / 1024))" "${DISK_MODEL:-unknown model}"
    printf 'serial:      confirmed\n'
    printf 'existing partitions that will be DESTROYED: %s\n' "${PARTS[*]:-none}"
    printf 'hostname=%s user=%s timezone=%s locale=%s keymap=%s hardware=%s\n' \
        "$HOSTNAME_ARG" "$USERNAME" "$TIMEZONE" "$LOCALE" "$KEYMAP" "$HARDWARE"
    if [ "${#NOTES[@]}" -gt 0 ]; then
        printf '\nNotes:\n'
        for n in "${NOTES[@]}"; do printf '  - %s\n' "$n"; done
    fi

    step "Clock"
    run timedatectl set-ntp true

    step "Partition $DISK (GPT: ESP 1 GiB + root)"
    run wipefs --all "$DISK"
    run sgdisk --zap-all "$DISK"
    run sgdisk --new=1:0:"$ESP_SIZE" --typecode=1:ef00 --change-name=1:EFI "$DISK"
    run sgdisk --new=2:0:0 --typecode=2:8304 --change-name=2:root "$DISK"
    run partprobe "$DEV"
    run udevadm settle

    step "File systems"
    run mkfs.fat -F 32 -n EFI "$PART_ESP"
    run mkfs.ext4 -L archroot "$PART_ROOT"

    step "Mount"
    run mount "$PART_ROOT" /mnt
    run mount --mkdir -o fmask=0077,dmask=0077 "$PART_ESP" /mnt/boot

    step "Base system (install-base + essential$([ "$HARDWARE" = intel ] && echo ' + hardware-intel'))"
    # shellcheck disable=SC2086
    run pacstrap -K /mnt $PKGS

    step "fstab"
    printf '  $ genfstab -U /mnt >> /mnt/etc/fstab\n'
    if [ "$MODE" = "apply" ] && [ "$EXECUTE" = 1 ]; then
        genfstab -U /mnt >> /mnt/etc/fstab
    fi

    step "Time, locale, console, hostname"
    run ln -sf "/usr/share/zoneinfo/$TIMEZONE" /mnt/etc/localtime
    run arch-chroot /mnt hwclock --systohc
    run sed -i "s/^#${LOCALE//./\\.} UTF-8/${LOCALE} UTF-8/" /mnt/etc/locale.gen
    run arch-chroot /mnt locale-gen
    printf 'LANG=%s\n' "$LOCALE" | write_file /mnt/etc/locale.conf 0644
    printf 'KEYMAP=%s\n' "$KEYMAP" | write_file /mnt/etc/vconsole.conf 0644
    printf '%s\n' "$HOSTNAME_ARG" | write_file /mnt/etc/hostname 0644

    step "Network inside the new system only (systemd-networkd, iwd, resolved)"
    # Both links count for network-online, and wait-online uses --any: it
    # succeeds as soon as ONE of them is routable. Wired-only machines
    # (no Wi-Fi link), Wi-Fi-only laptops (cable unplugged) and mixed setups
    # all reach network-online. RequiredForOnline=no on every link would
    # make wait-online time out (it then has no link to wait for).
    printf '[Match]\nName=en*\nName=eth*\n\n[Link]\nRequiredForOnline=routable\n\n[Network]\nDHCP=yes\nMulticastDNS=yes\n\n[DHCPv4]\nRouteMetric=100\n\n[IPv6AcceptRA]\nRouteMetric=100' |
        write_file /mnt/etc/systemd/network/20-ethernet.network 0644
    printf '[Match]\nName=wl*\n\n[Link]\nRequiredForOnline=routable\n\n[Network]\nDHCP=yes\nIgnoreCarrierLoss=3s\n\n[DHCPv4]\nRouteMetric=600\n\n[IPv6AcceptRA]\nRouteMetric=600' |
        write_file /mnt/etc/systemd/network/25-wireless.network 0644
    printf '[Service]\nExecStart=\nExecStart=/usr/lib/systemd/systemd-networkd-wait-online --any' |
        write_file /mnt/etc/systemd/system/systemd-networkd-wait-online.service.d/10-any.conf 0644
    run ln -sf ../run/systemd/resolve/stub-resolv.conf /mnt/etc/resolv.conf
    run arch-chroot /mnt systemctl enable systemd-networkd.service systemd-resolved.service systemd-timesyncd.service iwd.service
    printf '  note: Wi-Fi credentials are entered after first boot with iwctl; nothing is copied from the live system\n'

    step "User (passwords typed interactively; root account locked)"
    run arch-chroot /mnt useradd --create-home --groups wheel --shell /usr/bin/zsh "$USERNAME"
    printf '%%wheel ALL=(ALL:ALL) ALL\n' | write_file /mnt/etc/sudoers.d/10-wheel 0440
    run arch-chroot /mnt visudo --check --file=/etc/sudoers.d/10-wheel
    run arch-chroot /mnt passwd "$USERNAME"
    run arch-chroot /mnt passwd --lock root

    step "Bootloader (GRUB, UEFI, inside the target only)"
    run arch-chroot /mnt grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB
    run arch-chroot /mnt grub-mkconfig -o /boot/grub/grub.cfg

    step "Finish"
    run umount --recursive /mnt
    printf '  next: reboot, log in as %s, connect Wi-Fi (iwctl), clone the dotfiles to ~/.dotfiles,\n' "$USERNAME"
    printf '        run scripts/doctor.sh and scripts/bootstrap.sh (dry-run first). See docs/install-arch.md\n'
}

EXECUTE=0
print_plan

if [ "$MODE" = "plan" ]; then
    printf '\nPlan only: nothing was changed.\n'
    exit "$EXIT_OK"
fi

# ---------------------------------------------------------------- apply ---

if [ "$DESTRUCTIVE_PATH_VALIDATED" != "1" ] || [ -n "$SYSROOT" ]; then
    dot_die "$EXIT_REFUSED" "the destructive path is BLOCKED: not yet validated in a disposable x86_64 VM (docs/install-arch.md). Nothing was changed."
fi

# Reached only with DESTRUCTIVE_PATH_VALIDATED=1 and no test SYSROOT.
[ "$LIVE" = 1 ] || dot_die "$EXIT_REFUSED" "not in the live ISO"
[ -t 0 ] || dot_die "$EXIT_REFUSED" "interactive confirmation required"
printf '\nALL DATA ON %s (%s) WILL BE DESTROYED.\nType: ERASE %s\n> ' "$DISK" "$DEV" "$SERIAL"
answer=""
read -r answer || true
[ "$answer" = "ERASE $SERIAL" ] || dot_die "$EXIT_REFUSED" "not confirmed; nothing changed"

# Re-validate immediately before the first destructive command.
ERRORS=()
read_mounts
validate_disk
validate_target
if [ "${#ERRORS[@]}" -gt 0 ]; then
    for e in "${ERRORS[@]}"; do printf '  x %s\n' "$e" >&2; done
    dot_die "$EXIT_REFUSED" "disk state changed since validation; nothing changed"
fi

EXECUTE=1
STEP=0
print_plan
printf '\nInstallation finished.\n'
