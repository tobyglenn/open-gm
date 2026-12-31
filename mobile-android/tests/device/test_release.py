#!/usr/bin/env python3
"""Exercise Open GM Voice against a loopback-only fake manager and helper in a disposable Android emulator.

Example after installing the APK on a fresh emulator:
    python3 mobile-android/tests/device/test_release.py --disposable-emulator emulator-5582 --adb "$SDK/platform-tools/adb"

Add --features-only for the Wi-Fi mode switches and workout builder, or --builder-only just for workout planning.
Only the named emulator is used. Its Open GM app data is cleared. The default run requires no microphone
or Health Connect permission. Use --voice-only on a disposable English Android 14+ emulator with the host
microphone disabled and offline speech recognition installed. This grants and revokes test permissions.
"""
import argparse
from datetime import date
import base64
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import re
import subprocess
import sys
from threading import Thread
import time
from urllib.parse import quote
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
import lan_transport  # noqa: E402

PACKAGE = "com.opengm.voice"
ACTIVITY = PACKAGE + "/.MainActivity"


class SampleManager(BaseHTTPRequestHandler):
    """Synthetic state and records. No outside requests and no stored credentials."""

    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True

    def log_message(self, *_):
        pass

    def respond(self, data, status=200):
        raw = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def dispatch(self):
        app = self.server
        path = self.path
        app.requests.append((self.command, path))
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        if path.startswith("/api/"):
            if self.headers.get("Authorization") != "Bearer sample-manager":
                return self.respond({"error": "unauthorized"}, 401)
        elif self.headers.get("X-GM-Token") != "sample-helper":
            return self.respond({"error": "unauthorized"}, 401)
        if path == "/state":
            return self.respond(app.machine)
        if path in ("/mirror.mjpeg", "/audio.pcm"):
            return self.respond({"error": "stream unavailable"}, 503)
        if path == "/api/v1/workout-builder/status":
            return self.respond({"enabled": app.subscribed, "provider": app.provider, "unit": "lbs",
                                 "reason": "" if app.subscribed else "Connect a subscription on your Mac."})
        if path == "/api/v1/workout-builder/draft" and self.command == "POST":
            app.requests_for_drafts.append(body)
            if not app.subscribed or body.get("provider") != app.provider or body.get("consent") is not True:
                return self.respond({"error": "Subscription changed. Review the new provider."}, 409)
            return self.respond({"draft_id": "fixture01", "name": "Sample workout", "unit": "lbs",
                                 "summary": "Custom weights at half load", "warnings": ["Check your weights"],
                                 "exercises": [{"name": "Cable row", "preset_id": -1, "sets": [
                                     {"reps": 8, "weight": 17.5, "unit": "reps", "rest": 30},
                                     {"reps": 45, "weight": 10, "unit": "sec", "rest": 20}]}]})
        if path == "/api/v1/workout-builder/save" and self.command == "POST":
            app.saved_drafts.append(body)
            if app.stale:
                return self.respond({"error": "Draft expired."}, 409)
            return self.respond({"saved": True, "name": "Sample workout", "code": "fixture-code"})
        if path == "/command":
            action = body["action"]
            app.commands.append(action)
            if action == "turn_on":
                app.machine["weight_on"] = True
            elif action == "turn_off":
                app.machine["weight_on"] = False
            elif action == "add_weight":
                app.machine["weight_value"] += body["params"]["delta"]
            return self.respond({"ok": True, "confirmed": app.confirm, "state": app.machine, "reason": "done"})
        if path == "/api/v1/helper/payload":
            return self.respond({"notes": {}, "exercises": {}})
        if path in ("/notes", "/exercise-context"):
            return self.respond({"ok": True})
        if path == "/api/v1/dashboard":
            return self.respond({"unit": "kg", "today": {"volume": 777, "sessions": 2}, "stats": {"streak_days": 9}})
        if path == "/api/v1/workouts":
            return self.respond({"workouts": [{"name": "Warrior 2", "code": "warrior-2"}]})
        if path == "/api/v1/workouts/warrior-2":
            return self.respond({"name": "Warrior 2", "exercises": [{"name": f"Move {i // 2 + 1}"} for i in range(34)]})
        if path.startswith("/api/v1/calendar?month="):
            month = path.split("=", 1)[1]
            return self.respond({"month": month, "unit": "kg", "days": {month + "-15": {
                "planned": [{"title": "Sample mobility", "status": "planned", "code": "mobility"}],
                "done": [{"title": "Sample strength", "source": "speediance", "id": "manual123", "volume": 777}]
            }}})
        if path == "/api/v1/workouts/mobility":
            return self.respond({"name": "Sample mobility", "exercises": [{"name": "Sample stretch"}]})
        if path == "/api/v1/history/sessions/manual123":
            return self.respond({"title": "Sample strength", "date": date.today().isoformat(), "unit": "kg", "minutes": 23,
                                 "exercises": [{"name": "Sample cable row", "sets": [{"reps": 8, "weight": 21, "side": "R"},
                                                 {"seconds": 45, "weight": 9.5}]}]})
        if path == "/api/v1/coach":
            return self.respond({"claude": {"on": True, "available": True, "requires_consent": app.consent}})
        if path == "/api/v1/coach/chat":
            if self.command == "GET":
                return self.respond({"messages": [{"role": "assistant", "content": "Sample saved conversation"}]})
            app.coach_flags.append(body.get("use_claude", False))
            return self.respond({"reply": {"reply": "Sample manager received the message."}})
        if path == "/api/v1/health/summary":
            return self.respond({"readiness": {"score": 64, "label": "Sample readiness"}, "metrics": {}})
        return self.respond({"error": "unexpected route"}, 404)

    do_GET = do_POST = do_PUT = dispatch


