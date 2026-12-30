"""No hardware or esptool installation required."""
import base64
import importlib.util
import os
import select
import threading
from pathlib import Path
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("sticks3_setup", ROOT / "macos-app/sticks3_setup.py")
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)


class StickInstallerTests(unittest.TestCase):
    def setUp(self):
        self.port = SimpleNamespace(device="/dev/cu.usbmodem1", location="5-1", serial_number="sample", pid=0x1001)
        self.esp = MagicMock()
        self.rom = self.esp.detect_chip.return_value.__enter__.return_value
        self.rom.CHIP_NAME = "ESP32-S3"
        self.rom.secure_download_mode = False
        self.rom.get_pkg_version.return_value = 1
        self.rom.get_flash_cap.return_value = 1
        self.rom.get_psram_cap.return_value = 1
        self.rom.get_secure_boot_enabled.return_value = False
        self.rom.get_flash_encryption_enabled.return_value = False
        self.esp.detect_flash_size.return_value = "8MB"
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.events = MagicMock()
        for cm in (patch.dict(sys.modules, esptool=self.esp),
                   patch.object(setup, "BACKUPS", Path(self.temp.name)),
                   patch.object(setup, "IMAGE", ROOT / "firmware/sticks3/opengm-sticks3.bin"),
                   patch.object(setup, "stick_present", return_value=False),
                   patch.object(setup, "boards", return_value=[self.port]),
                   patch.object(setup, "emit", self.events)):
            cm.start()
            self.addCleanup(cm.stop)

    session = "0123456789abcdef"

    def frame(self, seq, session=None):
        raw = bytes([seq, 0x80]) * 320
        return f"PCM {session or self.session} {seq} ".encode() + base64.b64encode(raw) + b"\n"

    def test_update_follows_only_the_same_idle_stick(self):
        normal = SimpleNamespace(device="/dev/cu.usbmodem1", location="5-1", serial_number="0123456789AB",
                                 product="Open GM StickS3", pid=2)
        serial = MagicMock()
        stream = serial.Serial.return_value.__enter__.return_value
        stream.read_until.return_value = b"MIC 1\n"
        with patch.dict(sys.modules, serial=serial), patch.object(setup, "install") as install, patch.object(setup.time, "sleep") as sleep:
            for serial_id, location, success in [("01:23:45:67:89:ab", "5-1", True),
                                                 ("0123456789AC", "5-1", False),
                                                 ("0123456789AB", "5-2", False)]:
                install.reset_mock()
                stream.write.reset_mock()
                close = serial.Serial.return_value.__exit__
                close.reset_mock()
                held_open = []
                sleep.side_effect = lambda seconds: held_open.append(seconds) if stream.write.called and not close.called else None
                self.port.serial_number, self.port.location = serial_id, location
                setup.stick_present.side_effect = [True, False]
                setup.boards.side_effect = [[normal], [], [self.port]]
                with patch.object(setup.time, "monotonic", side_effect=range(12)):
                    self.assertEqual(setup.main(["update"]), 0 if success else 1)
                stream.write.assert_called_once_with(b"UPDATE\n")
                self.assertGreaterEqual(sum(held_open), 0.25)
                if success:
                    install.assert_called_once_with(setup.identity(self.port))
                else:
                    install.assert_not_called()
            setup.boards.side_effect = [[normal]]
            setup.stick_present.side_effect = [True]
            stream.write.reset_mock()
            stream.read_until.return_value = b"DIRECT 1\n"
            with patch.object(setup.time, "monotonic", side_effect=range(12)):
                self.assertEqual(setup.main(["update"]), 0)
            stream.write.assert_not_called()
            self.assertEqual(self.events.call_args.args[0], "factory")

    def test_guide_requires_one_open_gm_device(self):
        serial = MagicMock()
        with patch.dict(sys.modules, serial=serial):
            for ports in ([], [self.port], [self.port, self.port]):
                setup.boards.return_value = ports
                self.assertEqual(setup.main(["guide"]), 1)
            setup.boards.return_value = [self.port]
            self.port.pid = 2
            self.assertEqual(setup.main(["guide"]), 1)
            serial.Serial.assert_not_called()

    def test_guide_never_streams_to_legacy_or_silent_devices(self):
        self.port.pid = 2
        setup.stick_present.return_value = True
        for chunk, status, expected in [
                (b"READY 900 195/195 3\nDIRECT 1\nSCORE 900\nHEARD weights on\n", 0, "factory"),
                (b"READY 900\n", 0, "factory"),
                (b"", 1, "failed")]:
            serial = MagicMock()
            stream = serial.Serial.return_value.__enter__.return_value
            stream.read.return_value = chunk
            with patch.dict(sys.modules, serial=serial), patch.object(setup.sys, "stdin", None), \
                    patch.object(setup.time, "monotonic", side_effect=[0, 1, 3.1, 6.1]):
                self.assertEqual(setup.main(["guide"]), status)
            serial.Serial.assert_called_once_with(self.port.device, 115200, timeout=0.02,
                                                  write_timeout=0.25, exclusive=True)
            stream.reset_input_buffer.assert_called_once()
            stream.write.assert_not_called()
            self.assertEqual(self.events.call_args.args[0], expected)
            self.esp.detect_chip.assert_not_called()

    def test_fragmented_frames_gaps_feedback_and_refresh(self):
        stream = MagicMock()
        read, write = os.pipe()
        self.addCleanup(os.close, read)
        self.addCleanup(os.close, write)
        os.write(write, b"practice weights on\nGM1 bad\nDO command\npractice " + b"x" * 60 +
                 b"\nmissed no match\npractice bad\rcommand\n")
        frames = b"".join(self.frame(i) for i in range(5))
        stream.read.side_effect = [
            b"READY 1\nMI", b"C 1\r\n", b"invalid" * 160,
            self.frame(0) + self.frame(0, "1111111111111111") + b"PCM invalid\n",
            frames[:501], frames[501:3000], frames[3000:] + self.frame(4) + self.frame(5),
            self.frame(6).replace(b"==", b"??") + b"".join(self.frame(i) for i in range(7, 11)),
            self.frame(11), b""]
        with patch.object(setup.secrets, "token_hex", return_value=self.session), \
                patch.object(setup.time, "monotonic", side_effect=[0, .1, .2, .3, .4, .5, .6, .7, .8, .9, 3.95]):
            with self.assertRaisesRegex(setup.SetupError, "stopped sending"):
                setup.bridge(stream, read)
        self.assertEqual([c.args[0] for c in stream.write.call_args_list], [
            b"STREAM 0123456789abcdef\n", b"RESULT 0123456789abcdef practice weights on\n",
            b"RESULT 0123456789abcdef missed no match\n", b"STREAM 0123456789abcdef\n"])
        starting, first, second = self.events.call_args_list
        self.assertEqual(starting.args[0], "testing")
        for event, start in [(first, 0), (second, 7)]:
            self.assertEqual(event.args, ("audio", ""))
            self.assertEqual(event.kwargs["first"], start)
            self.assertEqual(event.kwargs["peak"], 32768 - start)
            raw = b"".join(bytes([seq, 0x80]) * 320 for seq in range(start, start + 5))
            self.assertEqual(base64.b64decode(event.kwargs["pcm"], validate=True), raw)

    def test_incomplete_audio_does_not_silently_hang_practice(self):
        stream = MagicMock()
        stream.read.side_effect = [b"MIC 1\n", self.frame(0), self.frame(2), self.frame(4)]
        with patch.object(setup.secrets, "token_hex", return_value=self.session), \
                patch.object(setup.time, "monotonic", side_effect=[0, 0, 1, 2, 3]):
            with self.assertRaisesRegex(setup.SetupError, "stopped sending"):
                setup.bridge(stream, None)
        self.assertEqual([e.args[0] for e in self.events.call_args_list], ["testing"])

    @unittest.skipUnless(hasattr(os, "openpty"), "Needs a pseudo terminal")
    def test_practice_pty_round_trip(self):
        # Exercise pyserial and the same pipes used by the Mac app, without
        # opening a physical device. The app's embedded Python has pyserial.
        try:
            import serial
        except ImportError:
            self.skipTest("Run with Open GM's bundled Python for the pyserial integration check")
        master, slave = os.openpty()
        read, write = os.pipe()
        for fd in (slave, read, write):
            self.addCleanup(os.close, fd)
        self.port.pid = 2
        self.port.device = os.ttyname(slave)
        setup.stick_present.return_value = True
        ready = threading.Event()
        received = threading.Event()
        def observe(kind, *args, **kwargs):
            if kind == "testing":
                ready.set()
            if kind == "audio" and kwargs.get("first") == 0:
                received.set()
        self.events.side_effect = observe
        status = []
        with os.fdopen(read, "rb", closefd=False) as pipe, patch.object(setup.sys, "stdin", pipe):
            worker = threading.Thread(target=lambda: status.append(setup.main(["guide"])), daemon=True)
            worker.start()
            try:
                self.assertTrue(ready.wait(2))
                os.write(master, b"MIC 1\n")
                self.assertTrue(select.select([master], [], [], 2)[0])
                stream = os.read(master, 512)
                self.assertRegex(stream, rb"^STREAM [0-9a-f]{16}\n$")
                session = stream.strip().split()[1].decode()
                for i in range(5):
                    payload = self.frame(i, session)
                    for j in range(0, len(payload), 64):
                        os.write(master, payload[j:j + 64])
                self.assertTrue(received.wait(2))
                os.write(write, b"practice weights off\n")
                self.assertTrue(select.select([master], [], [], 2)[0])
                self.assertEqual(os.read(master, 512), f"RESULT {session} practice weights off\n".encode())
            finally:
                os.close(master)
                worker.join(5)
        self.assertFalse(worker.is_alive())
        self.assertEqual(status, [1])  # Unplugging during practice is reported.
        self.assertEqual(self.events.call_args.args[0], "failed")
        self.esp.detect_chip.assert_not_called()

    def test_scan_distinguishes_simple_disconnect_from_device_issues(self):
        setup.boards.return_value = []
        setup.scan()
        self.assertFalse(self.events.call_args.kwargs.get("issue"))
        setup.stick_present.return_value = True
        self.port.pid = 2
        setup.boards.return_value = [self.port]
        setup.scan()
        self.assertEqual(self.events.call_args.args[0], "detected")
        setup.boards.return_value = [self.port, self.port]
        setup.scan()
        self.assertEqual(self.events.call_args.args[0], "missing")
        self.assertTrue(self.events.call_args.kwargs["issue"])
        setup.boards.return_value = [self.port]
        setup.stick_present.return_value = False
        setup.scan()
        self.assertEqual(self.events.call_args.args[0], "missing")
        self.assertTrue(self.events.call_args.kwargs["issue"])
        self.port.pid, self.port.product = 0x832B, "StickS3(UiFlow2)"
        setup.scan()
        self.assertEqual(self.events.call_args.args[0], "factory")

    def test_scan_and_identity(self):
        for ports, result in [([], "missing"), ([self.port, self.port], "missing"), ([self.port], "candidate")]:
            setup.boards.return_value = ports
            setup.scan()
            self.assertEqual(self.events.call_args.args[0], result)
        old = setup.identity(self.port)
        self.port.serial_number = "replacement"
        with self.assertRaises(setup.SetupError):
            setup.install(old)
        self.esp.detect_chip.assert_not_called()

    def test_protected_or_wrong_hardware(self):
        for name, value in [("get_pkg_version", 0), ("get_secure_boot_enabled", True),
                            ("get_flash_encryption_enabled", True), ("get_flash_cap", 2)]:
            method = getattr(self.rom, name)
            previous, method.return_value = method.return_value, value
            with self.assertRaises(setup.SetupError):
                setup.install(setup.identity(self.port))
            method.return_value = previous
        self.esp.write_flash.assert_not_called()

    def test_backup_and_readback_required(self):
        original = b"U" * setup.FLASH_BYTES
        self.esp.read_flash.side_effect = [b"partial", original, b"mismatch"]
        with self.assertRaises(setup.SetupError):
            setup.install(setup.identity(self.port))
        self.esp.write_flash.assert_not_called()
        with self.assertRaises(setup.SetupError):
            setup.install(setup.identity(self.port))
        self.esp.reset_chip.assert_not_called()
        first = next(setup.BACKUPS.glob("*.bin"))
        self.assertEqual(first.read_bytes(), original)
        if sys.platform != "win32":
            self.assertEqual(first.stat().st_mode & 0o077, 0)
        self.esp.read_flash.side_effect = [original, setup.firmware()]
        setup.install(setup.identity(self.port))
        self.assertEqual(self.events.call_args.args[0], "verified")
        self.assertEqual(len(list(setup.BACKUPS.glob("*.bin"))), 2)
        self.esp.reset_chip.assert_called_once()

    def test_current_firmware_resets_without_backup_or_write(self):
        image = setup.firmware()
        self.esp.read_flash.return_value = image.ljust(setup.FLASH_BYTES, b"Z")
        setup.install(setup.identity(self.port))
        self.esp.read_flash.assert_called_once_with(self.esp.run_stub.return_value, 0, setup.FLASH_BYTES, no_progress=True)
        self.esp.write_flash.assert_not_called()
        self.esp.reset_chip.assert_called_once_with(self.esp.run_stub.return_value, "watchdog-reset")
        self.assertFalse(list(setup.BACKUPS.iterdir()))
        self.assertEqual(self.events.call_args.args[0], "verified")

    def test_first_boot_settings_do_not_trigger_a_reinstall(self):
        image = bytearray(setup.firmware().ljust(setup.FLASH_BYTES, b"Z"))
        image[0x9000] ^= 1
        image[0xDFFF] ^= 1
        self.esp.read_flash.return_value = bytes(image)
        setup.install(setup.identity(self.port))
        self.esp.write_flash.assert_not_called()
        self.esp.reset_chip.assert_called_once()
        self.assertFalse(list(setup.BACKUPS.iterdir()))
        image[0x10000] ^= 1
        self.esp.read_flash.side_effect = [bytes(image), setup.firmware()]
        setup.install(setup.identity(self.port))
        self.esp.write_flash.assert_called_once()

    def test_matching_prefix_of_incomplete_read_does_not_verify(self):
        self.esp.read_flash.return_value = setup.firmware()
        with self.assertRaises(setup.SetupError):
            setup.install(setup.identity(self.port))
        self.esp.write_flash.assert_not_called()
        self.esp.reset_chip.assert_not_called()

    def test_versions_come_from_the_flash_and_the_stick(self):
        image = setup.firmware()
        newest = setup.version_of(image)
        self.assertRegex(newest, r"^[0-9]+\.[0-9]+$")
        self.assertIsNone(setup.version_of(b"U" * setup.FLASH_BYTES))
        old = bytearray(0x11000)
        old[0x10200:0x10210] = b"Open GM StickS3\0"
        self.assertEqual(setup.version_of(old), "before 1.0")
        for digest, number in setup.NUMBERED.items():
            old[0x100B0:0x100D0] = bytes.fromhex(digest)
            self.assertEqual(setup.version_of(old), number)
        self.esp.read_flash.side_effect = [bytes(old).ljust(setup.FLASH_BYTES, b"Z"), image]
        setup.install(setup.identity(self.port))
        self.assertEqual(self.events.call_args.kwargs, {"previous": "1.1", "installed": newest})
        self.port.pid = 2
        setup.stick_present.return_value = True
        for lines, expected in [([b"MIC 1", b"READY 1 0/0 1", b"RATE 16000", b"LINK 0 0 0 3900 1", b"BATTERY 70 1", b"VERSION 1.2"], "1.2"),
                                ([b"RATE 16000", b"LINK 0 0 0 3900 1", b"MIC 1"], "1.1"),
                                ([b"MIC 1", b"READY 1 0/0 1", b"RATE 16000", b"MIC 1"], "1.0 or earlier"),
                                ([b"VERSION nonsense"] + [b""] * 20, None)]:
            serial = MagicMock()
            stream = serial.Serial.return_value.__enter__.return_value
            stream.read_until.side_effect = [line + b"\n" for line in lines]
            with patch.dict(sys.modules, serial=serial):
                setup.scan()
            self.assertEqual(self.events.call_args.args[0], "detected")
            extra = {"battery": 70, "charging": True} if expected == "1.2" else {}
            self.assertEqual(self.events.call_args.kwargs, {"version": expected, "latest": newest, **extra})
            stream.write.assert_not_called()

    def test_corrupt_image_refused_before_connect(self):
        setup.IMAGE = setup.BACKUPS / "bad.bin"
        setup.IMAGE.write_bytes(b"bad")
        with self.assertRaises(setup.SetupError):
            setup.install(setup.identity(self.port))
        self.esp.detect_chip.assert_not_called()
