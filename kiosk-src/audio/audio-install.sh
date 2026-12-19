#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
install -m 0755 adw-audio-setup /usr/local/sbin/adw-audio-setup
install -m 0755 adw-audio-jack /usr/local/sbin/adw-audio-jack
install -m 0644 adw-audio.service /etc/systemd/system/adw-audio.service
python3 make-chime.py
systemctl daemon-reload
systemctl enable adw-audio.service >/dev/null 2>&1
pkill -x gpioset 2>/dev/null || true
systemctl restart adw-audio.service
echo "audio installed"
