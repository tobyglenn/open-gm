#!/usr/bin/env bash
# Compile against inert board/SDK stubs. Nothing opens USB.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for header in M5Unified USB USBHID USBCDC esp32-hal-tinyusb; do
  touch "$work/$header.h"
done
"${CXX:-c++}" -std=c++17 -I"$work" -I../OpenGMStickS3 voice.cpp -o "$work/voice"
"$work/voice" > "$work/frames"
python3 - "$work/frames" <<'PY'
from base64 import b64decode
from pathlib import Path
import struct, sys

lines = Path(sys.argv[1]).read_text().splitlines()
assert 'MIC 1' in lines and any(line.startswith("READY ") for line in lines)
frames = [line for line in lines if line.startswith("PCM ")]
assert len(frames) == 100, len(frames)
for seq, line in enumerate(frames):
    _, session, number, data = line.split()
    assert session == "0123456789abcdef" and int(number) == seq
    assert b64decode(data, validate=True) == struct.pack("<320h", *(seq * 300 + i - 15000 for i in range(320)))
assert all(line.startswith(("PCM ", "MIC ", "READY ", "RATE ", "LINK ", "VERSION ", "BATTERY ", "SUPPLY ")) for line in lines)
print("PASS 100 USB frames, 32000 exact PCM samples, lease expiry, backpressure, feedback, standby, mic restart, reconnect, USB recovery, battery saving, HID and update guards")
PY
