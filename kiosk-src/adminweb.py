#!/usr/bin/env python3
"""ADW kiosk admin page (port 8080; the firewall only admits the home network and Tailscale).

Password login (PBKDF2 hash in /etc/adw-kiosk/admin-password), session cookie, JSON API used by
admin.html. Edits /etc/adw-kiosk/kiosk.json (the controller reloads it on change), sends commands to
the controller via /run/adw-kiosk/cmd, manages offline photos, shows a live screenshot (DevTools) and
system / update status. Runs as root (reboot, update status); standard library + python3-websocket.
"""
import hashlib, hmac, http.server, json, os, re, secrets, shutil, socket, socketserver, subprocess
import threading, time, urllib.parse, urllib.request
import websocket

PORT = 8080
HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG = "/etc/adw-kiosk/kiosk.json"
PWFILE = "/etc/adw-kiosk/admin-password"
STATE = "/run/adw-kiosk/state.json"
CMD = "/run/adw-kiosk/cmd"
PHOTOS = "/var/lib/adw-kiosk/photos"
BL = "/sys/class/backlight/backlight"
DEVTOOLS = "http://127.0.0.1:9222"
SESSION_HOURS = 12
MAX_PHOTO = 20 * 1024 * 1024
PHOTO_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._ -]{0,120}\.(jpe?g|png|webp)$", re.I)
HHMM = re.compile(r"^([01]\d|2[0-3]):[0-5]\d$")

sessions = {}          # token -> expiry
fails = {}             # ip -> (count, last)
lock = threading.Lock()


# ------------------------------------------------------------------ helpers
def read(path, default=""):
    try:
        with open(path) as f: return f.read().strip()
    except OSError: return default


def run(cmd, timeout=20):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except Exception as e:
        return f"({e})"


def hash_pw(pw, salt=None, it=200000):
    salt = salt or secrets.token_hex(16)
    h = hashlib.pbkdf2_hmac("sha256", pw.encode(), bytes.fromhex(salt), it).hex()
    return f"pbkdf2_sha256${it}${salt}${h}"


def check_pw(pw):
    try:
        _, it, salt, h = read(PWFILE).split("$")
        return hmac.compare_digest(hash_pw(pw, salt, int(it)).split("$")[3], h)
    except ValueError:
        return False


def write_atomic(path, data, mode=0o664, group="kiosk"):
    tmp = path + ".tmp"
    with open(tmp, "w") as f: f.write(data)
    os.chmod(tmp, mode)
    try: shutil.chown(tmp, "root", group)
    except (LookupError, OSError): pass
    os.replace(tmp, path)


def cdp_screenshot():
    with urllib.request.urlopen(f"{DEVTOOLS}/json", timeout=3) as r:
        pages = [t for t in json.load(r) if t.get("type") == "page"]
    ws = websocket.create_connection(pages[0]["webSocketDebuggerUrl"], timeout=10, suppress_origin=True)
    try:
        ws.send(json.dumps({"id": 1, "method": "Page.captureScreenshot", "params": {"format": "jpeg", "quality": 70}}))
        while True:
            m = json.loads(ws.recv())
            if m.get("id") == 1:
                import base64
                return base64.b64decode(m["result"]["data"])
    finally:
        ws.close()


_upd_cache = [0, ""]
def update_status():
    if time.time() - _upd_cache[0] > 60:
        _upd_cache[:] = [time.time(), run(["/usr/local/sbin/adw-update", "--status"], 30)]
    return _upd_cache[1]


