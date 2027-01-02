"""A stand-in for the modem's location service (QMI LOC, QRTR service 16)."""
import select, signal, socket, struct, sys, threading, time

AF_QIPCRTR, CTRL = 42, 0xFFFFFFFE
locked, mute = 4, "--mute" in sys.argv
names = {0x21: "register", 0x22: "start", 0x23: "stop", 0x37: "orbits?", 0x38: "time",
         0x3A: "set lock", 0x3B: "lock?", 0x4B: "mode?", 0xA7: "orbits"}

s = socket.socket(AF_QIPCRTR, socket.SOCK_DGRAM)
node = s.getsockname()[0]
s.bind((node, 0))
s.sendto(struct.pack("<5I", 4, 16, 2, node, s.getsockname()[1]), (node, CTRL))
print("ready", flush=True)


def tlv(t, v):
    return struct.pack("<BH", t, len(v)) + v


def send(to, kind, txn, msg, *tlvs):
    body = b"".join(tlvs)
    try:
        s.sendto(struct.pack("<BHHH", kind, txn, msg, len(body)) + body, to)
    except OSError as e:
        print("lost", e, flush=True)


def u32(v):
    return struct.pack("<I", v)


def satellite(system, number, status, cn0):
    return struct.pack("<IIHBIBfff", 0xFF, system, number, 1, status, 3, 40.0, 90.0, cn0) + b"\0"


sessions = {}


def reports(to, stop):
    send(to, 4, 0, 0x29)
    send(to, 4, 0, 0x28)
    n = 0
    while not stop.wait(1):
        n += 1
        heard = 3 if n > 2 else 2
        sky = [satellite(1, 5, heard, 41.0), satellite(1, 7, heard, 38.5), satellite(5, 3, heard, 30.0),
               satellite(2, 304, heard, 35.0), satellite(1, 9, 2, 0.0)]
        send(to, 4, 0, 0x25, tlv(1, b"\0"), tlv(0x11, bytes([len(sky)]) + b"".join(sky)))
        if n <= 4:
            send(to, 4, 0, 0x24, tlv(1, u32(1)), tlv(2, b"\1"))
        else:
            send(to, 4, 0, 0x24, tlv(1, u32(0)), tlv(2, b"\1"),
                 tlv(0x10, struct.pack("<d", 48.117312)), tlv(0x11, struct.pack("<d", 11.516634)),
                 tlv(0x12, struct.pack("<f", 9.0)), tlv(0x16, bytes([39])), tlv(0x1B, struct.pack("<f", 545.0)),
                 tlv(0x24, struct.pack("<fff", 2.0, 1.5, 1.2)),
                 tlv(0x25, struct.pack("<Q", int(time.time() * 1000))), tlv(0x2C, struct.pack("<BHHHH", 4, 5, 7, 67, 304)))


signal.signal(signal.SIGUSR1, lambda *_: sys.exit("the modem crashes"))
while True:
    # The kernel keeps the socket locked in a read that waits, and then nobody can send.
    select.select([s], [], [])
    data, to = s.recvfrom(65536)
    if to[1] == CTRL or len(data) < 7:
        continue
    _, txn, msg, _ = struct.unpack_from("<BHHH", data)
    fields, at = {}, 7
    while at < len(data):
        t, n = struct.unpack_from("<BH", data, at)
        fields[t] = data[at + 3:at + 3 + n]
        at += 3 + n
    print(names.get(msg, f"FORBIDDEN {msg:#x}"), flush=True)
    error = 0
    if msg == 0x22 and (locked != 1 or mute):
        error = 3
    send(to, 2, txn, msg, tlv(2, struct.pack("<HH", 1 if error else 0, error)))
    if error:
        continue
    done = tlv(1, u32(0))
    if msg == 0x22:
        sessions[to] = threading.Event()
        threading.Thread(target=reports, args=(to, sessions[to]), daemon=True).start()
    elif msg == 0x23:
        sessions.pop(to).set()
    elif msg == 0x3A:
        locked = struct.unpack("<I", fields[1])[0]
        print("lock is", locked, flush=True)
        send(to, 4, 0, msg, done)
    elif msg == 0x3B:
        send(to, 4, 0, msg, done, tlv(0x10, u32(locked)))
    elif msg == 0x4B:
        send(to, 4, 0, msg, done, tlv(0x10, u32(4)))
    elif msg == 0x37:
        send(to, 4, 0, msg, done, tlv(0x10, struct.pack("<QH", 315964800, 0)))
    elif msg in (0x38, 0xA7):
        send(to, 4, 0, msg, done)
