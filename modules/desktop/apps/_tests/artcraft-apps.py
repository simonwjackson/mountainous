"""checks.artcraft: the artcraft-apps script against a local release site.

A real HTTP server plays GitHub (/releases/latest redirects to the tag, assets
under /releases/download/<tag>/), and each AppImage is a real squashfs behind
a minimal ELF header, so the script's own extraction reads it.
"""

import hashlib
import http.server
import os
import pathlib
import shutil
import subprocess
import tempfile
import threading

ROOT = pathlib.Path(tempfile.mkdtemp())
SITE = ROOT / "site"
ARCH = "aarch64"
MARKER = "X-ArtCraft-Launcher=true"


def appimage(app_id: str, version: str) -> bytes:
    """An ELF header whose section headers end at byte 64, then a squashfs.

    ArtCraft Studio's root entry and icon are links into usr/share, as in its
    Tauri AppImage; the other apps keep theirs at the root.
    """
    tree = ROOT / "tree" / f"{app_id}-{version}"
    image = ROOT / "tree" / f"{app_id}-{version}.sqfs"
    if image.exists():
        return HEADER + image.read_bytes()
    tree.mkdir(parents=True)
    linked = app_id == "artcraft"
    entry_name = "ArtCraft.desktop" if linked else f"ai.storyteller.{app_id}.desktop"
    icon = app_id if linked else f"ai.storyteller.{app_id}"
    entry_dir = tree / "usr/share/applications" if linked else tree
    icon_dir = tree / "usr/share/icons/hicolor/128x128/apps" if linked else tree
    entry_dir.mkdir(parents=True, exist_ok=True)
    icon_dir.mkdir(parents=True, exist_ok=True)
    (entry_dir / entry_name).write_text(
        "[Desktop Entry]\nType=Application\n"
        f"Name={app_id}\nExec={app_id}\nTryExec={app_id}\n"
        f"Icon={icon}\nX-AppImage-Version={version}\n"
    )
    (icon_dir / f"{icon}.png").write_bytes(b"png " + app_id.encode())
    if linked:
        (tree / entry_name).symlink_to(f"usr/share/applications/{entry_name}")
        (tree / f"{icon}.png").symlink_to(
            f"usr/share/icons/hicolor/128x128/apps/{icon}.png"
        )
    subprocess.run(
        ["mksquashfs", str(tree), str(image), "-quiet", "-no-progress", "-all-root"],
        check=True,
    )
    return HEADER + image.read_bytes()


HEADER = bytearray(64)
HEADER[0:4] = b"\x7fELF"
HEADER[58:60] = (64).to_bytes(2, "little")  # e_shentsize
HEADER[60:62] = (1).to_bytes(2, "little")  # e_shnum; e_shoff stays 0
HEADER = bytes(HEADER)


def publish(repo: str, tag: str, app_id: str, version: str, sums: str = "good") -> None:
    """One release of `repo`; sums is good, bad or none."""
    tag_dir = SITE / repo / "releases" / "download" / tag
    tag_dir.mkdir(parents=True)
    name = f"{app_id}-{version}-linux-{ARCH}.AppImage"
    data = appimage(app_id, version)
    (tag_dir / name).write_bytes(data)
    digest = hashlib.sha256(data).hexdigest() if sums == "good" else "0" * 64
    if sums != "none":
        (tag_dir / "SHA256SUMS.txt").write_text(
            f"{digest}  {name}\n{'1' * 64}  other.deb\n"
        )
    (SITE / repo / "latest").write_text(tag)


class Site(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body: bool) -> None:
        parts = self.path.strip("/").split("/")
        repo = "/".join(parts[:2])
        if parts[2:] == ["releases", "latest"]:
            tag = (SITE / repo / "latest").read_text()
            self.send_response(302)
            self.send_header("Location", f"/{repo}/releases/tag/{tag}")
            self.end_headers()
            return
        if parts[2:4] == ["releases", "tag"]:
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        path = SITE.joinpath(*parts)
        if not path.is_file():
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        data = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if body:
            self.wfile.write(data)

    def do_GET(self):
        self.reply(True)

    def do_HEAD(self):
        self.reply(False)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Site)
threading.Thread(target=server.serve_forever, daemon=True).start()
URL = f"http://127.0.0.1:{server.server_address[1]}"

publish("storytold/photocraft", "v1.2.0", "photocraft", "1.2.0")
publish("storytold/artcraft", "artcraft-v0.5.0", "artcraft", "0.5.0")
publish("storytold/figcraft", "v2.0.0", "figcraft", "2.0.0", sums="bad")
publish("storytold/cadcraft", "v3.0.0", "cadcraft", "3.0.0", sums="none")

APPS = {
    "photocraft": "storytold/photocraft install",
    "artcraft": "storytold/artcraft follow",
    "figcraft": "storytold/figcraft install",
    "cadcraft": "storytold/cadcraft install",
}


def run(name: str, apps: list[str], setup=None) -> tuple[pathlib.Path, int, str]:
    home = ROOT / "homes" / name
    (home / "Applications").mkdir(parents=True, exist_ok=True)
    if setup:
        setup(home)
    env = {
        "PATH": os.environ["PATH"],
        "HOME": str(home),
        "ARTCRAFT_GITHUB": URL,
        "ARTCRAFT_ARCH": ARCH,
        "ARTCRAFT_APPS": "".join(f"{a} {APPS[a]}\n" for a in apps),
    }
    done = subprocess.run(
        ["artcraft-apps"], env=env, capture_output=True, text=True, timeout=120
    )
    print(f"--- {name} (exit {done.returncode})\n{done.stderr}")
    return home, done.returncode, done.stderr


