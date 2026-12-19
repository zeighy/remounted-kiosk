#!/bin/bash
# Build a flashable image from the running eMMC system.  Usage: build-image.sh final|generic
#   final   : this kiosk as configured (logs cleared)
#   generic : personal configuration removed (see scrub_generic), needs setting up
# Runs on the board as root. Output: /root/adw-kiosk-<mode>.img (+ .sha256)
set -euo pipefail
MODE=$1; [[ $MODE == final || $MODE == generic ]] || { echo "mode?"; exit 1; }
GEN=/tmp/gen; TOP=/mnt/top; SNAP=@img-$MODE; IMG=/root/adw-kiosk-$MODE.img
[ "$(findmnt -no SOURCE / | sed 's/\[.*//')" = /dev/mmcblk0p2 ] || { echo "run from the eMMC system"; exit 1; }
mkdir -p $TOP; mountpoint -q $TOP || mount -o subvolid=5 /dev/mmcblk0p2 $TOP
for s in $SNAP $SNAP-ro; do [ -e $TOP/$s ] && btrfs subvolume delete $TOP/$s >/dev/null; done
btrfs subvolume snapshot $TOP/@ $TOP/$SNAP >/dev/null
R=$TOP/$SNAP

# --- common: logs, caches, transient state
rm -rf $R/var/log/journal/* $R/var/log.hdd/journal/* 2>/dev/null || true
find $R/var/log $R/var/log.hdd -type f \( -name "*.gz" -o -name "*.[0-9]" -o -name "*.old" -o -name "*.xz" \) -delete 2>/dev/null || true
find $R/var/log $R/var/log.hdd -type f -exec truncate -s 0 {} + 2>/dev/null || true
rm -rf $R/var/cache/apt/archives/*.deb $R/var/lib/adw-update/pending-verify
rm -f $R/root/.bash_history $R/home/admin/.bash_history $R/home/admin/.python_history $R/root/adw-kiosk-*.img*

scrub_generic() {
	rm -rf $R/var/lib/tailscale/*
	rm -f $R/etc/NetworkManager/system-connections/*
	rm -f $R/var/lib/NetworkManager/{timestamps,seen-bssids,secret_key,NetworkManager.state} $R/var/lib/NetworkManager/*.lease
	install -m 0664 -o root -g kiosk $GEN/kiosk.json $R/etc/adw-kiosk/kiosk.json
	rm -f $R/etc/adw-kiosk/kiosk.json.bak $R/etc/adw-kiosk/kiosk.json.real
	install -m 0600 -o root -g root $GEN/admin-password $R/etc/adw-kiosk/admin-password
	install -m 0644 -o kiosk -g kiosk $GEN/setup.html $R/var/lib/adw-kiosk/setup.html
	rm -rf $R/var/lib/adw-kiosk/photos/* $R/var/lib/adw-kiosk/offline/photos.js $R/var/lib/adw-kiosk/storage-health.* \
	       $R/var/lib/adw-kiosk/last-nightly-restart $R/var/lib/adw-kiosk/netwatch
	rm -rf $R/home/kiosk/.config/chromium-kiosk $R/home/kiosk/.cache
	rm -f $R/home/admin/.ssh/known_hosts* $R/root/.ssh/known_hosts* $R/root/.wget-hsts
	rm -f $R/var/lib/adw-update/* 2>/dev/null || true
	# your monitoring agent: keep the program, drop its credentials, do not start it
	rm -f $R/etc/servmon/agent.conf $R/etc/systemd/system/timers.target.wants/servmon-agent.timer
	# per-device identity, regenerated on first boot
	: > $R/etc/machine-id
	rm -f $R/etc/ssh/ssh_host_*
	install -m 0644 $GEN/adw-firstboot.service $R/etc/systemd/system/adw-firstboot.service
	ln -sf /etc/systemd/system/adw-firstboot.service $R/etc/systemd/system/multi-user.target.wants/adw-firstboot.service
}
[[ $MODE == generic ]] && scrub_generic

# --- image file: GPT, bootloader from the eMMC, fresh filesystems with new IDs
ROOTUUID=$(cat /proc/sys/kernel/random/uuid); BOOTID=$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n' | tr a-f A-F)
rm -f $IMG; truncate -s 6G $IMG
sfdisk -q $IMG <<SF
label: gpt
first-lba: 34
start=32768, size=1048576, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="boot"
start=1081344, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="rootfs"
SF
L=$(losetup -f --show -P $IMG)
dd if=/dev/mmcblk0 of=$L bs=512 skip=64 seek=64 count=32704 conv=notrunc,fsync status=none
mkfs.vfat -F 32 -s 8 -n armbi_boot -i $BOOTID ${L}p1 >/dev/null 2>&1
mkfs.btrfs -q -L armbi_root -U $ROOTUUID ${L}p2
mkdir -p /mnt/img /mnt/imgboot; mount -o compress=zstd ${L}p2 /mnt/img; mount ${L}p1 /mnt/imgboot
btrfs subvolume snapshot -r $R $TOP/$SNAP-ro >/dev/null; sync
btrfs send -q $TOP/$SNAP-ro | btrfs receive -q /mnt/img/
btrfs subvolume snapshot /mnt/img/$SNAP-ro /mnt/img/@ >/dev/null
btrfs subvolume delete /mnt/img/$SNAP-ro >/dev/null
mkdir -p /mnt/img/@snapshots
btrfs subvolume set-default $(btrfs subvolume show /mnt/img/@ | awk '/Subvolume ID:/ {print $3}') /mnt/img
tar -C /boot --exclude='*.pre-*' --exclude='*.prev' -cf - . | tar -C /mnt/imgboot -xf -
: > /mnt/imgboot/adw-rollback.log
[[ $MODE == generic ]] && cp /usr/share/adw/adw-wifi.txt.template /mnt/imgboot/adw-wifi.txt
BOOTUUID=$(blkid -s UUID -o value ${L}p1)
sed -i "s/^rootdev=.*/rootdev=UUID=$ROOTUUID/" /mnt/imgboot/armbianEnv.txt
sed -i "s|^UUID=[^ ]* / |UUID=$ROOTUUID / |; s|^UUID=[^ ]* /boot |UUID=$BOOTUUID /boot |" /mnt/img/@/etc/fstab
echo "== $MODE: root $ROOTUUID boot $BOOTUUID"
grep -v '^#' /mnt/img/@/etc/fstab | head -2; grep rootdev /mnt/imgboot/armbianEnv.txt
ls /mnt/imgboot | tr '\n' ' '; echo
cmp /boot/dtb/rockchip/rk3566-adw-ad-c05.dtb /mnt/imgboot/dtb/rockchip/rk3566-adw-ad-c05.dtb && echo "current DTB (jack fix) in image"
for f in usr/sbin/iptables usr/local/sbin/adw-audio-jack usr/share/adw-audio/chime.wav usr/local/bin/servmon-agent; do [ -e /mnt/img/@/$f ] && echo "has /$f"; done
[ -e /mnt/img/@/etc/servmon/agent.conf ] && echo "servmon config: present" || echo "servmon config: removed"
df -h /mnt/img | tail -1
sync; umount /mnt/imgboot /mnt/img
fsck.vfat -n ${L}p1 | tail -1; btrfs check --readonly ${L}p2 2>&1 | tail -1
losetup -d $L
btrfs subvolume delete $TOP/$SNAP-ro $TOP/$SNAP >/dev/null
umount $TOP
sha256sum $IMG | tee $IMG.sha256
