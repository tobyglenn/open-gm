#!/usr/bin/env python3
"""A StickS3 in download mode on a local TCP port, for testing installers without hardware.

    fake_sticks3.py LOADER.json IMAGE.bin        serves one Stick per connection; prints PORT n
    fake_sticks3.py LOADER.json IMAGE.bin mac    runs the Mac's own installer (esptool) against it, to prove the fake is right

The first line a test client sends picks the case: "CASE name\\n". A client that sends none gets a Stick with other software.
"""
import hashlib, json, base64, socket, struct, sys, threading, zlib
from pathlib import Path

FLASH = 8 * 1024 * 1024
loader = json.loads(Path(sys.argv[1]).read_text())
LOADER = {loader["text_start"]: base64.b64decode(loader["text"]), loader["data_start"]: base64.b64decode(loader["data"])}
IMAGE = Path(sys.argv[2]).read_bytes()


def factory():
    flash = bytearray(b"\xff" * FLASH)
    flash[0x10000:0x10000 + 0x70] = b"\xe9" + bytes(0x4f) + b"micropython".ljust(32, b"\0")
    flash[0x100000:0x100000 + 4096] = bytes(range(256)) * 16  # every byte value, so the framing is tried in both directions
    return flash


def current():
    flash = bytearray(b"\xff" * FLASH)
    flash[:len(IMAGE)] = IMAGE
    flash[0x9000:0x9010] = b"settings differ!"
    return flash


class Stick:
    def __init__(self, conn, case="factory"):
        self.conn, self.case, self.buffer = conn, case, b""
        self.flash = current() if case == "current" else factory()
        self.before = bytes(self.flash)
        self.stub = case == "loader running"
        self.sized = False
        self.memory, self.log = {}, []
        self.registers = {0x60007050: 1 << 21 | 1 << 27, 0x60007054: 1 << 3, 0x60007058: 0, 0x60007034: 0, 0x60007038: 0,
                          0x40001000: 9}
        if case == "protected": self.registers[0x60007038] = 1 << 20
        if case == "encrypted": self.registers[0x60007034] = 1 << 18
        if case == "other package": self.registers[0x60007050] = 1 << 27

    def frames(self):
        packet = None
        while True:
            while b"\xc0" not in self.buffer or packet is None:
                if packet is None and b"\xc0" in self.buffer:
                    self.buffer = self.buffer[self.buffer.index(b"\xc0") + 1:]; packet = b""; continue
                data = self.conn.recv(65536)
                if not data: return
                self.buffer += data
            body, self.buffer = self.buffer.split(b"\xc0", 1)
            if not body: continue
            packet = None
            yield body.replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")

    def send(self, body):
        self.conn.sendall(b"\xc0" + body.replace(b"\xdb", b"\xdb\xdd").replace(b"\xc0", b"\xdb\xdc") + b"\xc0")

    def reply(self, op, value=0, data=b"", error=0):
        status = bytes([1 if error else 0, error]) + (b"" if self.stub else b"\0\0")
        self.send(struct.pack("<BBHI", 1, op, len(data) + len(status), value) + data + status)

    def write_register(self, address, value, mask):
        self.registers[address] = self.registers.get(address, 0) & ~mask | value & mask
        if address == 0x60002000 and value & 1 << 18:
            command = self.registers[0x60002020] & 0xFF  # only the identification matters here
            assert command != 0x9F or self.registers[0x60002028] == 23
            self.registers[0x60002000] &= ~(1 << 18)
            self.registers[0x60002058] = 0 if command != 0x9F else 0x1640C8 if self.case == "small flash" else 0x1740C8
        if address == 0x60008098 and value >> 31: self.log.append("restart")

    def serve(self):
        frames = self.frames()
        inflate = target = None
        for body in frames:
            _, op, size, check = struct.unpack("<BBHI", body[:8])
            data = body[8:]
            assert len(data) == size, "length"
            if op == 0x08:
                assert data == b"\x07\x07\x12\x20" + b"\x55" * 32
                for _ in range(8): self.reply(op, 0 if self.stub else 0x20120707)
            elif op == 0x14: self.reply(op, 0, struct.pack("<IB7sII", 4 if self.case == "locked" else 0, 0, bytes(7), 9, 0))
            elif op == 0x0A: self.reply(op, self.registers.get(struct.unpack("<I", data[:4])[0], 0))
            elif op == 0x09:
                self.write_register(*struct.unpack("<III", data[:12])); self.reply(op)
            elif op == 0x05:
                length, blocks, block, target = struct.unpack("<IIII", data); assert block <= 0x1800 and not self.stub
                self.memory[target] = b""; self.reply(op)
            elif op in (0x07, 0x11):
                length, number = struct.unpack("<II", data[:8]); part = data[16:]
                total = 0xEF
                for b in part: total ^= b
                assert length == len(part) and total == check, "checksum"
                if op == 0x07: self.memory[target] += part; self.reply(op); continue
                if self.case == "unplugged while writing" and number == 3: return
                out = inflate.decompress(part); offset = target[0]
                self.flash[offset:offset + len(out)] = out; target[0] += len(out)
                self.reply(op)
            elif op == 0x0B:
                assert self.stub and struct.unpack("<IIIIII", data) == (0, FLASH, 65536, 4096, 256, 0xFFFF)
                self.sized = True; self.reply(op)
            elif op == 0x06:
                assert self.memory == LOADER and struct.unpack("<II", data) == (0, loader["entry"]), "loader upload"
                if self.case != "no confirmation": self.reply(op)
                self.stub = True; self.send(b"OHAI")
            elif op == 0x10:
                size, blocks, block, offset, encrypted = struct.unpack("<IIIII", data)
                assert self.stub and self.sized and size == len(IMAGE) and offset == 0 and block == 0x4000 and not encrypted
                self.log.append("write"); inflate, target = zlib.decompressobj(), [0]; self.reply(op)
            elif op == 0x12:
                assert data == struct.pack("<I", 1) and inflate.eof
                if self.case == "bad write": self.flash[0x20000] ^= 1
                self.reply(op)
            elif op == 0xD2:
                assert self.stub and self.sized, "flash size first"
                offset, length, block, window = struct.unpack("<IIII", data); self.reply(op)
                sent = acked = 0
                while acked < length:
                    while sent < length and sent - acked < window * block:
                        if self.case == "unplugged while reading" and sent > 1 << 20: return
                        self.send(bytes(self.flash[offset + sent:offset + min(length, sent + block)])); sent = min(length, sent + block)
                    acked, = struct.unpack("<I", next(frames))
                self.send(hashlib.md5(self.flash[offset:offset + length]).digest())
            elif op == 0x13:  # esptool compares a checksum too
                offset, length, _, _ = struct.unpack("<IIII", data)
                self.reply(op, 0, hashlib.md5(self.flash[offset:offset + length]).digest())
            else: self.reply(op, error=5)


