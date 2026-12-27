"""The Beszel hub's own API, for programs that run as the hub's user on its host.

A short-lived superuser token is signed from the hub's database, which is only read; the token stays in memory. Every write
goes through the API, so that the hub's own memory of its records is right.
"""

import base64
import hashlib
import hmac
import json
from pathlib import Path
import sqlite3
import time
import urllib.error
import urllib.request


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def superuser_token(db_path: Path) -> str:
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = db.execute("SELECT id, tokenKey FROM _superusers ORDER BY created LIMIT 1").fetchone()
        collection_id, options = db.execute(
            "SELECT id, options FROM _collections WHERE name = '_superusers'"
        ).fetchone()
    finally:
        db.close()
    if row is None:
        raise SystemExit("no superuser yet: create the first Beszel account in the web UI")
    secret = json.loads(options)["authToken"]["secret"]
    header = b64(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    claims = b64(json.dumps({
        "id": row[0], "type": "auth", "collectionId": collection_id,
        "refreshable": False, "exp": int(time.time()) + 120,
    }).encode())
    signature = hmac.new((row[1] + secret).encode(), f"{header}.{claims}".encode(), hashlib.sha256)
    return f"{header}.{claims}.{b64(signature.digest())}"


class Hub:
    def __init__(self, url: str):
        self.url = url.rstrip("/")

    def call(self, method, path, body=None, auth=None):
        headers = {"Content-Type": "application/json"}
        if auth:
            headers["Authorization"] = auth
        request = urllib.request.Request(
            self.url + path, method=method, headers=headers,
            data=None if body is None else json.dumps(body).encode(),
        )
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return response.status, json.loads(response.read() or b"null")
        except urllib.error.HTTPError as error:
            return error.code, None

    def wait(self, seconds: int) -> None:
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                if self.call("GET", "/api/health")[0] == 200:
                    return
            except OSError:
                pass
            time.sleep(2)
        raise SystemExit("hub did not answer /api/health")
