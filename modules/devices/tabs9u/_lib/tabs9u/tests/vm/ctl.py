#!/usr/bin/env python3
"""Talk to the virtual tablet of run.sh, in the current directory.

ctl.py qmp COMMAND [JSON]       one QMP command, for example system_reset
ctl.py sh [-t SECONDS] COMMAND  a command as root on the serial console
ctl.py last-kmsg                what TWRP would show as /proc/last_kmsg
ctl.py screen FILE.png          the display
"""
import json, os, re, socket, sys, time


def connect(name, timeout):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(timeout)
    s.connect(name)
    return s


def qmp(command, arguments=None):
    f = connect('qmp.sock', 60).makefile('rw')
    f.readline()
    for request in ({'execute': 'qmp_capabilities'}, {'execute': command, 'arguments': arguments or {}}):
        f.write(json.dumps(request) + '\n')
        f.flush()
        while True:
            answer = json.loads(f.readline())
            if 'return' in answer or 'error' in answer:
                break
    return answer


def shell(command, timeout):
    s = connect('serial.sock', 5)
    tag = f'{time.time_ns():x}'
    # The echo of the typed line has the quotes, the output does not.
    line = f"sudo -n sh -c {json.dumps(command).replace('$', chr(92) + '$').replace('`', chr(92) + '`')} 2>&1 | cat; echo 'end-''{tag}'\n"
    s.sendall(b'\n' + line.encode())
    data, end = b'', time.time() + timeout
    while time.time() < end:
        try:
            data += s.recv(65536)
        except TimeoutError:
            continue
        if f'end-{tag}'.encode() in data:
            text = re.sub(r'\x1b\[[0-9;?]*[a-zA-Z]|\x1b\][^\x07]*\x07|\r', '', data.decode(errors='replace'))
            at = text.rfind("'end-''" + tag)
            return text[at + len(tag) + 8:].split(f'end-{tag}')[0].strip('\n'), 0
    return data.decode(errors='replace') + '\nNO ANSWER', 1


def last_kmsg():
    # devicetree.py: 2 MiB at 0x80200000. Header: count, "LOGM", index, previous.
    path = os.path.abspath('sec_log.bin')
    qmp('pmemsave', {'val': 0x80200000, 'size': 0x200000, 'filename': path})
    raw = open(path, 'rb').read()
    count, magic, index, previous = (int.from_bytes(raw[i:i + 4], 'little') for i in range(0, 16, 4))
    ring, at = raw[16:], previous % (len(raw) - 16)
    text = ring[:previous] if previous < len(ring) else ring[at:] + ring[:at]
    return f'boot {count}, magic {magic.to_bytes(4, "little")}, {previous} bytes\n' + text.decode(errors='replace')


args = sys.argv[1:]
if args[0] == 'qmp':
    print(json.dumps(qmp(args[1], json.loads(args[2]) if len(args) > 2 else None)))
elif args[0] == 'sh':
    limit = 120
    if args[1] == '-t':
        limit, args = int(args[2]), args[2:]
    text, code = shell(args[1], limit)
    print(text)
    sys.exit(code)
elif args[0] == 'last-kmsg':
    print(last_kmsg())
elif args[0] == 'screen':
    print(json.dumps(qmp('screendump', {'filename': os.path.abspath(args[1]), 'format': 'png'})))
