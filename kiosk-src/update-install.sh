#!/bin/bash
# Installs the update + rollback machinery. Pass --enable to switch the nightly timer on.
set -euo pipefail
cd "$(dirname "$0")"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends unattended-upgrades btrfs-progs curl >/dev/null

install -m 0755 adw-update /usr/local/sbin/adw-update
install -m 0755 adw-update-verify /usr/local/sbin/adw-update-verify

# security + stable updates only; we handle snapshot/reboot ourselves
cat > /etc/apt/apt.conf.d/52adw-unattended <<'EOF'
Unattended-Upgrade::Origins-Pattern {
	"origin=Debian,codename=${distro_codename},label=Debian";
	"origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
	"origin=Debian,codename=${distro_codename}-updates";
	"origin=Tailscale,label=Tailscale";
};
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "false";
Unattended-Upgrade::Remove-Unused-Dependencies "false";
Dpkg::Options { "--force-confdef"; "--force-confold"; };
EOF
# Debian's own timer would upgrade outside our snapshot wrapper
systemctl disable --now apt-daily-upgrade.timer >/dev/null 2>&1 || true

cat > /etc/systemd/system/adw-update.service <<'EOF'
[Unit]
Description=ADW nightly updates (snapshot, upgrade, reboot to verify)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/adw-update
TimeoutStartSec=2h
EOF
cat > /etc/systemd/system/adw-update.timer <<'EOF'
[Unit]
Description=ADW nightly updates in the screen-off window

[Timer]
OnCalendar=*-*-* 04:10
RandomizedDelaySec=15min
Persistent=false

[Install]
WantedBy=timers.target
EOF
cat > /etc/systemd/system/adw-update-verify.service <<'EOF'
[Unit]
Description=ADW post-update health check (rolls back on failure)
After=adw-kioskd.service adw-kiosk.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/adw-update-verify
TimeoutStartSec=10min

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable adw-update-verify.service
if [ "${1:-}" = "--enable" ]; then systemctl enable --now adw-update.timer; echo "nightly timer ENABLED"
else echo "installed; nightly timer NOT enabled (run with --enable)"; fi