def status():
    st = {}
    try: st["kiosk"] = json.loads(read(STATE, "{}"))
    except ValueError: st["kiosk"] = {}
    st["rotation"] = read("/run/adw-rotate/rotation", "landscape")
    st["kiosk_age"] = int(time.time() - os.stat(STATE).st_mtime) if os.path.exists(STATE) else None
    up = float(read("/proc/uptime", "0").split()[0])
    mem = {l.split(":")[0]: int(l.split()[1]) for l in read("/proc/meminfo").splitlines() if l.split()}
    du = shutil.disk_usage("/")
    temps = []
    for z in sorted(os.listdir("/sys/class/thermal")):
        t = read(f"/sys/class/thermal/{z}/temp")
        if t.lstrip("-").isdigit(): temps.append(round(int(t) / 1000, 1))
    wifi = run(["nmcli", "-t", "-f", "ACTIVE,SSID,SIGNAL", "dev", "wifi"]).splitlines()
    wifi = next((l.split(":") for l in wifi if l.startswith("yes:")), None)
    st["system"] = {
        "hostname": socket.gethostname(), "uptime_s": int(up), "load": read("/proc/loadavg").split()[:3],
        "mem_used_mb": (mem.get("MemTotal", 0) - mem.get("MemAvailable", 0)) // 1024, "mem_total_mb": mem.get("MemTotal", 0) // 1024,
        "disk_used_gb": round(du.used / 1e9, 1), "disk_total_gb": round(du.total / 1e9, 1),
        "temp_c": max(temps) if temps else None, "kernel": os.uname().release,
        "wifi": {"ssid": wifi[1], "signal": wifi[2]} if wifi else None,
        "ips": run(["ip", "-4", "-br", "addr"]).splitlines(),
        "services": {s: run(["systemctl", "is-active", s]) for s in ("adw-kiosk", "adw-kioskd", "tailscaled", "adw-update.timer")},
        "next_update": run(["systemctl", "show", "adw-update.timer", "-p", "NextElapseUSecRealtime", "--value"]),
        "max_brightness": int(read(f"{BL}/max_brightness", "255") or 255),
    }
    st["updates"] = update_status()
    try: st["storage"] = json.loads(read("/var/lib/adw-kiosk/storage-health.json", "{}"))
    except ValueError: st["storage"] = {}
    return st


def validate_config(new):
    cfg = json.loads(read(CONFIG, "{}") or "{}")
    pages = new.get("pages")
    if not isinstance(pages, list) or not pages:
        raise ValueError("at least one page is required")
    clean = []
    for p in pages:
        url = str(p.get("url", "")).strip()
        if not re.match(r"^https?://\S+$", url): raise ValueError(f"bad URL: {url!r}")
        mins = float(p.get("minutes", 0))
        if not 0.5 <= mins <= 1440: raise ValueError(f"minutes must be 0.5-1440 ({url})")
        zoom = int(p.get("zoom") or 100)
        if not 50 <= zoom <= 300: raise ValueError(f"zoom must be 50-300% ({url})")
        clean.append({"url": url, "minutes": int(mins) if mins == int(mins) else mins, "zoom": zoom})
    cfg["pages"] = clean
    s = new.get("schedule", {})
    if not (HHMM.match(str(s.get("off", ""))) and HHMM.match(str(s.get("on", "")))): raise ValueError("schedule times must be HH:MM")
    cfg["schedule"] = {"enabled": bool(s.get("enabled")), "off": s["off"], "on": s["on"]}
    mx = int(read(f"{BL}/max_brightness", "255") or 255)
    rules = {"brightness": (1, mx), "touch_wake_minutes": (1, 120), "idle_return_seconds": (10, 3600), "offline_slide_seconds": (3, 600), "cursor_park_seconds": (5, 3600), "volume": (0, 100)}
    for k, (lo, hi) in rules.items():
        if k in new:
            v = int(new[k])
            if not lo <= v <= hi: raise ValueError(f"{k} must be {lo}-{hi}")
            cfg[k] = v
    if "rotation" in new:
        if new["rotation"] not in ("auto", "landscape", "portrait-left", "portrait-right", "landscape-flipped"):
            raise ValueError("unknown screen orientation")
        cfg["rotation"] = new["rotation"]
    if "rotation_swap_portrait" in new:
        cfg["rotation_swap_portrait"] = bool(new["rotation_swap_portrait"])
    if "nightly_browser_restart" in new:
        v = str(new["nightly_browser_restart"] or "")
        if v and not HHMM.match(v): raise ValueError("nightly restart must be HH:MM or empty")
        cfg["nightly_browser_restart"] = v
    return cfg


