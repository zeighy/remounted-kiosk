#!/bin/bash
# System-level self-healing for the ADW kiosk. Run as root on the board.
set -euo pipefail

# 1) Hardware watchdog driven by systemd: a hung kernel/userspace reboots the board in ~30 s
install -d /etc/systemd/system.conf.d
cat > /etc/systemd/system.conf.d/10-adw-watchdog.conf <<'EOF'
[Manager]
RuntimeWatchdogSec=30s
RebootWatchdogSec=2min
EOF

# 2) Network watchdog: escalate from Wi-Fi reset to NetworkManager restart to (rate-limited) reboot
cat > /usr/local/sbin/adw-netwatch <<'EOF'
#!/bin/bash
# Runs every 2 minutes from adw-netwatch.timer.
STATE=/var/lib/adw-kiosk/netwatch
mkdir -p "$STATE"
check() {  # any of these reachable over TCP = we have internet
	for hp in 1.1.1.1:443 8.8.8.8:443 9.9.9.9:443; do
		timeout 5 bash -c "</dev/tcp/${hp%:*}/${hp#*:}" 2>/dev/null && return 0
	done
	return 1
}
now=$(date +%s)
if check; then
	rm -f "$STATE/down-since"; exit 0
fi
[ -f "$STATE/down-since" ] || echo "$now" > "$STATE/down-since"
down=$(( now - $(cat "$STATE/down-since") ))
echo "no internet for ${down}s"
if [ $down -ge 1800 ]; then
	last=$(cat "$STATE/last-reboot" 2>/dev/null || echo 0)
	if [ $(( now - last )) -ge 21600 ]; then
		echo "$now" > "$STATE/last-reboot"; rm -f "$STATE/down-since"
		echo "offline 30+ min: rebooting"; systemctl reboot
	fi
elif [ $down -ge 600 ] && [ ! -f "$STATE/nm-restarted" ]; then
	touch "$STATE/nm-restarted"
	echo "offline 10+ min: resetting Wi-Fi and NetworkManager"
	nmcli radio wifi off; sleep 3; nmcli radio wifi on
	systemctl restart NetworkManager
fi
[ $down -lt 600 ] && rm -f "$STATE/nm-restarted"
exit 0
EOF
chmod 0755 /usr/local/sbin/adw-netwatch

cat > /etc/systemd/system/adw-netwatch.service <<'EOF'
[Unit]
Description=ADW network watchdog
After=NetworkManager.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/adw-netwatch
EOF
cat > /etc/systemd/system/adw-netwatch.timer <<'EOF'
[Unit]
Description=ADW network watchdog every 2 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=2min

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl daemon-reexec          # apply the watchdog settings to PID 1
systemctl enable --now adw-netwatch.timer
systemctl show -p RuntimeWatchdogUSec -p RebootWatchdogUSec
systemctl list-timers adw-netwatch.timer --no-pager | head -2
/usr/local/sbin/adw-netwatch && echo "netwatch check OK (online)"
