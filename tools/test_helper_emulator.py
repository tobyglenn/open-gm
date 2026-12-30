#!/usr/bin/env python3
"""End-to-end check of the helper APK on an Android emulator, against tools/fake-gym-monster.

    python3 tools/test_helper_emulator.py --serial emulator-5580

Refuses anything that is not an emulator, so it never touches a phone or a real Gym Monster.
"""
import argparse
import atexit
import contextlib
import http.client
import array
import json
import math
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from lan_transport import PinnedConnection, verify_helper

ap = argparse.ArgumentParser()
ap.add_argument("--serial", required=True)
ap.add_argument("--adb", default=None)
ap.add_argument("--shots", type=Path)
args = ap.parse_args()
if not args.adb:
    sys.path.insert(0, str(ROOT / "bridge"))
    from gm_wifi_bridge import find_adb
    args.adb = find_adb()
if not args.serial.startswith("emulator-"):
    sys.exit("Only emulators are allowed.")
TOKEN, PORT = "emulator-test-token", 18791
pin = ""
failures = 0


def adb(*a: str, binary: bool = False):
    r = subprocess.run([args.adb, "-s", args.serial, *a], capture_output=True, timeout=60)
    return r.stdout if binary else r.stdout.decode(errors="replace") + r.stderr.decode(errors="replace")


def discover(path="/opengm-tls"):
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=3)
    try:
        c.request("GET", path)
        r = c.getresponse()
        return r.status, json.loads(r.read())
    finally:
        c.close()


def secure():
    return PinnedConnection("127.0.0.1", PORT + 1, pin, 40)


warm = None

def call(method: str, path: str, body=None, token: str = TOKEN):
    global warm
    if warm is None:
        warm = secure()
        atexit.register(warm.close)
    warm.request(method, path, None if body is None else json.dumps(body).encode(),
                 {"X-GM-Token": token, "Content-Type": "application/json"})
    r = warm.getresponse()
    return r.status, json.loads(r.read())


@contextlib.contextmanager
def stream(path):
    c = secure()
    try:
        c.request("GET", path, headers={"X-GM-Token": TOKEN})
        with c.getresponse() as r:
            assert r.status == 200
            yield r
    finally:
        c.close()


def cmd(action: str, **params):
    return call("POST", "/command", {"action": action, "params": params})[1]


def check(ok, what, got=""):
    global failures
    failures += not ok
    print(("ok   " if ok else "FAIL ") + what + ("" if ok else f"  -> {got}"))


def show(screen: str):
    adb("shell", "am", "start", "-n", "com.speediance.fake/.FakeActivity", "--es", "screen", screen)
    time.sleep(1.5)


def shot(name: str):
    if args.shots:
        args.shots.mkdir(parents=True, exist_ok=True)
        (args.shots / f"{name}.png").write_bytes(adb("exec-out", "screencap", "-p", binary=True))


if adb("shell", "getprop", "ro.kernel.qemu").strip() != "1":
    sys.exit("Expected a virtual test device.")
print(adb("install", "--no-streaming", "-r", "-g", str(ROOT / "helper-android/build/open-gm-helper-debug.apk")).strip())
print(adb("install", "--no-streaming", "-r", str(ROOT / "tools/fake-gym-monster/build/fake-gym-monster.apk")).strip())
adb("shell", "appops", "set", "com.opengm.helper", "PROJECT_MEDIA", "allow")
adb("shell", "settings", "put", "secure", "enabled_accessibility_services", "com.opengm.helper/com.opengm.helper.SpeedianceAccessibilityService")
adb("shell", "settings", "put", "secure", "accessibility_enabled", "1")
adb("shell", "settings", "put", "global", "hide_error_dialogs", "1")  # the emulator's own Google services crash now and then
adb("shell", "am", "broadcast", "-a", "android.intent.action.CLOSE_SYSTEM_DIALOGS")
for local, remote in ((PORT, 8765), (PORT + 1, 8766)):
    if adb("forward", "--no-rebind", f"tcp:{local}", f"tcp:{remote}").strip() not in {"", str(local)}:
        sys.exit(f"Could not reserve port {local}.")
    atexit.register(adb, "forward", "--remove", f"tcp:{local}")
