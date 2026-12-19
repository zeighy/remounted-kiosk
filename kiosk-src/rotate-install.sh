#!/bin/bash
# Screen orientation service (accelerometer auto-rotate or a fixed orientation from kiosk.json).
set -euo pipefail
cd "$(dirname "$0")"
install -m 0755 adw-rotate /usr/local/sbin/adw-rotate
echo da223 > /etc/modules-load.d/adw-accel.conf
cat > /etc/systemd/system/adw-rotate.service <<'UNIT'
[Unit]
Description=ADW screen orientation (accelerometer)
After=adw-kiosk.service
Wants=adw-kiosk.service

[Service]
ExecStart=/usr/bin/python3 /usr/local/sbin/adw-rotate
Restart=always
RestartSec=5

[Install]
WantedBy=graphical.target
UNIT
systemctl daemon-reload
systemctl enable adw-rotate.service >/dev/null 2>&1
systemctl restart adw-rotate.service
echo "rotation service installed"
