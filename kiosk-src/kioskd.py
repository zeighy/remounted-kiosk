#!/usr/bin/env python3
"""adw-kioskd: page rotation, screen schedule, offline fallback, self-healing and touch handling
for the ADW kiosk. Drives Chromium over the DevTools protocol on 127.0.0.1:9222.

Runs as the unprivileged 'kiosk' user (groups: video for backlight, input for touch).
Config: /etc/adw-kiosk/kiosk.json (re-read automatically when it changes).
State:  /run/adw-kiosk/state.json (for the admin page / monitoring).
"""
import fcntl, glob, json, os, select, signal, socket, struct, subprocess, sys, time
import urllib.parse, urllib.request
from datetime import datetime, timedelta

try:
    import websocket  # python3-websocket
except ImportError:
    print("python3-websocket is required", file=sys.stderr); sys.exit(1)

CONFIG = "/etc/adw-kiosk/kiosk.json"
STATE_DIR = "/run/adw-kiosk"
OFFLINE_DIR = "/var/lib/adw-kiosk/offline"
PHOTO_DIR = "/var/lib/adw-kiosk/photos"
RESTART_STAMP = "/var/lib/adw-kiosk/last-nightly-restart"
DEVTOOLS = "http://127.0.0.1:9222"
BL = "/sys/class/backlight/backlight"
# navigation errors that mean "no network" (anything else is a problem with the page itself)
OFFLINE_ERRORS = {
    "net::ERR_INTERNET_DISCONNECTED", "net::ERR_NAME_NOT_RESOLVED", "net::ERR_NAME_RESOLUTION_FAILED",
    "net::ERR_ADDRESS_UNREACHABLE", "net::ERR_NETWORK_CHANGED", "net::ERR_CONNECTION_TIMED_OUT",
    "net::ERR_TIMED_OUT", "net::ERR_CONNECTION_REFUSED", "net::ERR_CONNECTION_RESET",
    "net::ERR_NETWORK_ACCESS_DENIED", "net::ERR_PROXY_CONNECTION_FAILED",
}
BLACK_PAGE ="data:text/html,<html><body style='background:#000'></body></html>"
# Per-page zoom (CSS zoom on <html> of the top document); __Z__ is replaced with the factor.
ZOOM_JS = r"""(function(){
 if (window.top !== window) return;
 var z = __Z__;
 function apply(){ var r = document.documentElement; if (!r) return;
  r.style.zoom = (z === 1 ? '' : String(z));
  r.style.scrollbarWidth = (z === 1 ? '' : 'none'); }
 apply(); document.addEventListener('readystatechange', apply);
})();"""
# Injected into every document: cursor hidden unless a real mouse moved in the last 3 s.
HIDE_CURSOR_JS = r"""(function(){
 if (window.__adwCursor) return; window.__adwCursor = 1;
 var HIDE = '*, *::before, *::after { cursor: none !important; }', s = null, shown = false, t;
 function ensure(){
  var r = document.documentElement; if (!r) return;
  if (!s) { s = document.createElement('style'); s.id = 'adw-cursor'; }
  if (!s.isConnected) (document.head || r).appendChild(s);
  s.textContent = shown ? '' : HIDE;
 }
 ensure();
 document.addEventListener('readystatechange', ensure);
 setInterval(ensure, 5000);   // re-attach if the page replaced <head>
 addEventListener('wheel', function(){   // scrolling with the mouse wheel also shows the cursor
  if (Date.now() - (window.__adwSynth || 0) < 1500) return;
  shown = true; ensure(); clearTimeout(t);
  t = setTimeout(function(){ shown = false; ensure(); }, 3000);
 }, {capture: true, passive: true});
 addEventListener('pointermove', function(e){
  if (e.pointerType !== 'mouse' || (e.sourceCapabilities && e.sourceCapabilities.firesTouchEvents)) return;
  if (Date.now() - (window.__adwSynth || 0) < 1500) return;   // the controller's cursor refresh, not a person
  shown = true; ensure(); clearTimeout(t);
  t = setTimeout(function(){ shown = false; ensure(); }, 3000);
 }, true);
})();"""

