"""Local StickS3 installer, launched separately by the Mac app. No network or ADB."""
import base64
import binascii
import contextlib
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import select
import struct
import subprocess
import sys
import tempfile
import time

FLASH_BYTES = 8 * 1024 * 1024
IMAGE = Path(__file__).with_name("opengm-sticks3.bin")
BACKUPS = Path.home() / "Library/Application Support/Open GM/StickS3 Backups"


class SetupError(Exception):
    pass


# Software from before the Stick reported its own number, by the ELF digest
# that the ESP32 application header carries.
NUMBERED = {
    "6c4e2a056a98c70533ff6a429a7fa6f94065fb0dde6f8fe25e924fb0a4ca2c60": "1.0",
    "421491f6d3cbd40f8cc6b2285089f326e7755b08597fcad3c3c80c972f335589": "1.1",
}


def version_of(flash):
    """The Stick software version inside a flash image, or None if it can't be told."""
    app = bytes(flash[0x10000:])
    if b"Open GM StickS3\0" in app:
        found = set(re.findall(rb"\nVERSION ([0-9]{1,3}\.[0-9]{1,3})\n", app))
        if len(found) == 1:
            return found.pop().decode()
        return NUMBERED.get(app[0xB0:0xD0].hex(), "before 1.0")
    if app[0x50:0x70].rstrip(b"\0") == b"micropython":
        return "M5Stack UiFlow2"
    return None


def running(port):
    """Ask the Stick itself. It reports about once a second. Never blocks setup."""
    battery = {}
    with contextlib.suppress(Exception):
        from serial import Serial
        with Serial(port.device, 115200, timeout=0.25, write_timeout=0.25, exclusive=True) as stream:
            stream.reset_input_buffer()
            deadline = time.monotonic() + 3.5
            seen = None
            while time.monotonic() < deadline:
                line = stream.read_until(b"\n", 900).rstrip(b"\r\n")
                if match := re.fullmatch(rb"VERSION ([0-9]{1,3}\.[0-9]{1,3})", line):
                    return dict(version=match[1].decode(), **battery)
                if match := re.fullmatch(rb"BATTERY ([0-9]{1,3}) ([01])", line):
                    battery = dict(battery=int(match[1]), charging=match[2] == b"1")
                if line == b"MIC 1" and seen:
                    return dict(version=seen)  # a whole report without a version line
                if line.startswith(b"RATE "):
                    seen = "1.0 or earlier"
                elif line.startswith(b"LINK "):
                    seen = "1.1"
    return dict(version=None)


def emit(state, message, **extra):
    print(json.dumps(dict(state=state, message=message, **extra)), file=sys.__stdout__, flush=True)


def stick_present():
    devices = plistlib.loads(subprocess.check_output(
        ["/usr/sbin/ioreg", "-a", "-r", "-c", "IOUSBHostDevice", "-d", "1"], timeout=8))
    return any(d.get("idVendor") == 0x303A and d.get("idProduct") == 0x0002
               and d.get("USB Product Name") == "Open GM StickS3" for d in devices)


def boards():
    from serial.tools.list_ports import comports
    return [p for p in comports() if p.device.startswith("/dev/cu.usbmodem")
            and p.vid == 0x303A]


def identity(port):
    parts = [port.device, port.location, port.serial_number]
    return hashlib.sha256(json.dumps(parts).encode()).hexdigest()


def scan():
    ports = boards()
    if len(ports) > 1:
        emit("missing", "Disconnect the other boards. Leave just one StickS3 connected.", issue=True)
    elif not ports:
        emit("missing", "Plug the StickS3 into this Mac with a USB-C data cable.")
    elif ports[0].pid == 0x0002 and stick_present():
        emit("detected", "Open GM StickS3 connected.", **running(ports[0]),
             latest=version_of(IMAGE.read_bytes()) if IMAGE.is_file() else None)
    elif ports[0].pid == 0x832B and ports[0].product == "StickS3(UiFlow2)":
        emit("factory", "Hold the recessed side button by the S3 label until the green light blinks, then release.")
    elif ports[0].pid != 0x1001 or stick_present():
        emit("missing", "Connect only the StickS3. Hold its side button until the green light blinks, then release.", issue=True)
    elif not ports[0].serial_number:
        emit("missing", "The Mac couldn’t identify this Stick. Reconnect it directly with a data cable.", issue=True)
    else:
        emit("candidate", "Ready to install. Check that the label says StickS3.", token=identity(ports[0]))


FRAME_BYTES = 640  # 20 ms, 16 kHz mono PCM16LE
BATCH_FRAMES = 5


class Lines:
    """Keep fragments between reads. Discard an overlong line through its newline."""
    def __init__(self, limit):
        self.limit = limit
        self.pending = b""

    def feed(self, chunk):
        for part in chunk.splitlines(keepends=True):
            if self.pending is not None:
                self.pending += part
                if len(self.pending) > self.limit + 2:
                    self.pending = None
            if part.endswith(b"\n"):
                if self.pending is not None:
                    line = self.pending[:-1].removesuffix(b"\r")
                    if len(line) <= self.limit:
                        yield line
                self.pending = b""


