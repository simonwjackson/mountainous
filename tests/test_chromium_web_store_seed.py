"""Check that the pinned chromium-web-store CRX matches the seed descriptor.

Chromium installs an external CRX only when the descriptor's file name (the
extension ID) and external_version match the package. Reads CRX, EXPECTED_ID
and EXPECTED_VERSION from the environment (checks.ungoogled-chromium).
"""

import base64
import hashlib
import io
import json
import os
import struct
import sys
import zipfile


def read_manifest(crx: bytes) -> dict:
    magic, version, header_size = struct.unpack("<4sII", crx[:12])
    if magic != b"Cr24" or version != 3:
        raise ValueError(f"not a CRX3 file: magic={magic!r} version={version}")
    archive = zipfile.ZipFile(io.BytesIO(crx[12 + header_size :]))
    return json.loads(archive.read("manifest.json"))


def extension_id(public_key_der: bytes) -> str:
    digest = hashlib.sha256(public_key_der).hexdigest()[:32]
    return "".join(chr(ord("a") + int(c, 16)) for c in digest)


def main() -> int:
    with open(os.environ["CRX"], "rb") as handle:
        manifest = read_manifest(handle.read())
    found_id = extension_id(base64.b64decode(manifest["key"]))
    errors = []
    if found_id != os.environ["EXPECTED_ID"]:
        errors.append(f"ID {found_id}, expected {os.environ['EXPECTED_ID']}")
    if manifest["version"] != os.environ["EXPECTED_VERSION"]:
        errors.append(f"version {manifest['version']}, expected {os.environ['EXPECTED_VERSION']}")
    for error in errors:
        print(f"chromium-web-store CRX: {error}", file=sys.stderr)
    if not errors:
        print(f"chromium-web-store CRX: {found_id} {manifest['version']}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