def files(home: pathlib.Path) -> list[str]:
    return sorted(p.name for p in (home / "Applications").iterdir())


def entry(home: pathlib.Path, app_id: str, name: str = "") -> str:
    name = name or f"ai.storyteller.{app_id}.desktop"
    return (home / ".local/share/applications" / name).read_text()


def place(home: pathlib.Path, name: str, app_id: str, version: str) -> None:
    """An AppImage already in ~/Applications, as a user or the launcher left it."""
    path = home / "Applications" / name
    path.write_bytes(appimage(app_id, version))
    path.chmod(0o755)


# A fresh home gets each app's latest release, executable, with a menu entry
# the launcher owns and the app's icon.
home, code, _ = run("fresh", ["photocraft", "artcraft"])
assert code == 0
assert files(home) == [
    "artcraft-0.5.0-linux-aarch64.AppImage",
    "photocraft-1.2.0-linux-aarch64.AppImage",
], files(home)
installed = home / "Applications/photocraft-1.2.0-linux-aarch64.AppImage"
assert os.access(installed, os.X_OK)
text = entry(home, "photocraft")
assert f'Exec="{installed}" %F' in text, text
assert MARKER in text and "TryExec" not in text and "X-AppImage-Version" not in text, (
    text
)
assert "Icon=ai.storyteller.photocraft" in text
assert (
    home / ".local/share/icons/ai.storyteller.photocraft.png"
).read_bytes() == b"png photocraft"
# ArtCraft Studio's linked entry and icon are read through their links.
studio = home / "Applications/artcraft-0.5.0-linux-aarch64.AppImage"
text = entry(home, "artcraft", "ArtCraft.desktop")
assert f'Exec="{studio}" %F' in text and "Name=artcraft" in text, text
assert (home / ".local/share/icons/artcraft.png").read_bytes() == b"png artcraft"

# A second run changes nothing.
before = {p: p.stat().st_mtime_ns for p in home.rglob("*") if p.is_file()}
_, code, _ = run("fresh", ["photocraft", "artcraft"])
assert code == 0
assert {p: p.stat().st_mtime_ns for p in home.rglob("*") if p.is_file()} == before


# An installed app the launcher updates is never replaced, even when older; a
# follow app moves to the newer release and its older copy goes; the
# launcher's own AppImage is not an ArtCraft Studio copy.
def older(home):
    place(home, "photocraft-1.0.0-linux-aarch64.AppImage", "photocraft", "1.0.0")
    place(home, "artcraft-0.4.0-linux-aarch64.AppImage", "artcraft", "0.4.0")
    place(
        home,
        "artcraft-launcher-9.0.0-linux-aarch64.AppImage",
        "artcraft-launcher",
        "9.0.0",
    )


home, code, _ = run("older", ["photocraft", "artcraft"], older)
assert code == 0
assert files(home) == [
    "artcraft-0.5.0-linux-aarch64.AppImage",
    "artcraft-launcher-9.0.0-linux-aarch64.AppImage",
    "photocraft-1.0.0-linux-aarch64.AppImage",
], files(home)
assert (
    home / "Applications/photocraft-1.0.0-linux-aarch64.AppImage"
).read_bytes() == appimage("photocraft", "1.0.0")
assert f'Exec="{home}/Applications/artcraft-0.5.0-linux-aarch64.AppImage" %F' in entry(
    home, "artcraft", "ArtCraft.desktop"
)


# Never a downgrade: a newer follow app, or a bare unversioned name, stays.
def newer(home):
    place(home, "artcraft-0.9.0-linux-aarch64.AppImage", "artcraft", "0.9.0")
    place(home, "PhotoCraft.AppImage", "photocraft", "0.1.0")


home, code, _ = run("newer", ["photocraft", "artcraft"], newer)
assert code == 0
assert files(home) == [
    "PhotoCraft.AppImage",
    "artcraft-0.9.0-linux-aarch64.AppImage",
], files(home)


# A menu entry without the launcher's mark is someone else's.
def foreign(home):
    apps = home / ".local/share/applications"
    apps.mkdir(parents=True)
    (apps / "ai.storyteller.photocraft.desktop").write_text(
        "[Desktop Entry]\nName=Mine\n"
    )


home, code, _ = run("foreign", ["photocraft"], foreign)
assert code == 0
assert entry(home, "photocraft") == "[Desktop Entry]\nName=Mine\n"

# A file that is not an AppImage gets no menu entry, and the run fails.
home, code, log = run(
    "broken",
    ["cadcraft"],
    lambda home: (
        home / "Applications/cadcraft-1.0.0-linux-aarch64.AppImage"
    ).write_text("x"),
)
assert code == 1 and "is not an AppImage" in log, log
assert not (home / ".local/share/applications").exists()

# A checksum mismatch installs nothing for that app, leaves no partial file,
# fails the run so systemd retries, and does not stop the other apps. A
# release without SHA256SUMS.txt is installed unchecked.
home, code, log = run("checksums", ["figcraft", "cadcraft", "photocraft"])
assert code == 1
assert files(home) == [
    "cadcraft-3.0.0-linux-aarch64.AppImage",
    "photocraft-1.2.0-linux-aarch64.AppImage",
], files(home)
assert not list((home / "Applications").glob(".*")), "partial download left behind"
assert (
    "figcraft: SHA-256" in log and "cadcraft: the release has no SHA256SUMS.txt" in log
)

server.shutdown()
shutil.rmtree(ROOT)
print("artcraft-apps: all cases pass")
