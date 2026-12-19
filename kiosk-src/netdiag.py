#!/usr/bin/env python3
"""Navigate the kiosk tab to a URL and report redirects and blocked cookies: netdiag.py URL"""
import json, sys, time, urllib.request
import websocket

t = [x for x in json.load(urllib.request.urlopen("http://127.0.0.1:9222/json")) if x["type"] == "page"][0]
ws = websocket.create_connection(t["webSocketDebuggerUrl"], timeout=5, suppress_origin=True)
n = 0
def send(method, params=None):
    global n; n += 1
    ws.send(json.dumps({"id": n, "method": method, "params": params or {}})); return n
send("Network.enable")
send("Page.navigate", {"url": sys.argv[1]})
end = time.time() + 20; redirects = 0
while time.time() < end:
    try:
        m = json.loads(ws.recv())
    except websocket.WebSocketTimeoutException:
        continue
    meth, p = m.get("method"), m.get("params", {})
    if meth == "Network.requestWillBeSent" and p.get("redirectResponse") and redirects < 6:
        redirects += 1
        print(f"redirect {p['redirectResponse']['status']}: {p['redirectResponse']['url'][:110]}\n      -> {p['request']['url'][:110]}")
    elif meth == "Network.responseReceivedExtraInfo" and p.get("blockedCookies"):
        for c in p["blockedCookies"][:4]:
            print("BLOCKED set-cookie:", c.get("cookie", {}).get("name") or c.get("cookieLine", "")[:40], c.get("blockedReasons"))
    elif meth == "Network.requestWillBeSentExtraInfo" and p.get("associatedCookies") and redirects < 3:
        bad = [c for c in p["associatedCookies"] if c.get("blockedReasons")]
        for c in bad[:3]:
            print("NOT SENT cookie:", c["cookie"]["name"], c["blockedReasons"])
    elif meth == "Network.loadingFailed":
        print("loadingFailed:", p.get("errorText")); break
print("total redirects seen:", redirects)