# ------------------------------------------------------------------ HTTP
class H(http.server.BaseHTTPRequestHandler):
    server_version = "adw-admin"
    sys_version = ""

    def log_message(self, fmt, *a):
        if not self.path.startswith(("/api/status", "/api/screenshot", "/photo/")):
            print(self.client_address[0], fmt % a, flush=True)

    # --- plumbing
    def send(self, code, body=b"", ctype="application/json", headers=()):
        if isinstance(body, (dict, list)): body = json.dumps(body).encode()
        elif isinstance(body, str): body = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        for k, v in headers: self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)

    def body(self, limit=1 << 20):
        n = int(self.headers.get("Content-Length") or 0)
        if n > limit: raise ValueError("request too large")
        return self.rfile.read(n)

    def jbody(self):
        return json.loads(self.body() or b"{}")

    def authed(self):
        c = self.headers.get("Cookie", "")
        m = re.search(r"(?:^|;\s*)adw_session=([A-Za-z0-9_-]+)", c)
        with lock:
            now = time.time()
            for t in [t for t, e in sessions.items() if e < now]: sessions.pop(t)
            return bool(m and m.group(1) in sessions)

    def csrf_ok(self):
        return self.headers.get("X-ADW") == "1"   # custom header: cross-site forms cannot send it

    # --- routes
    def do_GET(self):
        p = urllib.parse.urlparse(self.path).path
        if p in ("/", "/index.html"):
            with open(os.path.join(HERE, "admin.html"), "rb") as f:
                return self.send(200, f.read(), "text/html; charset=utf-8")
        if not self.authed(): return self.send(401, {"error": "login required"})
        if p == "/api/status": return self.send(200, status())
        if p == "/api/config": return self.send(200, read(CONFIG, "{}"))
        if p == "/api/screenshot":
            try: return self.send(200, cdp_screenshot(), "image/jpeg")
            except Exception as e: return self.send(503, {"error": f"screenshot failed: {e}"})
        if p == "/api/photos":
            files = sorted(f for f in os.listdir(PHOTOS) if PHOTO_RE.match(f)) if os.path.isdir(PHOTOS) else []
            return self.send(200, [{"name": f, "kb": os.path.getsize(f"{PHOTOS}/{f}") // 1024} for f in files])
        if p.startswith("/photo/"):
            name = urllib.parse.unquote(p[7:])
            if not PHOTO_RE.match(name) or not os.path.isfile(f"{PHOTOS}/{name}"): return self.send(404, {"error": "not found"})
            with open(f"{PHOTOS}/{name}", "rb") as f:
                ext = name.rsplit(".", 1)[1].lower()
                return self.send(200, f.read(), {"png": "image/png", "webp": "image/webp"}.get(ext, "image/jpeg"),
                                 headers=[("Cache-Control", "private, max-age=86400")])
        if p == "/api/logs":
            return self.send(200, {"kioskd": run(["journalctl", "-u", "adw-kioskd", "-n", "60", "--no-pager", "-o", "short"])})
        return self.send(404, {"error": "not found"})

    def do_POST(self):
        p = urllib.parse.urlparse(self.path).path
        ip = self.client_address[0]
        if not self.csrf_ok(): return self.send(403, {"error": "missing header"})
        try:
            if p == "/api/login":
                with lock:
                    n, last = fails.get(ip, (0, 0))
                    if n >= 10 and time.time() - last < 300: return self.send(429, {"error": "too many attempts, wait 5 minutes"})
                if check_pw(str(self.jbody().get("password", ""))):
                    tok = secrets.token_urlsafe(32)
                    with lock: sessions[tok] = time.time() + SESSION_HOURS * 3600; fails.pop(ip, None)
                    return self.send(200, {"ok": True}, headers=[("Set-Cookie", f"adw_session={tok}; HttpOnly; SameSite=Strict; Path=/; Max-Age={SESSION_HOURS * 3600}")])
                with lock: fails[ip] = (fails.get(ip, (0, 0))[0] + 1, time.time())
                time.sleep(2)
                return self.send(403, {"error": "wrong password"})
            if not self.authed(): return self.send(401, {"error": "login required"})
            if p == "/api/logout":
                m = re.search(r"adw_session=([A-Za-z0-9_-]+)", self.headers.get("Cookie", ""))
                with lock: sessions.pop(m.group(1) if m else "", None)
                return self.send(200, {"ok": True}, headers=[("Set-Cookie", "adw_session=; Max-Age=0; Path=/")])
            if p == "/api/config":
                cfg = validate_config(self.jbody())
                write_atomic(CONFIG, json.dumps(cfg, indent=2) + "\n")
                run(["/usr/local/sbin/adw-audio-setup"])          # apply the speaker volume now
                return self.send(200, {"ok": True, "config": cfg})
            if p == "/api/cmd":
                cmd = str(self.jbody().get("cmd", ""))
                if not re.match(r"^(next|prev|reload|wake|page:\d{1,3})$", cmd): return self.send(400, {"error": "bad command"})
                with open(CMD, "w") as f: f.write(cmd)
                return self.send(200, {"ok": True})
            if p == "/api/action":
                a = str(self.jbody().get("action", ""))
                if a == "restart-browser":
                    subprocess.Popen(["systemctl", "restart", "adw-kiosk.service"]); return self.send(200, {"ok": True})
                if a == "reboot":
                    subprocess.Popen(["sh", "-c", "sleep 2; systemctl reboot"]); return self.send(200, {"ok": True})
                if a == "test-sound":
                    subprocess.Popen(["aplay", "-q", "-D", "default", "/usr/share/adw-audio/chime.wav"])
                    return self.send(200, {"ok": True})
                if a == "update-resume":
                    out = run(["/usr/local/sbin/adw-update", "--resume"]); _upd_cache[0] = 0
                    return self.send(200, {"ok": True, "output": out})
                return self.send(400, {"error": "unknown action"})
            if p == "/api/photos":
                name = os.path.basename(urllib.parse.unquote(self.headers.get("X-Filename", "")))
                name = re.sub(r"[^A-Za-z0-9._ -]", "_", name)
                if not PHOTO_RE.match(name): return self.send(400, {"error": "use .jpg/.png/.webp file names"})
                data = self.body(MAX_PHOTO)
                if not (data[:3] == b"\xff\xd8\xff" or data[:8] == b"\x89PNG\r\n\x1a\n" or data[8:12] == b"WEBP"):
                    return self.send(400, {"error": "not an image"})
                os.makedirs(PHOTOS, exist_ok=True)
                tmp = f"{PHOTOS}/.{name}.part"
                with open(tmp, "wb") as f: f.write(data)
                os.chmod(tmp, 0o644); os.replace(tmp, f"{PHOTOS}/{name}")
                return self.send(200, {"ok": True, "name": name})
            if p == "/api/password":
                b = self.jbody()
                if not check_pw(str(b.get("old", ""))): time.sleep(2); return self.send(403, {"error": "current password is wrong"})
                new = str(b.get("new", ""))
                if len(new) < 10: return self.send(400, {"error": "use at least 10 characters"})
                write_atomic(PWFILE, hash_pw(new) + "\n", 0o600, "root")
                with lock: sessions.clear()
                return self.send(200, {"ok": True})
            return self.send(404, {"error": "not found"})
        except (ValueError, KeyError, TypeError) as e:
            return self.send(400, {"error": str(e)})

    def do_DELETE(self):
        p = urllib.parse.urlparse(self.path).path
        if not self.csrf_ok(): return self.send(403, {"error": "missing header"})
        if not self.authed(): return self.send(401, {"error": "login required"})
        if p.startswith("/api/photos/"):
            name = urllib.parse.unquote(p[12:])
            if not PHOTO_RE.match(name) or not os.path.isfile(f"{PHOTOS}/{name}"): return self.send(404, {"error": "not found"})
            os.unlink(f"{PHOTOS}/{name}")
            return self.send(200, {"ok": True})
        return self.send(404, {"error": "not found"})


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)   # IPv4 + IPv6
        super().server_bind()


if __name__ == "__main__":
    import sys
    if sys.argv[1:] == ["--set-password"]:   # password on stdin (never on the command line)
        pw = sys.stdin.readline().rstrip("\n")
        if len(pw) < 10: sys.exit("use at least 10 characters")
        write_atomic(PWFILE, hash_pw(pw) + "\n", 0o600, "root"); print("password set"); sys.exit(0)
    if not os.path.exists(PWFILE):
        sys.exit(f"no admin password: run  echo 'new password' | {sys.argv[0]} --set-password")
    print(f"adw-admin listening on :{PORT}", flush=True)
    Server(("::", PORT), H).serve_forever()