DEFAULTS = {
    "pages": [],                     # [{"url": "...", "minutes": 20}, ...]
    "schedule": {"enabled": True, "off": "23:00", "on": "07:00"},
    "brightness": 200,               # 1..max_brightness while the screen is on
    "touch_wake_minutes": 5,         # screen-on time after a touch during off hours
    "idle_return_seconds": 120,      # after the last touch, go back to the rotation page
    "nightly_browser_restart": "03:30",
    "freeze_check_seconds": 30,
    "online_check_seconds": 60,
    "offline_slide_seconds": 15,
    "cursor_park_seconds": 60,       # idle time before the pointer is moved into the screen corner
}


def log(*a):
    print(datetime.now().strftime("%H:%M:%S"), *a, flush=True)


def hm(s):
    h, m = s.split(":"); return int(h) * 60 + int(m)


def in_window(now_min, start, end):
    """True if now is inside [start, end) where the window may cross midnight."""
    return start <= now_min < end if start < end else (now_min >= start or now_min < end)


# ------------------------------------------------------------------ config
class Config:
    def __init__(self):
        self.mtime = None; self.data = dict(DEFAULTS)

    def maybe_reload(self):
        try:
            m = os.stat(CONFIG).st_mtime
        except FileNotFoundError:
            return False
        if m == self.mtime:
            return False
        try:
            with open(CONFIG) as f:
                d = json.load(f)
            merged = dict(DEFAULTS); merged.update(d)
            merged["schedule"] = {**DEFAULTS["schedule"], **d.get("schedule", {})}
            merged["pages"] = [p for p in merged["pages"] if p.get("url") and float(p.get("minutes", 0)) > 0]
            self.data = merged; self.mtime = m
            log(f"config loaded: {len(merged['pages'])} pages, schedule {merged['schedule']}")
            return True
        except Exception as e:
            log("config error (keeping previous):", e); self.mtime = m
            return False

    def __getitem__(self, k):
        return self.data[k]

    def get(self, k, default=None):
        return self.data.get(k, default)


# ------------------------------------------------------------------ backlight
class Screen:
    def __init__(self):
        self.on = None; self.brightness = None

    def _w(self, name, val):
        try:
            with open(f"{BL}/{name}", "w") as f:
                f.write(str(val))
        except OSError as e:
            log(f"backlight write {name} failed: {e}")

    def set(self, on, brightness):
        if on == self.on:
            if on and brightness != self.brightness:   # brightness changed on the admin page: apply now
                self._w("brightness", brightness); self.brightness = brightness
                log("backlight brightness", brightness)
            return
        self.brightness = brightness if on else self.brightness
        if on:
            self._w("bl_power", 0); self._w("brightness", brightness)
        else:
            self._w("brightness", 0); self._w("bl_power", 4)   # 4 = FB_BLANK_POWERDOWN: backlight enable off
        self.on = on
        log("screen", "ON" if on else "OFF")


