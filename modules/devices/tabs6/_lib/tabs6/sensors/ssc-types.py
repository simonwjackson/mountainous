#!/usr/bin/env python3
"""Ask the sensor DSP which sensors it has.

    ssc-types.py                 every sensor: data type, name, vendor, available
    ssc-types.py --watch TYPE    the events of one sensor for 5 s, as plain numbers

It asks only. The DSP's lookup sensor (SUID) lists all others when the type is
empty; the Tab S6's lists only itself, and then this asks for KNOWN one by one. --watch also turns that one sensor on for the 5 s. The messages are those of
libssc (data/*.proto): protobuf in QMI service 400, over QRTR.
"""
import select
import socket
import struct
import sys
import time

SERVICE = 400
LOOKUP = (0xabababababababab, 0xabababababababab)
# From libssc, Qualcomm's sensors and Samsung's HAL.
LIGHT = ('ambient_light rgb auto_brightness light_cct light ambient_light_rgb cct als uv ir '
         'light_ir light_seamless wake_up_light camera_light screen_mode sub_light color rgbw '
         'veml3328 sns_veml3328 flicker light_autobrightness').split()
KNOWN = LIGHT + (
    'accel gyro mag proximity hover_proximity rotv game_rv geomag_rv gravity linear_acceleration '
    'device_orient facing tilt sig_motion amd rmd smd basic_gestures pedometer step_detect '
    'pressure sensor_temperature registry timer interrupt async_com_port gyro_cal mag_cal '
    'data_acquisition_engine cmc psmd multishake bring_to_ear wrist_pedo tilt_to_wake ccd_walk '
    'ccd_ttw ccd_amd distance_bound dpc fmv remote_proc_state resampler gyro_rot_matrix '
    'motion_detect power_sensor signal_sensor hall ppg heart_rate test sar grip '
    'auto_rotation device_position sns_hw_revision diag_sensor').split()


def varint(value):
    out = b''
    while value > 0x7f:
        out += bytes([value & 0x7f | 0x80])
        value >>= 7
    return out + bytes([value])


def field(number, value):
    if isinstance(value, bytes):
        return varint(number << 3 | 2) + varint(len(value)) + value
    return varint(number << 3) + varint(value)


def fields(data):
    """(number, value) of each protobuf field; fixed32 and fixed64 stay bytes."""
    at = 0

    def number():
        nonlocal at
        value = shift = 0
        while True:
            byte = data[at]
            at += 1
            value |= (byte & 0x7f) << shift
            shift += 7
            if not byte & 0x80:
                return value
    while at < len(data):
        key = number()
        kind = key & 7
        if kind == 0:
            yield key >> 3, number()
            continue
        size = {1: 8, 5: 4}.get(kind)
        if size is None:
            if kind != 2:
                raise ValueError(f'wire type {kind}')
            size = number()
        yield key >> 3, data[at:at + size]
        at += size


def uid_bytes(uid):
    return b'\x09' + struct.pack('<Q', uid[0]) + b'\x11' + struct.pack('<Q', uid[1])


def uid_of(data):
    parts = dict(fields(data))
    return struct.unpack('<Q', parts[1])[0], struct.unpack('<Q', parts[2])[0]


