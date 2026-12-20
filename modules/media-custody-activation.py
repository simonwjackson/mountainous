"""Check-only Accept=yes endpoint and separate recovery entry point."""
import os
import pwd
import runpy
import socket
import struct
import subprocess
import sys
import time
from contextlib import ExitStack, closing


def require_peer(client, uid, pid):
    actual_pid, actual_uid, _ = struct.unpack('3i', client.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    if pid <= 0 or (actual_uid, actual_pid) != (uid, pid):
        raise PermissionError('not Jellyfin')


def require_maintenance(data):
    if data.get("activeJobRuns") != []:
        raise ValueError("unknown or active native jobs")
    if not isinstance(data.get('acquisitionSettings'), dict) or data['acquisitionSettings'].get('enabled') is not False:
        raise ValueError('cannot establish maintenance hold')


def main(mode, source, common):
    os.umask(0o077)
    with ExitStack() as stack:
        if mode == 'accept':
            client = stack.enter_context(socket.socket(fileno=0))
            uid = pwd.getpwnam('jellyfin').pw_uid
            pid = int(subprocess.check_output(['systemctl', 'show', '--value', '-p', 'MainPID',
                                               'jellyfin.service'], timeout=3))
            require_peer(client, uid, pid)
        elif mode != 'recover':
            raise ValueError('invalid mode')
        custody = runpy.run_path(source)
        root = custody['ROOT']
        db = stack.enter_context(closing(custody['database']('scryer/scryer')))
        jellyfin = stack.enter_context(closing(custody['database']('jellyfin/data/jellyfin')))
        api = runpy.run_path(common)['Scryer'].saved()
        require_maintenance(api.graphql('{acquisitionSettings{enabled} activeJobRuns{__typename}}'))
        if mode == 'accept':
            custody['serve_episode'](client, root, db, jellyfin, api)
        elif custody['recover_sessions'](root, db, jellyfin, api, int(time.time())):
            raise RuntimeError('unresolved sessions')


if __name__ == '__main__':
    try:
        main(*sys.argv[1:])
    except Exception as error:
        sys.exit('custody refused: ' + type(error).__name__)
