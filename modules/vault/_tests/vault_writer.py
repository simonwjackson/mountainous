"""Save made-up logins in a vault without a pause, and count what is lost.

  vault_writer.py seed URL                       make the made-up account
  vault_writer.py write URLS LOG [SECONDS]       save until LOG.stop exists
  vault_writer.py check URLS LOG                 compare, one line of JSON

URLS: `https://name`, or HOST=URL,... for the VM test, which has no name: then
every address is asked, and the writer uses the one that answers.
Every line of the log: time, what, number, host, milliseconds.
"""
import base64, http.client, json, os, socket, ssl, sys, threading, time, urllib.parse, uuid

EMAIL = os.environ.get("WRITER_EMAIL", "writer@example.invalid")
SECRET = os.environ.get("WRITER_HASH", base64.b64encode(b"made-up-password-hash-of-a-test!").decode())
DEVICE = str(uuid.uuid5(uuid.NAMESPACE_DNS, EMAIL))
b = lambda n: base64.b64encode(os.urandom(n)).decode()
enc = lambda: f"2.{b(16)}|{b(32)}|{b(32)}"


class Site:
    def __init__(self, url):
        self.url = urllib.parse.urlsplit(url)
        self.token = None
        self.connection = None

    def ask(self, method, path, body=None, headers={}, timeout=6):
        if self.connection is None:
            kind = http.client.HTTPSConnection if self.url.scheme == "https" else http.client.HTTPConnection
            self.connection = kind(self.url.hostname, self.url.port, timeout=timeout)
        try:
            h = {"Bitwarden-Client-Version": "2026.12.0", "Bitwarden-Client-Name": "cli", **headers}
            if self.token:
                h["Authorization"] = "Bearer " + self.token
            self.connection.request(method, path, body, h)
            r = self.connection.getresponse()
            return r.status, r.read(), r.getheader("X-Vault-Host") or "?"
        except Exception:
            self.close()
            raise

    def close(self):
        if self.connection:
            self.connection.close()
        self.connection = None

    def json(self, method, path, body):
        return self.ask(method, path, json.dumps(body), {"Content-Type": "application/json"})

    def login(self):
        self.token = None
        form = urllib.parse.urlencode({
            "grant_type": "password", "username": EMAIL, "password": SECRET, "scope": "api offline_access",
            "client_id": "cli", "deviceType": "8", "deviceIdentifier": DEVICE, "deviceName": "writer"})
        status, data, host = self.ask("POST", "/identity/connect/token", form,
                                      {"Content-Type": "application/x-www-form-urlencoded"})
        if status != 200:
            raise RuntimeError(f"login: HTTP {status}")
        self.token = json.loads(data)["access_token"]
        return host


def sites(urls):
    return [Site(u.split("=", 1)[-1]) for u in urls.split(",")]


def seed(url):
    site = Site(url)
    # Without a mail server the token for the next step is the answer.
    status, data, _ = site.json("POST", "/identity/accounts/register/send-verification-email",
                                {"email": EMAIL, "name": "Writer", "receiveMarketingEmails": False})
    if status != 200:
        sys.exit(f"register: HTTP {status} {data[:300]!r}")
    status, data, _ = site.json("POST", "/identity/accounts/register/finish", {
        "email": EMAIL, "emailVerificationToken": data.decode().strip('"'), "masterPasswordHash": SECRET, "masterPasswordHint": None,
        "key": enc(), "kdf": 0, "kdfIterations": 600000,
        "keys": {"publicKey": b(294), "encryptedPrivateKey": enc()}})
    if status != 200:
        sys.exit(f"register: HTTP {status} {data[:300]!r}")


