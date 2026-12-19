#!/bin/bash
# 30-build-image.sh - run ON THE BOARD as root, after 10-stage-and-scrub.sh.
#
# Builds a flashable whole-disk image from the scrubbed stage:
#   sectors 0-33      new GPT
#   sectors 64-32767  bootloader copied from this eMMC (idbloader + u-boot.itb)
#   p1  512 MiB FAT32  "armbi_boot"  (from the scrubbed /boot copy)
#   p2  rest    btrfs  "armbi_root"  subvolume @ (default), empty @snapshots/
# The new filesystems get NEW UUIDs (the image is built while the original root is
# mounted, and two btrfs filesystems with one UUID must never be attached at once);
# /etc/fstab and armbianEnv.txt inside the image are updated to match.
set -euo pipefail
TOP=/run/adwbak/top
W=$TOP/adw-backup-work
S=$W/stage
B=$W/boot
DISK=/dev/mmcblk0
IMG=$W/adw-kiosk-backup.img
SIZE_MIB=${SIZE_MIB:-6144}          # 6 GiB total, fits any 8 GB card

[ -d "$S" ] || { echo "run 10-stage-and-scrub.sh first"; exit 1; }
umount -R "$W/mnt" 2>/dev/null || true
rm -f "$IMG"; touch "$IMG"; chattr +C "$IMG" 2>/dev/null || true
truncate -s ${SIZE_MIB}M "$IMG"

sfdisk -q "$IMG" <<'EOF'
label: gpt
first-lba: 34
start=32768, size=1048576, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="boot"
start=1081344, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="rootfs"
EOF
dd if=$DISK of="$IMG" bs=512 skip=64 seek=64 count=$((32768-64)) conv=notrunc status=none

LOOP=$(losetup -f --show -P "$IMG")
cleanup() { umount -R "$W/mnt" 2>/dev/null || true; losetup -d "$LOOP" 2>/dev/null || true; }
trap cleanup EXIT
udevadm settle

mkfs.vfat -F 32 -n armbi_boot "${LOOP}p1" >/dev/null
mkfs.btrfs -q -f -L armbi_root "${LOOP}p2"
BOOT_UUID=$(blkid -s UUID -o value "${LOOP}p1")
ROOT_UUID=$(blkid -s UUID -o value "${LOOP}p2")

mkdir -p "$W/mnt"
mount -o compress=zstd:3 "${LOOP}p2" "$W/mnt"
btrfs subvolume create "$W/mnt/@" >/dev/null
mkdir "$W/mnt/@snapshots"
btrfs subvolume set-default "$W/mnt/@"
umount "$W/mnt"

# mount the way the board does (default subvolume @, /boot on p1)
mount -o compress=zstd:3 "${LOOP}p2" "$W/mnt"
rsync -aHAXS --numeric-ids "$S/" "$W/mnt/"
mount "${LOOP}p1" "$W/mnt/boot"
cp -r --preserve=timestamps "$B/." "$W/mnt/boot/"

sed -i -E "s#^UUID=[^ ]+( +/ +btrfs)#UUID=$ROOT_UUID\1#; s#^UUID=[^ ]+( +/boot +vfat)#UUID=$BOOT_UUID\1#" "$W/mnt/etc/fstab"
sed -i -E "s#^rootdev=.*#rootdev=UUID=$ROOT_UUID#" "$W/mnt/boot/armbianEnv.txt"

echo "--- image fstab";      grep UUID "$W/mnt/etc/fstab"
echo "--- image armbianEnv"; grep rootdev "$W/mnt/boot/armbianEnv.txt"
btrfs filesystem df "$W/mnt"; df -h "$W/mnt" "$W/mnt/boot" | tail -2
sync
cleanup; trap - EXIT

sfdisk -d "$IMG" > "$W/image-partition-table.sfdisk"
echo "BOOT_UUID=$BOOT_UUID ROOT_UUID=$ROOT_UUID" > "$W/image-uuids.txt"
sha256sum "$IMG" | awk '{print $1}' > "$W/image.sha256"
echo "image ready: $IMG ($(stat -c %s "$IMG") bytes) sha256 $(cat "$W/image.sha256")"
