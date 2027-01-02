"""A simple picture from one packed RAW10 frame (GRBG): picture.py RAW WIDTH HEIGHT STRIDE PNG

Half the size: each 2x2 of the sensor is one pixel. Black level, grey-world white
balance, and a gamma. For looking at, not for measuring.
"""
import struct
import sys
import zlib

raw, width, height, stride, out = sys.argv[1], *map(int, sys.argv[2:5]), sys.argv[5]
data = open(raw, "rb").read()
if len(data) < stride * height:
    sys.exit(f"the frame is too short: {len(data)} bytes, not {stride * height}")
BLACK, WHITE = 64, 1023


def line(y):
    """The ten bits of each pixel: four bytes, then their low bits in a fifth."""
    row = data[y * stride:y * stride + width * 5 // 4]
    px = [0] * width
    low = row[4::5]
    for i in range(4):
        px[i::4] = [(a << 2) | (b >> (2 * i) & 3) for a, b in zip(row[i::5], low)]
    return px


red, green, blue = [], [], []
for y in range(0, height - 1, 2):
    top, bottom = line(y), line(y + 1)
    red.append(top[1::2])
    green.append([(a + b) // 2 for a, b in zip(top[0::2], bottom[1::2])])
    blue.append(bottom[0::2])


def about(plane):
    values = [v for row in plane[::4] for v in row[::4]]
    mean = sum(values) / len(values)
    return mean, (sum((v - mean) ** 2 for v in values) / len(values)) ** 0.5, min(values), max(values)


means = {}
for name, plane in (("red", red), ("green", green), ("blue", blue)):
    mean, spread, low, high = about(plane)
    means[name] = max(mean - BLACK, 1)
    print(f"{name}: mean {mean:.0f}, spread {spread:.0f}, {low} to {high} of {WHITE}")
spread = about(green)[1]
if spread < 1:
    print("FLAT: every pixel is the same. Data arrives, but this is no picture")
elif means["green"] < 8:
    print("DARK: uncover the camera or make light")

# Green of a bright pixel (the 99th percentile) becomes white.
bright = sorted(v for row in green[::4] for v in row[::4])
top = max(bright[len(bright) * 99 // 100] - BLACK, 16)


def curve(gain):
    return bytes(min(255, int(255 * (min(max(v - BLACK, 0) * gain / top, 1)) ** (1 / 2.2))) for v in range(1024))


curves = [curve(min(means["green"] / means[n], 4)) for n in ("red", "green", "blue")]
lines = []
for r, g, b in zip(red, green, blue):
    row = bytearray(len(r) * 3)
    for i, (plane, c) in enumerate(zip((r, g, b), curves)):
        row[i::3] = bytes(c[v] for v in plane)
    lines.append(b"\0" + row)


def chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))


with open(out, "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width // 2, height // 2, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(lines), 6)) + chunk(b"IEND", b""))
print(f"picture: {out}, {width // 2} x {height // 2}")
