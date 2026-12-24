#!/usr/bin/env python3
"""The bright spot for a fingerprint scan, until Denial shows one itself.

    tabs9u-fingerprint-target            as root, while the page is on the screen
    tabs9u-fingerprint-target page FILE  write the page

The sensor is a camera under the screen. The driver switches the light of the panel on
only when a program says that a white spot is on the screen at the sensor. Open the page
in full screen, with the tablet in landscape, then start this. It says "ready" every half
second, as the port's service for GNOME Shell does, and answers each request for light.
Ctrl-C ends it, and then no scan gets light.

The place is the port's: the middle is 16.7 mm from the short edge and in the middle of
it, 14.8 mm wide, on a panel of 196 mm on the short side.
"""
from pathlib import Path
import re
import sys
import time

UI = Path('/run/gts9u-fingerprint-ui')
REQUEST = Path('/run/gts9u-fingerprint/light')
SHORT, LONG = 1848, 2960
MM = SHORT / 196
PAGE = f'''<!doctype html><title>Fingerprint</title><style>
html,body{{margin:0;height:100%;background:#000;cursor:none}}
div{{position:fixed;left:{100 * (1 - 16.7 * MM / LONG):.3f}vw;top:50vh;width:{100 * 14.8 * MM / LONG:.3f}vw;
aspect-ratio:1;border-radius:50%;background:#fff;transform:translate(-50%,-50%)}}
</style><div></div>
'''


def now():
    return time.monotonic_ns() // 1000


def requested(text, at):
    """The time stamp of a request that is not older than a second."""
    match = re.fullmatch(r'prepare ([0-9]+)\n', text)
    token = int(match[1]) if match else 0
    return token if 0 < token <= at < token + 1_000_000 else 0


def say(name, expires):
    temporary = UI / (name + '.new')
    temporary.write_text(f'ready {expires}\n')
    temporary.chmod(0o644)
    temporary.replace(UI / name)


def main():
    if sys.argv[1:2] == ['page']:
        Path(sys.argv[2]).write_text(PAGE)
        return
    UI.mkdir(mode=0o755, exist_ok=True)
    renew = answered = 0
    try:
        while True:
            at = now()
            if at >= renew:
                say('ready', at + 1_900_000)
                renew = at + 500_000
            try:
                token = requested(REQUEST.read_text(), at)
            except FileNotFoundError:
                token = 0
            if token and token != answered:
                say('presented', token + 1_000_000)
                answered = token
                print('light', flush=True)
            time.sleep(0.005)
    except KeyboardInterrupt:
        pass
    finally:
        for name in ('ready', 'presented'):
            (UI / name).unlink(missing_ok=True)


if __name__ == '__main__':
    main()
