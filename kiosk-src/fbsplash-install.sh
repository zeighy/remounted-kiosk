#!/bin/bash
# Framebuffer boot splash (no Plymouth): drawn from the initramfs as soon as the display exists.
set -euo pipefail
cd "$(dirname "$0")/fbsplash"
gcc -O2 -Wall -o /usr/local/sbin/adw-fbsplash adw-fbsplash.c
install -d /usr/share/adw-splash
install -m 0644 msg.raw spin.raw /usr/share/adw-splash/
install -m 0755 hook-adw-splash /etc/initramfs-tools/hooks/adw-splash
install -m 0755 init-top-adw-splash /etc/initramfs-tools/scripts/init-top/adw-splash
ENV=/boot/armbianEnv.txt
for a in vt.global_cursor_default=0 systemd.show_status=false; do
	grep -q "$a" "$ENV" || sed -i "s/^extraargs=\(.*\)$/extraargs=\1 $a/" "$ENV"
done
update-initramfs -u >/dev/null 2>&1
sync; echo 3 > /proc/sys/vm/drop_caches
tail -c +65 /boot/uInitrd | cmp - "/boot/initrd.img-$(uname -r)"
echo "splash installed; uInitrd verified on card"