# ------------------------------------------------------------------ chromium (DevTools protocol)
class Browser:
    def __init__(self):
        self.ws = None; self.msg_id = 0; self.fails = 0; self.zoom = None; self.zoom_script = None; self.kick_at = []

    def connect(self):
        try:
            with urllib.request.urlopen(f"{DEVTOOLS}/json", timeout=3) as r:
                targets = json.load(r)
            pages = [t for t in targets if t.get("type") == "page"]
            if not pages:
                return False
            self.ws = websocket.create_connection(pages[0]["webSocketDebuggerUrl"], timeout=10, suppress_origin=True)
            log("connected to chromium")
            self.zoom = None; self.zoom_script = None   # a new session starts without zoom scripts
            try:  # hide the mouse cursor in every page until real mouse movement (touch never shows it)
                self.call("Page.enable")
                self.call("Page.addScriptToEvaluateOnNewDocument", {"source": HIDE_CURSOR_JS})
                self.call("Runtime.evaluate", {"expression": HIDE_CURSOR_JS})
            except Exception as e:
                log("cursor hide script failed:", e)
            return True
        except Exception:
            self.ws = None
            return False

    def call(self, method, params=None, timeout=10):
        if not self.ws and not self.connect():
            raise ConnectionError("chromium not reachable")
        self.msg_id += 1; mid = self.msg_id
        self.ws.settimeout(timeout)
        try:
            self.ws.send(json.dumps({"id": mid, "method": method, "params": params or {}}))
            deadline = time.time() + timeout
            while time.time() < deadline:
                msg = json.loads(self.ws.recv())
                self._event(msg)
                if msg.get("id") == mid:
                    if "error" in msg:
                        raise RuntimeError(msg["error"])
                    return msg.get("result", {})
            raise TimeoutError(method)
        except (websocket.WebSocketException, OSError, TimeoutError):
            self.close(); raise

    def close(self):
        try:
            if self.ws: self.ws.close()
        except Exception:
            pass
        self.ws = None; self.zoom = None; self.zoom_script = None

    def set_zoom(self, pct):
        """Per-page zoom via CSS zoom on the top document (the page re-lays out to fill the real screen;
        input hit-testing stays correct). Registered for every new document of this DevTools session;
        a reconnect starts clean (close() resets self.zoom so the caller re-applies it)."""
        z = max(0.25, min(5.0, float(pct or 100) / 100))
        if self.zoom == z:
            return
        if self.zoom_script:
            try: self.call("Page.removeScriptToEvaluateOnNewDocument", {"identifier": self.zoom_script})
            except Exception: pass
            self.zoom_script = None
        js = ZOOM_JS.replace("__Z__", repr(z))
        if abs(z - 1) >= 0.005:
            self.zoom_script = self.call("Page.addScriptToEvaluateOnNewDocument", {"source": js}).get("identifier")
        self.call("Runtime.evaluate", {"expression": js})   # current document (cleared when z == 1)
        self.zoom = z

    def _event(self, msg):
        # any new top-level document (our navigation or the page reloading itself): refresh the cursor
        if msg.get("method") in ("Page.loadEventFired", "Page.domContentEventFired"):
            t = time.time(); self.kick_at = [t + 1, t + 5]

    def pump(self):
        """Read DevTools events that arrived since the last call (non-blocking)."""
        try:
            while self.ws and select.select([self.ws.sock], [], [], 0)[0]:
                self._event(json.loads(self.ws.recv()))
        except Exception:
            self.close()

    def kick_cursor(self):
        """Chromium only re-evaluates the cursor on mouse movement; after a page change the hidden-cursor
        style is in place but the old arrow stays drawn. Send a synthetic move (flagged so the page's
        script does not treat it as a person) so Chromium applies cursor:none."""
        if not self.kick_at or time.time() < self.kick_at[0]:
            return
        self.kick_at.pop(0)
        try:
            self.call("Runtime.evaluate", {"expression": "window.__adwSynth = Date.now()"})
            for x in (1900, 1910):   # two positions: a move to the same spot may be ignored
                self.call("Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": 1070})
        except Exception:
            pass

    def navigate(self, url):
        t = time.time(); self.kick_at = [t + 2, t + 8]
        r = self.call("Page.navigate", {"url": url}, timeout=20)
        return r.get("errorText")  # e.g. net::ERR_INTERNET_DISCONNECTED

    def alive(self):
        try:
            # doubles as a re-apply of the cursor hider (idempotent) in case a page missed it
            self.call("Runtime.evaluate", {"expression": HIDE_CURSOR_JS + ";1+1", "returnByValue": True}, timeout=10)
            self.fails = 0
            return True
        except Exception:
            self.fails += 1
            return False

    def restart(self, why):
        log(f"restarting browser ({why})")
        self.close()
        subprocess.run(["pkill", "-u", str(os.getuid()), "-x", "chromium"], check=False)
        time.sleep(5)


# ------------------------------------------------------------------ connectivity
def online(url):
    """Can we reach the page's host? (TCP connect; quick and DNS-aware)."""
    try:
        u = urllib.parse.urlparse(url)
        host = u.hostname
        if not host or u.scheme == "file":
            return True
        port = u.port or (443 if u.scheme == "https" else 80)
        with socket.create_connection((host, port), timeout=5):
            return True
    except OSError:
        return False


def write_photo_list():
    os.makedirs(OFFLINE_DIR, exist_ok=True)
    exts = (".jpg", ".jpeg", ".png", ".webp", ".gif")
    photos = sorted(f for f in os.listdir(PHOTO_DIR) if f.lower().endswith(exts)) if os.path.isdir(PHOTO_DIR) else []
    js = "window.ADW_PHOTOS = " + json.dumps([f"file://{PHOTO_DIR}/{p}" for p in photos]) + ";\n"
    try:
        old = open(f"{OFFLINE_DIR}/photos.js").read()
    except OSError:
        old = None
    if js != old:
        with open(f"{OFFLINE_DIR}/photos.js", "w") as f:
            f.write(js)


