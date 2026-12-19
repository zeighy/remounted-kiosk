#!/bin/bash
# 10-stage-and-scrub.sh - run ON THE BOARD as root.
#
# Takes a writable btrfs snapshot of the running root (@) into a work area in the
# btrfs top level, copies /boot next to it, and removes the owner's personal data
# (keys, passwords, Wi-Fi, Tailscale, tokens, browser profile, logs) from the copy.
# The running system is not modified.
#
# Output:  $TOP/adw-backup-work/{stage (subvolume), boot/, scrub.log}
set -euo pipefail

DEV=${DEV:-/dev/mmcblk0p2}
TOP=/run/adwbak/top
W=$TOP/adw-backup-work
log() { echo "[stage] $*" | tee -a "$W/scrub.log"; }

mkdir -p "$TOP"
mountpoint -q "$TOP" || mount -o subvolid=5 "$DEV" "$TOP"

if [ -d "$W" ]; then
	[ -d "$W/stage" ] && btrfs subvolume delete "$W/stage" >/dev/null
	rm -rf "$W"
fi
mkdir -p "$W"
: > "$W/scrub.log"

# 1) point-in-time copy of the root subvolume and the FAT /boot
btrfs subvolume snapshot "$TOP/@" "$W/stage" >/dev/null
log "snapshot of @ taken at $(date -Is)"
mkdir -p "$W/boot"
cp -r --preserve=timestamps /boot/. "$W/boot/"
log "copied /boot"

S=$W/stage
B=$W/boot

rmf() { for p in "$@"; do if [ -e "$p" ] || [ -L "$p" ]; then rm -rf -- "$p"; log "removed ${p#$W/}"; fi; done; }

# 2) SSH: owner's key, host keys (regenerated on first start by a drop-in)
rmf "$S/home/admin/.ssh/authorized_keys" "$S"/root/.ssh/*
rmf "$S"/etc/ssh/ssh_host_*
mkdir -p "$S/etc/systemd/system/ssh.service.d"
cat > "$S/etc/systemd/system/ssh.service.d/10-adw-hostkeys.conf" <<'EOF'
# Added by the backup scrub: host keys were removed from the backup image, so
# create any missing ones before sshd starts. ssh-keygen -A never overwrites.
[Service]
ExecStartPre=
ExecStartPre=/usr/bin/ssh-keygen -A
ExecStartPre=/usr/sbin/sshd -t
EOF
log "added ssh.service drop-in that regenerates host keys"

# 3) Passwords: replace every hash (including already-locked "!$..." ones) with "!",
#    in shadow, gshadow and their backups
for f in "$S/etc/shadow" "$S/etc/shadow-" "$S/var/backups/shadow.bak"; do
	[ -f "$f" ] || continue
	awk -F: 'BEGIN{OFS=":"} $2 ~ /\$/ {$2="!"} {print}' "$f" > "$f.new"
	chmod --reference="$f" "$f.new"; chown --reference="$f" "$f.new"; mv "$f.new" "$f"
	log "locked password hashes in ${f#$S}"
done
for f in "$S/etc/gshadow" "$S/etc/gshadow-" "$S/var/backups/gshadow.bak"; do
	[ -f "$f" ] || continue
	awk -F: 'BEGIN{OFS=":"} $2 ~ /\$/ {$2="!"} {print}' "$f" > "$f.new"
	chmod --reference="$f" "$f.new"; chown --reference="$f" "$f.new"; mv "$f.new" "$f"
done

# 4) Kiosk: admin page password, private page URLs (keep every other setting)
rmf "$S/etc/adw-kiosk/admin-password" "$S/etc/adw-kiosk/kiosk.json.bak" "$S/etc/adw-kiosk/kiosk.json.real"
python3 - "$S/etc/adw-kiosk/kiosk.json" <<'EOF'
import json, sys, os
p = sys.argv[1]
st = os.stat(p)
cfg = json.load(open(p))
cfg["pages"] = []
tmp = p + ".new"
with open(tmp, "w") as f:
    json.dump(cfg, f, indent=2); f.write("\n")
os.chmod(tmp, st.st_mode & 0o7777); os.chown(tmp, st.st_uid, st.st_gid); os.replace(tmp, p)
EOF
log "kiosk.json: page list emptied (other settings kept)"

# 5) Networking: Wi-Fi profile and PSK, NM state, Tailscale node identity
rmf "$S"/etc/NetworkManager/system-connections/*
rmf "$S"/var/lib/NetworkManager/*.lease "$S/var/lib/NetworkManager/secret_key" \
    "$S/var/lib/NetworkManager/seen-bssids" "$S/var/lib/NetworkManager/timestamps"
rmf "$S"/var/lib/dhcp/*.leases
rmf "$S"/var/lib/tailscale/* "$S"/var/cache/tailscale/*
cp "$S/usr/share/adw/adw-wifi.txt.template" "$B/adw-wifi.txt"
log "boot/adw-wifi.txt reset from template"

# 6) ServMon inventory agent: URL and per-host token removed, timer disabled
if [ -f "$S/etc/servmon/agent.conf" ]; then
	sed -i -E 's/^(SERVMON_URL|SERVMON_TOKEN)=.*/\1=""/' "$S/etc/servmon/agent.conf"
	log "servmon agent.conf: URL and token blanked"
fi
rmf "$S/etc/systemd/system/timers.target.wants/servmon-agent.timer"

# 7) Other per-host secrets (all regenerated automatically)
rmf "$S"/etc/cockpit/ws-certs.d/0-self-signed.* \
    "$S/var/lib/systemd/random-seed" "$S/var/lib/systemd/credential.secret" \
    "$S"/var/lib/bluetooth/*
# a fresh machine-id (an empty one would make systemd re-apply unit presets on boot)
tr -d '-' < /proc/sys/kernel/random/uuid > "$S/etc/machine-id"
log "new machine-id written"

# 8) Browser profiles, caches, shell history
rmf "$S"/home/*/.config/chromium* "$S"/root/.config/chromium* \
    "$S"/home/*/.local/share/pki "$S"/root/.local/share/pki \
    "$S/home/admin/.bash_history" "$S/root/.bash_history" "$S/root/.wget-hsts" \
    "$S/home/kiosk/.bash_history"
for d in "$S/home/kiosk/.cache" "$S/home/admin/.cache" "$S/root/.cache" "$S/var/tmp"; do
	[ -d "$d" ] && find "$d" -mindepth 1 -delete && log "emptied ${d#$W/}"
done
rmf "$S"/var/lib/systemd/coredump/* "$S/var/lib/wtmpdb/wtmp.db" "$S/var/lib/sudo/lectured"

# 9) Logs (contain addresses and host names) and the apt download cache
rmf "$S"/var/log/journal/*
find "$S/var/log" -type f \( -name '*.gz' -o -name '*.[0-9]' -o -name '*.old' \) -delete
find "$S/var/log" -type f -exec truncate -s 0 {} +
log "logs truncated"
rmf "$S"/var/cache/apt/archives/*.deb "$S"/var/cache/apt/*.bin

log "scrub done"
du -sxh "$S" | tee -a "$W/scrub.log"
