#!/usr/bin/env python3
"""Direct Wi-Fi ADB Pairing, Helper Installer & Mock Gym Monster Server.

Supports:
- GM1 pre-3.17 (e.g., 31600 / v3.16) and GM1 and GM2/2S v3.17+ Wireless Debugging
- Automatic adb discovery (PATH, ADB_PATH, ANDROID_HOME, an sdk folder beside this project, or the usual Android Studio place)
- Installing helper-android APK, granting overlay permission, provisioning token
- Realistic local mock-server implementing contracts/helper-api.schema.json for
  end-to-end testing before connecting to a live Gym Monster.
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
import secrets
import shutil
import socketserver
import ssl
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

if not __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lan_transport

DEFAULT_ADB_CANDIDATES = [
    os.environ.get("ADB_PATH", ""),
    *(str(Path(sdk) / "platform-tools" / "adb") for sdk in (
        os.environ.get("ANDROID_HOME") or "/nonexistent", Path(__file__).resolve().parents[2] / "sdk", Path.home() / "Library/Android/sdk", Path.home() / "Android/Sdk")),
]
HELPER_PACKAGE = "com.opengm.helper"
HELPER_MAIN_ACTIVITY = f"{HELPER_PACKAGE}/.SetupActivity"


def find_adb() -> str:
    which = shutil.which("adb")
    if which:
        return which
    for candidate in DEFAULT_ADB_CANDIDATES:
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    raise FileNotFoundError("adb not found. Set ADB_PATH or install Android platform-tools.")


def run_adb(args: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    adb = find_adb()
    return subprocess.run([adb, *args], text=True, capture_output=True, check=check)


class MockGymMonsterState:
    def __init__(self, token: str):
        self.lock = threading.Lock()
        self.token = token
        self.notes: dict[str, str] = {}
        self.names: dict[str, str] = {}
        self.contexts: dict[str, Any] = {}
        self.replies: dict[str, dict[str, Any]] = {}
        self.overlays: dict[str, Any] = {
            "stats_bar": True,
            "exercise_card": True,
            "progress_panel": True,
            "custom_note_banner": True,
            "exercise_corner": "top_left",
            "progress_corner": "top_right",
        }
        self.auto_skip_rest: dict[str, Any] = {"enabled": False, "skipped": 0, "stuck": False, "unknown_buttons": []}
        self.auto_extra_weight: dict[str, Any] = {
            "enabled": False,
            "target_pct": 50.0,
            "barbell_min": 5.0,
            "barbell_max": 30.0,
            "non_barbell_min": 2.0,
            "non_barbell_max": 15.0,
            "unit": "lbs",
        }
        self.state: dict[str, Any] = {
            "mode": "free_lift",
            "weight_on": False,
            "weight_value": 25.0,
            "extra_weight_value": 0.0,
            "unit": "lbs",
            "implement": "barbell",
            "resistance_mode": "standard",
            "assistance": "zero",
            "pilates_bands": [],
            "rowing_level": 1,
            "exercise_id": 101,
            "exercise_name": "Barbell Bench Press",
            "active_note": "",
            "duration_sec": 0,
            "volume": 0.0,
            "power_watts": 0.0,
            "calories": 0.0,
            "distance_m": 0.0,
            "timestamp_ms": int(time.time() * 1000),
        }

    def snapshot(self) -> dict[str, Any]:
        with self.lock:
            self.state["timestamp_ms"] = int(time.time() * 1000)
            name = self.state["exercise_name"]
            ids = [k for k, v in self.names.items() if v.strip().lower() == name.lower()]
            note = next((self.notes[k] for k in (*ids, name, str(self.state["exercise_id"])) if self.notes.get(k)), "")
            self.state["exercise_context"] = self.contexts.get(name)
            self.state["active_note"] = note
            self.state["auto_skip_rest"] = dict(self.auto_skip_rest)
            return dict(self.state)

    def apply_command(self, body: dict[str, Any]) -> dict[str, Any]:
        """Like the real helper: a repeated `command_id` runs once, and something it cannot do is reported as a failure."""
        with self.lock:
            key = str(body.get("command_id") or "")
            if key and key in self.replies:
                return self.replies[key]
            reply = self._run(body)
            if key:
                self.replies[key] = reply
                if len(self.replies) > 200:
                    self.replies.pop(next(iter(self.replies)))
            return reply

    def _run(self, body: dict[str, Any]) -> dict[str, Any]:
        if body.get("type") == "tap":
            return {"ok": True, "action": "tap", "confirmed": False, "nx": body.get("nx"), "ny": body.get("ny")}
        action = body.get("action", "")
        params = body.get("params") or {}
        st = self.state
        if action == "turn_on":
            st["weight_on"] = True
        elif action == "turn_off":
            st["weight_on"] = False
        elif action == "add_weight":
            st["weight_value"] = round(st["weight_value"] + float(params.get("delta", 5)), 1)
            self._maybe_auto_extra()
        elif action == "remove_weight":
            st["weight_value"] = max(0.0, round(st["weight_value"] - float(params.get("delta", 5)), 1))
            self._maybe_auto_extra()
        elif action in {"change_weight", "set_weight"}:
            st["weight_value"] = round(float(params.get("to_weight", params.get("weight", st["weight_value"]))), 1)
            self._maybe_auto_extra()
        elif action == "set_extra_weight":
            st["extra_weight_value"] = round(float(params.get("weight", 0)), 1)
        elif action == "set_barbell":
            st["implement"] = "barbell"
        elif action == "set_dumbbell":
            st["implement"] = "dumbbell"
        elif action == "set_mode":
            st["resistance_mode"] = params.get("mode", st["resistance_mode"])
        elif action == "set_assistance":
            st["assistance"] = params.get("level", st["assistance"])
        elif action == "add_band":
            st["pilates_bands"].extend(params.get("bands") or [])
        elif action == "remove_band":
            for b in params.get("bands") or []:
                if b in st["pilates_bands"]:
                    st["pilates_bands"].remove(b)
        elif action == "set_bands":
            st["pilates_bands"] = list(params.get("bands") or [])
        elif action == "remove_all_bands":
            st["pilates_bands"] = []
        elif action == "add_levels":
            st["rowing_level"] = min(10, st["rowing_level"] + int(params.get("delta", 1)))
        elif action == "remove_levels":
            st["rowing_level"] = max(1, st["rowing_level"] - int(params.get("delta", 1)))
        elif action not in {"cancel_command", "cancel_turn_off", "flip_screen", "skip_step", "pause", "resume", "next_screen", "previous_screen",
                            "more_time_15s", "continue_training", "turn_left", "turn_right"}:
            return {"ok": False, "action": action, "reason": "unknown_action", "confirmed": False, "detail": f"{action or 'That'} is not something the helper does.", "state": dict(st)}
        st["timestamp_ms"] = int(time.time() * 1000)
        return {"ok": True, "action": action, "reason": "", "confirmed": True, "detail": "", "state": dict(st)}

    def _maybe_auto_extra(self) -> None:
        cfg = self.auto_extra_weight
        if not cfg.get("enabled"):
            return
        prefix = "barbell" if self.state["implement"] == "barbell" else "non_barbell"
        raw = self.state["weight_value"] * (float(cfg.get("target_pct", 50.0)) / 100.0)
        lo = float(cfg.get(f"{prefix}_min", 2.0))
        hi = float(cfg.get(f"{prefix}_max", 20.0))
        self.state["extra_weight_value"] = round(max(lo, min(hi, raw)) * 2) / 2


def make_mock_handler(mock: MockGymMonsterState):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        disable_nagle_algorithm = True
        def log_message(self, format: str, *args: Any) -> None:
            return

        def _authorized(self) -> bool:
            if not mock.token:
                return True
            hdr = self.headers.get("X-GM-Token", "")
            return secrets.compare_digest(hdr, mock.token)

        def _send_json(self, code: int, payload: Any) -> None:
            data = json.dumps(payload).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _read_json(self) -> dict[str, Any]:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length else b"{}"
            return json.loads(raw.decode("utf-8"))

        def do_GET(self) -> None:
            path = urlparse(self.path).path
            if path == "/health":
                return self._send_json(
                    200,
                    {
                        "status": "ok",
                        "mock": True,
                        "version": "1.0.0",
                        "capabilities": {
                            "accessibility": True,
                            "overlays": True,
                            "mirror": False,
                            "audio": False,
                            "auto_extra_weight": True,
                            "auto_skip_rest": True,
                        },
                    },
                )
            if not self._authorized():
                return self._send_json(401, {"error": "Unauthorized"})
            if path == "/state":
                return self._send_json(200, mock.snapshot())
            if path == "/overlays":
                return self._send_json(200, mock.overlays)
            if path == "/auto-extra-weight":
                return self._send_json(200, mock.auto_extra_weight)
            if path == "/selectors":
                return self._send_json(200, {"selectors": {}, "mock": True})
            if path == "/debug/ui-tree":
                return self._send_json(200, {"nodes": [{"text": "Mock Speediance Screen", "clickable": False}]})
            return self._send_json(404, {"error": "Not found"})

        def do_POST(self) -> None:
            if not self._authorized():
                return self._send_json(401, {"error": "Unauthorized"})
            path = urlparse(self.path).path
            if path == "/command":
                return self._send_json(200, mock.apply_command(self._read_json()))
            return self._send_json(404, {"error": "Not found"})

        def do_PUT(self) -> None:
            if not self._authorized():
                return self._send_json(401, {"error": "Unauthorized"})
            path = urlparse(self.path).path
            body = self._read_json()
            if path == "/notes":
                with mock.lock:
                    if body.get("replace"):
                        mock.notes, mock.names = {}, {}
                    mock.names.update({str(k): str(v) for k, v in (body.get("names") or {}).items()})
                    mock.notes.update({str(k): str(v)[:500] for k, v in (body.get("notes") or {}).items()})
                    count = len(mock.notes)
                return self._send_json(200, {"ok": True, "notes_count": count})
            if path == "/exercise-context":
                with mock.lock:
                    mock.contexts = dict(body.get("exercises") or {})
                return self._send_json(200, {"ok": True, "count": len(mock.contexts)})
            if path == "/overlays":
                with mock.lock:
                    mock.overlays.update(body)
                return self._send_json(200, {"ok": True, "overlays": mock.overlays})
            if path == "/auto-skip-rest":
                if type(body.get("enabled")) is not bool:
                    return self._send_json(400, {"ok": False, "detail": "Send enabled as true or false."})
                with mock.lock:
                    mock.auto_skip_rest["enabled"] = body["enabled"]
                return self._send_json(200, {"ok": True, "config": mock.auto_skip_rest})
            if path == "/auto-extra-weight":
                with mock.lock:
                    mock.auto_extra_weight.update(body)
                return self._send_json(200, {"ok": True, "config": mock.auto_extra_weight})
            return self._send_json(404, {"error": "Not found"})

    return Handler


class ReusableThreadingTCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = os.name != "nt"
    daemon_threads = True


class MockTlsServer(ReusableThreadingTCPServer):
    def finish_request(self, request, client_address):
        request.settimeout(75)
        try:
            with self.context.wrap_socket(request, server_side=True) as secure:
                super().finish_request(secure, client_address)
        except (OSError, ssl.SSLError):
            return


class DiscoveryServer(ReusableThreadingTCPServer):
    tls = None

    def server_close(self):
        super().server_close()
        if self.tls is not None:
            self.tls.shutdown()
            self.tls.server_close()
            self.worker.join(timeout=2)
            self.tls = None


def start_mock_server(host: str = "127.0.0.1", port: int = 8765, token: str = "dev-token", *, encrypted_only: bool = False) -> tuple[socketserver.TCPServer, MockGymMonsterState]:
    """Match the helper’s original and encrypted Wi-Fi options."""
    if not token or not 0 <= port < 65535:
        raise ValueError("Use a nonempty pairing code and a port below 65535.")
    mock = MockGymMonsterState(token=token)
    context, pin = lan_transport.server_identity()

    class Discovery(make_mock_handler(mock)):
        def do_POST(self):
            return self.send_error(404) if encrypted_only else super().do_POST()

        def do_PUT(self):
            return self.send_error(404) if encrypted_only else super().do_PUT()

        def log_message(self, format: str, *args: Any) -> None:
            pass

        def do_GET(self) -> None:
            if self.path != lan_transport.BOOTSTRAP:
                return self.send_error(404) if encrypted_only else super().do_GET()
            data = json.dumps(lan_transport.helper_descriptor(mock.token, pin, self.server.server_address[1] + 1)).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

    for attempt in range(12):
        server = DiscoveryServer((host, port), Discovery)
        try:
            server.tls = MockTlsServer((host, server.server_address[1] + 1), make_mock_handler(mock))
        except (OSError, OverflowError):
            server.server_close()
            if port or attempt == 11:
                raise
            continue
        server.tls.context = context
        server.worker = threading.Thread(target=server.tls.serve_forever, daemon=True)
        server.worker.start()
        return server, mock
    raise RuntimeError("No consecutive simulation ports available.")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Open GM Direct Wi-Fi ADB Bridge & Mock Server")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("discover", help="Discover Android Wireless Debugging targets via adb mdns")

    p_pair = sub.add_parser("pair", help="Pair with a Gym Monster 1 or 2/2S over Wireless Debugging")
    p_pair.add_argument("--host", required=True)
    p_pair.add_argument("--pair-port", required=True, type=int)
    p_pair.add_argument("--code", required=True)
    p_pair.add_argument("--connect-port", type=int)
    p_pair.add_argument("--model", choices=["gm1", "gm2"], default="gm1", type=lambda m: "gm2" if m == "gm2s" else m, help="gm2 covers the 2 and the 2S")
    p_pair.add_argument("--fw", default="3.16")

    p_inst = sub.add_parser("install-helper", help="Install Helper APK and provision pairing token")
    p_inst.add_argument("--host", required=True)
    p_inst.add_argument("--connect-port", required=True, type=int)
    p_inst.add_argument("--apk", required=True)
    p_inst.add_argument("--token", default="")

    p_panel = sub.add_parser("open-quick-panel", help="Expand Android quick settings on paired Gym Monster")
    p_panel.add_argument("--serial", required=True)

    p_mock = sub.add_parser("mock-server", help="Run local mock Gym Monster Helper server")
    p_mock.add_argument("--host", default="127.0.0.1")
    p_mock.add_argument("--port", type=int, default=8765)
    p_mock.add_argument("--token", default="dev-token", help="For loopback testing. Prefer --token-stdin.")
    p_mock.add_argument("--encrypted-only", action="store_true", help="Refuse original Wi-Fi control")
    p_mock.add_argument("--token-stdin", action="store_true", help="Read one pairing code line privately from stdin")

    args = ap.parse_args(argv)
    if args.cmd == "discover":
        res = run_adb(["mdns", "services"], check=False)
        print(res.stdout or res.stderr)
        return res.returncode

    if args.cmd == "pair":
        pair_res = run_adb(["pair", f"{args.host}:{args.pair_port}", args.code], check=False)
        print(pair_res.stdout or pair_res.stderr)
        if args.connect_port:
            conn_res = run_adb(["connect", f"{args.host}:{args.connect_port}"], check=False)
            print(conn_res.stdout or conn_res.stderr)
        print(f"Configured model={args.model} firmware={args.fw} (tip: on GM1 ensure USB debugging is enabled first).")
        return pair_res.returncode

    if args.cmd == "install-helper":
        serial = f"{args.host}:{args.connect_port}"
        apk_path = Path(args.apk).resolve()
        if not apk_path.is_file():
            print(f"APK not found: {apk_path}", file=sys.stderr)
            return 1
        token = args.token or secrets.token_urlsafe(24)
        print(run_adb(["-s", serial, "install", "-r", str(apk_path)]).stdout)
        run_adb(["-s", serial, "shell", "appops", "set", HELPER_PACKAGE, "SYSTEM_ALERT_WINDOW", "allow"], check=False)
        run_adb(
            ["-s", serial, "shell", "am", "start", "-n", HELPER_MAIN_ACTIVITY, "--es", "pairing_token", token],
            check=False,
        )
        print(f"Helper installed on {serial}. Pairing token: {token}")
        print("Finish enabling Accessibility & Screen/Audio Capture directly on the Gym Monster screen.")
        return 0

    if args.cmd == "open-quick-panel":
        res = run_adb(["-s", args.serial, "shell", "cmd", "statusbar", "expand-settings"], check=False)
        print(res.stdout or res.stderr)
        return res.returncode

    if args.cmd == "mock-server":
        token = sys.stdin.readline(257).strip() if args.token_stdin else args.token
        if not token or (args.host not in {"127.0.0.1", "localhost"} and (not args.token_stdin or len(token) < 24)):
            ap.error("For a network simulation use --token-stdin with a fresh random pairing code.")
        server, _ = start_mock_server(args.host, args.port, token, encrypted_only=args.encrypted_only)
        mode = "discovery only" if args.encrypted_only else "original HTTP and discovery"
        print(f"Simulated Open GM Helper {mode} on port {server.server_address[1]}, encrypted control on the next port.", flush=True)
        with server:
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
        return 0

    return 1


if __name__ == "__main__":
    raise SystemExit(main())