class AudioFrames:
    """Only consecutive frames from this session can share a batch."""
    def __init__(self, session):
        self.pattern = re.compile(rb"PCM " + session + rb" ([0-9]{1,10}) ([A-Za-z0-9+/]{854}==)")
        self.next_seq = 0
        self.batch = bytearray()

    def accept(self, line):
        """Return true only after delivering a complete batch to the app."""
        match = self.pattern.fullmatch(line)
        if not match:
            return False
        seq = int(match[1])
        if seq < self.next_seq or seq > 0xFFFFFFFF:
            return False
        try:
            raw = base64.b64decode(match[2], validate=True)
        except binascii.Error:
            return False
        if len(raw) != FRAME_BYTES:
            return False
        if seq != self.next_seq:
            # Discard the partial batch. Swift sees the gap in the next first index.
            self.batch.clear()
        self.next_seq = seq + 1
        self.batch.extend(raw)
        if len(self.batch) == FRAME_BYTES * BATCH_FRAMES:
            peak = max(abs(x) for (x,) in struct.iter_unpack("<h", self.batch))
            emit("audio", "", first=self.next_seq - BATCH_FRAMES,
                 pcm=base64.b64encode(self.batch).decode("ascii"), peak=peak)
            self.batch.clear()
            return True
        return False


def bridge(stream, feedback_fd):
    """USB practice only. Neither the Helper heartbeat nor commands are sent."""
    session = secrets.token_hex(8).encode("ascii")
    audio = AudioFrames(session)
    usb, display = Lines(900), Lines(60)
    started = time.monotonic()
    next_stream = None
    last_audio = None
    legacy = False
    emit("testing", "Starting the Stick microphone…")
    while True:
        # Bounded reads instead of one system call per byte of a PCM line.
        chunk = stream.read(4096)
        now = time.monotonic()
        for line in usb.feed(chunk):
            if line == b"MIC 1":
                if next_stream is None:
                    next_stream = last_audio = now
            elif line.startswith((b"READY ", b"DIRECT ")):
                legacy = True
            elif next_stream is not None and audio.accept(line):
                last_audio = now
        if next_stream is None:
            if now - started >= 3 and legacy:
                emit("factory", "Update the Stick for Mac voice recognition. Hold the side button beside S3 until green blinks, then release.")
                return
            if now - started >= 6:
                raise SetupError("No microphone detected. Reconnect your Stick to this Mac.")
            continue
        if now - last_audio >= 3:
            raise SetupError("The Stick stopped sending audio. Reconnect it and try again.")
        if now >= next_stream:
            stream.write(b"STREAM " + session + b"\n")
            next_stream = now + 0.5
        if feedback_fd is not None and select.select([feedback_fd], [], [], 0)[0]:
            data = os.read(feedback_fd, 512)
            if not data:
                feedback_fd = None
            for line in display.feed(data):
                if re.fullmatch(rb"(practice|missed) [ -~]+", line):
                    stream.write(b"RESULT " + session + b" " + line + b"\n")


def guide():
    from serial import Serial
    ports = boards()
    if len(ports) != 1 or ports[0].pid != 2 or not stick_present():
        raise SetupError("Connect only the StickS3 to this Mac. Press Power once to start Open GM.")
    with Serial(ports[0].device, 115200, timeout=0.02, write_timeout=0.25, exclusive=True) as stream:
        stream.reset_input_buffer()
        bridge(stream, sys.stdin.fileno() if sys.stdin is not None else None)


def firmware():
    data = IMAGE.read_bytes()
    digest = "fb35c0f1d6407f7d2db9901d7761e5679c98d6ed0df5aeade85293999ad42474"
    if not (0x10000 < len(data) <= FLASH_BYTES and data[0] == 0xE9
            and data[12:14] == b"\x09\x00" and data[0x10000] == 0xE9
            and hashlib.sha256(data).hexdigest() == digest):
        raise SetupError("The firmware check failed. Reinstall the complete Mac app.")
    return data


def backup(data):
    if len(data) != FLASH_BYTES:
        raise SetupError("The backup was incomplete. Nothing was written to the Stick.")
    BACKUPS.mkdir(parents=True, mode=0o700, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=BACKUPS, prefix="StickS3-", suffix=".partial", delete=False) as f:
        path = Path(f.name)
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            if path.read_bytes() != data:
                raise SetupError("The saved backup did not match. Nothing was written to the Stick.")
            path.rename(path.with_suffix(".bin"))
        finally:
            path.unlink(missing_ok=True)