class Discovery(SampleManager):
    """Reject authenticated plaintext except when explicitly simulating the original local helper."""

    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != "/opengm-tls":
            return self.original()
        if any(self.headers.get(k) for k in
                ("Authorization", "Cookie", "X-GM-Token", "Proxy-Authorization")):
            self.server.unsafe = True
            self.send_error(403)
            return
        self.server.hits += 1
        if self.server.legacy:
            self.send_error(404)
            return
        descriptor = lan_transport.helper_descriptor("sample-helper", self.server.pin, self.server.target_port + 1)
        if self.server.invalid:
            descriptor["proof"] = "0" * 64
        raw = json.dumps(descriptor).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def original(self):
        if not self.server.original_enabled or self.path.startswith("/api/") or self.headers.get("Authorization"):
            self.server.unsafe = True
            self.send_error(403)
            return
        return self.dispatch()

    do_POST = do_PUT = original


def loopback_services():
    context, pin = lan_transport.server_identity()
    for _ in range(30):
        public = ThreadingHTTPServer(("127.0.0.1", 0), Discovery)
        try:
            server = ThreadingHTTPServer(("127.0.0.1", public.server_port + 1), SampleManager)
        except (OSError, OverflowError):
            public.server_close()
            continue
        server.socket = context.wrap_socket(server.socket, server_side=True)
        public.pin = pin
        public.hits = 0
        public.unsafe = False
        public.invalid = False
        public.target_port = public.server_port
        public.legacy = False
        public.original_enabled = False
        return public, server
    raise SystemExit("Two adjacent loopback ports were unavailable.")


