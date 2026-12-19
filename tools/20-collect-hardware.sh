#!/bin/bash
# 20-collect-hardware.sh - run ON THE BOARD as root, after 10-stage-and-scrub.sh.
#
# Collects everything board-specific into $W/hw:
#   raw/        bootloader area, eMMC boot partitions, partition table
#   dt/         device trees (running, installed, overlays)
#   firmware/   Wi-Fi, Bluetooth and touch firmware actually used
#   modules/    patched silead.ko, da223.ko, module config, lsmod
#   debs/       the three held board packages, repacked as .deb from the installed files
#   info/       hardware inventory, kernel config, cmdline, package lists, custom files
# Files are taken from the live system except where they could hold personal data;
# those come from the scrubbed stage.
set -euo pipefail
TOP=/run/adwbak/top
W=$TOP/adw-backup-work
S=$W/stage
H=$W/hw
DISK=/dev/mmcblk0
KVER=$(uname -r)
rm -rf "$H"; mkdir -p "$H"/{raw,dt,firmware,modules,debs,info}

# --- raw areas
dd if=$DISK of="$H/raw/emmc-first-16MiB.img" bs=512 count=32768 status=none
dd if=$DISK of="$H/raw/bootloader-sectors-64-32767.bin" bs=512 skip=64 count=$((32768-64)) status=none
for b in boot0 boot1; do dd if=${DISK}$b of="$H/raw/mmcblk0$b.img" bs=1M status=none; done
sfdisk -d $DISK > "$H/raw/partition-table.sfdisk"
cp /usr/lib/linux-u-boot-*/u-boot-rockchip.bin "$H/raw/u-boot-rockchip.bin"
# does the installed bootloader package match what is on the disk?
n=$(stat -c %s "$H/raw/u-boot-rockchip.bin")
if cmp -s -n "$n" "$H/raw/u-boot-rockchip.bin" "$H/raw/bootloader-sectors-64-32767.bin"; then
	echo "identical: u-boot-rockchip.bin == eMMC sectors 64.. (first $n bytes)" > "$H/raw/bootloader-check.txt"
else
	echo "DIFFERENT: u-boot-rockchip.bin != eMMC sectors 64.. (first $n bytes)" > "$H/raw/bootloader-check.txt"
fi

# --- device trees
cp /sys/firmware/fdt "$H/dt/running-live.dtb"
cp /boot/dtb/rockchip/rk3566-adw-ad-c05.dtb "$H/dt/"
[ -d /boot/dtb/rockchip/overlay ] && ls /boot/dtb/rockchip/overlay > "$H/dt/available-overlays.txt"
cat /proc/device-tree/model > "$H/dt/model.txt"; echo >> "$H/dt/model.txt"
tr '\0' '\n' < /proc/device-tree/compatible > "$H/dt/compatible.txt"

# --- firmware in use
mkdir -p "$H/firmware/brcm" "$H/firmware/silead"
cp -L /lib/firmware/brcm/brcmfmac43430-sdio.bin /lib/firmware/brcm/brcmfmac43430-sdio.txt \
      /lib/firmware/brcm/BCM43430A1.hcd "$H/firmware/brcm/"
