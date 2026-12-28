#!/usr/bin/env python3
"""A pretend Speediance server, for testing and trying the web app without an account.

    python tools/mock_speediance.py                       # listens on 127.0.0.1:18080
    SPEEDIANCE_BASE_URL=http://127.0.0.1:18080 OPENGM_DATA_DIR=/some/empty/folder python app.py

Any email signs in with the password "demo". Everything is made up and kept in memory.
"""

from __future__ import annotations

import argparse
import json
import random
import threading
from datetime import date, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

# name, muscle, starting kg, one side at a time, barbell, accessories, cable position
# The muscle labels copy the real service, which often names an assisting muscle (bench press: Triceps).
MOVES = [
    ("Barbell Bench Press", "Triceps", 40, 0, 1, "Barbell, Bench", "Low"), ("Incline Dumbbell Press", "Triceps", 14, 0, 0, "Handles, Bench", "Low"), ("Cable Fly", "Front Delts", 8, 0, 0, "Handles", "Middle"),
    ("Barbell Back Squat", "Hamstrings", 55, 0, 1, "Barbell", "Low"), ("Goblet Squat", "Hamstrings", 20, 0, 0, "Handles", "Low"), ("Bulgarian Split Squat", "Hamstrings", 12, 1, 0, "Handles, Bench", "Low"),
    ("Leg Extension", "Quadriceps", 15, 0, 0, "Ankle straps, Bench", "Low"), ("Romanian Deadlift", "Hamstrings", 50, 0, 1, "Barbell", "Low"), ("Leg Curl", "Hamstrings", 14, 0, 0, "Ankle straps, Bench", "Low"),
    ("Deadlift", "Hamstrings", 65, 0, 1, "Barbell", "Low"), ("Seated Cable Row", "Rear Delts", 35, 0, 0, "Handles", "Middle"), ("Lat Pulldown", "Rear Delts", 35, 0, 1, "Barbell, Bench", "High"),
    ("Single Arm Row", "Rear Delts", 18, 1, 0, "Handles", "Low"), ("Face Pull", "Trapezius", 12, 0, 0, "Rope", "High"), ("Overhead Press", "Side Delts", 25, 0, 1, "Barbell", "Low"),
    ("Lateral Raise", "Side Delts", 5, 0, 0, "Handles", "Low"), ("Hip Thrust", "Hamstrings", 60, 0, 1, "Barbell, Bench", "Low"), ("Cable Kickback", "Gluteus", 8, 1, 0, "Ankle straps", "Low"),
    ("Biceps Curl", "Forearms", 14, 0, 1, "Barbell", "Low"), ("Hammer Curl", "Forearms", 8, 0, 0, "Handles", "Low"), ("Triceps Pushdown", "Triceps", 14, 0, 0, "Rope", "High"),
    ("Overhead Triceps Extension", "Triceps", 10, 0, 0, "Rope", "Low"), ("Standing Calf Raise", "Calves", 40, 0, 1, "Barbell", "Low"), ("Pallof Press", "Abs", 10, 1, 0, "Handles", "Middle"),
    ("Cable Crunch", "Abs", 20, 0, 0, "Rope", "High"),
]
WEEK = {0: ("Push day", ["Barbell Bench Press", "Overhead Press", "Lateral Raise", "Triceps Pushdown"]),
        2: ("Pull day", ["Deadlift", "Seated Cable Row", "Lat Pulldown", "Biceps Curl"]),
        4: ("Leg day", ["Barbell Back Squat", "Romanian Deadlift", "Hip Thrust", "Pallof Press"])}
AREA = {"Front Delts": 11, "Side Delts": 12, "Trapezius": 12, "Rear Delts": 13, "Gluteus": 14, "Quadriceps": 15, "Hamstrings": 15, "Calves": 15, "Forearms": 16, "Triceps": 16, "Abs": 17}
GEAR = ["Barbell", "Bench", "Handles", "Rope", "Ankle straps"]
PARTS = sorted({m[1] for m in MOVES})
VITA = 190


