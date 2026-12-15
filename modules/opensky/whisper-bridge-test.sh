#!/usr/bin/env bash
# The bridge answers whisper-server's /health and /inference and forwards
# the clip, model and key to a stand-in gateway.
set -euo pipefail
bridge=$1
work=$(mktemp -d)
printf 'secret-key\n' >"$work/key"
printf 'RIFFfakewav' >"$work/clip.wav"
cat >"$work/gateway.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        ok = (self.path == "/v1/audio/transcriptions"
              and self.headers["Authorization"] == "Bearer secret-key"
              and b"whisper-1" in body and b"RIFFfakewav" in body
              and b'name="language"\r\n\r\nen' in body)
        out = json.dumps({"text": "scroll down" if ok else "BAD"}).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(out))); self.end_headers()
        self.wfile.write(out)
    def log_message(self, *a): pass
HTTPServer(("127.0.0.1", 18431), H).serve_forever()
PY
python3 "$work/gateway.py" &
gw=$!
OPENSKY_GATEWAY_URL=http://127.0.0.1:18431/v1 OPENSKY_KEY_FILE="$work/key" \
  OPENSKY_WHISPER_PORT=18178 python3 "$bridge" &
br=$!
trap 'kill $gw $br' EXIT
for _ in $(seq 50); do curl -sf http://127.0.0.1:18178/health >/dev/null && break; sleep 0.1; done
test "$(curl -sf http://127.0.0.1:18178/health)" = '{"status": "ok"}'
out=$(curl -sf http://127.0.0.1:18178/inference -F file=@"$work/clip.wav" \
  -F response_format=json -F language=en -F translate=false)
test "$out" = '{"text": "scroll down"}' || { echo "bridge returned $out" >&2; exit 1; }
echo "whisper bridge ok"