cp -L /lib/firmware/brcm/brcmfmac43430-sdio.clm_blob "$H/firmware/brcm/" 2>/dev/null || true
cp -L /lib/firmware/silead/* "$H/firmware/silead/"
# firmware files not owned by any package (added by hand during the conversion)
cat /var/lib/dpkg/info/*.list | sed 's#^/lib/#/usr/lib/#' | sort -u > /tmp/.owned
find /usr/lib/firmware -type f | sort > /tmp/.fw
comm -23 /tmp/.fw /tmp/.owned > "$H/firmware/unpackaged-firmware-files.txt"
while read -r f; do mkdir -p "$H/firmware/unpackaged$(dirname "$f")"; cp -L "$f" "$H/firmware/unpackaged$f"; done < "$H/firmware/unpackaged-firmware-files.txt"
(cd "$H/firmware" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + | sort -k2 > SHA256SUMS)

# --- kernel modules
cp /lib/modules/$KVER/updates/silead.ko "$H/modules/silead.ko.patched"
cp /lib/modules/$KVER/kernel/drivers/input/touchscreen/silead.ko "$H/modules/silead.ko.stock-vendor-kernel"
cp /lib/modules/$KVER/kernel/drivers/input/sensors/accel/da223.ko "$H/modules/"
modinfo /lib/modules/$KVER/updates/silead.ko > "$H/modules/silead.modinfo.txt"
lsmod > "$H/modules/lsmod.txt"
mkdir -p "$H/modules/etc"
cp -r /etc/modules /etc/modules-load.d /etc/modprobe.d "$H/modules/etc/" 2>/dev/null || true

# --- held board packages as .deb (rebuilt from the installed files, like dpkg-repack)
for pkg in $(apt-mark showhold); do
	R=$(mktemp -d "$W/repack.XXXX"); mkdir -p "$R/DEBIAN"
	dpkg-query -s "$pkg" | grep -vE '^(Status|Config-Version):' > "$R/DEBIAN/control"
	for s in preinst postinst prerm postrm conffiles triggers shlibs; do
		[ -f /var/lib/dpkg/info/$pkg.$s ] && cp -p /var/lib/dpkg/info/$pkg.$s "$R/DEBIAN/$s"
	done
	dpkg -L "$pkg" | while read -r f; do
		[ "$f" = "/." ] && continue
		src=$f
		# Armbian renames /boot/dtb-<kver> to /boot/dtb on install (FAT has no symlinks)
		case "$f" in /boot/dtb-*) [ -e "$f" ] || src=/boot/dtb${f#/boot/dtb-$KVER} ;; esac
		if [ -d "$src" ]; then mkdir -p "$R$f"            # real dirs, and /lib -> usr/lib, stay dirs
		elif [ -e "$src" ] || [ -L "$src" ]; then mkdir -p "$R$(dirname "$f")"; cp -a "$src" "$R$f"
		else echo "  $pkg: missing on disk: $f" >&2; fi
	done
	ver=$(dpkg-query -W -f '${Version}' "$pkg"); arch=$(dpkg-query -W -f '${Architecture}' "$pkg")
	dpkg-deb --root-owner-group -Zxz -b "$R" "$H/debs/${pkg}_${ver}_${arch}.deb" >/dev/null
	rm -rf "$R"
done
(cd "$H/debs" && sha256sum *.deb > SHA256SUMS)

# --- inventory (best effort: a missing file must not stop the run)
set +e
I=$H/info
uname -a > $I/uname.txt
cat /proc/cmdline > $I/cmdline.txt
cp /boot/config-$KVER $I/kernel-config-$KVER
cp /proc/cpuinfo $I/cpuinfo.txt
free -b > $I/memory.txt
cat /etc/os-release /etc/armbian-release 2>/dev/null > $I/os-release.txt
dmesg > $I/dmesg-boot.txt 2>/dev/null || true
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,UUID,PARTUUID,MOUNTPOINTS > $I/lsblk.txt
for f in name manfid oemid date type cid csd fwrev hwrev serial; do
	[ "$f" = serial ] && continue   # skip chip serial number
	[ "$f" = cid ] && continue      # CID embeds the serial number
	printf '%-7s %s\n' "$f" "$(cat /sys/block/mmcblk0/device/$f 2>/dev/null)"
done > $I/emmc.txt
cat /sys/kernel/debug/mmc0/ios 2>/dev/null >> $I/emmc.txt || true
lsusb > $I/lsusb.txt 2>&1 || true
i2cdetect -l > $I/i2c-buses.txt 2>&1 || true
for d in /sys/bus/i2c/devices/*-*; do printf '%s %s %s\n' "$(basename $d)" "$(cat $d/name 2>/dev/null)" "$(basename "$(readlink $d/driver 2>/dev/null)")"; done > $I/i2c-devices.txt
ls -l /sys/class/drm/ > $I/drm.txt 2>&1; for c in /sys/class/drm/card*-*; do echo "$c $(cat $c/status 2>/dev/null) $(head -1 $c/modes 2>/dev/null)"; done >> $I/drm.txt
cat /proc/asound/cards > $I/sound-cards.txt 2>&1 || true
cat /proc/bus/input/devices > $I/input-devices.txt
ls -l /sys/class/rtc/ > $I/rtc.txt; cat /sys/class/rtc/rtc*/name >> $I/rtc.txt
cat /sys/class/thermal/thermal_zone*/type > $I/thermal-zones.txt
ls /sys/class/backlight > $I/backlight.txt
dpkg-query -W -f '${Package}\t${Version}\t${Architecture}\n' | sort > $I/packages.tsv
apt-mark showmanual | sort > $I/packages-manual.txt
apt-mark showhold > $I/packages-held.txt
cat /etc/apt/sources.list 2>/dev/null > $I/apt-sources.txt; cat /etc/apt/sources.list.d/* >> $I/apt-sources.txt 2>/dev/null
systemctl list-unit-files --state=enabled --no-pager > $I/enabled-units.txt
btrfs filesystem df / > $I/btrfs-df.txt; btrfs subvolume list / > $I/btrfs-subvolumes-live.txt
# files outside /home and /var that no package owns = what the conversion added by hand
find /etc /usr /opt -xdev \( -type f -o -type l \) 2>/dev/null | sort > /tmp/.all
cat /var/lib/dpkg/info/*.list | sed 's#^/lib/#/usr/lib/#; s#^/bin/#/usr/bin/#; s#^/sbin/#/usr/sbin/#' | sort -u > /tmp/.owned
comm -23 /tmp/.all /tmp/.owned | grep -vE '^/etc/(ssh/ssh_host_|machine-id|ld.so.cache|\.pwd\.lock|shadow|gshadow|passwd-|group-|subuid|subgid)|/__pycache__/|^/usr/lib/python3/dist-packages/.*\.pyc$|^/etc/alternatives/|^/usr/share/mime/|^/usr/share/icons/.*cache|^/usr/lib/modules/.*/modules\.|^/etc/systemd/system/.*\.wants/|^/etc/rc[0-6S]\.d/|/__pycache__' > $I/unpackaged-files.txt
rm -f /tmp/.all /tmp/.owned /tmp/.fw
echo "hardware bundle done: $(du -sh $H | cut -f1)"