# ------------------------------------------------------------------ input (touch / keyboard / mouse)
EV_KEY, EV_ABS = 0x01, 0x03
BTN_TOUCH, ABS_X, ABS_Y, ABS_MT_POSITION_X, ABS_MT_POSITION_Y = 0x14a, 0x00, 0x01, 0x35, 0x36
ROTATION_FILE = "/run/adw-rotate/rotation"   # written by adw-rotate
EVENT = struct.Struct("llHHi")


def eviocgabs(code):
    return (2 << 30) | (24 << 16) | (ord("E") << 8) | (0x40 + code)


PARK_NAME = b"adw-cursor-park"


class CursorPark:
    """A virtual relative mouse (uinput). Moving it far right/down clamps the compositor pointer into the
    bottom-right corner, so the arrow is drawn off-screen. Independent of what the page does (iframes,
    re-renders). Our own Inputs reader ignores this device by name."""
    UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_RELBIT, UI_DEV_CREATE = 0x40045564, 0x40045565, 0x40045566, 0x5501

    def __init__(self):
        self.fd = None
        try:
            fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
            fcntl.ioctl(fd, self.UI_SET_EVBIT, 0x01); fcntl.ioctl(fd, self.UI_SET_KEYBIT, 0x110)   # EV_KEY, BTN_LEFT
            fcntl.ioctl(fd, self.UI_SET_EVBIT, 0x02)                                                # EV_REL
            fcntl.ioctl(fd, self.UI_SET_RELBIT, 0x00); fcntl.ioctl(fd, self.UI_SET_RELBIT, 0x01)    # REL_X, REL_Y
            # struct uinput_user_dev: name[80], input_id (bustype=BUS_VIRTUAL), ff_effects_max, abs arrays
            os.write(fd, struct.pack("80sHHHHi", PARK_NAME, 0x06, 0x1, 0x1, 1, 0) + bytes(4 * 64 * 4))
            fcntl.ioctl(fd, self.UI_DEV_CREATE)
            self.fd = fd
        except OSError as e:
            log("cursor park unavailable:", e)

    def park(self):
        if self.fd is None:
            return
        try:
            for _ in range(3):   # pointer acceleration/clamping: a few big moves always reach the corner
                os.write(self.fd, EVENT.pack(0, 0, 0x02, 0x00, 3000) + EVENT.pack(0, 0, 0x02, 0x01, 3000) + EVENT.pack(0, 0, 0, 0, 0))
        except OSError:
            pass


class Inputs:
    def __init__(self):
        self.fds = {}; self.width = {}; self.height = {}; self.last_scan = 0; self.ignored = set()
        self.touch = {}  # fd -> {"x0", "x", "t0", "down"}

    def scan(self):
        if time.time() - self.last_scan < 30:
            return
        self.last_scan = time.time()
        for path in glob.glob("/dev/input/event*"):
            if path in self.fds.values() or path in self.ignored:
                continue
            try:
                fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
            except OSError:
                continue
            try:
                buf = bytearray(256); fcntl.ioctl(fd, (2 << 30) | (256 << 16) | (ord("E") << 8) | 0x06, buf)
                if bytes(buf).split(bytes(1))[0] in (PARK_NAME, b"gsensor"):   # not user input
                    os.close(fd); self.ignored.add(path); continue   # our virtual mouse / the accelerometer
            except OSError:
                pass
            self.fds[fd] = path
            for store, codes in ((self.width, (ABS_MT_POSITION_X, ABS_X)), (self.height, (ABS_MT_POSITION_Y, ABS_Y))):
                for code in codes:
                    try:
                        buf = bytearray(24); fcntl.ioctl(fd, eviocgabs(code), buf)
                        _, mn, mx, *_ = struct.unpack("6i", buf)
                        if mx > mn:
                            store[fd] = mx - mn; break
                    except OSError:
                        pass

    def screen_dx(self, fd, st):
        """Raw touch movement -> horizontal movement on the (possibly rotated) screen. The raw panel x axis
        runs left->right in landscape; in portrait the screen's horizontal is the raw y axis."""
        try: rot = open(ROTATION_FILE).read().strip()
        except OSError: rot = "landscape"
        if rot in ("portrait-left", "portrait-right"):
            h = self.height.get(fd)
            if not h or st.get("y0") is None or st.get("y") is None: return None
            d = (st["y"] - st["y0"]) / h
            return d if rot == "portrait-left" else -d
        w = self.width.get(fd)
        if not w or st.get("x0") is None or st.get("x") is None: return None
        d = (st["x"] - st["x0"]) / w
        return -d if rot == "landscape-flipped" else d

    def poll(self, timeout):
        """Returns (interacted, swipe) where swipe is -1 (left), +1 (right) or 0."""
        self.scan()
        if not self.fds:
            time.sleep(timeout); return False, 0
        r, _, _ = select.select(list(self.fds), [], [], timeout)
        interacted, swipe = False, 0
        for fd in r:
            try:
                data = os.read(fd, EVENT.size * 64)
            except OSError:   # device went away (e.g. touch driver re-probed after a rotation): rescan soon
                os.close(fd); self.fds.pop(fd, None); self.last_scan = time.time() - 27; continue
            for i in range(0, len(data) - EVENT.size + 1, EVENT.size):
                _, _, typ, code, val = EVENT.unpack_from(data, i)
                st = self.touch.setdefault(fd, {"down": False})
                if typ == EV_KEY and code == BTN_TOUCH:
                    interacted = True
                    if val == 1:
                        st.update(down=True, t0=time.time(), x0=None, x=None, y0=None, y=None)
                    elif st.get("down"):
                        st["down"] = False
                        if time.time() - st["t0"] < 1.5:
                            h = self.screen_dx(fd, st)   # horizontal movement on screen, as a fraction of its width
                            if h is not None and abs(h) > 0.25:
                                swipe = -1 if h < 0 else 1
                elif typ == EV_KEY and val == 1:
                    interacted = True
                elif typ == EV_ABS and code in (ABS_X, ABS_MT_POSITION_X, ABS_Y, ABS_MT_POSITION_Y):
                    if st.get("down"):
                        k = "x" if code in (ABS_X, ABS_MT_POSITION_X) else "y"
                        if st.get(k + "0") is None: st[k + "0"] = val
                        st[k] = val
                elif typ == 0x02:  # EV_REL: mouse movement
                    interacted = True
        return interacted, swipe


