#!/bin/sh
# Launched by cage inside adw-kiosk.service. When Chromium exits, cage exits and systemd restarts both.
PROFILE="$HOME/.config/chromium-kiosk"
mkdir -p "$PROFILE"
# Clear "Chromium didn't shut down correctly" state so no restore bubble appears after a crash/restart
sed -i 's/"exited_cleanly":false/"exited_cleanly":true/; s/"exit_type":"[A-Za-z]*"/"exit_type":"Normal"/' \
	"$PROFILE/Default/Preferences" 2>/dev/null

exec /usr/bin/chromium \
	--ozone-platform=wayland \
	--kiosk \
	--user-data-dir="$PROFILE" \
	--remote-debugging-address=127.0.0.1 \
	--remote-debugging-port=9222 \
	--no-first-run \
	--noerrdialogs \
	--disable-infobars \
	--disable-session-crashed-bubble \
	--disable-features=Translate,TranslateUI,MediaRouter,DialMediaRouteProvider,InfiniteSessionRestore \
	--overscroll-history-navigation=0 \
	--disable-pinch \
	--password-store=basic \
	--check-for-update-interval=31536000 \
	--autoplay-policy=no-user-gesture-required \
	--enable-features=CanvasOopRasterization \
	--ignore-gpu-blocklist \
	"data:text/html,<html><body style='background:#000'></body></html>"
