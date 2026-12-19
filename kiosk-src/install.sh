#!/bin/bash
# Installs the ADW kiosk stack on the board. Run as root from the directory holding these files.
set -euo pipefail
cd "$(dirname "$0")"

apt-get install -y --no-install-recommends python3 python3-websocket >/dev/null

# unprivileged kiosk user: display (video/render), touch/keyboard (input), backlight via udev rule (video)
id kiosk >/dev/null 2>&1 || useradd -m -s /bin/bash -c "Kiosk display" kiosk
passwd -l kiosk >/dev/null
usermod -aG video,render,input,audio kiosk

install -d -m 0755 /usr/local/lib/adw-kiosk /etc/adw-kiosk /usr/share/adw-kiosk
install -d -m 0775 -o kiosk -g kiosk /var/lib/adw-kiosk /var/lib/adw-kiosk/offline /var/lib/adw-kiosk/photos
install -m 0755 kioskd.py /usr/local/lib/adw-kiosk/kioskd.py
install -m 0755 browser.sh /usr/local/lib/adw-kiosk/browser.sh
install -m 0644 -o kiosk -g kiosk offline-index.html /var/lib/adw-kiosk/offline/index.html
[ -f /etc/adw-kiosk/kiosk.json ] || install -m 0664 -g kiosk kiosk.json /etc/adw-kiosk/kiosk.json

# backlight writable by the video group
cat > /etc/udev/rules.d/90-adw-backlight.rules <<'EOF'
SUBSYSTEM=="backlight", ACTION=="add", RUN+="/bin/chgrp video /sys%p/brightness /sys%p/bl_power", RUN+="/bin/chmod g+w /sys%p/brightness /sys%p/bl_power"
EOF
# virtual mouse used by the controller to park the pointer in a screen corner when idle
echo 'KERNEL=="uinput", SUBSYSTEM=="misc", GROUP="input", MODE="0660"' > /etc/udev/rules.d/91-adw-uinput.rules
udevadm control --reload
udevadm trigger --subsystem-match=backlight --action=add
udevadm trigger --subsystem-match=misc --sysname-match=uinput --action=add

# display session: cage + chromium on tty1
cat > /etc/systemd/system/adw-kiosk.service <<'EOF'
[Unit]
Description=ADW kiosk display (cage + Chromium)
After=systemd-user-sessions.service network-online.target plymouth-quit-wait.service
Wants=network-online.target
Conflicts=getty@tty1.service
StartLimitIntervalSec=0

[Service]
User=kiosk
PAMName=login
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes
StandardInput=tty-fail
StandardOutput=journal
StandardError=journal
UtmpIdentifier=tty1
UtmpMode=user
Environment=XDG_SESSION_TYPE=wayland
ExecStart=/usr/bin/cage -d -s -- /usr/local/lib/adw-kiosk/browser.sh
Restart=always
RestartSec=3

[Install]
WantedBy=graphical.target
EOF

# controller
cat > /etc/systemd/system/adw-kioskd.service <<'EOF'
[Unit]
Description=ADW kiosk controller (rotation, schedule, offline, self-healing, touch)
After=adw-kiosk.service
Wants=adw-kiosk.service
StartLimitIntervalSec=0

[Service]
User=kiosk
Group=kiosk
SupplementaryGroups=video input
RuntimeDirectory=adw-kiosk
RuntimeDirectoryMode=0755
ExecStart=/usr/bin/python3 /usr/local/lib/adw-kiosk/kioskd.py
Restart=always
RestartSec=5

[Install]
WantedBy=graphical.target
EOF

systemctl daemon-reload
systemctl set-default graphical.target
systemctl disable --now getty@tty1.service 2>/dev/null || true
systemctl enable adw-kiosk.service adw-kioskd.service
systemctl restart adw-kiosk.service
sleep 8
systemctl restart adw-kioskd.service
echo "installed"