adb("shell", "am", "start", "-n", "com.opengm.helper/.SetupActivity", "--es", "pairing_token", TOKEN)
time.sleep(3)
shot("setup")
for i in range(15):
    try:
        status, descriptor = discover()
        pin, remote = verify_helper(descriptor, 8765, TOKEN)
        break
    except (OSError, http.client.HTTPException, ValueError, RuntimeError):
        if i == 14:
            raise
        time.sleep(1)
check(status == 200 and remote == 8766 and TOKEN not in str(descriptor), "signed Wi-Fi discovery without token disclosure")
check(discover("/state")[0] == 401, "original Wi-Fi refuses anonymous state")
with contextlib.closing(http.client.HTTPConnection("127.0.0.1", PORT, timeout=5)) as plain:
    plain.connect()
    original_socket = plain.sock
    for i in range(4):
        plain.request("GET", "/state", headers={"X-GM-Token": TOKEN})
        reply = plain.getresponse()
        reply.read()
        check(plain.sock is original_socket and reply.status == 200, "warm original connection reused")
    import re
    xml = adb("exec-out", "uiautomator", "dump", "/dev/tty")
    bounds = re.search(r'Require encrypted Wi-Fi"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]', xml)
    assert bounds, "Missing encryption switch"
    x, y, right, bottom = map(int, bounds.groups())
    adb("shell", "input", "tap", str((x + right)//2), str((y + bottom)//2))
    time.sleep(.5)
    check(not original_socket.recv(1), "encryption requirement closes existing original socket")
    check(discover("/state")[0] == 404 and discover()[0] == 200, "encrypted only leaves signed discovery available")
    check(call("GET", "/state")[0] == 200, "TLS still works when required")
    adb("shell", "input", "tap", str((x + right)//2), str((y + bottom)//2))
    time.sleep(.5)
    check(discover("/state")[0] == 401, "original mode can be restored")
with contextlib.closing(secure()) as c:
    c.connect()
    connection = c.sock
    for i in range(4):
        c.request("GET", "/state", headers={"X-GM-Token": TOKEN})
        reply = c.getresponse()
        reply.read()
        check(c.sock is connection and reply.status == 200, "warm encrypted connection reused")
s, h = call("GET", "/health", token="")
check(s == 200 and h["capabilities"]["accessibility"], "helper is up with screen control", h)
print("     capabilities:", h["capabilities"])
check(call("GET", "/state", token="nope")[0] == 401, "wrong token refused")
check(call("GET", f"/state?token={TOKEN}", token="")[0] == 401, "token in the URL refused outside streams")
check(cmd("turn_on")["reason"] == "speediance_not_in_front", "no presses while another app is in front")

check(call("POST", "/command", {"type": "tap", "nx": .5, "ny": .5})[1]["reason"] == "speediance_not_in_front", "no mirror tap outside Speediance")
adb("shell", "am", "start", "-n", "com.opengm.helper/.HelperLauncherActivity", "--es", "pairing_token", "ignored-launcher-value")
time.sleep(.5)
check(call("GET", "/state")[0] == 200 and call("GET", "/state", token="ignored-launcher-value")[0] == 401, "public launcher cannot replace a pairing")
show("free_lift")
call("DELETE", "/selectors")
for path, data in [("/command", {"type":"tap", "nx": 1.01, "ny": .5}),
                   ("/selectors/teach", {"action":"turn_on", "nx": -.01, "ny": .4}),
                   ("/auto-extra-weight", {"enabled": True, "target_pct": -5})]:
    check(call("PUT" if path == "/auto-extra-weight" else "POST", path, data)[0] == 400, f"invalid {path} request rejected before touch")
check(not cmd("remove_weight", delta=-10)["ok"] and not cmd("add_weight", delta=5, unit="stones")["ok"], "negative deltas and unknown units refused")

st = call("GET", "/state")[1]
check(st["weight_value"] == 25 and st["unit"] == "lbs" and st["weight_on"] is False and st["exercise_name"] in (None, "Barbell Bench Press"), "live state read from screen", st)
r = call("PUT", "/notes", {"notes": {"101": "Elbows in"}, "names": {"101": "Barbell Bench Press"}, "replace": True})
call("PUT", "/exercise-context", {"exercises": {"Barbell Bench Press": {
    "name": "Barbell Bench Press", "accessories": "Barbell", "cable_position": "Low, wide", "bench_angle": "Flat", "unit": "lbs", "best": "145 lbs x 5",
    "last_sets": ["10 x 95", "8 x 115", "6 x 125"], "weight_trend": [95, 105, 105, 115, 125], "volume_trend": [2100, 2400, 2350, 2700, 2920]}}})
call("PUT", "/overlays", {"stats_bar": True, "exercise_card": True, "progress_panel": True, "custom_note_banner": True})
cmd("pause")
st = call("GET", "/state")[1]
check(st["exercise_name"] == "Barbell Bench Press" and st["active_note"] == "Elbows in" and st["exercise_id"] == 101, "note saved by id pops up for the exercise on screen", st)
r = cmd("turn_on"); check(r["ok"] and r["confirmed"] and r["state"]["weight_on"], "turn on", r)
r = cmd("add_weight", delta=10, unit="lbs"); check(r["ok"] and r["state"]["weight_value"] == 35, "add 10", r)
twice = [call("POST", "/command", {"action": "remove_weight", "params": {"delta": 5}, "command_id": "retry-1"})[1] for _ in range(2)]
check(all(t["ok"] for t in twice) and call("GET", "/state")[1]["weight_value"] == 30, "a retried command runs once", twice)
check(call("POST", "/command", {"action":"turn_off", "command_id":"retry-1"})[0] == 409 and call("GET","/state")[1]["weight_on"], "a different request cannot reuse a command ID")
r = cmd("change_weight", from_weight=30, to_weight=60, unit="lbs"); check(r["ok"] and r["state"]["weight_value"] == 60, "change to 60", r)
r = cmd("set_mode", mode="chain"); check(r["confirmed"] and r["state"]["resistance_mode"] == "chain", "chain mode", r)
r = cmd("set_extra_weight", weight=9, unit="lbs"); check(r["ok"] and r["state"]["extra_weight_value"] == 9, "extra weight", r)
r = cmd("set_dumbbell"); check(r["confirmed"], "dumbbell", r)
r = cmd("set_assistance", level="high"); check(r["confirmed"], "high assistance", r)
for a in ("resume", "skip_step", "more_time_15s", "continue_training", "next_screen", "previous_screen"):
    r = cmd(a); check(r["ok"], a, r)
shot("overlays")
r = cmd("turn_off"); check(r["ok"] and r["confirmed"], "turn off", r)
r = cmd("ring_long_press"); check(not r["ok"] and r["reason"] == "control_not_found", "a control that is not there is reported as a failure", r)
tree = call("GET", "/debug/ui-tree")[1]["nodes"]
box = next(n["bounds"] for n in tree if n["text"] == "Turn On")
r = call("POST", "/command", {"type": "tap", "nx": (box[0] + box[2]) / 2, "ny": (box[1] + box[3]) / 2})[1]
time.sleep(.6)
check(r["ok"] and call("GET", "/state")[1]["weight_on"], "mirror tap lands on the button under it", r)
skip = next(n["bounds"] for n in tree if n["text"] == "Skip")
r = call("POST", "/selectors/teach", {"action": "turn_left", "nx": (skip[0] + skip[2]) / 2, "ny": (skip[1] + skip[3]) / 2})[1]
check(r["ok"] and cmd("turn_left")["ok"], "teach a control by pointing at it", r)

show("rowing")
r = cmd("add_levels", delta=3); check(r["ok"] and r["state"]["rowing_level"] == 6, "add levels", r)
r = cmd("remove_levels", delta=2); check(r["ok"] and r["state"]["rowing_level"] == 4, "remove levels", r)
show("pilates")
for a, b in (("add_band", ["yellow", "yellow", "blue"]), ("remove_band", ["yellow"]), ("set_bands", ["pink", "purple"])):
    r = cmd(a, bands=b); check(r["ok"], a, r)
time.sleep(.5)
check(any(n["text"] == "pink + purple" for n in call("GET", "/debug/ui-tree")[1]["nodes"]), "bands on screen are pink + purple")
r = cmd("remove_all_bands"); check(r["ok"], "remove all bands", r)

def rest():
    return call("GET", "/state")[1]["auto_skip_rest"]


def words():
    return [n["text"] for n in call("GET", "/debug/ui-tree")[1]["nodes"]]


# Auto Skip Rest works by itself: from here on nothing is asked of the helper until the page is checked.
check(call("GET", "/health")[1]["capabilities"]["auto_skip_rest"] and rest()["enabled"] is False, "Auto Skip Rest is off until it is chosen")
show("rest")
time.sleep(3)
check("End Rest" in words(), "a rest is left alone while it is off")
check(call("PUT", "/auto-skip-rest", {"enabled": "yes"})[0] == 400, "Auto Skip Rest needs true or false")
r = call("PUT", "/auto-skip-rest", {"enabled": True})[1]; check(r["ok"] and r["config"]["enabled"], "Auto Skip Rest on", r)
time.sleep(3)
check("Set started" in words() and rest()["skipped"] == 1, "turning it on ends the rest that is showing", rest())
for i in (2, 3):
    show("rest"); time.sleep(2.5)
    check("Set started" in words() and rest()["skipped"] == i, f"rest {i} ended by itself", rest())
show("guided"); time.sleep(3)
check(rest()["skipped"] == 3, "nothing pressed during a set", rest())
show("rest_stuck"); time.sleep(11)
check("Presses 2" in words() and rest()["stuck"], "a button that does nothing is pressed twice, then left alone", (words(), rest()))
shot("rest-stuck")
show("rest_other"); time.sleep(2.5)
check("fertig" in rest()["unknown_buttons"] and "Presses 0" in words(), "an unknown rest button is reported, not pressed", rest())
box = next(n["bounds"] for n in call("GET", "/debug/ui-tree")[1]["nodes"] if n["text"] == "Fertig")
r = call("POST", "/selectors/teach", {"action": "end_rest", "nx": (box[0] + box[2]) / 2, "ny": (box[1] + box[3]) / 2})[1]
time.sleep(3)
check(r["ok"] and "Set started" in words() and not rest()["unknown_buttons"], "a taught End rest works from then on", (r, rest()))
call("PUT", "/auto-skip-rest", {"enabled": False}); show("rest"); time.sleep(3)
check("Presses 0" in words(), "off again means no more presses")
call("DELETE", "/selectors")

# Screen capture, through the real consent flow (auto-allowed above by appops)
adb("shell", "am", "start", "-n", "com.opengm.helper/.SetupActivity")
time.sleep(1.5)
away = call("GET", "/state")[1]
check(away["weight_on"] is None and away["observed_at_ms"] is None and away["exercise_name"] is None, "leaving Speediance clears the old reading")
adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
xml = adb("shell", "cat", "/sdcard/ui.xml")
i = xml.find("3. Start mirror")
if i > 0:
    l, t, rr, b = (int(v) for v in xml[xml.find('bounds="[', i) + 9:].split(']"')[0].replace("][", ",").split(","))
    adb("shell", "input", "tap", str((l + rr) // 2), str((t + b) // 2))
time.sleep(3)
# the accessibility service pauses while uiautomator runs, so it is checked again here
show("free_lift")
caps = call("GET", "/health")[1]["capabilities"]
check(caps["mirror"], "mirror running", caps)
check(caps["audio"], "audio capture running", caps)
if caps["mirror"]:
    with stream("/mirror.mjpeg") as m:
        head = m.read(200)
        size = int(head.split(b"Content-Length: ")[1].split(b"\r\n")[0])
        jpeg = head.split(b"\r\n\r\n", 1)[1]
        jpeg += m.read(size - len(jpeg))
    check(jpeg[:2] == b"\xff\xd8" and jpeg[-2:] == b"\xff\xd9", "mirror sends whole JPEG frames", jpeg[:4])
    if args.shots:
        (args.shots / "mirror.jpg").write_bytes(jpeg)
if caps["audio"]:
    with stream("/audio.pcm") as m:
        rate = int(m.headers["X-Sample-Rate"])
        pcm = array.array("h", m.read(rate * 2))
    crossings = sum(1 for a, b in zip(pcm, pcm[1:]) if a < 0 <= b)
    level = math.sqrt(sum(v * v for v in pcm) / len(pcm))
    check(level > 200 and abs(crossings - 440) < 25, "audio carries the machine's 440 Hz tone", (round(level), crossings))
print("\nhelper on emulator:", "passed" if not failures else f"{failures} failed")
sys.exit(bool(failures))
