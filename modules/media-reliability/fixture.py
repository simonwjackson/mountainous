"""A single original audiovisual article. No tracker, public indexer or publisher."""
import secrets
import socketserver
import subprocess
import zlib


def generate(root):
    path = root / 'Unzen Signals (2026).mp4'
    subprocess.run(['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', 'smptebars=size=1280x720:rate=2',
                    '-f', 'lavfi', '-i', 'sine=frequency=660:sample_rate=16000', '-t', '65', '-threads', '1',
                    '-c:v', 'mpeg4', '-g', '30', '-c:a', 'aac', '-b:a', '24k', path], timeout=15, check=True)
    return path


def article(path):
    data = path.read_bytes()
    body = bytearray(f'=ybegin line=128 size={len(data)} name={path.name}\r\n'.encode())
    for offset in range(0, len(data), 64):
        for byte in data[offset:offset + 64]:
            value = (byte + 42) % 256
            if value in (0, 9, 10, 13, 32, 46, 61):
                body.append(61)
                value += 64
            body.append(value)
        body.extend(b'\r\n')
    body.extend(f'=yend size={len(data)} crc32={zlib.crc32(data):08x}\r\n'.encode())
    return bytes(body)


class Reader(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(15)
        self.wfile.write(b'200 Ready\r\n')
        while line := self.rfile.readline(512):
            if line.strip() == b'BODY <' + self.server.identifier + b'>':
                self.wfile.write(b'222 0 <' + self.server.identifier + b'>\r\n' + self.server.body + b'.\r\n')
                self.server.served = True
            elif line.startswith(b'QUIT'):
                return
            elif line.startswith(b'CAPABILITIES'):
                self.wfile.write(b'101 list\r\nVERSION 2\r\nREADER\r\n.\r\n')
            elif line.startswith(b'MODE READER'):
                self.wfile.write(b'200 Ready\r\n')
            else:
                self.wfile.write(b'500 unsupported\r\n')


class Source(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def __init__(self, file):
        self.served = False
        self.identifier = (secrets.token_hex(20) + '@unzen.invalid').encode()
        self.body = article(file)
        self.nzb = f'''<?xml version="1.0"?><nzb xmlns="http://www.newzbin.com/DTD/2003/nzb">
          <file poster="fixture" date="1767225600" subject='"{file.name}" yEnc (1/1)'>
          <groups><group>local.fixture</group></groups>
          <segments><segment bytes="{len(self.body)}" number="1">{self.identifier.decode()}</segment></segments>
          </file></nzb>'''
        super().__init__(('127.0.0.1', 0), Reader)
