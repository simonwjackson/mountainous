"""Opensky's local Whisper endpoint, answered by the AI gateway.

Opensky transcribes speech with whisper-server's API on 127.0.0.1:8178
(GET /health, POST /inference with a multipart "file"). This bridge answers
that API on loopback and sends each clip to the gateway's whisper-1
(/v1/audio/transcriptions), which Zao runs. Only the WAV clip and the
language leave the phone. The key comes from the file in OPENSKY_KEY_FILE.
"""

import email.parser
import email.policy
import json
import os
import sys
import urllib.error
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

GATEWAY = os.environ["OPENSKY_GATEWAY_URL"].rstrip("/")
KEY_FILE = os.environ["OPENSKY_KEY_FILE"]
PORT = int(os.environ.get("OPENSKY_WHISPER_PORT", "8178"))
MAX_BODY = 16 * 1024 * 1024


def form_fields(content_type, body):
    """Return {name: (filename, bytes)} from a multipart/form-data body."""
    message = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
        b"Content-Type: " + content_type.encode() + b"\r\n\r\n" + body
    )
    if not message.is_multipart():
        raise ValueError("expected multipart/form-data")
    fields = {}
    for part in message.iter_parts():
        name = part.get_param("name", header="content-disposition")
        if name:
            fields[name] = (part.get_filename(), part.get_payload(decode=True) or b"")
    return fields


def transcribe(audio, language):
    boundary = uuid.uuid4().hex
    parts = [("model", None, b"whisper-1"), ("response_format", None, b"json")]
    if language:
        parts.append(("language", None, language.encode()))
    parts.append(("file", "command.wav", audio))
    body = b""
    for name, filename, value in parts:
        disposition = f'form-data; name="{name}"'
        if filename:
            disposition += f'; filename="{filename}"\r\nContent-Type: audio/wav'
        body += f"--{boundary}\r\nContent-Disposition: {disposition}\r\n\r\n".encode()
        body += value + b"\r\n"
    body += f"--{boundary}--\r\n".encode()
    with open(KEY_FILE) as handle:
        key = handle.read().strip()
    request = urllib.request.Request(
        GATEWAY + "/audio/transcriptions",
        data=body,
        headers={
            "Authorization": "Bearer " + key,
            "Content-Type": "multipart/form-data; boundary=" + boundary,
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response).get("text", "")


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, data):
        payload = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        if self.path == "/health":
            self.reply(200, {"status": "ok"})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/inference":
            return self.reply(404, {"error": "not found"})
        length = int(self.headers.get("Content-Length") or 0)
        if not 0 < length <= MAX_BODY:
            return self.reply(413, {"error": "bad length"})
        try:
            fields = form_fields(
                self.headers.get("Content-Type", ""), self.rfile.read(length)
            )
            audio = fields["file"][1]
            language = (fields.get("language") or (None, b""))[1].decode()
            text = transcribe(audio, language)
        except (KeyError, ValueError) as error:
            return self.reply(400, {"error": str(error)})
        except (urllib.error.URLError, OSError) as error:
            print("gateway:", error, file=sys.stderr)
            return self.reply(502, {"error": "gateway transcription failed"})
        self.reply(200, {"text": text})

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