def handle(conn):
    stick = Stick(conn)
    try:
        first = conn.recv(5, socket.MSG_PEEK)
        if first == b"CASE ":
            name = b""
            while not name.endswith(b"\n"): name += conn.recv(1)
            stick = Stick(conn, name[5:-1].decode())
        stick.serve()
    except (ConnectionError, StopIteration): pass
    except AssertionError as e: stick.log.append(f"refused: {e}")
    finally:
        conn.close()
        stick.log.append("intact" if stick.flash == stick.before else "installed" if stick.flash[:len(IMAGE)] == IMAGE else "damaged")
        print("STICK", stick.case, "|", ", ".join(stick.log), flush=True)
    return stick


server = socket.create_server(("127.0.0.1", 0))
port = server.getsockname()[1]
print("PORT", port, flush=True)


def accept():
    while True:
        conn, _ = server.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()


threading.Thread(target=accept, daemon=True).start()
if sys.argv[3:] == ["mac"]:
    import tempfile
    from types import SimpleNamespace
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "macos-app"))
    import sticks3_setup as mac
    mac.IMAGE = Path(sys.argv[2])
    device = SimpleNamespace(device=f"socket://127.0.0.1:{port}", pid=0x1001, serial_number="AA", location="1")
    mac.boards = lambda: [device]
    mac.stick_present = lambda: False
    with tempfile.TemporaryDirectory() as folder:
        mac.BACKUPS = Path(folder)
        mac.install(mac.identity(device))
        saved = list(Path(folder).glob("*.bin"))
        assert len(saved) == 1 and saved[0].read_bytes() == bytes(factory()), "backup"
    print("The Mac's installer accepts this fake Stick.")
else:
    sys.stdin.read()
