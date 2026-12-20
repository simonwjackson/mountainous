#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3
"""Monitored movie to direct playback, only in the disposable import VM."""
import os
from pathlib import Path
import socket
import tempfile

from acquisition import exercise


def verify_network():
    assert Path('/run/netns/vpn').samefile('/proc/self/ns/net') and socket.if_nameindex() == [(1, 'lo')]


if not __debug__ or not Path('/etc/import-drill-vm').exists():
    raise RuntimeError('requires disposable test VM with assertions enabled')
verify_network()
with tempfile.TemporaryDirectory(dir='/var/lib') as tmp:
    os.environ['TMPDIR'] = tmp
    claim = Path(tmp) / 'request.started'
    print('automatic playback', exercise(Path(tmp), claim, verify_network))
    assert claim.is_file()
assert not Path(tmp).exists()
print('fixture removed')
