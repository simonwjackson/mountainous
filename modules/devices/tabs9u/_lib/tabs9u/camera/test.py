#!/usr/bin/env python3
"""Test the cameras of the tablet without hands. As root.

It takes one frame of each camera in memory and prints its size, mean, variance and
whether it is one flat colour. It stores no frame and sends none. A dark room gives a
low mean, but the noise of the sensor still gives a variance.

  hardware   the sensors that the kernel offers, without braun's service
  braun      each camera through braun, as Denial's Camera app gets it
  webcams    each camera as a webcam, and the raw nodes closed to the user
  pipewire   the same cameras through PipeWire
  chromium   the cameras that a web page in Chromium sees

The exit code is 0 when every part finds a front and a back camera with a picture.
For Chromium frames are enough: it shows everything darker than 16 as black, so a dark
room can look flat to it.
"""

import argparse
import fcntl
import html
import json
import os
import pwd
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

# A frame of one colour has a variance of 0. JPEG keeps it far under this.
FLAT = 0.05
# The exposure needs about a second.
FRAMES = 60


class Failure(Exception):
    pass


def figures(pixels):
    """The mean of red, green and blue in RGB bytes, and the largest variance of the three."""
    channels = [channel_figures(pixels[channel::3]) for channel in range(3)]
    return [mean for mean, _ in channels], max(variance for _, variance in channels)


def channel_figures(pixels):
    counts = [pixels.count(value) for value in range(256)]
    mean = sum(value * count for value, count in enumerate(counts)) / len(pixels)
    return mean, sum(count * (value - mean) ** 2 for value, count in enumerate(counts)) / len(pixels)


def report(name, size, mean, variance):
    flat = variance < FLAT
    colours = " ".join(f"{value:.1f}" for value in mean)
    print(f"  {name}: {size[0]}x{size[1]} mean {sum(mean) / 3:.2f} (red green blue {colours}) variance {variance:.2f}, {'FLAT: no picture' if flat else 'a picture'}", flush=True)
    return not flat


def run(command, seconds):
    try:
        return subprocess.run(command, timeout=seconds, capture_output=True)
    except subprocess.TimeoutExpired as error:
        raise Failure(f"no answer after {seconds} s: {last_line(error.stderr)}") from None


def last_line(output):
    lines = (output or b"").decode(errors="replace").strip().splitlines()
    return lines[-1] if lines else "no message"


def facing_of(name):
    name = name.lower()
    return "front" if "front" in name else "back" if "back" in name else None


def need_both(facings, what):
    missing = {"front", "back"} - set(facings)
    if missing:
        raise Failure(f"no {what} from a {' and a '.join(sorted(missing))} camera")


def format_of(device):
    """Width, height and pixel format of a webcam (VIDIOC_G_FMT for a capture device)."""
    answer = bytearray(208)
    struct.pack_into("I", answer, 0, 1)
    with open(device, "rb", buffering=0) as node:
        fcntl.ioctl(node, 0xC0D05604, answer)
    return struct.unpack_from("II4s", answer, 8)


