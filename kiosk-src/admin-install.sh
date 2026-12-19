#!/bin/bash
# Installs the admin page (http://<board>:8080, home network + Tailscale only via nftables).
# Initial password: pipe it on stdin, e.g.  sudo ./admin-install.sh < pwfile   (skipped if stdin is empty
# and a password already exists).
set -euo pipefail
cd "$(dirname "$0")"
install -m 0755 adminweb.py /usr/local/lib/adw-kiosk/adminweb.py
install -m 0644 admin.html /usr/local/lib/adw-kiosk/admin.html
if [ ! -t 0 ]; then pw=$(head -n1); [ -n "$pw" ] && printf '%s\n' "$pw" | python3 /usr/local/lib/adw-kiosk/adminweb.py --set-password; fi

cat > /etc/systemd/system/adw-admin.service <<'EOF'
[Unit]
Description=ADW kiosk admin page (port 8080)
After=network.target

[Service]
ExecStart=/usr/bin/python3 /usr/local/lib/adw-kiosk/adminweb.py
Restart=always
RestartSec=5
PrivateTmp=yes
ProtectHome=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable adw-admin.service >/dev/null 2>&1
systemctl restart adw-admin.service
echo "admin page installed on port 8080"