def run(args):
    serial = args.disposable_emulator
    if not re.fullmatch(r"emulator-\d+", serial):
        raise SystemExit("Use a disposable emulator, not a physical device.")

    def adb(*parts):
        return subprocess.check_output([args.adb, "-s", serial, *parts], text=True, timeout=35).strip()

    def shell(*parts):
        return adb("shell", *parts)

    if shell("getprop", "ro.kernel.qemu") != "1" and shell("getprop", "ro.boot.qemu") != "1":
        raise SystemExit("This test requires a disposable Android emulator.")
    print("Android API", shell("getprop", "ro.build.version.sdk"), flush=True)
    public, server = loopback_services()
    server.coach_flags = []
    server.consent = False
    server.commands = []
    server.requests = []
    server.machine = {"weight_on": False, "controller_ready": True, "weight_value": 35, "unit": "lbs",
                      "mode": "free_lift", "page": "lift", "exercise_name": "Sample exercise"}
    server.confirm = True
    server.provider = "ChatGPT"
    server.subscribed = False
    server.stale = False
    server.requests_for_drafts = []
    server.saved_drafts = []
    public.machine = server.machine
    public.commands = []
    public.requests = []
    public.confirm = True
    if args.features_only:
        public.target_port = 8765
    port = public.target_port
    forwarded = []
    for listener in (server, public):
        Thread(target=listener.serve_forever, daemon=True).start()

    def launch():
        shell("am", "start", "-W", "-n", ACTIVITY)

    def screen(recover_play_services=True):
        time.sleep(0.3)
        result = adb("exec-out", "uiautomator", "dump", "/dev/tty")
        root = ET.fromstring(result[result.index("<?xml"):result.index("</hierarchy>") + len("</hierarchy>")])
        labels = [(node.get("text", ""), list(map(int, re.findall(r"\d+", node.get("bounds", "")))))
                  for node in root.iter("node") if node.get("text")]
        # Some cold Play Store images interrupt an otherwise offline test with a
        # Play services crash dialog. Never dismiss a crash in the app under test.
        if recover_play_services and any(t == "Google Play services keeps stopping" for t, _ in labels):
            if "Application Error: com.google.android.gms" in shell("dumpsys", "window"):
                for text, (x1, y1, x2, y2) in labels:
                    if text == "Close app":
                        print("INFO dismissed emulator Google Play services error", flush=True)
                        shell("input", "tap", str((x1+x2)//2), str((y1+y2)//2))
                        return screen(False)
        return labels

    def find(text, exact=False, attempts=3):
        for _ in range(attempts):
            visible = screen()
            for actual, bounds in visible:
                if actual.casefold() == text.casefold() or (not exact and text.casefold() in actual.casefold()):
                    return bounds
        if args.features_only:
            print("Visible fixture labels:", [s[:60] for s, _ in visible], flush=True)
        raise AssertionError(f"Expected the screen to contain {text!r}")

    def tap(text, exact=True):
        x1, y1, x2, y2 = find(text, exact=exact)
        shell("input", "tap", str((x1+x2)//2), str((y1+y2)//2))

    def link(uri):
        shell("am", "start", "-W", "-n", ACTIVITY, "-a", "android.intent.action.VIEW", "-d", uri)

    def check(condition, name):
        if not condition:
            raise AssertionError(name)
        print("PASS", name, flush=True)

    def features(pairing, handoff):
        size = shell("wm", "size")
        w, h = map(int, re.findall(r"(\d+)x(\d+)", size)[-1])

        def swipe(up=True):
            start, end = (0.78, 0.15) if up else (0.18, 0.83)
            shell("input", "swipe", str(w//2), str(int(h*start)), str(w//2), str(int(h*end)), "310")

        def switch_mode(pill):
            tap(pill, exact=False)
            tap("Connection settings")
            check(find("network you trust"), "trusted network warning shown before changing mode")
            tap("Encrypted Wi-Fi")

        def restart():
            shell("am", "force-stop", PACKAGE)
            time.sleep(0.3)
            launch()

        def type_prompt(text):
            tap("Use my last workout", exact=False)
            shell("input", "text", text)
            # A hardware keyboard may leave the software keyboard closed.
            if "mInputShown=true" in shell("dumpsys", "input_method"):
                shell("input", "keyevent", "KEYCODE_BACK")

        def routes(api, label, personal=True):
            find("Sample exercise")
            tap("Turn on")
            tap("Turn off")
            find("Turn on", exact=True)
            check(api.commands == ["turn_on", "turn_off"], label + " sends each action exactly once")
            paths = [path for _, path in api.requests]
            check("/state" in paths and all((path in paths) == personal for path in ["/notes", "/exercise-context"]),
                  label + (" reads state and sends both helper notes endpoints" if personal else " reads state and never carries notes"))
            swipe()
            tap("Mirror")
            find("Start Mirror & Audio")
            shell("input", "keyevent", "KEYCODE_BACK")
            tap("Audio to headphones")
            tap("Audio on")
            check(("GET", "/mirror.mjpeg") in api.requests and ("GET", "/audio.pcm") in api.requests,
                  label + " requests authenticated mirror and audio routes")
            swipe(False)

        if not args.builder_only:
            public.original_enabled = True
            public.legacy = True
            original = dict(pairing)
            del original["helper_encrypted"], original["helper_port"]
            check('data="paired"' in handoff(original) and find("Update Open GM Helper") and not public.requests,
                  "the default is encrypted and sends an older helper nothing over HTTP")
            tap("Connection settings")
            tap("Encrypted Wi-Fi")
            find("Original Wi-Fi")
            routes(public, "Original Wi-Fi", personal=False)
            check(not any(not path.startswith("/api/") for _, path in server.requests),
                  "legacy helper needs no second service and manager data remains HTTPS")
            switch_mode("Original Wi-Fi")
            check(find("Update Open GM Helper"), "encrypted selection refuses an original-only helper")
            clear = len(public.requests)
            public.original_enabled = False
            public.legacy = False
            public.invalid = True
            restart()
            check(find("Update Open GM Helper") and len(public.requests) == clear and not public.unsafe,
                  "encrypted choice survives restart and a bad certificate proof never downgrades")
            public.invalid = False
            check(find("Encrypted Wi-Fi") and not public.unsafe, "valid descriptor enables only pinned HTTPS")
            routes(server, "Encrypted Wi-Fi")
            check(not public.unsafe and len(public.requests) == clear, "no helper credentials or media sent over HTTP in encrypted mode")
            public.original_enabled = True
            switch_mode("Encrypted Wi-Fi")
            check(find("Original Wi-Fi"), "switching back selects the original route")
            discovery_count = public.hits
            restart()
            check(find("Original Wi-Fi") and find("Sample exercise") and public.hits == discovery_count,
                  "explicit original mode survives relaunch")
            check(not public.unsafe, "no manager credentials on original Wi-Fi")
        check('data="paired"' in handoff(pairing) and find("Encrypted Wi-Fi"), "explicit encrypted Mac handoff")
        public.original_enabled = False
        commands = list(server.commands), list(public.commands)
        tap("Coach")
        tap("Build by voice")
        check(find("Connect a subscription") and all(t != "Speak request" for t, _ in screen()),
              "disconnected subscription cannot open dictation")
        server.subscribed = True
        tap("Check again")
        check(find("Connected to ChatGPT") and not server.requests_for_drafts, "named provider shown before any draft")
        if any(t == "Speak request" for t, _ in screen()):
            tap("Speak request")
            for text, bounds in screen():
                if text.replace("’", "'").casefold() == "don't allow":
                    x1, y1, x2, y2 = bounds
                    shell("input", "tap", str((x1+x2)//2), str((y1+y2)//2))
                    break
            check(find("Allow microphone access") and not server.requests_for_drafts, "microphone denial keeps request local")
            tap("Close")
        type_prompt("Use%smy%slast%sworkout%scustom%sweights%sat%s50%")
        tap("Review request")
        check(find("Share with ChatGPT") and find("subscription usage") and not server.requests_for_drafts,
              "provider, personal information and subscription usage disclosed before sharing")
        tap("Cancel")
        check(not server.requests_for_drafts, "cancel sends nothing")
        tap("Review request")
        server.provider = "Claude"
        tap("Share request")
        check(find("Subscription changed") and not server.saved_drafts and len(server.requests_for_drafts) == 1,
              "provider change blocks draft until reviewed again")
        tap("Edit request")
        find("Connected to Claude")
        tap("Review request")
        find("Share with Claude")
        tap("Share request")
        check(find("Review workout") and find("17.5 lbs") and find("45 sec") and find("20 s rest") and find("Check your weights"),
              "preview includes warnings, custom weights, repetitions, duration and rest")
        expected = {"prompt": "Use my last workout custom weights at 50%", "consent": True, "provider": "Claude"}
        check(server.requests_for_drafts[-1] == expected and not server.saved_drafts,
              "only reviewed prompt, provider and consent reach draft API and no save yet")
        server.stale = True
        tap("Save to Speediance")
        check(find("Draft expired") and server.saved_drafts == [{"draft_id": "fixture01"}],
              "stale draft fails with no automatic retry")
        tap("Close")
        server.stale = False
        server.provider = "Google Antigravity"
        tap("Build by voice")
        find("Connected to Google Antigravity")
        type_prompt("turn%son")
        tap("Review request")
        find("Share with Google Antigravity")
        tap("Share request")
        find("Review workout")
        tap("Save to Speediance")
        check(find("Saved to Speediance") and find("fixture-code") and
              server.saved_drafts == [{"draft_id": "fixture01"}] * 2, "separate review action saves only the draft id")
        check(commands == (server.commands, public.commands) and not public.unsafe and
              "HotMicService" not in shell("dumpsys", "activity", "services", PACKAGE),
              "planning requests never activate the machine or start hands-free capture")
        tap("Close")
        tap("Remote")
        swipe()
        tap("Demo Mode")
        find("No commands reach your machine")
        before = sum(path.endswith("/workout-builder/status") for _, path in server.requests)
        tap("Coach")
        check(all(t != "Build by voice" for t, _ in screen()) and
              sum(path.endswith("/workout-builder/status") for _, path in server.requests) == before,
              "demo planning stays offline and the connected builder is unavailable")

    def voice_lifecycle():
        if int(shell("getprop", "ro.build.version.sdk")) < 34:
            raise SystemExit("The voice lifecycle fixture requires Android 14+.")

        def start():
            tap("Try Demo Mode")
            tap("Start hands-free listening")
            find("Hands-free listening")

        def fresh():
            check(shell("pm", "clear", PACKAGE) == "Success", "reset voice permissions")
            launch()
            start()
            tap("Continue")

        def service():
            return shell("dumpsys", "activity", "services", PACKAGE)

        def deny():
            for text, bounds in screen():
                if text.replace("’", "'").casefold() == "don't allow":
                    x1, y1, x2, y2 = bounds
                    shell("input", "tap", str((x1+x2)//2), str((y1+y2)//2))
                    return
            raise AssertionError("Missing Android permission denial button")

        start()
        tap("Cancel")
        check(find("Start hands-free listening") and "HotMicService" not in service(),
              "cancel consent leaves the microphone off")
        fresh()
        deny()
        tap("Allow")
        check(find("Allow microphone access") and "HotMicService" not in service(),
              "microphone denial leaves voice off")
        fresh()
        tap("While using the app")
        deny()
        check(find("Enable voice control notifications") and "HotMicService" not in service(),
              "notification denial leaves voice off")
        fresh()
        tap("While using the app")
        tap("Allow")
        find("Listening. Tap to stop")
        shell("input", "keyevent", "KEYCODE_HOME")
        time.sleep(1)
        info = service()
        check("isForeground=true" in info and "types=00000080" in info,
              "user-started microphone runs in the foreground while the app is backgrounded")
        launch()
        tap("Demo · Exit")
        check(find("Try Demo Mode") and "HotMicService" not in service(),
              "leaving Demo Mode stops the microphone")
        tap("Try Demo Mode")
        tap("Voice Guard")
        tap("Record my voice")
        find("Say (1 of")
        tap("Done")
        check(find("Start hands-free listening") and "HotMicService" not in service(),
              "canceling Voice Guard enrollment ends capture")
        tap("Voice Guard")
        check(find("Record my voice"), "canceled enrollment did not save a voiceprint")

    try:
        if not args.voice_only:
            for endpoint, listener in ((port, public), (port + 1, server)):
                adb("reverse", "--no-rebind", f"tcp:{endpoint}", f"tcp:{listener.server_port}")
                forwarded.append(endpoint)
        if args.apk:
            adb("install", "--no-incremental", "-r", str(args.apk))
        check(shell("pm", "clear", PACKAGE) == "Success", "fresh install data")
        shell("input", "keyevent", "KEYCODE_WAKEUP")
        shell("wm", "dismiss-keyguard")
        launch()
        check(find("Try Demo Mode"), "one-tap demo visible before pairing")
        if args.voice_only:
            voice_lifecycle()
            return
        # All hand-offs are synthetic and stay inside the emulator and loopback fixture.
        def handoff(record):
            payload = base64.urlsafe_b64encode(json.dumps(record).encode()).decode()
            return shell("am", "broadcast", "-n", PACKAGE + "/.PairingReceiver", "--es", "pairing", payload)

        manager = {"host": "127.0.0.1", "manager_token": "sample-manager", "manager_pin": public.pin,
                   "manager_port": port + 1}
        check('data="not paired"' in handoff(dict(manager, manager_url=f"http://127.0.0.1:{port}"))
              and not server.requests and not public.hits, "legacy plaintext manager pairing rejected before networking")
        check('data="paired"' in handoff(dict(manager, manager_pin="0"*64)), "manager-only hand-off accepted")
        tap("Dashboard")
        check(find("Could not verify Open Manager") and not server.requests, "incorrect certificate never receives a bearer token")
        tap("Remote")
        pairing = dict(manager, helper_host="127.0.0.1", helper_port=port, helper_token="sample-helper", helper_encrypted=True)
        if args.features_only:
            features(pairing, handoff)
            return
        public.invalid = True
        check('data="paired"' in handoff(pairing) and find("Update Open GM Helper") and not server.requests,
              "invalid helper proof blocks the authenticated request")
        public.invalid = False
        reply = handoff(pairing)
        check('data="paired"' in reply and find("Sample exercise"), "Mac hand-off to loopback helper")
        shell("am", "force-stop", PACKAGE)
        launch()
        check(find("Sample exercise"), "saved pairing survives process restart")

        link("opengm://action/turn_on")
        check(find("Review shortcut") and not server.commands, "external link cannot activate without confirmation")
        tap("Cancel")
        check(find("Weight off") and not server.commands, "cancel has no side effects")
        link("opengm://action/listen")
        tap("Cancel")
        check("HotMicService" not in shell("dumpsys", "activity", "services", PACKAGE), "external link cannot start the microphone")
        server.machine["weight_on"] = None
        link("opengm://action/turn_on")
        tap("Run command")
        check(find("Check that the weight is off") and not server.commands, "missing resistance reading blocks activation")
        server.machine["weight_on"] = False
        server.confirm = False
        link("opengm://say?command=" + quote("add five pounds and then turn on"))
        tap("Run command")
        check(find("before the next command") and server.commands == ["add_weight"], "unconfirmed adjustment ends chain")
        server.confirm = True
        tap("Turn on")
        check(find("Weight on") and server.commands[-1] == "turn_on", "confirmed action reaches only the fake machine")
        tap("Turn off")
        check(find("Weight off") and server.commands[-1] == "turn_off", "off reaches the fake machine")
        tap("Dashboard")
        check(find("777 kg"), "manager dashboard uses API units")
        tap("My workouts")
        tap("Warrior 2")
        check(find("34 exercises") and find("1. Move 1") and find("2. Move 1"), "saved workout preserves repeats")
        w, h = map(int, re.findall(r"(\d+)x(\d+)", shell("wm", "size"))[-1])
        for _ in range(8):
            if any(label == "34. Move 17" for label, _ in screen()):
                break
            shell("input", "swipe", str(w // 2), str(int(h * 0.68)), str(w // 2), str(int(h * 0.28)), "310")
        check(find("34. Move 17") and ("GET", "/api/v1/workouts/warrior-2") in server.requests, "last exercise reachable")
        tap("Back to workouts")
        tap("Done")
        tap("Training calendar")
        check(find("Sample mobility") and find("Sample strength"), "read-only agenda shows planned and completed workouts")
        tap("Next")
        tap("Previous")
        tap("Sample mobility", exact=False)
        check(find("Sample stretch"), "planned workout opens saved exercises")
        tap("Back to calendar")
        tap("View session")
        check(find("Sample cable row") and find("8 reps") and find("45 s"), "session shows sides, reps and timed sets")
        tap("Back to calendar")
        tap("Done")
        tap("Coach")
        check(find("Sample saved conversation"), "manager coach history")
        check(find("Update Open Manager") and not server.coach_flags, "old manager cannot share local messages")
        server.consent = True
        tap("Dashboard")
        tap("Coach")
        find("Send with Claude…")
        tap("Ask Coach…")
        shell("input", "text", "sample")
        shell("input", "keyevent", "KEYCODE_BACK")
        tap("Send message")
        check(find("Sample manager received") and server.coach_flags == [False], "default coach message stays local")
        tap("Ask Coach…")
        shell("input", "text", "example")
        shell("input", "keyevent", "KEYCODE_BACK")
        tap("Send with Claude…")
        check(find("recent Coach conversation") and server.coach_flags == [False], "external coach context disclosed before sending")
        tap("Cancel")
        check(server.coach_flags == [False], "cancel leaves message local")
        tap("Send with Claude…")
        tap("Send to Claude")
        check(find("Ask Coach…") and server.coach_flags == [False, True], "one-message consent reaches only simulated manager")
        tap("Health")
        check(find("Sample readiness"), "manager health summary")
        if int(shell("getprop", "ro.build.version.sdk")) >= 34:
            tap("Sync from Health Connect")
            check(find("Send to Open Manager?") and find("https://127.0.0.1"), "confirm secure destination before Health Connect")
            tap("Cancel")
            controller = shell("cmd", "package", "resolve-activity", "--brief", "-a",
                               "android.health.connect.action.HEALTH_HOME_SETTINGS").splitlines()[-1]
            if "/" in controller:
                tap("Manage access")
                package = controller.split("/")[0]
                for _ in range(8):
                    activities = [s for s in shell("dumpsys", "activity", "top").splitlines()
                                  if s.strip().startswith("ACTIVITY ")]
                    if activities and package in activities[-1]:
                        break
                    time.sleep(0.25)
                check(activities and package in activities[-1], "Manage access opens the Health Connect controller")
                for _ in range(3):
                    shell("input", "keyevent", "KEYCODE_BACK")
                    time.sleep(0.4)
                    if PACKAGE in shell("dumpsys", "window").split("mCurrentFocus=")[-1][:160]:
                        break
                find("Sample readiness")
        check(not any(path.endswith("/health/import") for _, path in server.requests), "no unsolicited health import")
        tap("Remote")
        size = shell("wm", "size")
        w, h = map(int, re.findall(r"(\d+)x(\d+)", size)[-1])
        shell("input", "swipe", str(w//2), str(int(h*.79)), str(w//2), str(int(h*.15)), "320")
        tap("Demo Mode")
        find("No commands reach your machine")
        before = list(server.requests)
        discoveries = public.hits
        tap("+5")
        check(find("30", exact=True), "local demo weight replaces the live reading")
        tap("Dashboard")
        check(find("2,400 lbs"), "synthetic dashboard only")
        tap("My workouts")
        tap("Upper body")
        check(find("2 exercises") and find("Cable row"), "local saved workout details")
        tap("Back to workouts")
        tap("Done")
        tap("Training calendar")
        check(find("Upper body"), "synthetic calendar")
        tap("Done")
        tap("Coach")
        tap("I slept poorly last night.")
        check(find("sample week"), "synthetic coach reply")
        tap("Health")
        check(find("82 · Good") and not any("Sync from Health Connect" in item for item, _ in screen()), "sample health only")
        check(server.requests == before and public.hits == discoveries, "demo has zero requests to paired manager and helper")
        tap("Demo · Exit")
        tap("Leave demo")
        check(find("Sample exercise"), "explicit return to live pairing")
        tap("Wi-Fi", exact=False)
        tap("Connection settings")
        tap("Forget pairing")
        tap("Forget pairing")
        check(find("Try Demo Mode"), "local pairing removed")
        shell("am", "force-stop", PACKAGE)
        launch()
        check(find("Try Demo Mode"), "pairing stays forgotten after restart")
        check(public.hits > 0 and not public.unsafe, "HTTP carries only anonymous discovery, all app data uses pinned HTTPS")
    finally:
        cleanup_steps = [("shell", "am", "force-stop", PACKAGE), ("shell", "pm", "clear", PACKAGE)]
        cleanup_steps.extend(("reverse", "--remove", f"tcp:{endpoint}") for endpoint in forwarded)
        for cleanup in cleanup_steps:
            try:
                adb(*cleanup)
            except subprocess.SubprocessError:
                print("WARNING: emulator cleanup incomplete for", cleanup[0])
        for listener in (server, public):
            listener.shutdown()
            listener.server_close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--disposable-emulator", required=True, help="The emulator's Open GM data is cleared.")
    parser.add_argument("--adb", default="adb")
    parser.add_argument("--apk", type=Path, help="Optionally install this APK before the test.")
    suite = parser.add_mutually_exclusive_group()
    suite.add_argument("--voice-only", action="store_true",
                        help="Only test voice permissions and lifecycle. Disable host microphone input on the emulator.")
    suite.add_argument("--features-only", action="store_true",
                        help="Test Original and Encrypted Wi-Fi plus the workout builder against local fixtures.")
    suite.add_argument("--builder-only", action="store_true", help="Only run workout builder checks.")
    options = parser.parse_args()
    options.features_only |= options.builder_only
    run(options)
