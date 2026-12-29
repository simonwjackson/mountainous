"""Fetches what the tool does not ask for. Each piece comes from one small program in
the folder `sources`; HELPERS.md says what each must do."""

import base64
import json
import os
import subprocess
import tarfile
from datetime import datetime
from pathlib import Path

REPO_PARTS = {"config", "keys", "snapshots", "index", "data"}


class KitError(Exception):
    """Something Simon must read, in plain words."""


def _start(sources, name, **options):
    try:
        return subprocess.Popen([sources / name], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, **options)
    except OSError as error:
        raise KitError(f"The program sources/{name} does not start ({error.strerror}). HELPERS.md says what it must do.") from None


def _read(sources, name):
    process = _start(sources, name, stderr=subprocess.DEVNULL)
    try:
        out, _ = process.communicate(timeout=180)
    except subprocess.TimeoutExpired:
        process.kill()
        raise KitError(f"sources/{name} gave no answer in 3 minutes.") from None
    if process.returncode or not out.strip():
        raise KitError(f"sources/{name} gave nothing (it ended with {process.returncode}).")
    return out


def main_key(sources):
    key = _read(sources, "main-key")
    raw = key
    if key.startswith(b"-----BEGIN AGE ENCRYPTED FILE-----"):
        raw = base64.b64decode(key.split(b"\n")[1])
    if not raw.startswith(b"age-encryption.org/v1\n-> scrypt "):
        raise KitError("The main key that came is not locked with a passphrase, so it does not go into the kit.")
    return key


def guide(sources):
    text = _read(sources, "vault-guide").decode()
    if "restic" not in text:
        raise KitError("What came is not the restore guide.")
    return text


def vault_password(sources):
    lines = _read(sources, "vault-password").decode().strip("\n").split("\n")
    if len(lines) != 1:
        raise KitError("The password of the vault's copy must be one line.")
    return lines[0]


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
                    raise KitError(f"sources/vault-repo sent something that is not part of a vault copy: {member.name}")
                tar.extract(member, target, filter="data")
        process.stdout.read()
    except tarfile.TarError:
        raise KitError("The copy of the vault did not come through (sources/vault-repo).") from None
    finally:
        process.stdout.close()
        code = process.wait()
    if code:
        raise KitError(f"The copy of the vault did not come through whole (sources/vault-repo ended with {code}).")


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
        raise KitError("The password does not open the copy of the vault, or the copy is damaged.")
    times = [datetime.fromisoformat(s["time"]) for s in json.loads(result.stdout) or []]
    if not times:
        raise KitError("The copy of the vault is empty.")
    return max(times)