class Dsp:
    def __init__(self):
        self.sock = socket.socket(socket.AF_QIPCRTR, socket.SOCK_DGRAM)
        self.transaction = 0
        node = self.sock.getsockname()[0]
        # QRTR_TYPE_NEW_LOOKUP to the name server; it answers with QRTR_TYPE_NEW_SERVER.
        self.sock.sendto(struct.pack('<5I', 10, SERVICE, 0, 0, 0), (node, 0xfffffffe))
        self.server = None
        end = time.monotonic() + 5
        while self.server is None:
            message, source = self.receive(end)
            if message is None:
                sys.exit('no sensor service on QRTR: is hexagonrpcd attached?')
            if source[1] == 0xfffffffe and len(message) >= 20:
                command, service, _, node, port = struct.unpack('<5I', message[:20])
                if command == 4 and service == SERVICE:
                    self.server = (node, port)

    def receive(self, end):
        left = end - time.monotonic()
        if left <= 0 or not select.select([self.sock], [], [], left)[0]:
            return None, None
        return self.sock.recvfrom(65536)

    def send(self, uid, message_id, payload=b''):
        request = (field(1, uid_bytes(uid)) + b'\x15' + struct.pack('<I', message_id)
                   + field(3, field(1, 1) + field(2, 0)) + field(4, field(2, payload)))
        tlvs = (b'\x10' + struct.pack('<HB', 1, 1)  # large reports
                + b'\x01' + struct.pack('<HH', len(request) + 2, len(request)) + request)
        self.transaction += 1
        self.sock.sendto(struct.pack('<BHHH', 0, self.transaction, 0x20, len(tlvs)) + tlvs, self.server)

    def events(self, seconds):
        """(sensor, message id, payload) of each report."""
        end = time.monotonic() + seconds
        while True:
            message, source = self.receive(end)
            if message is None:
                return
            if source != self.server or message[0] != 4:
                continue
            at = 7
            while at < len(message):
                tag, size = struct.unpack('<BH', message[at:at + 3])
                if tag == 2:
                    parts = list(fields(message[at + 5:at + 3 + size]))
                    uid = uid_of(dict(parts)[1])
                    for number, body in parts:
                        if number == 2:
                            event = dict(fields(body))
                            yield uid, struct.unpack('<I', event[1])[0], event.get(3, b'')
                at += 3 + size

    def find(self, data_type, seconds=3):
        self.send(LOOKUP, 512, field(1, data_type.encode()))
        for uid, message_id, payload in self.events(seconds):
            if uid == LOOKUP and message_id == 768:
                return [uid_of(value) for number, value in fields(payload) if number == 2]
        return None

    def attributes(self, sensor):
        self.send(sensor, 1)
        for uid, message_id, payload in self.events(2):
            if uid != sensor or message_id != 128:
                continue
            found = {}
            for _, attribute in fields(payload):
                parts = dict(fields(attribute))
                values = []
                for _, value in fields(parts.get(2, b'')):
                    for kind, raw in fields(value):
                        if kind == 2:
                            values.append(raw.decode(errors='replace').rstrip('\0'))
                        elif kind == 3:
                            values.append(round(struct.unpack('<f', raw)[0], 3))
                        elif kind == 4:
                            values.append(struct.unpack('<q', raw)[0])
                        elif kind == 5:
                            values.append(bool(raw))
                found[parts.get(1, 0)] = values
            return found
        return None


def floats(payload):
    out = []
    for _, value in fields(payload):
        if isinstance(value, int):
            out.append(value)
        elif len(value) % 4 == 0:
            out += [round(number, 3) for number in struct.unpack(f'<{len(value) // 4}f', value)]
        else:
            out.append(value.hex())
    return out


def main():
    dsp = Dsp()
    if sys.argv[1:2] == ['--watch']:
        sensors = dsp.find(sys.argv[2])
        if not sensors:
            sys.exit(f'{sys.argv[2]}: the DSP does not offer it')
        sensor = sensors[0]
        about = dsp.attributes(sensor) or {}
        # Stream type 0 has a sample rate, type 1 sends on change.
        if about.get(16) == [0]:
            rate = next((rate for rate in about.get(6, []) if rate > 0), 5.0)
            dsp.send(sensor, 513, b'\x0d' + struct.pack('<f', rate))
        else:
            dsp.send(sensor, 514)
        try:
            for uid, message_id, payload in dsp.events(5):
                if uid == sensor:
                    print(message_id, *floats(payload), flush=True)
        finally:
            dsp.send(sensor, 10)
            # Take the answer before the socket closes.
            for _ in dsp.events(0.5):
                pass
        return
    sensors = dsp.find('')
    if sensors and set(sensors) != {LOOKUP}:
        print(f'{len(sensors)} sensors')
    else:
        print(f'the DSP lists no others; asking for {len(KNOWN)} names')
        found = {name: dsp.find(name, 1) for name in KNOWN}
        silent = [name for name in KNOWN if found[name] is None]
        if silent:
            print('no answer for:', *silent)
        print('light:', *([name for name in LIGHT if found[name]] or ['none of the names']))
        sensors = [sensor for name in KNOWN for sensor in found[name] or []]
    rows = []
    for sensor in dict.fromkeys(sensors):
        about = dsp.attributes(sensor)
        if about is None:
            rows.append(('?', f'{sensor[1]:016x}{sensor[0]:016x}', '', 'no answer'))
            continue
        text = [' '.join(map(str, about.get(key, []))) for key in (2, 0, 1)]
        rows.append((*text, {(True,): 'available', (False,): 'NOT available'}.get(tuple(about.get(3, [])), '')))
    for row in sorted(rows):
        print(f'{row[0]:28} {row[1]:24} {row[2]:16} {row[3]}'.rstrip())


if __name__ == '__main__':
    main()
