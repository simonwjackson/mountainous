"""Fetches what the tool does not ask for. Each piece comes from one small program in
the folder `sources`; HELPERS.md says what each must do."""

import base64
import io
import json
import os
import subprocess
import tarfile
from datetime import datetime
from pathlib import Path

REPO_PARTS = {"config", "keys", "snapshots", "index", "data"}
STATE_BACKUP = {"state-backup.md", "yari.yaml", "rakku.yaml"}


class KitError(Exception):
    """Something Simon must read, in plain words."""


def _broken(what):
    return KitError(f"The copy of your server did not come. Try again; if it happens twice, tell the chat “{what}”.")


def _start(sources, name, **options):
    try:
        return subprocess.Popen([sources / name], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, **options)
    except OSError:
        raise _broken(name) from None


def _read(sources, name):
    process = _start(sources, name, stderr=subprocess.DEVNULL)
    try:
        out, _ = process.communicate(timeout=180)
    except subprocess.TimeoutExpired:
        process.kill()
        raise _broken(name) from None
    if process.returncode or not out.strip():
        raise _broken(name)
    return out


def main_key(sources):
    key = _read(sources, "main-key")
    raw = key
    if key.startswith(b"-----BEGIN AGE ENCRYPTED FILE-----"):
        raw = base64.b64decode(key.split(b"\n")[1])
    if not raw.startswith(b"age-encryption.org/v1\n-> scrypt "):
        raise _broken("main-key: not locked")
    return key


def guide(sources):
    text = _read(sources, "vault-guide").decode()
    if "restic" not in text:
        raise _broken("vault-guide")
    return text


def stand_ins(sources):
    """The page that the guide points to: how the machines that share the vault work."""
    text = _read(sources, "vault-stand-ins").decode()
    if "vault status" not in text:
        raise _broken("vault-stand-ins")
    return text


def vault_password(sources):
    lines = _read(sources, "vault-password").decode().strip("\n").split("\n")
    if len(lines) != 1:
        raise _broken("vault-password")
    return lines[0]


def state_backup(sources):
    """The guide and the locked passwords of the other backups. The main key opens them."""
    try:
        with tarfile.open(fileobj=io.BytesIO(_read(sources, "state-backup"))) as tar:
            files = {member.name: tar.extractfile(member).read() for member in tar if member.isreg()}
    except tarfile.TarError:
        raise _broken("state-backup") from None
    if set(files) != STATE_BACKUP or any(b"ENC[AES256_GCM" not in files[n] for n in files if n.endswith(".yaml")):
        raise _broken("state-backup: not locked, or not whole")
    return {n if n.endswith(".md") else f"state-backup-{n}": data for n, data in files.items()}


def vault_repo(sources, target):
    """Unpack the encrypted repository. Only restic's own files are let in."""
    target.mkdir()
    process = _start(sources, "vault-repo", stderr=subprocess.DEVNULL)
    try:
        with tarfile.open(fileobj=process.stdout, mode="r|") as tar:
            for member in tar:
                parts = Path(member.name).parts
                if not parts:
                    continue
                if parts[0] not in REPO_PARTS or not (member.isreg() or member.isdir()):
                    raise _broken("vault-repo: a strange file")
                tar.extract(member, target, filter="data")
        process.stdout.read()
    except tarfile.TarError:
        raise _broken("vault-repo") from None
    finally:
        process.stdout.close()
        code = process.wait()
    if code:
        raise _broken("vault-repo")


def restic(repo, password, *args):
    """restic reads its password from a pipe: not from its arguments, environment or a file."""
    read, write = os.pipe()
    os.write(write, password.encode() + b"\n")
    os.close(write)
    try:
        return subprocess.run(
            ["restic", "--no-cache", "--no-lock", "--repo", repo, "--password-file", f"/dev/fd/{read}", *args],
            pass_fds=[read], stdin=subprocess.DEVNULL, capture_output=True, text=True)
    finally:
        os.close(read)


def newest_copy(repo, password):
    result = restic(repo, password, "snapshots", "--json")
    if result.returncode:
        raise _broken("restic: does not open")
    times = [datetime.fromisoformat(s["time"]) for s in json.loads(result.stdout) or []]
    if not times:
        raise _broken("restic: empty")
    return max(times)
