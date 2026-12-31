#!/usr/bin/bash
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
#PARAMETERS
if [[ $1 == test ]]; then
    sfdisk --version
    efibootmgr --version
    e2fsck -V
    exit
fi
[[ $$ == 1 ]] || exit 1
finish(){
    trap - EXIT
    set +e
    echo "RevX shutdown result $1 at line $2"
    sync
    busybox reboot -f
    while :; do sleep 10; done
}
trap 'finish $? $LINENO' EXIT
exec >/dev/console 2>&1
if [[ -c /dev/ttyS0 && -r /sys/class/dmi/id/sys_vendor && $(cat /sys/class/dmi/id/sys_vendor) == QEMU ]]; then exec >/dev/ttyS0 2>&1; fi
set -x
[[ $1 == reboot ]]
disk=$2 root=$3 target=$4 sectors=$5 start=$6 uuid=$7 digest=$8
cd /
# Never use lazy unmount. A busy root must abort all changes.
if grep -q ' /oldroot ' /proc/mounts; then umount -R /oldroot; fi
[[ -r /proc/self/mountinfo && -b $root && ! -e $target ]]
major_minor=$(cat /sys/class/block/${root##*/}/dev)
awk -v id="$major_minor" '$3==id {exit 1}' /proc/self/mountinfo
[[ -z $(ls /sys/class/block/${root##*/}/holders) ]]
sfdisk --dump "$disk" | cmp - /original
[[ $(blockdev --getsz "$root") == $((sectors+20971520)) ]]
e2fsck -fp "$root"
resize2fs "$root" "$((sectors/8))"
e2fsck -fn "$root"
blocks=$(tune2fs -l "$root" | awk '/^Block count:/ { print $3 }')
[[ $blocks == $((sectors/8)) ]]
sfdisk --dump "$disk" | cmp - /original
sfdisk --wipe never --wipe-partitions never "$disk" < /planned
sync
for i in {1..10}; do [[ -b $target ]] && break; sleep 1; done
[[ -b $target && $(blockdev --getsz "$root") == "$sectors" ]]
[[ $(blockdev --getsz "$target") == 20971520 ]]
[[ $(cat /sys/class/block/${target##*/}/start) == "$start" ]]
[[ $(sfdisk --part-uuid "$disk" 3 | tr A-F a-f) == "$uuid" ]]
mount -t ext4 -o ro,noload "$root" /mnt
image=/mnt/var/lib/revx-single/setup.img
[[ -f $image && ! -L $image ]]
echo "$digest  $image" | sha256sum -c -
dd if="$image" of="$target" bs=4M conv=fsync
umount /mnt
echo "$digest  $target" | sha256sum -c -
if ! grep -q ' efivarfs ' /proc/mounts; then
    mount -t efivarfs efivarfs /sys/firmware/efi/efivars
fi
before=$(efibootmgr)
[[ $before != *BootNext:* && $before != *'RevX Setup'* ]]
efibootmgr --create-only --disk "$disk" --part 3 --label 'RevX Setup' --loader '\EFI\BOOT\BOOTX64.EFI'
after=$(efibootmgr)
[[ $(grep '^BootOrder:' <<<"$before") == "$(grep '^BootOrder:' <<<"$after")" ]]
entry=$(sed -nE 's/^Boot([0-9A-Fa-f]{4})\*? +RevX Setup.*/\1/p' <<<"$after")
[[ $entry =~ ^[[:xdigit:]]{4}$ ]]
efibootmgr -n "$entry"
