#!/bin/bash
# Daily eMMC wear report (also at boot); result shown on the admin page.
set -euo pipefail
cd "$(dirname "$0")"
install -m 0755 adw-storage-health /usr/local/sbin/adw-storage-health
cat > /etc/systemd/system/adw-storage-health.service <<'EOF'
[Unit]
Description=ADW eMMC wear report

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/adw-storage-health
EOF
cat > /etc/systemd/system/adw-storage-health.timer <<'EOF'
[Unit]
Description=ADW eMMC wear report (daily)

[Timer]
OnBootSec=2min
OnCalendar=*-*-* 12:00
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now adw-storage-health.timer >/dev/null 2>&1
systemctl start adw-storage-health.service
echo "storage health installed"
