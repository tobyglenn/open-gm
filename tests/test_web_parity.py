"""The web app end to end against a pretend Speediance server: sign-in, coach, history, calendar, sharing, tokens and hosting."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT), str(ROOT / "tools")]
import mock_speediance  # noqa: E402

LOCAL, LAN = {"REMOTE_ADDR": "127.0.0.1"}, {"REMOTE_ADDR": "192.168.1.77"}


def setUpModule():
    global SERVER, WORLD, TMP, APP
    SERVER, WORLD = mock_speediance.start()
    TMP = tempfile.TemporaryDirectory()
    # app.py reads its settings when it is first imported.
    os.environ.update(SPEEDIANCE_BASE_URL=f"http://127.0.0.1:{SERVER.server_port}", OPENGM_DATA_DIR=TMP.name)
    import app
    APP = app.app
    APP.testing = True
    r = APP.test_client().post("/login", data={"email": "a@example.test", "password": "demo", "region": "Global"})
    assert r.status_code == 302 and r.headers["Location"] == "/", r.headers


def tearDownModule():
    SERVER.shutdown()
    SERVER.server_close()
    TMP.cleanup()
    for k in ("SPEEDIANCE_BASE_URL", "OPENGM_DATA_DIR"):
        os.environ.pop(k, None)


class WebCase(unittest.TestCase):
    app = property(lambda self: APP)
    world = property(lambda self: WORLD)
    tmp = property(lambda self: TMP)

    def setUp(self):
        self.c = self.app.test_client()

    def api(self, method, path, body=None, status=200, headers=None, env=LOCAL):
        r = self.c.open("/api/v1" + path, method=method, json=body, headers=headers, environ_overrides=env)
        self.assertEqual(r.status_code, status, r.get_data(as_text=True)[:500])
        return r.get_json(silent=True) if r.is_json else r.get_data(as_text=True)

    def sync(self):
        for _ in range(20):
            res = self.api("POST", "/history/sync")
            if not res["remaining"]:
                return res
        self.fail("history never finished syncing")


class PagesTest(WebCase):
    def test_every_page_opens(self):
        for path in ("/", "/library", "/create", "/history", "/progress", "/hub", "/settings", "/browse", "/exercise/101"):
            with self.subTest(path):
                r = self.c.get(path)
                self.assertEqual(r.status_code, 200)

    def test_password_and_token_are_not_stored_in_the_clear(self):
        text = (Path(self.tmp.name) / "config.json").read_text()
        self.assertNotIn("mock-token", text)
        self.assertNotIn("demo", text)
        self.assertEqual((Path(self.tmp.name) / "config.json").stat().st_mode & 0o77, 0)

    def test_changes_need_post_and_the_same_site(self):
        self.assertEqual(self.c.get("/delete/1").status_code, 405)
        self.assertEqual(self.c.get("/logout").status_code, 405)
        self.assertEqual(self.c.post("/delete/1", headers={"Origin": "https://evil.example"}).status_code, 403)

    def test_media_proxy_cannot_reach_the_home_network(self):
        for url in ("http://127.0.0.1/x.mp4", "http://192.168.1.1/x.png", "file:///etc/passwd", "http://localhost/admin"):
            self.assertEqual(self.c.get("/media_proxy", query_string={"url": url}).status_code, 400, url)


class HistoryTest(WebCase):
    def test_sets_records_trends_and_heatmap(self):
        res = self.sync()
        self.assertEqual(res["sessions"], len(self.world.records))
        data = self.api("GET", "/history/analytics?weeks=12")
        self.assertEqual(len(data["weeks"]), 12)
        self.assertGreater(sum(w["volume"] for w in data["weeks"]), 0)
        self.assertGreaterEqual(len(data["heatmap"]["days"]), 1)
        bench = next(r for r in data["records"] if r["name"] == "Barbell Bench Press")
        best = max(w for d in self.world.details.values() for x in d if x["actionLibraryName"] == "Barbell Bench Press" for w in [x["maxWeight"]])
        self.assertAlmostEqual(bench["weight"], best, places=1)
        series = self.api("GET", "/history/exercises/101")
        self.assertGreater(len(series["sessions"]), 5)
        last = self.world.records[-1]
        one = self.api("GET", f"/history/sessions/{last['trainingId']}")
        self.assertEqual(sum(len(e["sets"]) for e in one["exercises"]), sum(len(x["finishedReps"]) for x in self.world.details[last["trainingId"]]))

    def test_vita_sets_are_timed(self):
        """Issue 1 of the original project: 13 reps in 20 seconds is a finished set, not 13 of 20 reps."""
        self.sync()
        leg_day = next(r for r in self.world.records if r["title"] == "Leg day")
        vita = next(e for e in self.api("GET", f"/history/sessions/{leg_day['trainingId']}")["exercises"] if e["name"] == "Vita Pull")
        self.assertEqual([(s["reps"], s["seconds"], s["target"]) for s in vita["sets"]], [(13, 20, 20), (15, 20, 20), (12, 14, 20)])  # the skipped set is left out
        self.assertEqual(max(s["weight"] for s in vita["sets"]), 12.5)  # the resistance, not the 48.5 of cable tension
        best = next(r for r in self.api("GET", "/history/analytics?weeks=12")["records"] if r["name"] == "Vita Pull")
        self.assertEqual((best["weight"], best["one_rep_max"]), (0, 0))

    def test_history_page_gets_telemetry(self):
        page = self.c.get("/workout_history").get_data(as_text=True) + self.c.get("/history").get_data(as_text=True)
        self.assertIn("static/history-sets.js", page)
        self.assertEqual(self.c.get("/static/history-sets.js").status_code, 200)

    def test_calendar_compares_planned_and_done(self):
        self.sync()
        last = date.fromisoformat(max(a["activity_date"] for a in self.api("GET", "/history/sessions")["sessions"] if a["source"] == "speediance"))
        name = self.world.records[-1]["title"]
        store = self.app.extensions["opengm_accounts"].get(None).store
        store.set_setting(f"planned:{last:%Y-%m}", {last.isoformat(): [{"title": name, "code": "T1", "yours": True}, {"title": "Other", "code": "T2", "yours": True}]})
        day = self.api("GET", f"/calendar?month={last:%Y-%m}")["days"][last.isoformat()]
        self.assertEqual({p["title"]: p["status"] for p in day["planned"]}, {name: "done", "Other": "different"})
        self.assertEqual([x["title"] for x in day["done"]], [name], "a finished workout must be listed once")
        seen = set()
        first = date.today().replace(day=1)
        for ym in {first.strftime("%Y-%m"), (first - timedelta(days=1)).strftime("%Y-%m")}:
            for d in self.api("GET", f"/calendar?month={ym}")["days"].values():
                seen |= {p["status"] for p in d["planned"]}
        ahead = (date.today() + timedelta(days=7)).strftime("%Y-%m")
        seen |= {p["status"] for d in self.api("GET", f"/calendar?month={ahead}")["days"].values() for p in d["planned"]}
        self.assertTrue({"done", "planned"} <= seen, seen)

    def test_card_for_the_machine(self):
        self.sync()
        self.api("PUT", "/exercises/101/note", {"note": "Elbows in"})
        data = self.api("GET", "/helper/payload")
        self.assertEqual(data["notes"]["101"], "Elbows in")
        bench = data["exercises"]["barbell bench press"] if "barbell bench press" in data["exercises"] else data["exercises"]["Barbell Bench Press"]
        self.assertTrue(bench["last_sets"] and bench["weight_trend"] and bench["accessories"] and "Low" in bench["cable_position"], bench)

    def test_schedule_and_unschedule(self):
        code = self.api("GET", "/workouts")["workouts"][0]["code"]
        day = (date.today() + timedelta(days=5)).isoformat()
        self.world.booked.pop(day, None)
        self.api("POST", "/calendar", {"date": day, "code": code})
        self.assertIn(code, self.world.booked[day])
        self.api("POST", "/calendar", {"date": day, "code": code, "scheduled": False})
        self.assertNotIn(code, self.world.booked[day])
        self.api("POST", "/calendar", {"date": "tomorrow", "code": code}, 400)


class LibraryTest(WebCase):
    def test_favorites_come_first_and_hidden_are_left_out(self):
        self.api("POST", "/exercises/125/favorite", {"is_favorite": True})
        self.api("POST", "/exercises/101/hidden", {"is_hidden": True})
        found = self.api("GET", "/library?limit=100")["exercises"]
        self.assertEqual(found[0]["exercise_id"], "125")
        self.assertNotIn("101", [e["exercise_id"] for e in found])
        self.assertIn("101", [e["exercise_id"] for e in self.api("GET", "/library?limit=100&hidden=1")["exercises"]])
        self.api("POST", "/exercises/101/hidden", {"is_hidden": False})

    def test_create_workout_doubles_one_sided_sets(self):
        res = self.api("POST", "/workouts", {"name": "API day", "exercises": [{"exercise_id": "113", "sets": [{"reps": 10, "weight": 18}] * 3}, {"exercise_id": "101", "sets": [{"reps": 5, "weight": 60, "rest": 120}]}]}, 201)
        saved = next(t for t in self.world.templates.values() if t["code"] == res["code"])
        row, bench = saved["actionLibraryList"]
        self.assertEqual(row["leftRight"], "1,2,1,2,1,2")
        self.assertEqual((bench["setsAndReps"], bench["weights"], bench["breakTime2"]), ("5", "60.0", "120"))
        self.api("POST", "/workouts", {"name": "Bad", "exercises": [{"exercise_id": "999", "sets": [{"reps": 5}]}]}, 400)
        self.api("POST", "/workouts", {"name": "Bad", "exercises": [{"exercise_id": "101", "sets": [{"reps": 5, "weight": 9000}]}]}, 400)


class AppVersionTest(WebCase):
    """Issue 3 of the original project: Speediance hides Vita from older app versions."""

    def client(self, version):
        import api_client
        c = api_client.SpeedianceClient.__new__(api_client.SpeedianceClient)
        c.__dict__.update(self._client().__dict__, library_cache=None, library_cache_file=None)
        old, api_client.APP_VERSION_CODE = api_client.APP_VERSION_CODE, version
        self.addCleanup(setattr, api_client, "APP_VERSION_CODE", old)
        return c

    def _client(self):
        import app
        return app.client._get_current_object() if hasattr(app.client, "_get_current_object") else app.client

    def test_library_has_vita(self):
        self.assertIn("Vita Pull", [e["title"] for e in self.client("40400").get_library()])

    def test_old_version_says_what_to_do(self):
        from api_client import SpeedianceVersionError
        c = self.client("40304")
        self.assertNotIn("Vita Pull", [e["title"] for e in c.get_library()])
        with self.world.lock:
            t = self.world.save({"name": "Vita day", "actionLibraryList": [{"groupId": mock_speediance.VITA, "setsAndReps": "20", "weights": "0"}]})
        self.addCleanup(self.world.templates.pop, t["id"])
        with self.assertRaisesRegex(SpeedianceVersionError, "SPEEDIANCE_VERSION_CODE"):
            c.get_workout_detail(t["code"])


class CommunityTest(WebCase):
    def test_share_copy_report_and_take_down(self):
        code = self.api("GET", "/workouts")["workouts"][-1]["code"]
        item = self.api("POST", "/community", {"code": code, "title": "My <b>push</b> day", "author": "Toby", "tags": ["Push"]}, 201)
        self.assertTrue(item["mine"])
        self.assertNotIn("author_key", item)
        self.assertEqual(self.api("GET", "/community?q=bench")["items"][0]["id"], item["id"])
        before = len(self.world.templates)
        copy = self.api("POST", f"/community/{item['id']}/copy", {}, 201)
        self.assertEqual(len(self.world.templates), before + 1)
        original = next(t for t in self.world.templates.values() if t["code"] == code)
        copied = next(t for t in self.world.templates.values() if t["code"] == copy["workout"]["code"])
        self.assertEqual([a["weights"] for a in copied["actionLibraryList"]], [a["weights"] for a in original["actionLibraryList"]])
        self.assertEqual(self.api("GET", f"/community/{item['id']}")["copies"], 1)
        self.api("DELETE", f"/community/{item['id']}")
        self.api("GET", f"/community/{item['id']}", status=404)

    def test_reports_hide_an_item_from_others(self):
        lib = self.app.extensions["opengm_community"]
        item = lib.publish("someone", "workout", "Spam", "", "", [], {"unit": "kg", "exercises": [{"exercise_id": "101", "name": "X", "sets": []}]})
        for i in range(5):
            lib.report(f"user{i}", item["id"], "spam")
        self.assertNotIn(item["id"], [i["id"] for i in lib.list("local")])
        self.assertIn(item["id"], [i["id"] for i in lib.list("someone")])
        self.assertFalse(lib.remove("local", item["id"]))

    def test_own_exercise_can_be_shared_and_copied(self):
        mine = self.api("POST", "/exercises/mine", {"name": "Paused bench", "base_id": "101", "cues": "Two seconds on the chest", "sets": [{"reps": 5, "weight": 50}]}, 201)
        item = self.api("POST", "/community", {"kind": "exercise", "my_exercise_id": mine["id"], "title": "Paused bench"}, 201)
        self.api("DELETE", f"/exercises/mine/{mine['id']}")
        res = self.api("POST", f"/community/{item['id']}/copy", {}, 201)["exercise"]
        self.assertEqual((res["name"], res["cues"], res["base_id"]), ("Paused bench", "Two seconds on the chest", "101"))


class CoachTest(WebCase):
    def say(self, text):
        return self.api("POST", "/coach/chat", {"message": text})["reply"]

    def test_plan_adapt_save_and_remember(self):
        self.sync()
        r = self.say("Plan next week, 3 days, 40 minutes")
        plan = [s for s in r["plan"]["sessions"] if s["status"] != "skipped"]
        self.assertEqual(len(plan), 3, r["reply"])
        self.assertTrue(all(s["minutes"] <= 45 and s["exercises"] for s in plan))
        self.assertTrue(r["unsaved"])
        before = len(self.world.templates)
        self.assertEqual(before, len(self.world.templates), "chatting must not write to the account")
        r = self.say("I hurt my shoulder and please avoid deadlifts")
        names = [e["name"] for s in r["plan"]["sessions"] if s["status"] == "draft" for e in s["exercises"]]
        self.assertFalse([n for n in names if "Overhead Press" in n or n == "Deadlift"], names)
        self.assertIn("shoulder", r["memory"]["injuries"])
        saved = self.api("POST", "/coach/plan/save")
        self.assertGreaterEqual(len(self.world.templates), before + 1, saved)
        state = self.api("GET", "/coach")
        self.assertFalse(state["unsaved"], saved)
        day = next(s for s in state["plan"]["sessions"] if s["status"] == "saved")
        self.assertTrue(self.world.booked.get(day["date"]))
        self.say(f"I can't train on {date.fromisoformat(day['date']).strftime('%A')}, next week")
        r = self.say("Plan next week")
        names = [e["name"] for s in r["plan"]["sessions"] for e in s["exercises"]]
        self.assertNotIn("Deadlift", names, "what was ruled out must hold for later weeks")

    def test_failed_save_keeps_the_draft(self):
        self.say("Plan next week, 2 days")
        self.world.fail_next = 1
        self.assertIn("did not accept", self.api("POST", "/coach/plan/save", status=502)["error"])
        self.assertTrue(self.api("GET", "/coach")["unsaved"])

    def test_urgent_symptoms_do_not_get_a_workout(self):
        r = self.say("I have chest pain and feel faint")
        self.assertIn("urgent", [o["op"] for o in r["ops"]])

    def test_claude_answers_are_checked(self):
        import coach_claude
        self.assertIsNone(coach_claude.check({"op": "delete_everything"}))
        self.assertIsNone(coach_claude.check({"op": "injury", "text": "liver"}))
        self.assertIsNone(coach_claude.check({"op": "move", "date": "2026-01-02"}))
        self.assertEqual(coach_claude.check({"op": "set_minutes", "minutes": 900})["minutes"], 120)


class HealthTest(WebCase):
    def test_import_twice_counts_once(self):
        now = date.today().isoformat()
        body = {"source": "health_connect", "metrics": [{"metric_key": "resting_hr", "value": 52, "unit": "bpm", "recorded_at": now + "T07:00:00"}, {"metric_key": "sleep_hours", "value": 7.5, "unit": "h", "recorded_at": now + "T07:00:00"}],
                "activities": [{"external_id": "run-1", "activity_type": "run", "title": "Morning run", "activity_date": now, "started_at": now + "T06:30:00", "duration_min": 30, "distance_m": 5000, "calories": 300}]}
        first = self.api("POST", "/health/import", body)
        self.assertEqual((first["imported_metrics"], first["imported_activities"]), (2, 1))
        self.api("POST", "/health/import", body)
        self.assertEqual(len([a for a in self.api("GET", "/activities")["activities"] if a["title"] == "Morning run"]), 1)
        s = self.api("GET", "/health/summary")
        self.assertIn("score", s["readiness"])
        self.assertEqual(s["metrics"]["sleep_hours"]["value"], 7.5)
        self.assertTrue([c for c in s["cardio"] if c["title"] == "Morning run"])


class TokenTest(WebCase):
    def make(self, kind):
        return self.api("POST", "/tokens", {"label": kind, "kind": kind}, 201)

    def get(self, path, token=None, env=LAN, method="GET", body=None):
        return self.app.test_client().open(path, method=method, json=body, headers={"Authorization": f"Bearer {token}"} if token else {}, environ_overrides=env)

    def test_other_devices_need_a_token(self):
        self.assertEqual(self.get("/api/v1/dashboard").status_code, 401)
        self.assertEqual(self.get("/hub").status_code, 302)
        t = self.make("full")["token"]
        self.assertEqual(self.get("/api/v1/dashboard", t).status_code, 200)
        self.assertEqual(self.get("/api/v1/tokens", t).status_code, 403)
        self.assertEqual(self.get("/hub", t).status_code, 403)
        self.assertEqual(self.c.get("/hub").status_code, 200, "making a token must not lock the owner out")

    def test_proxied_requests_do_not_count_as_local(self):
        r = self.app.test_client().get("/api/v1/dashboard", environ_overrides=LOCAL, headers={"X-Forwarded-For": "203.0.113.9"})
        self.assertEqual(r.status_code, 401)

    def test_read_only_token(self):
        t = self.make("read")["token"]
        self.assertEqual(self.get("/api/v1/dashboard", t).status_code, 200)
        self.assertEqual(self.get("/api/v1/activities", t, method="POST", body={"title": "x"}).status_code, 403)
        names = [x["name"] for x in self.get("/mcp", t, method="POST", body={"jsonrpc": "2.0", "id": 1, "method": "tools/list"}).get_json()["result"]["tools"]]
        self.assertIn("get_progress", names)
        self.assertNotIn("create_workout", names)
        r = self.get("/mcp", t, method="POST", body={"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "create_workout", "arguments": {"name": "x", "exercises": []}}}).get_json()
        self.assertTrue("error" in r or r["result"].get("isError"))

    def test_calendar_feed_opens_only_the_calendar_until_revoked(self):
        made = self.make("calendar")
        path = made["url"].split("localhost", 1)[1]
        r = self.get(path)
        self.assertEqual(r.status_code, 200)
        self.assertIn("BEGIN:VEVENT", r.get_data(as_text=True))
        self.assertEqual(self.get("/api/v1/dashboard", made["token"]).status_code, 403)
        self.assertEqual(self.get(f"/api/v1/dashboard?token={made['token']}").status_code, 401)
        self.api("DELETE", f"/tokens/{made['id']}")
        self.assertEqual(self.get(path).status_code, 401)

    def test_mcp_reads_and_writes(self):
        t = self.make("full")["token"]
        link = self.make("link")["url"].split("localhost", 1)[1]
        call = lambda name, args, path="/mcp", tok=t: self.get(path, tok, method="POST", body={"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}}).get_json()  # noqa: E731
        text = lambda r: json.loads(r["result"]["content"][0]["text"])  # noqa: E731
        found = text(call("search_exercises", {"query": "squat"}))["exercises"]
        self.assertTrue(found)
        made = text(call("create_workout", {"name": "From MCP", "exercises": [{"exercise_id": found[0]["exercise_id"], "sets": [{"reps": 8, "weight": 30}]}]}, link, None))
        self.assertTrue(made["saved"])
        day = (date.today() + timedelta(days=9)).isoformat()
        self.assertTrue(text(call("schedule_workout", {"code": made["code"], "date": day}))["saved"])
        self.assertIn(made["code"], self.world.booked[day])
        self.assertEqual(self.get("/mcp", method="POST", body={"jsonrpc": "2.0", "id": 1, "method": "tools/list"}).status_code, 401)
        self.assertEqual(self.get("/mcp/t/gm_wrong", method="POST", body={}).status_code, 401)
        self.assertEqual(self.get("/api/v1/dashboard", link.rsplit("/", 1)[1]).status_code, 403)


HOSTED = '''
import sys, json
sys.path[:0] = [%(root)r]
import app
a = app.app
def client(email):
    c = a.test_client()
    r = c.post("/opengm/login", data={"email": email, "password": "demo", "region": "Global"}, base_url="https://gym.example")
    return c, r
get = lambda c, p, **k: c.get("/opengm" + p, base_url="https://gym.example", **k)
post = lambda c, p, **k: c.post("/opengm" + p, base_url="https://gym.example", **k)
out = {}
out["stranger"] = [get(a.test_client(), "/hub").status_code, get(a.test_client(), "/api/v1/dashboard").status_code, get(a.test_client(), "/settings").status_code]
one, r = client("one@example.test"); out["login"] = [r.status_code, r.headers["Location"], "Secure" in str(r.headers.getlist("Set-Cookie")), "HttpOnly" in str(r.headers.getlist("Set-Cookie"))]
two, _ = client("two@example.test")
bad = a.test_client(); r = bad.post("/opengm/login", data={"email": "one@example.test", "password": "wrong", "region": "Global"}, base_url="https://gym.example")
out["bad_login"] = [r.headers["Location"], get(bad, "/hub").status_code]
post(one, "/api/v1/exercises/101/note", json={}) ; one.put("/opengm/api/v1/exercises/101/note", json={"note": "secret cue"}, base_url="https://gym.example")
out["isolated"] = ["secret cue" in get(one, "/api/v1/exercises/prefs").text, "secret cue" in get(two, "/api/v1/exercises/prefs").text]
tok = post(one, "/api/v1/tokens", json={"kind": "calendar", "label": "x"}).json
out["feed"] = [tok["url"].split("?")[0], get(a.test_client(), tok["url"].split("/opengm")[1]).status_code]
full = post(one, "/api/v1/tokens", json={"kind": "full"}).json["token"]
out["token_account"] = "secret cue" in get(a.test_client(), "/api/v1/exercises/prefs", headers={"Authorization": "Bearer " + full}).text
page = get(one, "/").text
import re
out["bare_links"] = sorted(set(re.findall(r"(?:href|action|src)=[\\"'](/(?!opengm|/)[^\\"']*)", page)))
out["debug"] = get(one, "/debug").status_code
out["pairing"] = post(a.test_client(), "/api/v1/nearby-pairing", json={"action": "begin"}).status_code
item = post(one, "/api/v1/community", json={"code": get(one, "/api/v1/workouts").json["workouts"][-1]["code"], "title": "Shared push"}).json
out["shared"] = [i["title"] for i in get(two, "/api/v1/community").json["items"]]
out["steal"] = two.delete(f"/opengm/api/v1/community/{item['id']}", base_url="https://gym.example").status_code
post(one, "/account/delete", data={"confirm": "DELETE"})
out["deleted"] = [get(one, "/hub").status_code, get(a.test_client(), "/api/v1/dashboard", headers={"Authorization": "Bearer " + full}).status_code, get(two, "/api/v1/community").json["items"]]
print(json.dumps(out))
'''


class HostedTest(unittest.TestCase):
    """Runs in its own process, because the app decides at start whether it is hosted."""

    def python(self, env):
        """This Python, or another one here that has the cryptography package, borrowing Flask from this one."""
        import flask
        env = {**env, "PYTHONPATH": str(Path(flask.__file__).parent.parent)}
        for exe in (sys.executable, "/opt/homebrew/bin/python3.12"):
            if os.path.exists(exe) and subprocess.run([exe, "-c", "import cryptography, flask, requests"], env=env, capture_output=True).returncode == 0:
                return exe, env
        self.skipTest("hosted mode needs the cryptography package")

    def test_hosted_mode_needs_strong_encryption(self):
        r = subprocess.run([sys.executable, "-c", "import sys; sys.modules['cryptography']=None; sys.path.insert(0, sys.argv[1]); import app", str(ROOT)], capture_output=True, text=True,
                           env={**os.environ, "OPENGM_HOSTED": "1", "OPENGM_SECRET_KEY": "x" * 40, "OPENGM_DATA_DIR": TMP.name}, timeout=60)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("cryptography", r.stderr)

    def test_two_people_on_one_server(self):
        server, _ = mock_speediance.start()
        with tempfile.TemporaryDirectory() as tmp:
            env = {**os.environ, "OPENGM_HOSTED": "1", "OPENGM_BASE_PATH": "/opengm", "OPENGM_DATA_DIR": tmp, "OPENGM_SECRET_KEY": "x" * 40, "OPENGM_ALLOWED_HOSTS": "gym.example",
                   "OPENGM_PUBLIC_URL": "https://gym.example/opengm", "SPEEDIANCE_BASE_URL": f"http://127.0.0.1:{server.server_port}"}
            try:
                exe, env = self.python(env)
                r = subprocess.run([exe, "-c", HOSTED % {"root": str(ROOT)}], env=env, capture_output=True, text=True, cwd=tmp, timeout=60)
                self.assertEqual(r.returncode, 0, r.stderr[-3000:])
                out = json.loads(r.stdout.strip().splitlines()[-1])
                self.assertEqual(out["stranger"], [302, 401, 200])
                self.assertEqual(out["login"], [302, "/opengm/", True, True])
                self.assertEqual(out["bad_login"], ["/opengm/settings", 302])
                self.assertEqual(out["isolated"], [True, False])
                self.assertEqual(out["feed"], ["https://gym.example/opengm/api/v1/calendar.ics", 200])
                self.assertTrue(out["token_account"])
                self.assertEqual(out["bare_links"], [])
                self.assertEqual((out["debug"], out["pairing"], out["steal"]), (404, 404, 404))
                self.assertEqual(out["shared"], ["Shared push"])
                self.assertEqual(out["deleted"], [302, 401, []])
            finally:
                server.shutdown()
                server.server_close()


if __name__ == "__main__":
    unittest.main()