class Test:
    def __init__(self, user, page):
        self.page = page
        self.user = pwd.getpwnam(user)
        self.runtime = f"/run/user/{self.user.pw_uid}"

    def as_user(self, command):
        """COMMAND as an app of the user runs, with the groups of the user."""
        environment = [
            f"HOME={self.user.pw_dir}", f"USER={self.user.pw_name}", f"XDG_RUNTIME_DIR={self.runtime}",
            f"DBUS_SESSION_BUS_ADDRESS=unix:path={self.runtime}/bus",
        ]
        become = ["runuser", "-u", self.user.pw_name, "--"] if os.geteuid() == 0 else []
        return [*become, "env", *environment, *command]

    def hardware(self):
        result = run(["braunctl", "list"], 30)
        text = result.stdout.decode()
        print("  " + text.strip().replace("\n", "\n  "))
        need_both([facing for facing in ("front", "back") if f"\n  {facing} camera" in text], "answer")

    def braun(self):
        result = run(["braunctl", "cameras"], 30)
        cameras = [line.split(": ", 1) for line in result.stdout.decode().splitlines() if ": " in line]
        if not cameras:
            raise Failure(f"braun offers no camera: {last_line(result.stderr)}")
        seen = []
        for camera, about in cameras:
            try:
                # A pipe, not a file. The user cannot open a pipe of root by its name, so
                # the shell of the user makes one.
                frame = run(self.as_user(["bash", "-o", "pipefail", "-c", 'braunctl preview "$1" /dev/stdout | cat', "-", camera]), 30)
                if frame.returncode or not frame.stdout.startswith(b"P6\n"):
                    raise Failure(last_line(frame.stderr))
                _, size, _, pixels = frame.stdout.split(b"\n", 3)
                if report(f"{camera} ({about})", [int(side) for side in size.split()], *figures(pixels)):
                    seen.append(facing_of(about))
            except Failure as error:
                print(f"  {camera} ({about}): {error}", flush=True)
        need_both(seen, "picture")

    def grab(self, source, size):
        """The last of some frames of a GStreamer SOURCE, in RGB."""
        kind = {b"MJPG": ["image/jpeg", "!", "jpegdec"], b"YUYV": ["video/x-raw,format=YUY2"]}[size[2]]
        result = run(self.as_user([
            shutil.which("gst-launch-1.0"), "-q", *source, f"num-buffers={FRAMES}", "!", *kind, "!",
            "videoconvert", "!", "video/x-raw,format=RGB", "!", "fdsink", "fd=1", "sync=false",
        ]), 40)
        length = size[0] * size[1] * 3
        if result.returncode or len(result.stdout) < length:
            errors = [line for line in result.stderr.splitlines() if b"ERROR" in line or b"WARNING" in line]
            raise Failure(last_line(errors[0] if errors else result.stderr))
        return figures(result.stdout[-length:])

    def webcams(self):
        seen, closed, open_nodes = [], [], []
        entries = Path("/sys/class/video4linux").iterdir()
        for entry in sorted(entries, key=lambda path: (len(path.name), path.name)):
            device, name = f"/dev/{entry.name}", (entry / "name").read_text().strip()
            if name.startswith("msm_") or entry.name.startswith("v4l-subdev"):
                refused = run(self.as_user(["test", "-r", device]), 10).returncode
                (closed if refused else open_nodes).append(device)
                continue
            try:
                size = format_of(device)
                if report(f"{device} {name}", size, *self.grab(["v4l2src", f"device={device}"], size)):
                    seen.append(facing_of(name))
            except (Failure, OSError) as error:
                print(f"  {device} {name}: {error}", flush=True)
        print(f"  raw nodes: {len(closed)} closed to {self.user.pw_name}, {len(open_nodes)} open", flush=True)
        if open_nodes:
            raise Failure(f"{self.user.pw_name} can open raw nodes: {' '.join(open_nodes)}")
        need_both(seen, "picture")

    def pipewire(self):
        # PipeWire can start at this first call.
        for _ in range(10):
            result = run(self.as_user(["pw-dump"]), 20)
            if result.returncode:
                raise Failure(last_line(result.stderr))
            nodes = [(item.get("info") or {}).get("props") or {} for item in json.loads(result.stdout)]
            cameras = [node for node in nodes if node.get("media.class") == "Video/Source"]
            if cameras:
                break
            time.sleep(1)
        seen = []
        for node in cameras:
            name, device = node.get("node.description") or node["node.name"], node.get("api.v4l2.path")
            if not device:
                print(f"  {name}: {node['node.name']}, not a webcam", flush=True)
                continue
            try:
                size = format_of(device)
                if report(f"{name} ({device})", size, *self.grab(["pipewiresrc", f"target-object={node['node.name']}"], size)):
                    seen.append(facing_of(name))
            except (Failure, OSError) as error:
                print(f"  {name} ({device}): {error}", flush=True)
        need_both(seen, "picture")

    def chromium(self):
        chromium = shutil.which("chromium")
        if not chromium:
            raise Failure("no chromium in PATH")
        # In memory. The profile goes when the test ends.
        profile = Path(tempfile.mkdtemp(prefix="camera-test-", dir=self.runtime if Path(self.runtime).is_dir() else None))
        if os.geteuid() == 0:
            os.chown(profile, self.user.pw_uid, self.user.pw_gid)
        browser = subprocess.Popen(self.as_user([
            chromium, "--headless=new", f"--user-data-dir={profile}", "--no-first-run", "--disable-extensions",
            # A page may use the cameras without a question. This is only for this process.
            "--use-fake-ui-for-media-stream", "--remote-debugging-port=0", f"file://{self.page}",
        ]), stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, start_new_session=True)
        try:
            result = self.answer_of_page(browser, profile)
        finally:
            for name in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(browser.pid, name)
                    browser.wait(10)
                except (ProcessLookupError, subprocess.TimeoutExpired):
                    pass
            shutil.rmtree(profile, ignore_errors=True)
        seen = []
        for camera in result["cameras"]:
            if "error" in camera:
                print(f"  {camera['name']}: {camera['error']}")
                continue
            report(f"{camera['name']} ({camera['frames']} frames)", (camera["width"], camera["height"]), camera["colours"], camera["variance"])
            # Frames are enough here. Chromium shows everything darker than 16 as black,
            # so a dark room can look flat to it while the other parts see the noise.
            if camera["frames"]:
                seen.append(facing_of(camera["name"]))
        if "error" in result:
            raise Failure(result["error"])
        need_both(seen, "frames")

    def answer_of_page(self, browser, profile):
        os.set_blocking(browser.stderr.fileno(), False)
        title = "Chromium did not start"
        end = time.monotonic() + 90
        while time.monotonic() < end:
            time.sleep(1)
            if browser.poll() is not None:
                raise Failure(f"Chromium ended: {last_line(browser.stderr.read())}")
            try:
                port = (profile / "DevToolsActivePort").read_text().split()[0]
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=3) as answer:
                    # Chromium escapes the titles in this list.
                    titles = [html.unescape(page["title"]) for page in json.load(answer)]
                title = next(text for text in titles if text.startswith("camera test: "))
            except (OSError, StopIteration, IndexError):
                continue
            if title.startswith("camera test: done "):
                return json.loads(title.removeprefix("camera test: done "))
        raise Failure(f"no answer after 90 s: {title}")


def main():
    parts = ["hardware", "braun", "webcams", "pipewire", "chromium"]
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--page", required=True, help=argparse.SUPPRESS)
    parser.add_argument("--user", default="simon", help="the user whose apps are tested")
    parser.add_argument("--only", default=",".join(parts), help="some of the parts, with commas between them")
    options = parser.parse_args()
    chosen = options.only.split(",")
    if set(chosen) - set(parts):
        parser.error(f"the parts are {', '.join(parts)}")
    test, failed = Test(options.user, options.page), []
    for part in chosen:
        print(f"== {part}", flush=True)
        try:
            getattr(test, part)()
            print("  good", flush=True)
        except Failure as error:
            failed.append(part)
            print(f"  FAILED: {error}", flush=True)
    print(f"== {'failed: ' + ', '.join(failed) if failed else 'all good'}")
    return bool(failed)


if __name__ == "__main__":
    sys.exit(main())
