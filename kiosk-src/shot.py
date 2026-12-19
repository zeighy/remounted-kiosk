#!/usr/bin/env python3
"""Save a screenshot of what Chromium is showing: shot.py OUT.png [navigate-url]"""
import base64, json, sys, time, urllib.request
import websocket

t = [x for x in json.load(urllib.request.urlopen("http://127.0.0.1:9222/json")) if x["type"] == "page"][0]
ws = websocket.create_connection(t["webSocketDebuggerUrl"], timeout=30, suppress_origin=True)
n = 0
def call(method, params=None):
    global n; n += 1
    ws.send(json.dumps({"id": n, "method": method, "params": params or {}}))
    while True:
        m = json.loads(ws.recv())
        if m.get("id") == n:
            return m.get("result", {})
if len(sys.argv) > 2:
    call("Page.navigate", {"url": sys.argv[2]}); time.sleep(8)
r = call("Page.captureScreenshot", {"format": "png"})
open(sys.argv[1], "wb").write(base64.b64decode(r["data"]))
print(sys.argv[1], "|", call("Runtime.evaluate", {"expression": "location.href+' | '+document.title", "returnByValue": True})["result"]["value"][:140])
