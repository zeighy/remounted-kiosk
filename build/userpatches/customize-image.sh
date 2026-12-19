#!/bin/bash
# Armbian image customization for the ADW AD-C05 kiosk (runs inside the image chroot).
# Args: $1=RELEASE $2=LINUXFAMILY $3=BOARD $4=BUILD_DESKTOP ; overlay mounted at /tmp/overlay
set -euo pipefail

BOARD="$3"
[[ "$BOARD" == "adw-ad-c05" ]] || exit 0
O=/tmp/overlay/adw

echo "[adw] base settings"
# CHANGE ME: set your own timezone and hostname if desired
ln -sf /usr/share/zoneinfo/America/Toronto /etc/localtime
echo "America/Toronto" > /etc/timezone
echo "adw-kiosk" > /etc/hostname
sed -i 's/^\(127\.0\.1\.1\s\+\).*/\1adw-kiosk/' /etc/hosts || true
grep -q "adw-kiosk" /etc/hosts || echo "127.0.1.1 adw-kiosk" >> /etc/hosts

echo "[adw] admin user (SSH key only; console password hash from the build host)"
if ! id admin >/dev/null 2>&1; then
	useradd -m -s /bin/bash -c "Kiosk maintenance" admin
fi
for g in sudo adm systemd-journal netdev video input render audio plugdev; do
	getent group "$g" >/dev/null && usermod -aG "$g" admin
done
usermod -p "$(cat "$O/admin_password_hash")" admin
install -d -m 0700 -o admin -g admin /home/admin/.ssh
install -m 0600 -o admin -g admin "$O/admin_authorized_keys" /home/admin/.ssh/authorized_keys
echo "admin ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-adw-admin
chmod 0440 /etc/sudoers.d/90-adw-admin

echo "[adw] lock root, SSH hardening"
passwd -l root
install -d /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-adw.conf <<-'EOF'
	PermitRootLogin no
	PasswordAuthentication no
	KbdInteractiveAuthentication no
	PubkeyAuthentication yes
	AllowUsers admin
EOF

echo "[adw] skip Armbian interactive first-login wizard"
rm -f /root/.not_logged_in_yet

echo "[adw] Wi-Fi from /boot/adw-wifi.txt"
install -d /usr/share/adw
install -m 0644 "$O/adw-wifi.txt.template" /usr/share/adw/adw-wifi.txt.template
install -m 0755 "$O/adw-wifi-provision" /usr/local/sbin/adw-wifi-provision
install -m 0644 "$O/adw-wifi-provision.service" /etc/systemd/system/adw-wifi-provision.service
systemctl enable adw-wifi-provision.service
install -m 0644 "$O/adw-wifi.txt.template" /boot/adw-wifi.txt

echo "[adw] hold board-specific packages (custom kernel config + DT); updated manually"
# only packages that are actually installed (dpkg-query -W also lists known-but-absent names)
pkgs="$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'linux-image-*' 'linux-dtb-*' 'linux-u-boot-*' 2>/dev/null | awk '$1 == "ii" {print $2}' || true)"
[[ -n "$pkgs" ]] && apt-mark hold $pkgs
echo "[adw] held: $(apt-mark showhold | tr '\n' ' ')"

echo "[adw] done"
