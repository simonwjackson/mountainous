"""Writes the kit, locked, and opens it again. Plain secrets pass through pipes only."""

import base64
import io
import json
import os
import re
import subprocess
import tarfile
from pathlib import Path

from sources import KitError

PAGE, KIT, READ_ME = "OPEN-ME.html", "kit.age", "READ-ME.txt"
TOP = "emergency-kit"
SEALED = re.compile(r'<script id="sealed" type="text/plain">([A-Za-z0-9+/=]+)</script>')


def _age(mode, passphrase, **streams):
    """The plain age program. Its passphrase comes through a pipe (age-plugin-batchpass)."""
    read, write = os.pipe()
    os.write(write, passphrase.encode())
    os.close(write)
    try:
        return subprocess.Popen(["age", mode, "-j", "batchpass"], pass_fds=[read],
                                env={"PATH": os.environ["PATH"], "AGE_PASSPHRASE_FD": str(read)},
                                stderr=subprocess.DEVNULL, **streams)
    finally:
        os.close(read)


def _through_age(mode, passphrase, data):
    process = _age(mode, passphrase, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    out, _ = process.communicate(data)
    return out if process.returncode == 0 else None


def write_page(folder, template, payload, passphrase, made_text):
    sealed = _through_age("-e", passphrase, json.dumps(payload).encode())
    if not sealed:
        raise KitError("The kit could not be locked. Try again; if it happens twice, tell the chat “age”.")
    page = (template.replace("{{MADE_ISO}}", payload["made"]).replace("{{MADE_TEXT}}", made_text)
            .replace("{{SEALED}}", base64.b64encode(sealed).decode()))
    _store(folder / PAGE, page.encode())


def open_page(folder, passphrase):
    """What the page holds, or None when the passphrase is wrong."""
    found = SEALED.search((folder / PAGE).read_text())
    if not found:
        raise KitError(f"{PAGE} in {folder} is damaged.")
    plain = _through_age("-d", passphrase, base64.b64decode(found[1]))
    return json.loads(plain) if plain else None


def _store(path, data):
    with open(path, "wb") as file:
        file.write(data)
        file.flush()
        os.fsync(file.fileno())


def write_read_me(folder, text):
    _store(folder / READ_ME, text.encode())


def write_kit(folder, small_files, repo, passphrase):
    """One tar of everything, straight into age. The small files come first."""
    with open(folder / KIT, "wb") as out:
        process = _age("-e", passphrase, stdin=subprocess.PIPE, stdout=out)
        try:
            with tarfile.open(fileobj=process.stdin, mode="w|") as tar:
                for name, data in small_files.items():
                    member = tarfile.TarInfo(f"{TOP}/{name}")
                    member.size, member.mode = len(data), 0o600
                    tar.addfile(member, io.BytesIO(data))
                tar.add(repo, f"{TOP}/repo", filter=_nobodys)
            process.stdin.close()
        except BrokenPipeError:
            pass
        if process.wait():
            raise KitError("The kit could not be locked. Try again; if it happens twice, tell the chat “age”.")
        os.fsync(out.fileno())


def _nobodys(member):
    member.uid = member.gid = 0
    member.uname = member.gname = ""
    member.mode = 0o700 if member.isdir() else 0o600
    return member


def open_kit(folder, passphrase, target):
    """Read kit.age back from the stick itself. The small files stay in memory; only the
    repository, which restic has locked, goes to `target`."""
    target.mkdir()
    small = {}
    with open(folder / KIT, "rb") as file:
        os.posix_fadvise(file.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
        process = _age("-d", passphrase, stdin=file, stdout=subprocess.PIPE)
        try:
            with tarfile.open(fileobj=process.stdout, mode="r|") as tar:
                for member in tar:
                    name = Path(member.name).relative_to(TOP)
                    if name.parts[0] == "repo":
                        tar.extract(member.replace(name=str(name)), target, filter="data")
                    else:
                        small[str(name)] = tar.extractfile(member).read()
            process.stdout.read()
        except tarfile.TarError:
            raise KitError("The kit could not be locked. Try again; if it happens twice, tell the chat “age”.") from None
        finally:
            process.stdout.close()
            code = process.wait()
    if code:
        raise KitError("The kit could not be locked. Try again; if it happens twice, tell the chat “age”.")
    return small, target / "repo"
