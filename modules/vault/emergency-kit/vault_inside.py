"""Signs in with bw and hands the vault back. vault.py starts it in a private namespace:
the current folder is a tmpfs that only this process and its children can see, and that
is gone when they end, however they end.

stdin   one line, a JSON object: server, email, password, code. It stays open; when it
        closes, the tool is gone, and so is everything here
stdout  JSON lines: {"signed_in": true}, then {"items": [...], "export": {...}};
        or {"error": "password" | "two-step" | "code" | "server" | "bw"}
"""

import json
import os
import subprocess
import sys
import threading


def bw(*args, secret=None, session=None):
    """No secret in the arguments. bw says nothing to a terminal: both outputs are pipes."""
    here = os.getcwd()
    env = {"PATH": os.environ["PATH"], "HOME": here, "TMPDIR": here, "BITWARDENCLI_APPDATA_DIR": here,
           "BW_NOINTERACTION": "true"}
    if "NODE_EXTRA_CA_CERTS" in os.environ:
        env["NODE_EXTRA_CA_CERTS"] = os.environ["NODE_EXTRA_CA_CERTS"]
    if session:
        env["BW_SESSION"] = session
    fds = []
    if secret is not None:
        read, write = os.pipe()
        os.write(write, secret.encode() + b"\n")
        os.close(write)
        fds = [read]
        args = (*args, "--passwordfile", f"/dev/fd/{read}")
    try:
        return subprocess.run(["bw", *args], env=env, pass_fds=fds, stdin=subprocess.DEVNULL,
                              capture_output=True, text=True)
    finally:
        for fd in fds:
            os.close(fd)


def why_login_failed(said, code):
    said = said.lower()
    if any(words in said for words in ("incorrect", "invalid master password", "invalid_grant")):
        return "password"
    if any(words in said for words in ("two-step", "two factor", "code is required", "no provider", "totp")):
        return "code" if code else "two-step"
    if any(words in said for words in ("fetch", "network", "econn", "enotfound", "timeout", "certificate")):
        return "server"
    return "bw"


def main():
    asked = json.loads(sys.stdin.readline())
    # This is process 1 of its namespace: when it ends, the kernel ends every bw as well.
    threading.Thread(target=lambda: (sys.stdin.read(), os._exit(1)), daemon=True).start()
    say = lambda message: print(json.dumps(message), flush=True)
    if bw("config", "server", asked["server"]).returncode:
        return say({"error": "bw"})
    two_step = ["--method", "0", "--code", asked["code"]] if asked["code"] else []
    login = bw("login", asked["email"], "--raw", *two_step, secret=asked["password"])
    if login.returncode or not login.stdout.strip():
        return say({"error": why_login_failed(login.stderr + login.stdout, asked["code"])})
    session = login.stdout.strip()
    say({"signed_in": True})
    try:
        export = bw("export", "--format", "json", "--raw", session=session)
        listed = bw("list", "items", "--raw", session=session)
        if export.returncode or listed.returncode:
            return say({"error": "bw"})
        say({"export": json.loads(export.stdout), "items": json.loads(listed.stdout)})
    finally:
        bw("logout")


if __name__ == "__main__":
    main()
