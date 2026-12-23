"""Check that a pinned CRX matches its seed descriptor.

Chromium installs an external CRX only when the descriptor's file name (the
extension ID) and external_version match the package. Reads CRX, EXPECTED_ID
and EXPECTED_VERSION from the environment (checks.ungoogled-chromium,
checks.onepassword).

The ID comes from the CRX3 header's signed crx_id, which every CRX3 has.
When the manifest also carries a "key" (chromium-web-store's does; Chrome
Web Store CRXs do not), the ID from the key must agree.
"""

import base64
import hashlib
import io
import json
import os
import struct
import sys
import zipfile


def to_id(hex_digest: str) -> str:
    return "".join(chr(ord("a") + int(c, 16)) for c in hex_digest[:32])


def read_varint(data: bytes, pos: int) -> tuple[int, int]:
    value = shift = 0
    while True:
        byte = data[pos]
        pos += 1
        value |= (byte & 0x7F) << shift
        if byte < 0x80:
            return value, pos
        shift += 7


def proto_bytes_field(message: bytes, number: int) -> bytes:
    """The first length-delimited field `number` of a protobuf message."""
    pos = 0
    while pos < len(message):
        tag, pos = read_varint(message, pos)
        wire = tag & 7
        if wire == 0:
            _, pos = read_varint(message, pos)
        elif wire == 1:
            pos += 8
        elif wire == 5:
            pos += 4
        elif wire == 2:
            length, pos = read_varint(message, pos)
            if tag >> 3 == number:
                return message[pos : pos + length]
            pos += length
        else:
            raise ValueError(f"unsupported protobuf wire type {wire}")
    raise ValueError(f"protobuf field {number} not found")


def read_crx(crx: bytes) -> tuple[str, dict]:
    magic, version, header_size = struct.unpack("<4sII", crx[:12])
    if magic != b"Cr24" or version != 3:
        raise ValueError(f"not a CRX3 file: magic={magic!r} version={version}")
    # CrxFileHeader.signed_header_data (10000) holds SignedData.crx_id (1).
    header = crx[12 : 12 + header_size]
    crx_id = proto_bytes_field(proto_bytes_field(header, 10000), 1)
    archive = zipfile.ZipFile(io.BytesIO(crx[12 + header_size :]))
    return to_id(crx_id.hex()), json.loads(archive.read("manifest.json"))


def main() -> int:
    with open(os.environ["CRX"], "rb") as handle:
        found_id, manifest = read_crx(handle.read())
    errors = []
    if "key" in manifest:
        key_id = to_id(hashlib.sha256(base64.b64decode(manifest["key"])).hexdigest())
        if key_id != found_id:
            errors.append(f"manifest key ID {key_id} differs from header ID {found_id}")
    if found_id != os.environ["EXPECTED_ID"]:
        errors.append(f"ID {found_id}, expected {os.environ['EXPECTED_ID']}")
    if manifest["version"] != os.environ["EXPECTED_VERSION"]:
        errors.append(f"version {manifest['version']}, expected {os.environ['EXPECTED_VERSION']}")
    for error in errors:
        print(f"CRX: {error}", file=sys.stderr)
    if not errors:
        print(f"CRX: {found_id} {manifest['version']}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
