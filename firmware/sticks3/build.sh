#!/usr/bin/env bash
# Build only. This script never opens a serial port or writes to a board.
set -euo pipefail
cd "$(dirname "$0")"
build="${1:?Pass an isolated Arduino build directory as the first argument}"
board='esp32:esp32:esp32s3:FlashSize=8M,FlashMode=qio,PSRAM=opi,PartitionScheme=default_8MB,USBMode=default,CDCOnBoot=default'
python3 phrases.py
arduino-cli compile --jobs 12 --fqbn "$board" --build-path "$build" OpenGMStickS3
python3 - "$build" <<'PY'
from hashlib import sha256
from pathlib import Path
import sys

build = Path(sys.argv[1])
name = 'OpenGMStickS3.ino'
merged = (build / (name + '.merged.bin')).read_bytes()
# Keep the exact Arduino bootloader, partitions, OTA selection and application.
# The Mac handles recognition, so no speech model is needed in flash.
for offset, source in ((0, name + '.bootloader.bin'),
                       (0x8000, name + '.partitions.bin'),
                       (0xe000, 'boot_app0.bin'),
                       (0x10000, name + '.bin')):
    part = (build / source).read_bytes()
    if not part or merged[offset:offset + len(part)] != part:
        sys.exit(f'Unexpected flash layout at {offset:#x}')
    if offset in (0, 0x10000):
        if part[0] != 0xe9 or int.from_bytes(part[12:14], 'little') != 9:
            sys.exit(f'Expected ESP32-S3 image in {source}')
        if part[23] != 1 or sha256(part[:-32]).digest() != part[-32:]:
            sys.exit(f'Invalid image digest in {source}')
end = 0x10000 + len(part)
if end > 0x340000 or merged[end:].strip(b'\xff') or b'Open GM StickS3\0' not in part:
    sys.exit('Unexpected application or trailing data')
out = Path('opengm-sticks3.bin')
if (build / 'partitions.csv').read_bytes() != Path('OpenGMStickS3/partitions.csv').read_bytes():
    sys.exit('Custom partition table missing')
out.write_bytes(merged[:end])
print(sha256(out.read_bytes()).hexdigest(), out)
PY