def write(urls, log, seconds):
    all_, out, lock = sites(urls), open(log, "a", buffering=1), threading.Lock()
    end = time.time() + seconds
    over = lambda: time.time() > end or os.path.exists(log + ".stop")

    def note(*what):
        with lock:
            print(f"{time.time():.3f}", *what, sep="\t", file=out)

    def look(url):
        # Who answers at all, a new connection each time.
        while not over():
            s, start = Site(url), time.time()
            try:
                status, _, host = s.ask("GET", "/api/config", timeout=2)
                note("read" if status == 200 else "shut", 0, host, round(1000 * (time.time() - start)))
            except Exception:
                note("none", 0, url, round(1000 * (time.time() - start)))
            s.close()
            time.sleep(0.1)

    for u in urls.split(","):
        threading.Thread(target=look, args=(u.split("=", 1)[-1],), daemon=True).start()
    # One login, as an app does: the session goes on when the vault moves.
    number, token = 0, None
    while not over():
        for s in all_:
            if over():
                break
            s.token = token
            if token is None:
                try:
                    s.login()
                    token = s.token
                    note("login", 0, "", 0)
                except Exception as error:
                    note("nologin", 0, str(error)[:60], 0)
                    time.sleep(0.5)
                    continue
            while not over():
                number += 1
                start = time.time()
                note("try", number, "", 0)
                try:
                    status, data, host = s.json("POST", "/api/ciphers", {
                        "type": 1, "name": enc(), "notes": None, "favorite": False, "folderId": None,
                        "organizationId": None,
                        "login": {"username": enc(), "password": enc(), "uris": None, "totp": None}})
                except Exception as error:
                    note("no", number, type(error).__name__, round(1000 * (time.time() - start)))
                    break
                took = round(1000 * (time.time() - start))
                if status != 200:
                    note("no", number, status, took)
                    if status == 401:
                        token = None
                    break
                note("saved", number, host, took, json.loads(data)["id"])
                time.sleep(0.05)
        else:
            time.sleep(0.1)


def check(urls, log):
    rows = [line.rstrip("\n").split("\t") for line in open(log)]
    told = [r[5] for r in rows if r[1] == "saved"]
    there = None
    for s in sites(urls):
        try:
            s.login()
            _, data, host = s.ask("GET", "/api/sync?excludeDomains=true")
            there = {c["id"] for c in json.loads(data)["ciphers"]}
            break
        except Exception:
            pass
    if there is None:
        sys.exit("nobody answers")
    # Who answered, in order. One that comes back after another has answered
    # without a move in between shows two servers at once.
    turns = []
    for r in rows:
        if r[1] in ("read", "saved") and (not turns or turns[-1][0] != r[3]):
            turns.append([r[3], float(r[0])])
    saves = sorted(int(r[4]) for r in rows if r[1] == "saved")
    gap = longest = 0.0
    last = None
    for r in rows:
        if r[1] == "saved":
            if last is not None:
                longest = max(longest, float(r[0]) - last)
            last = float(r[0])
    start = float(rows[0][0])
    for r in rows:
        if r[1] in ("no", "nologin", "login") or r[1] == "saved" and int(r[4]) > 1000:
            print("SLOW", round(float(r[0]) - start, 1), *r[1:5], file=sys.stderr)
    # Without an answer to anybody: also when the writer itself still waits.
    reads = [float(r[0]) for r in rows if r[1] in ("read", "saved")]
    silent = max((b - a for a, b in zip(reads, reads[1:])), default=0)
    print(json.dumps({"told": len(told), "lost": len(set(told) - there), "host": host,
                      "turns": [t[0] for t in turns], "logins": sum(r[1] == "login" for r in rows), "no_save_s": round(longest, 1),
                      "no_answer_s": round(silent, 1),
                      "median_ms": saves[len(saves) // 2] if saves else None,
                      "p95_ms": saves[len(saves) * 95 // 100] if saves else None}))


if sys.argv[1] == "seed":
    seed(sys.argv[2])
elif sys.argv[1] == "write":
    write(sys.argv[2], sys.argv[3], float(sys.argv[4]) if len(sys.argv) > 4 else 1e9)
else:
    check(sys.argv[2], sys.argv[3])
