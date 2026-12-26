#!/usr/bin/env python3
"""End-to-end check of the helper APK on an Android emulator, against tools/fake-gym-monster.

    python3 tools/test_helper_emulator.py --serial emulator-5580

Refuses anything that is not an emulator, so it never touches a phone or a real Gym Monster.
"""
import argparse
import array
import json
import math
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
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
TOKEN, PORT, BASE = "emulator-test-token", 18791, "http://127.0.0.1:18791"
failures = 0


def adb(*a: str, binary: bool = False):
    r = subprocess.run([args.adb, "-s", args.serial, *a], capture_output=True, timeout=60)
    return r.stdout if binary else r.stdout.decode(errors="replace") + r.stderr.decode(errors="replace")


def call(method: str, path: str, body=None, token: str = TOKEN):
    req = urllib.request.Request(BASE + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"X-GM-Token": token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=40) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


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


print(adb("install", "-r", "-g", str(ROOT / "helper-android/build/open-gm-helper-debug.apk")).strip())
print(adb("install", "-r", str(ROOT / "tools/fake-gym-monster/build/fake-gym-monster.apk")).strip())
adb("shell", "appops", "set", "com.opengm.helper", "PROJECT_MEDIA", "allow")
adb("shell", "settings", "put", "secure", "enabled_accessibility_services", "com.opengm.helper/com.opengm.helper.SpeedianceAccessibilityService")
adb("shell", "settings", "put", "secure", "accessibility_enabled", "1")
adb("shell", "settings", "put", "global", "hide_error_dialogs", "1")  # the emulator's own Google services crash now and then
adb("shell", "am", "broadcast", "-a", "android.intent.action.CLOSE_SYSTEM_DIALOGS")
adb("forward", f"tcp:{PORT}", "tcp:8765")
adb("shell", "am", "start", "-n", "com.opengm.helper/.SetupActivity", "--es", "pairing_token", TOKEN)
time.sleep(3)
shot("setup")
s, h = call("GET", "/health", token="")
check(s == 200 and h["capabilities"]["accessibility"], "helper is up with screen control", h)
print("     capabilities:", h["capabilities"])
check(call("GET", "/state", token="nope")[0] == 401, "wrong token refused")
check(call("GET", f"/state?token={TOKEN}", token="")[0] == 401, "token in the URL refused outside streams")
check(cmd("turn_on")["reason"] == "speediance_not_in_front", "no presses while another app is in front")

show("free_lift")
call("DELETE", "/selectors")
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
r = cmd("change_weight", from_weight=35, to_weight=60, unit="lbs"); check(r["ok"] and r["state"]["weight_value"] == 60, "change to 60", r)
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

# Screen capture, through the real consent flow (auto-allowed above by appops)
adb("shell", "am", "start", "-n", "com.opengm.helper/.SetupActivity")
time.sleep(1.5)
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
    with urllib.request.urlopen(f"{BASE}/mirror.mjpeg?token={TOKEN}", timeout=10) as m:
        head = m.read(200)
        size = int(head.split(b"Content-Length: ")[1].split(b"\r\n")[0])
        jpeg = head.split(b"\r\n\r\n", 1)[1]
        jpeg += m.read(size - len(jpeg))
    check(jpeg[:2] == b"\xff\xd8" and jpeg[-2:] == b"\xff\xd9", "mirror sends whole JPEG frames", jpeg[:4])
    if args.shots:
        (args.shots / "mirror.jpg").write_bytes(jpeg)
if caps["audio"]:
    with urllib.request.urlopen(f"{BASE}/audio.pcm?token={TOKEN}", timeout=10) as m:
        rate = int(m.headers["X-Sample-Rate"])
        pcm = array.array("h", m.read(rate * 2))
    crossings = sum(1 for a, b in zip(pcm, pcm[1:]) if a < 0 <= b)
    level = math.sqrt(sum(v * v for v in pcm) / len(pcm))
    check(level > 200 and abs(crossings - 440) < 25, "audio carries the machine's 440 Hz tone", (round(level), crossings))
print("\nhelper on emulator:", "passed" if not failures else f"{failures} failed")
sys.exit(bool(failures))
