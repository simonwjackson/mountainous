"""The units beside a gateway: none runs OpenClaw before the gateway is healthy. Usage: openclaw-start-order.py UNITS.json"""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time

healthy = threading.Event()


class Gateway(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200 if healthy.is_set() else 503)
        self.end_headers()
        self.wfile.write(json.dumps({"ok": healthy.is_set()}).encode())

    def log_message(self, *_):
        pass


units = json.loads(Path(sys.argv[1]).read_text())
wrong, found = [], set()
for unit in units:
    name = f"{unit['person']}: {unit['name']}"
    text = Path(unit["start"].split()[0]).read_text()
    runs = re.search(r"openclaw-admin gateway|/bin/openclaw ", text)
    if not runs:
        continue
    found.add(unit["name"])
    waits = re.search(r"^\S*/bin/openclaw-after-gateway$", text, re.M)
    if not waits or waits.start() > runs.start():
        wrong.append(f"{name} does not wait for the gateway")
    if unit["type"] not in ("simple", "exec"):
        wrong.append(f"{name} holds up a switch: Type={unit['type']}")
    if unit["restart"] not in ("always", "on-failure") or str(unit["limit"]) != "0":
        wrong.append(f"{name} can end up failed for good")
if not {"openclaw-session-share", "openclaw-morning-brief"} <= found:
    wrong.append(f"units were not found: {sorted(found)}")

# The sharing unit itself: no gateway, then one that is not healthy yet, then a healthy one.
share = next(u for u in units if u["name"] == "openclaw-session-share")
calls = Path("calls").resolve()
Path("front-door").write_text("test-only")
run = subprocess.Popen(share["start"].split(), env=os.environ | {"CALLS": str(calls), "CREDENTIALS_DIRECTORY": os.getcwd()})
time.sleep(3)
if calls.exists() or run.poll() is not None:
    wrong.append("the sharing unit ran without a gateway")
server = HTTPServer(("127.0.0.1", 18789), Gateway)
threading.Thread(target=server.serve_forever, daemon=True).start()
time.sleep(4)
if calls.exists() or run.poll() is not None:
    wrong.append("the sharing unit ran before the gateway was healthy")
healthy.set()
try:
    run.wait(20)
except subprocess.TimeoutExpired:
    run.kill()
if not calls.exists() or calls.read_text() != "node\n":
    wrong.append("the sharing unit did not run with a healthy gateway")
if wrong:
    sys.exit("\n".join(wrong))
print(f"{len(found)} kinds of unit wait for their gateway: {', '.join(sorted(found))}")
