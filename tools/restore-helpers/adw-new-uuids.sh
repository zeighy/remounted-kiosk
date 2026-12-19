#!/bin/bash
# adw-new-uuids.sh <disk> - give a written copy of the kiosk image its own identity.
#
# Every disk written from the backup image has the same disk GUID, partition GUIDs and
# filesystem UUIDs. If an SD card and the eMMC both carry the image, the kernel may mount
# the wrong root. Run this on ONE of them while it is NOT mounted (for example on the eMMC
# while the board runs from SD, or on an SD card in a Linux PC):
#
#   sudo ./adw-new-uuids.sh /dev/mmcblk0
#
# Note: until this runs, the disk's btrfs has the same UUID as any other copy of the
# image, e.g. a running SD card. The kernel then refuses to register it (harmless
# "duplicate device" message); btrfstune works on the raw device and is not affected.
# Running it on the SD card in a Linux PC before first boot avoids the situation.
#
# It changes the GPT disk/partition GUIDs, the btrfs UUID (p2) and the FAT volume ID (p1),
# then updates /etc/fstab and /boot/armbianEnv.txt on that disk. Needs: sfdisk, btrfstune,
# fatlabel (dosfstools 4.2+), blkid.
set -euo pipefail
DISK=${1:?usage: $0 /dev/<disk>}
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
case "$DISK" in *[0-9]) P=${DISK}p ;; *) P=$DISK ;; esac
for p in ${P}1 ${P}2; do
	findmnt -S "$p" >/dev/null && { echo "$p is mounted; unmount it first"; exit 1; }
done
# dd does not tell the kernel about the new partition table: re-read it first
blockdev --rereadpt "$DISK" 2>/dev/null || partx -u "$DISK" 2>/dev/null || true
udevadm settle 2>/dev/null || true
[ "$(blkid -p -s TYPE -o value ${P}2)" = btrfs ] || { echo "${P}2 is not btrfs (is the partition table current? try: sudo partx -u $DISK)"; exit 1; }
[ "$(blkid -p -s TYPE -o value ${P}1)" = vfat ]  || { echo "${P}1 is not FAT"; exit 1; }

newuuid() { cat /proc/sys/kernel/random/uuid; }
sfdisk -q --no-reread --relocate gpt-bak-std "$DISK" 2>/dev/null || true
sfdisk -q --no-reread --disk-id "$DISK" "$(newuuid)"
sfdisk -q --no-reread --part-uuid "$DISK" 1 "$(newuuid)"
sfdisk -q --no-reread --part-uuid "$DISK" 2 "$(newuuid)"
partx -u "$DISK" 2>/dev/null || true
udevadm settle 2>/dev/null || true
btrfstune -f -u "${P}2"
fatlabel -i -r "${P}1"
udevadm settle 2>/dev/null || true
ROOT_UUID=$(blkid -p -s UUID -o value ${P}2)
BOOT_UUID=$(blkid -p -s UUID -o value ${P}1)

M=$(mktemp -d)
trap 'umount "$M/boot" 2>/dev/null; umount "$M" 2>/dev/null; rmdir "$M" 2>/dev/null' EXIT
mount "${P}2" "$M"; mount "${P}1" "$M/boot"
sed -i -E "s#^UUID=[^ ]+( +/ +btrfs)#UUID=$ROOT_UUID\1#; s#^UUID=[^ ]+( +/boot +vfat)#UUID=$BOOT_UUID\1#" "$M/etc/fstab"
sed -i -E "s#^rootdev=.*#rootdev=UUID=$ROOT_UUID#" "$M/boot/armbianEnv.txt"
grep -E ' / | /boot ' "$M/etc/fstab"; grep rootdev "$M/boot/armbianEnv.txt"
echo "new UUIDs: root $ROOT_UUID  boot $BOOT_UUID"