class World:
    def __init__(self, today: date | None = None):
        self.lock = threading.RLock()
        self.today = today or date.today()
        self.library = [{
            "id": 101 + i, "title": n, "img": "", "accessories": ",".join(str(GEAR.index(a) + 1) for a in acc.split(", ")), "mainMuscleGroupName": part, "outPosition": {"High": 1, "Middle": 5, "Low": 9}[pos], "isUseDevice": 1, "isCustom": 0, "isLeftRight": side, "isBarbell": bar,
            "category_id": 1, "category_name": "Strength", "trainingPartId2": AREA[part], "recommendedWeight": kg, "dataStatType": 0, "completionMethod": 1,
            "auxiliaryMuscleGroupList": [], "templatePresetList": [{"id": -1}, {"id": 1}, {"id": 5}],
            "actionLibraryList": [{"id": 9001 + i, "coachId": 1, "coach": {"id": 1, "name": "Coach"}, "title": n}],
        } for i, (n, part, kg, side, bar, acc, pos) in enumerate(MOVES)]
        self.library.append({**self.library[0], "id": VITA, "title": "Vita Pull", "mainMuscleGroupName": "Trapezius", "trainingPartId2": AREA["Trapezius"], "isLeftRight": 0, "accessories": "3",
                             "recommendedWeight": 8, "dataStatType": 6, "completionMethod": 5, "templatePresetList": [], "actionLibraryList": [{"id": 9900, "coachId": 1, "coach": {"id": 1, "name": "Coach"}, "title": "Vita Pull"}]})
        self.by_name = {e["title"]: e for e in self.library}
        self.by_id = {e["id"]: e for e in self.library}
        # Catalog listings can outlive their detail pages. Keep these separate
        # so tests can remove a course between opening it and scheduling it.
        self.courses, self.course_details, self.course_bookings = [], {}, {}
        self.course_requests = []
        for number, title, category, difficulty, minutes, device, gear, focus in (
            (701, "Press & pull", "Strength", 2, 28, 1, "1,2", (0, 10)),
            (702, "Core reset", "Mobility", 1, 12, 1001, "", (23, 24)),
            (703, "Leg day essentials", "Strength", 1, 25, 1, "1", (3, 7)),
            (704, "Upper body ladder", "Strength", 3, 45, 1, "3", (14, 15)),
            (705, "Coach’s choice", "Strength", 2, 24, 1, "4", (20, 13)),
            (706, "Retired ride", "Cycling", 2, 20, 3, "", ()),
        ):
            row = {"id": number, "code": f"C{number}", "courseTitle": title, "durationMinute": minutes,
                   "deviceType": device, "difficultyId": difficulty, "categoryList": [{"categoryName": category}],
                   "accessories": gear, "isHot": number == 701, "isNew": number == 702, "isMyFavorites": number == 703,
                   "status": int(number == 706), "isDeprecated": 0, "permission": int(number == 705)}
            self.courses.append(row)
            if number != 706:
                actions = [{**self.library[i], "setsAndReps": "8,8,6", "isPermission": True} for i in focus]
                if number == 702:
                    actions[0].update(completionMethod=2, setsAndReps="30,30")
                self.course_details[number] = {**row, "isPermission": number != 705, "actionLibraryList": actions,
                                               "estimatedCalorie": minutes * 5, "estimatedCapacity": minutes * 40}
        self.programs = [{"id": 801, "name": "Start strong", "description": "Alternate core work with lower body strength.",
                          "weekCount": 2, "weekTrainingFrequency": 2, "difficultyId": 1, "deviceType": 1,
                          "categoryList": [{"name": "Strength"}], "tagList": [{"name": "Foundation"}],
                          "permission": 0, "isPermission": False, "status": 0}]
        self.program_details = {801: {**self.programs[0], "isPermission": True, "exclusivePlanWeekList": [
            {"week": week, "exclusivePlanDayList": [
                {"day": day, **({"courseList": [self.courses[1 if day == 1 else 2]]} if day in (1, 4) else {})}
                for day in range(1, 8)]} for week in (1, 2)]}}
        self.unit, self.next_id = 0, 5000
        self.templates: dict[int, dict] = {}
        self.booked: dict[str, list[str]] = {}
        self.records, self.details = [], {}
        self.fail_next = 0  # tests set this to make the next saves fail
        rng = random.Random(7)
        for _, (name, moves) in WEEK.items():
            self.save({"name": name, "actionLibraryList": [{"groupId": self.by_name[m]["id"], "actionLibraryId": self.by_name[m]["actionLibraryList"][0]["id"], "templatePresetId": -1, "setsAndReps": "10,10,8",
                       "weights": ",".join(f"{self.by_name[m]['recommendedWeight']:.1f}" for _ in range(3)), "breakTime2": "90,90,90", "sportMode": "1,1,1", "leftRight": "0,0,0", "completionMethod": "1,1,1"} for m in moves]})
        for back in range(120, 0, -1):
            day = self.today - timedelta(days=back)
            if day.weekday() in WEEK and rng.random() > 0.15:
                self.finish(day, *WEEK[day.weekday()], (120 - back) / 120, rng)
        monday = self.today - timedelta(days=self.today.weekday())
        codes = {t["name"]: t["code"] for t in self.templates.values()}
        for week in range(-3, 3):
            for wd, (name, _) in WEEK.items():
                self.booked.setdefault((monday + timedelta(days=7 * week + wd)).isoformat(), []).append(codes[name])

    def finish(self, day: date, name: str, moves: list[str], progress: float, rng: random.Random) -> None:
        tid, rows, total = 70000 + len(self.records), [], 0.0
        for m in moves:
            e = self.by_name[m]
            kg = round(e["recommendedWeight"] * (1 + 0.25 * progress + rng.uniform(-0.03, 0.03)) * 2) / 2
            reps = []
            for n in range(6 if e["isLeftRight"] else 3):
                done = max(5, 10 - n // 2 + rng.choice([-1, 0, 0, 1]))
                side = [1, 2][n % 2] if e["isLeftRight"] else 0
                w = [kg] * done
                reps.append({"finishedCount": done, "targetCount": 10, "time": done * 4, "capacity": kg * done, "leftRight": side,
                             "trainingInfoDetail": {"weights": w if not side else [], "leftWeights": w if side == 1 else [], "rightWeights": w if side == 2 else []}})
            cap = sum(r["capacity"] for r in reps)
            total += cap
            rows.append({"actionLibraryName": m, "actionLibraryGroupId": e["id"], "isLeftRight": e["isLeftRight"], "completionMethod": 1, "maxWeight": kg, "totalCapacity": cap, "finishedReps": reps})
        if name == "Leg day":
            rows.append(self.vita())
        start = datetime(day.year, day.month, day.day, 18, 5)
        secs = rng.randint(38, 55) * 60
        self.records.append({"id": tid, "trainingId": tid, "title": name, "type": 5, "startTimestamp": int(start.timestamp()), "endTimestamp": int(start.timestamp()) + secs,
                             "trainingTime": secs, "calorie": rng.randint(230, 380), "totalCapacity": round(total, 1)})
        self.details[tid] = rows

    def vita(self) -> dict:
        """A Vita exercise: 20 seconds a set, reps counted, arrays of uneven length, and "weights" that is not the resistance."""
        sets = []
        for reps, secs in ((13, 20), (15, 20), (12, 14), (0, 0)):
            ramp = [min(12.0, 7.5 + 1.5 * i) for i in range(reps)]
            sets.append({"finishedCount": reps, "targetCount": 20, "time": secs, "capacity": 0, "leftRight": 0, "trainingInfoDetail": {
                "leftWeights": ramp, "rightWeights": [*ramp, 12.5][:reps + 1] if reps else [], "weights": [48.5, 47, 30.5, *ramp] if reps else [],
                "leftWatts": [44 + (i * 7) % 12 for i in range(max(0, reps - 1))], "rightWatts": [41 + (i * 5) % 11 for i in range(reps)],
                "leftRopeSpeeds": [0.9] * reps, "leftAmplitudes": [0.54] * reps, "leftFinishedTimes": [1.4] * reps}})
        return {"actionLibraryName": "Vita Pull", "actionLibraryGroupId": VITA, "isLeftRight": 0, "completionMethod": 5, "maxWeight": 48.5, "totalCapacity": 0, "forceControlScore": 5, "amplitudeStableScore": 4,
                "finishedReps": sets}

    def save(self, body: dict) -> dict:
        self.next_id += 1
        tid = int(body.get("id") or self.next_id)
        old = self.templates.get(tid)
        self.templates[tid] = {"id": tid, "code": old["code"] if old else f"T{tid}", "name": body["name"], "actionNum": len(body["actionLibraryList"]), "durationMinute": 8 * len(body["actionLibraryList"]),
                               "totalCapacity": body.get("totalCapacity", 0), "createTime": int(datetime.now().timestamp() * 1000),
                               "actionLibraryList": [{**a, "title": self.by_id[a["groupId"]]["title"], "img": ""} for a in body["actionLibraryList"] if a["groupId"] in self.by_id]}
        return self.templates[tid]

    def month(self, ym: str) -> list[dict]:
        names = {t["code"]: t["name"] for t in self.templates.values()}
        done: dict[str, list[str]] = {}
        for r in self.records:
            done.setdefault(datetime.fromtimestamp(r["startTimestamp"]).date().isoformat(), []).append(r["title"])
        out, day = [], date.fromisoformat(ym + "-01")
        while day.strftime("%Y-%m") == ym:
            d, finished = day.isoformat(), done.get(day.isoformat(), [])
            # As in the real calendar, a finished workout takes the place of its booking.
            plans = [{"title": t, "code": None, "isReservation": False} for t in finished]
            plans += [{"title": names[c], "code": c, "templateCode": c, "isReservation": True} for c in self.booked.get(d, []) if c in names and names[c] not in finished]
            plans += [{"title": self.course_details[i]["courseTitle"], "code": self.course_details[i]["code"],
                       "courseId": i, "isReservation": True} for i in self.course_bookings.get(d, []) if i in self.course_details]
            out.append({"date": d, "trainingPlanList": plans})
            day += timedelta(days=1)
        return out


def make_handler(world: World):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def reply(self, data=None, status=200, code=0, message="success"):
            raw = json.dumps({"code": code, "message": message, "data": data}).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def handle_any(self):
            size = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(size) or b"{}") if size else {}
            url = urlparse(self.path)
            p, q = url.path, {k: v[-1] for k, v in parse_qs(url.query).items()}
            ids = [int(i) for i in parse_qs(url.query).get("ids", []) if i.isdigit()]
            new_app = int(self.headers.get("Versioncode") or 0) >= 40400  # Speediance hides Vita from older apps
            with world.lock:
                if p.endswith("/login/verifyIdentity"):
                    return self.reply({"isExist": True, "hasPwd": True})
                if p.endswith("/login/byPass"):
                    return self.reply({"token": "mock-token", "appUserId": "u-" + body["userIdentity"]}) if body.get("password") == "demo" else self.reply({}, code=1, message="Wrong password")
                if p.endswith("/login/logout"):
                    return self.reply(True)
                if self.headers.get("token") != "mock-token" and "mock-token" not in str(self.headers):
                    return self.reply(None, 401, 401, "Unauthorized")
                if p.endswith("/actionLibraryTab/list"):
                    return self.reply([{"id": 1, "name": "Strength"}])
                if p.endswith("/actionLibraryGroup/trainingPartGroup"):
                    return self.reply([{"name": part, "actionLibraryGroupList": [dict(e) for e in world.library if e["mainMuscleGroupName"] == part and (new_app or e["id"] != VITA)]} for part in PARTS])
                if p.endswith("/actionLibraryGroup/list"):
                    return self.reply([dict(world.by_id[i]) for i in ids if i in world.by_id])
                if p.endswith("/userActionStatPage"):
                    return self.reply([])
                if "/actionLibraryGroup/" in p:
                    return self.reply(world.by_id.get(int(p.rsplit("/", 1)[1]), {}))
                if p.endswith("/accessories/list"):
                    return self.reply([{"id": i + 1, "name": n} for i, n in enumerate(GEAR)])
                if p.endswith("/customTrainingTemplate/appPage"):
                    return self.reply([{k: v for k, v in t.items() if k != "actionLibraryList"} for t in sorted(world.templates.values(), key=lambda t: -t["id"])])
                if p.endswith("/detailByCode"):
                    found = next((t for t in world.templates.values() if t["code"] == q.get("code")), None)
                    if found and not new_app and any(a["groupId"] == VITA for a in found["actionLibraryList"]):
                        return self.reply(None, code=98, message="Please upgrade the APP version in System Setting")
                    return self.reply(found)
                if p.endswith("/customTrainingTemplate") and self.command == "POST":
                    if world.fail_next:
                        world.fail_next -= 1
                        return self.reply(None, code=500, message="Parameter Error")
                    if not body.get("id") and len(world.templates) >= 50:
                        return self.reply(None, code=1, message="Too many workouts")
                    world.save(body)
                    return self.reply(True)
                if p.endswith("/customTrainingTemplate") and self.command == "DELETE":
                    for i in ids:
                        world.templates.pop(i, None)
                    return self.reply(True)
                if p.endswith("/templateReservation"):
                    codes = world.booked.setdefault(body["thatDay"], [])
                    if body["status"] and body["templateCode"] not in codes:
                        codes.append(body["templateCode"])
                    if not body["status"] and body["templateCode"] in codes:
                        codes.remove(body["templateCode"])
                    return self.reply(True)
                if p.endswith("/trainingCalendar/monthNew"):
                    return self.reply(world.month(q["date"]))
                if p.endswith(("/userTrainingDataRecord", "/userTrainingDataStat")):
                    day = lambda r: datetime.fromtimestamp(r["startTimestamp"]).date().isoformat()  # noqa: E731
                    rows = [r for r in world.records if q["startDate"] <= day(r) <= q["endDate"]]
                    return self.reply(rows if p.endswith("Record") else {k: sum(r[k] for r in rows) for k in ("totalCapacity", "trainingTime", "calorie")})
                if "TrainingInfoDetail/" in p:
                    return self.reply(world.details.get(int(p.rsplit("/", 1)[1]), []))
                if "/courseTrainingInfo/" in p:
                    return self.reply(next((r for r in world.records if r["trainingId"] == int(p.rsplit("/", 1)[1])), {}))
                if p.endswith("/userinfo"):
                    world.unit = body.get("unit", world.unit)
                    return self.reply(True)
                if p.endswith(("/course/page", "/exclusivePlan/page")):
                    rows = world.courses if p.endswith("/course/page") else world.programs
                    page, size = int(q["pageNo"]), int(q["pageSize"])
                    return self.reply(rows[(page - 1) * size:page * size])
                if "/course/info/" in p or "/exclusivePlan/" in p:
                    details = world.course_details if "/course/info/" in p else world.program_details
                    item = details.get(int(p.rsplit("/", 1)[1]))
                    if item is None:
                        return self.reply(None, code=100026, message="Resource has been removed.")
                    return self.reply(item)
                if p.endswith("/courseReservation") and self.command == "POST":
                    world.course_requests.append(body)
                    number = body["courseId"]
                    if not world.course_details.get(number, {}).get("isPermission"):
                        return self.reply(False)
                    bookings = world.course_bookings.setdefault(body["thatDay"], [])
                    if body["status"] and number not in bookings:
                        bookings.append(number)
                    if not body["status"] and number in bookings:
                        bookings.remove(number)
                    return self.reply(True)
            self.reply(None, 404, 404, f"The pretend server has no {p}")

        do_GET = do_POST = do_PUT = do_DELETE = handle_any

    return Handler


def start(port: int = 0, today: date | None = None) -> tuple[ThreadingHTTPServer, World]:
    world = World(today)
    server = ThreadingHTTPServer(("127.0.0.1", port), make_handler(world))
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, world


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=18080)
    server, _ = start(ap.parse_args().port)
    print(f"Pretend Speediance at http://127.0.0.1:{server.server_port} (password: demo)", flush=True)
    try:
        threading.Event().wait()
    except KeyboardInterrupt:
        server.shutdown()