def read_command():
    path = f"{STATE_DIR}/cmd"
    try:
        with open(path) as f:
            cmd = f.read().strip()
        os.unlink(path)
        return cmd
    except OSError:
        return None


# ------------------------------------------------------------------ main loop
def main():
    os.makedirs(STATE_DIR, exist_ok=True)
    cfg, screen, br, inp = Config(), Screen(), Browser(), Inputs()
    park, parked = CursorPark(), False
    idx, slot_end = 0, 0.0
    showing = None             # url currently displayed
    mode = "start"             # rotation | offline | off | interactive
    last_touch, wake_until = 0.0, 0.0
    last_freeze_check = last_online_check = 0.0
    last_restart_day = None
    offline_since = None
    signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))

    while True:
        if cfg.maybe_reload():
            idx, slot_end, showing = 0, 0.0, None
        pages = cfg["pages"]; sched = cfg["schedule"]
        now = time.time(); dt = datetime.now(); now_min = dt.hour * 60 + dt.minute

        interacted, swipe = inp.poll(1.0)
        now = time.time()
        if interacted:
            last_touch = now
        br.pump()
        if interacted:
            parked = False
        if not (last_touch and now - last_touch < 10):   # never while someone is using the mouse/touch
            br.kick_cursor()
            if not parked and now - last_touch >= cfg["cursor_park_seconds"]:
                park.park(); parked = True   # pointer into the bottom-right corner (arrow off-screen)

        # --- commands from the admin page (/run/adw-kiosk/cmd, one word per write)
        cmd = read_command()
        if cmd:
            log("admin command:", cmd)
            if cmd == "next": swipe = -1
            elif cmd == "prev": swipe = 1
            elif cmd == "reload": showing = None
            elif cmd == "wake": wake_until = now + 60 * cfg["touch_wake_minutes"]
            elif cmd.startswith("page:") and pages:
                try: idx = int(cmd[5:]) % len(pages); slot_end = 0; showing = None; mode = "rotation"; last_touch = 0
                except ValueError: pass

        # --- screen schedule
        off_hours = sched.get("enabled", True) and in_window(now_min, hm(sched["off"]), hm(sched["on"]))
        if off_hours and interacted and not screen.on:
            wake_until = now + 60 * cfg["touch_wake_minutes"]
            log("touch during off hours: waking screen")
        if off_hours and interacted and screen.on:
            wake_until = now + 60 * cfg["touch_wake_minutes"]
        screen_on = (not off_hours) or now < wake_until
        screen.set(screen_on, cfg["brightness"])

        # --- nightly browser restart (only while the screen is off)
        rt = cfg.get("nightly_browser_restart")
        if rt and not screen_on and now_min >= hm(rt):
            if last_restart_day is None:
                try: last_restart_day = open(RESTART_STAMP).read().strip()
                except OSError: last_restart_day = ""
            today = dt.date().isoformat()
            if last_restart_day != today:
                last_restart_day = today; br.restart("nightly"); showing = None
                try:
                    with open(RESTART_STAMP, "w") as f: f.write(today)
                except OSError: pass

        # --- freeze detection
        if now - last_freeze_check > cfg["freeze_check_seconds"]:
            last_freeze_check = now
            if not br.alive():
                log(f"browser not responding ({br.fails})")
                if br.fails == 2:
                    try: br.call("Page.reload", {"ignoreCache": True}, timeout=10)
                    except Exception: pass
                elif br.fails >= 3:
                    br.restart("unresponsive"); br.fails = 0; showing = None
                continue

        # --- what should be shown
        try:
            if not screen_on:
                if showing != BLACK_PAGE:
                    br.set_zoom(100); br.navigate(BLACK_PAGE); showing = BLACK_PAGE; mode = "off"
                slot_end = 0  # restart the current slot when the screen comes back
                continue
            if not pages:
                continue
            if showing == BLACK_PAGE:      # screen just came back on: reload the current rotation page
                showing = None; mode = "rotation"

            # touch interaction: leave the page alone; swipe skips; idle returns to rotation
            if swipe:
                idx = (idx + (1 if swipe < 0 else -1)) % len(pages)
                slot_end = 0; showing = None   # showing=None: load this page now, don't advance again
                log("swipe ->", "next" if swipe < 0 else "previous")
            elif last_touch and now - last_touch < cfg["idle_return_seconds"] and showing is not None:
                # (showing is None right after a wake/swipe: load the page first, then pause)
                if mode != "interactive":
                    log("user interacting: rotation paused"); mode = "interactive"
                slot_end = max(slot_end, now + 5)
                continue
            elif mode == "interactive":
                log("idle: returning to rotation"); mode = "rotation"; showing = None

            # advance the slot first, so the reachability check below is for the page we are about to show
            if now >= slot_end and showing is not None and mode == "rotation" and not offline_since:
                idx = (idx + 1) % len(pages); showing = None
            page = pages[idx % len(pages)]
            if now - last_online_check > cfg["online_check_seconds"] or showing is None:
                last_online_check = now
                if online(page["url"]):
                    if offline_since:
                        log("back online"); offline_since = None; showing = None
                else:
                    if not offline_since:
                        log("offline: showing photo page"); offline_since = now
            if offline_since:
                write_photo_list()
                off_url = f"file://{OFFLINE_DIR}/index.html?s={int(cfg['offline_slide_seconds'])}"
                if showing != off_url:
                    br.set_zoom(100); br.navigate(off_url); showing = off_url; mode = "offline"
                continue

            if showing is None:
                br.set_zoom(page.get("zoom", 100))
                err = br.navigate(page["url"])
                if err and err not in OFFLINE_ERRORS:
                    # e.g. a first-visit cookie handshake (ERR_TOO_MANY_REDIRECTS): retry once
                    log(f"page error {err}, retrying once"); time.sleep(5)
                    err = br.navigate(page["url"])
                showing = page["url"]; mode = "rotation"
                slot_end = now + 60 * float(page["minutes"])
                log(f"page {idx + 1}/{len(pages)}: {page['url']} for {page['minutes']} min" + (f" at {page['zoom']}%" if page.get("zoom", 100) != 100 else "") + (f" (error {err})" if err else ""))
                if err in OFFLINE_ERRORS:
                    offline_since = now
                elif err and len(pages) > 1:
                    log("page still failing: moving to the next page"); slot_end = now
        except Exception as e:
            log("browser error:", e); showing = None
        finally:
            try:
                with open(f"{STATE_DIR}/state.json.tmp", "w") as f:
                    json.dump({"time": dt.isoformat(timespec="seconds"), "mode": mode, "screen_on": screen.on,
                               "page_index": idx, "showing": showing, "offline": bool(offline_since),
                               "slot_ends": int(slot_end), "wake_until": int(wake_until)}, f)
                os.replace(f"{STATE_DIR}/state.json.tmp", f"{STATE_DIR}/state.json")
            except OSError:
                pass


if __name__ == "__main__":
    main()