def update():
    """An explicit click can restart microphone firmware without pressing Power."""
    from serial import Serial
    firmware()
    ports = boards()
    if len(ports) != 1 or ports[0].pid != 2 or not stick_present():
        raise SetupError("Connect one Open GM StickS3 to this Mac.")
    port = ports[0]
    serial = (port.serial_number or "").upper()
    if port.product != "Open GM StickS3" or not port.location or not re.fullmatch("[0-9A-F]{12}", serial):
        raise SetupError("Couldn’t identify this Stick. Reconnect it directly to the Mac.")
    emit("checking", "Preparing to update the Stick…")
    with Serial(port.device, 115200, timeout=0.25, write_timeout=0.5, exclusive=True) as stream:
        stream.reset_input_buffer()
        # Let a previous practice session expire before requesting a restart.
        idle_since = time.monotonic()
        deadline = idle_since + 7
        while time.monotonic() < deadline:
            line = stream.read_until(b"\n", 900).rstrip(b"\r\n")
            if line.startswith(b"PCM "):
                idle_since = time.monotonic()
            if line == b"MIC 1" and time.monotonic() - idle_since > 2.1:
                stream.write(b"UPDATE\n")
                # Closing CDC immediately drops DTR before the Stick's next
                # USB poll. Keep the connection open while it starts rebooting.
                time.sleep(0.5)
                break
        else:
            emit("factory", "Hold the side button beside S3 until green blinks, then release.")
            return
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        time.sleep(0.25)
        ports = boards()
        if not ports:
            continue
        device = ports[0]
        if (len(ports) != 1 or device.location != port.location or
                (device.serial_number or "").replace(":", "").upper() != serial):
            raise SetupError("The connected device changed. Nothing was written.")
        if device.pid == 0x1001 and not stick_present():
            return install(identity(device))
    emit("factory", "Hold the side button beside S3 until green blinks, then release.")


def install(token):
    import esptool
    data = firmware()
    ports = boards()
    if (len(ports) != 1 or ports[0].pid != 0x1001 or not ports[0].serial_number or identity(ports[0]) != token
            or stick_present()):
        raise SetupError("The connection changed. Reconnect only the StickS3.")
    emit("checking", "Checking the StickS3…")
    with esptool.detect_chip(ports[0].device, connect_mode="no-reset", connect_attempts=3) as rom:
        if (rom.CHIP_NAME != "ESP32-S3" or rom.secure_download_mode
                or rom.get_pkg_version() != 1 or rom.get_flash_cap() != 1 or rom.get_psram_cap() != 1
                or rom.get_secure_boot_enabled() or rom.get_flash_encryption_enabled()):
            raise SetupError("This device is protected or isn’t a supported StickS3. Nothing changed.")
        esp = esptool.run_stub(rom)
        esptool.attach_flash(esp)
        if not esp.IS_STUB or esptool.detect_flash_size(esp) != "8MB":
            raise SetupError("Couldn’t verify the Stick’s storage. Nothing changed.")
        emit("checking", "Checking the installed version. Keep the Stick connected…")
        original = esptool.read_flash(esp, 0, FLASH_BYTES, no_progress=True)
        if len(original) != FLASH_BYTES:
            raise SetupError("Couldn’t read the entire Stick. Nothing changed.")
        # Arduino initializes its settings on first boot. Only exclude the
        # writable NVS region in OpenGMStickS3/partitions.csv. Still compare
        # the bootloader, partition table, OTA selection and app.
        current = original[:0x9000] == data[:0x9000] and original[0xE000:len(data)] == data[0xE000:]
        if not current:
            emit("saving", "Saving a private backup on this Mac…")
            backup(original)
            emit("writing", "Installing voice control. Keep the Stick connected…")
            try:
                esptool.write_flash(esp, [(0, data)], compress=True, no_progress=True)
                emit("verifying", "Verifying the installation…")
                if esptool.read_flash(esp, 0, len(data), no_progress=True) != data:
                    raise SetupError("Readback mismatch")
            except Exception as exc:
                raise SetupError("Couldn’t verify the installation. Keep the backup and reinstall before use.") from exc
        # Some boards need a manual reset after entering download mode.
        with contextlib.suppress(Exception):
            esptool.reset_chip(esp, "watchdog-reset")
    result = "Open GM is already up to date." if current else "Voice control installed and verified."
    emit("verified", f"{result} If the Stick doesn’t restart, press Power once.",
         previous=version_of(original), installed=version_of(data))


def main(args):
    # Keep esptool's console output separate from the line-delimited UI events.
    with contextlib.redirect_stdout(sys.stderr):
        try:
            if args == ["validate"]:
                firmware()
                emit("checked", "Firmware image validated.")
            elif args == ["update"]:
                update()
            elif args == ["guide"]:
                guide()
            elif args == ["scan"]:
                scan()
            elif len(args) == 2 and args[0] == "install":
                install(args[1])
            else:
                raise SetupError("Invalid setup request.")
        except SetupError as exc:
            emit("failed", str(exc))
            return 1
        except Exception:
            if args and args[0] == "install":
                emit("failed", "Installation stopped. Check the cable and available disk space, then retry before use.")
            else:
                emit("failed", "Couldn’t reach the Stick. Reconnect it and close other apps using it.")
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
