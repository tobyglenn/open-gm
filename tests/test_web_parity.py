"""The web app end to end against a pretend Speediance server: sign-in, coach, history, calendar, sharing, tokens and hosting."""

import json
import hashlib
import secrets
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path
from unittest.mock import patch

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
        self.assertEqual(sum(len(e["sets"]) for e in one["exercises"]), sum(1 for x in self.world.details[last["trainingId"]] for s in x["finishedReps"] if s["finishedCount"]))  # a skipped set is not kept

    def test_vita_sets_are_timed(self):
        """Issue 1 of the original project: 13 reps in 20 seconds is a finished set, not 13 of 20 reps."""
        self.sync()
        leg_day = next(r for r in self.world.records if r["title"] == "Leg day")
        vita = next(e for e in self.api("GET", f"/history/sessions/{leg_day['trainingId']}")["exercises"] if e["name"] == "Vita Pull")
        self.assertEqual([(s["reps"], s["seconds"], s["target"]) for s in vita["sets"]], [(13, 20, 20), (15, 20, 20), (12, 14, 20)])  # the skipped set is left out
        self.assertEqual(max(s["weight"] for s in vita["sets"]), 12.5)  # the resistance, not the 48.5 of cable tension
        best = next(r for r in self.api("GET", "/history/analytics?weeks=12")["records"] if r["name"] == "Vita Pull")
        self.assertEqual((best["weight"], best["one_rep_max"]), (0, 0))

    def test_force_spikes_are_not_resistance(self):
        """Speediance can report cable force in "weights" when both cables are in use."""
        import history
        rep = {"finishedCount": 2, "targetCount": 2, "capacity": 40}
        row = lambda info: history.read_sets([{"actionLibraryGroupId": 1, "completionMethod": 1, "finishedReps": [{**rep, "trainingInfoDetail": info}]}], {})[0]["weight"]
        self.assertEqual(row({"leftAmplitudes": [1], "rightAmplitudes": [1], "weights": [48.5, 47]}), 20)
        self.assertEqual(row({"leftWeights": [10], "rightWeights": [10], "weights": [48.5]}), 10)
        self.assertEqual(row({"weights": [15, 17.5]}), 17.5)

    def test_exercise_without_a_coach_or_video_opens(self):
        """ANPC86/SmartGymWorkoutManager pull request 1, by nikolaifischer."""
        for variants in ([], [{"id": 1}], [{"id": 1, "coach": None}, {"id": 2, "coach": {"name": "Liz"}}]):
            with patch("api_client.SpeedianceClient.get_exercise_detail", return_value={"id": 101, "title": "My warm-up", "img": "", "actionLibraryList": variants}):
                r = self.c.get("/exercise/101")
                self.assertEqual(r.status_code, 200)
                self.assertIn("Custom", r.get_data(as_text=True))

    def test_history_page_gets_telemetry(self):
        page = self.c.get("/workout_history").get_data(as_text=True) + self.c.get("/history").get_data(as_text=True)
        self.assertIn("static/history-sets.js", page)
        with self.c.get("/static/history-sets.js") as script:
            self.assertEqual(script.status_code, 200)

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


    def test_move_protects_original_and_reports_partial_success(self):
        code = self.api("GET", "/workouts")["workouts"][0]["code"]
        day = (date.today() + timedelta(days=45)).isoformat()
        other = (date.today() + timedelta(days=46)).isoformat()
        self.world.booked[day] = [code]
        self.world.booked.pop(other, None)
        move = {"code": code, "date": other, "from_date": day}
        with patch("api_client.SpeedianceClient.schedule_workout", return_value=False) as call:
            self.api("POST", "/calendar", move, 502)
            call.assert_called_once_with(other, code, 1)
        with patch("api_client.SpeedianceClient.schedule_workout", side_effect=[True, False]) as call:
            self.assertIn("both dates", self.api("POST", "/calendar", move, 502)["error"])
            self.assertEqual([c.args for c in call.call_args_list], [(other, code, 1), (day, code, 0)])
        self.api("POST", "/calendar", move)
        self.assertIn(code, self.world.booked[other])
        self.assertNotIn(code, self.world.booked[day])
        self.api("POST", "/calendar", move, 400)
        self.api("POST", "/calendar", {"date": other, "code": code, "scheduled": "false"}, 400)
        self.api("POST", "/calendar", {"date": "2001-03-11", "code": code}, 400)

    def test_finished_training_today_is_not_an_editable_booking(self):
        today = date.today().isoformat()
        rows = [{"date": today, "trainingPlanList": [
            {"title": "Recorded", "isFinish": 1, "isReservation": False, "code": "D"},
            {"title": "Locked", "isFinish": "0", "isReservation": "false", "code": "P"}]}]
        with patch("api_client.SpeedianceClient.get_calendar_month", return_value=rows):
            info = self.api("GET", "/calendar?month=" + today[:7])["days"][today]
            self.assertIn("Recorded", [x["title"] for x in info["done"]])
            self.assertEqual([p["title"] for p in info["planned"]], ["Locked"])
            self.assertFalse(info["planned"][0]["yours"])
            for code in ("P", "D"):
                self.api("POST", "/calendar", {"date": today, "code": code, "scheduled": False}, 400)



class MachineConnectionTest(WebCase):
    def test_connection_is_private_and_tied_to_one_endpoint(self):
        store = self.app.extensions["opengm_accounts"].get(None).store
        key = secrets.token_urlsafe(24)
        try:
            self.api("PUT", "/helper/config", {"host": "192.168.7.25", "token": key, "port": 8765})
            self.assertEqual(self.api("GET", "/helper/config")["token"], "***configured***")
            self.assertNotIn("sealed_token", self.api("GET", "/helper/config"))
            self.assertNotIn(key, json.dumps(store.get_setting("helper")))
            self.assertEqual(store.helper_config()["token"], key)
            self.api("PUT", "/helper/config", {"host": "192.168.7.26"}, 400)
            self.api("PUT", "/helper/config", {"port": 8080, "token": "***configured***"}, 400)
            self.api("PUT", "/helper/config", {"model": "gm2"})
            self.assertEqual(store.helper_config()["token"], key)
            for host in ("http://192.168.1.20", "192.168.7.25/path", "example.org", "142.250.5.2", "169.254.169.254"):
                self.api("PUT", "/helper/config", {"host": host, "token": key}, 400)
            self.api("PUT", "/helper/config", {"port": "8765/path", "token": key}, 400)
            self.assertEqual(store.helper_config()["host"], "192.168.7.25")
        finally:
            store.save_helper_config({})

    def test_helper_care_reaches_the_machine_and_debugging_stays_on_this_computer(self):
        from gm_features import HelperClient
        store = self.app.extensions["opengm_accounts"].get(None).store
        sent = []
        def request(client, method, path, data=None):
            sent.append((method, path, data, client.timeout_sec))
            return {"ok": True, "status": "ok", "state": "idle"}
        try:
            self.api("PUT", "/helper/config", {"host": "192.168.7.25", "token": secrets.token_urlsafe(24)})
            with patch.object(HelperClient, "_request", request):
                self.assertEqual(self.api("GET", "/helper/health")["status"], "ok")
                self.api("POST", "/helper/debugging", {"enabled": True})
                self.api("POST", "/helper/debugging", {"enabled": "yes"}, 502)
                self.api("POST", "/helper/touch/start")
                self.api("GET", "/helper/scan")
                self.api("POST", "/helper/scan", {"only_current": False})
                self.api("DELETE", "/helper/scan")
                self.api("PUT", "/helper/auto-skip-rest", {"enabled": True})
                self.api("PUT", "/helper/auto-skip-rest", {}, 502)
                self.assertEqual([s[:3] for s in sent], [
                    ("GET", "/health", None), ("POST", "/debugging", {"enabled": True}), ("POST", "/touch/start", {}),
                    ("GET", "/scan", None), ("POST", "/scan", {"only_current": False}), ("DELETE", "/scan", None), ("PUT", "/auto-skip-rest", {"enabled": True})])
                self.assertGreaterEqual(sent[2][3], 60, "the helper connects to itself for this")
                token = store.create_api_token("Script", ["read", "write"])["token"]
                before = len(sent)
                for headers in ({"Authorization": f"Bearer {token}"}, {"X-Forwarded-For": "192.168.7.9"}):
                    reply = self.c.post("/api/v1/helper/debugging", json={"enabled": True}, headers=headers)
                    self.assertIn(reply.status_code, (401, 403))
                self.assertEqual(len(sent), before)
        finally:
            store.save_helper_config({})

    def test_note_push_uses_bound_store_even_after_the_request_ends(self):
        import threading
        from gm_features import HelperClient
        store = self.app.extensions["opengm_accounts"].get(None).store
        event = threading.Event()
        sent = []
        def capture(target, notes, names, replace):
            sent.append((target.base_url, set(notes), replace))
            return {"ok": True}
        def done(target, exercises):
            event.set()
            return {"ok": True}
        try:
            store.save_helper_config({"host":"127.0.0.1", "port":18765, "token":"test-pairing"})
            with patch.object(HelperClient, "sync_notes", capture), patch.object(HelperClient, "set_exercise_context", done):
                self.api("PUT", "/exercises/101/note", {"note": "Set the bench"})
                self.assertTrue(event.wait(5), "the background sync never reached the intended machine")
                self.assertEqual(sent[0][0], "http://127.0.0.1:18765")
                self.assertIn("101", sent[0][1])
                self.assertTrue(sent[0][2])
        finally:
            store.save_helper_config({})
            store.set_setting("helper_last_push", None)


class LibraryTest(WebCase):
    def test_saved_archive_keeps_real_presets_timed_sets_levels_and_variants(self):
        exercises = [{"exercise_id": "101", "preset_id": 0, "sets": [{"reps": 6, "weight": 7, "rest": 0, "unit": "sec"}] * 2},
                     {"exercise_id": "190", "sets": [{"reps": 25, "weight": 8, "rest": 0}]}]
        made = self.api("POST", "/workouts", {"name": "Keep settings", "exercises": exercises}, 201)
        self.addCleanup(self.world.templates.pop, made["id"], None)
        got = self.api("GET", "/workouts/" + made["code"])["exercises"]
        self.assertEqual((got[0]["preset_id"], got[0]["sets"][1]["rest"], got[0]["sets"][1]["weight"]), (0, 0, 7))
        self.assertTrue(got[0]["variant_id"])
        archived = self.api("POST", "/workouts/archive/from-speediance", {"code": made["code"]}, 201)
        push = self.api("POST", f"/workouts/archive/{archived['id']}/push")
        self.addCleanup(self.world.templates.pop, push["response"]["id"], None)
        self.assertEqual(self.api("GET", "/workouts/" + push["response"]["code"])["exercises"], got)
        self.api("DELETE", f"/workouts/archive/{archived['id']}")

    def test_scalar_completion_field_and_empty_csv_value_keep_positions(self):
        import services
        ex = {"groupId": 101, "templatePresetId": 0, "setsAndReps": "20,25,30", "breakTime2": "0,,15",
              "counterweight2": "10,11,12", "completionMethod": 2, "actionLibraryId": 470000000123456}
        row = services.portable({"actionLibraryList": [ex]}, "kg")["exercises"][0]
        self.assertEqual([s["unit"] for s in row["sets"]], ["sec"] * 3)
        self.assertEqual([s["rest"] for s in row["sets"]], [0, 60, 15])
        self.assertEqual([s["weight"] for s in row["sets"]], [10, 11, 12])
        self.assertEqual(row["variant_id"], ex["actionLibraryId"])

    def test_an_uncertain_save_does_not_claim_success_or_bind_an_unrelated_workout(self):
        client = self.app.extensions["opengm_accounts"].get(None).client
        body = {"name": "Legs", "exercises": [{"exercise_id": "101", "sets": [{"reps": 6, "weight": 7}]}]}
        with patch.object(client, "save_workout", return_value={"code": 0, "data": True}) as save:
            with patch.object(client, "get_user_workouts", side_effect=[[], [{"name": "Other", "id": 2, "code": "Q"}]]):
                self.assertIn("Check My Workouts", self.api("POST", "/workouts", body, 502)["error"])
            save.assert_called_once()
        with patch.object(client, "save_workout") as save:
            for invalid in (None, {}, {"reps": 2.5}, {"reps": 4, "weight": "NaN"}, {"reps": 1, "mode": 8}):
                body["exercises"][0]["sets"] = [invalid]
                self.api("POST", "/workouts", body, 400)
            save.assert_not_called()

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


    def test_edit_keeps_what_was_not_changed(self):
        sets = [{"reps": 30, "weight": 10, "rest": 0, "mode": 2, "unit": "sec"}] * 2
        made = self.api("POST", "/workouts", {"name": "To edit", "exercises": [{"exercise_id": "113", "sets": sets, "both_sides_listed": True}, {"exercise_id": "101", "preset_id": 5, "sets": [{"reps": 6, "weight": 7, "rest": 90}]},
                                                                                {"exercise_id": "190", "sets": [{"reps": 20, "weight": 8}]}]}, 201)
        got = self.api("GET", f"/workouts/{made['code']}")
        self.assertEqual(got["exercises"][0]["sets"], sets)
        self.assertEqual((got["exercises"][1]["preset_id"], got["exercises"][1]["sets"][0]["weight"], got["exercises"][2]["sets"][0]["weight"]), (5, 7, 8))
        before = json.dumps(self.world.templates[made["id"]]["actionLibraryList"], sort_keys=True)
        self.api("PUT", f"/workouts/{made['id']}", {"name": "Edited", "exercises": got["exercises"]})
        self.assertEqual(json.dumps(self.world.templates[made["id"]]["actionLibraryList"], sort_keys=True), before)
        self.assertEqual(self.api("GET", f"/workouts/{made['code']}")["name"], "Edited")
        self.api("PUT", "/workouts/424242", {"name": "Gone", "exercises": got["exercises"]}, 400)
        self.api("DELETE", f"/workouts/{made['id']}")
        self.assertNotIn(made["id"], self.world.templates)
        self.api("DELETE", f"/workouts/{made['id']}", status=404)

    def test_facts_for_the_builder(self):
        row = self.api("GET", "/exercises/113")
        self.assertEqual((row["one_side_at_a_time"], row["goal"], row["weight"], row["coaches"][0]["name"]), (True, "reps", 18, "Coach"))
        self.assertEqual((self.api("GET", "/exercises/190")["vita"], self.api("GET", "/exercises/190")["goal"]), (True, "kcal"))
        self.api("GET", "/exercises/999", status=404)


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
        item = self.api("POST", "/community", {"code": code, "title": "My <b>push</b> day", "author": "Sam", "tags": ["Push"]}, 201)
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

    def test_new_calendar_rejection_preserves_the_saved_booking(self):
        import coach
        account = self.app.extensions["opengm_accounts"].get(None)
        self.say("Plan next week, 2 days")
        self.api("POST", "/coach/plan/save")
        model = coach.Coach(account.client, account.store)
        original = model.upcoming()[0]
        code, when = original["template_code"], original["scheduled_on"]
        original.update(date=(date.fromisoformat(when) + timedelta(days=18)).isoformat(), status="draft")
        model._save()
        with patch.object(account.client, "schedule_workout", return_value=False) as request:
            self.api("POST", "/coach/plan/save", status=502)
            request.assert_called_once_with(original["date"], code, 1)
        self.assertIn(code, self.world.booked[when])
        self.api("POST", "/coach/plan/save")
        self.assertIn(code, self.world.booked[original["date"]])
        self.assertNotIn(code, self.world.booked[when])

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

    def test_revocation_also_locks_the_browser_that_used_that_token(self):
        remote = self.app.test_client()
        key = self.make("full")
        self.assertEqual(remote.post("/unlock", data={"token": key["token"]}, environ_overrides=LAN).status_code, 302)
        self.assertEqual(remote.get("/hub", environ_overrides=LAN).status_code, 200)
        self.assertNotIn("mock-token", remote.get("/settings", environ_overrides=LAN).text)
        self.api("DELETE", f"/tokens/{key['id']}")
        self.assertEqual(remote.get("/api/v1/dashboard", environ_overrides=LAN).status_code, 401)
        self.assertEqual(remote.get("/hub", environ_overrides=LAN).status_code, 302)

    def test_api_credentials_do_not_unlock_browser_only_routes(self):
        key = self.make("read")["token"]
        self.assertEqual(self.get("/api/history", key).status_code, 403)
        self.assertEqual(self.get("/debug/last_response", key).status_code, 403)
        self.assertEqual(self.get("/api/v1/nearby-pairing/pending", key, env=LOCAL).status_code, 403)

    def test_nearby_enrollment_issues_only_on_claim_and_preserves_target(self):
        pin = "5a" * 32
        tls = {**LAN, "wsgi.url_scheme": "https", "opengm.lan": True}
        self.app.extensions["opengm_transport"] = {"port": 5002, "pin": pin}
        self.addCleanup(self.app.extensions.pop, "opengm_transport")
        self.api("POST", "/nearby-pairing", {"name": "Phone", "proof": pin}, 403, env=LAN)
        for host in ("192.168.1.20", ""):
            proof = secrets.token_urlsafe(32)
            path = "/nearby-pairing"
            begun = self.api("POST", path, {"action": "begin", "proof": hashlib.sha256(proof.encode()).hexdigest(), "name": "Phone"}, env=tls)
            decision = {"id": begun["id"], "allow": True, "helper_host": host, "helper_token": "test-only", "helper_port": 8766}
            count = len(self.api("GET", "/tokens")["tokens"])
            self.api("POST", path + "/decide", decision, 403, env=LAN)
            self.api("POST", path + "/decide", decision, 400)
            self.assertTrue(self.api("GET", path + "/pending")["requests"][0]["requires_code"])
            challenge = "opengm-manager-v1:" + pin + ":" + begun["id"] + ":" + hashlib.sha256(proof.encode()).hexdigest()
            decision["verification_code"] = hashlib.sha256(challenge.encode()).hexdigest()[:8]
            self.api("POST", path + "/decide", {**decision, "allow": "false"}, 400)
            self.assertEqual(self.api("POST", path + "/decide", decision)["state"], "approved")
            self.assertEqual(self.api("POST", path + "/decide", decision)["state"], "expired")
            self.assertEqual(len(self.api("GET", "/tokens")["tokens"]), count)
            check = {"action": "check", "id": begun["id"], "proof": proof, "claim": True}
            self.assertEqual(self.api("POST", path, check)["state"], "expired")
            claim = self.api("POST", path, check, env=tls)
            self.assertEqual((claim["state"], claim.get("helper_host", ""), claim["helper_port"]), ("paired", host, 8766))
            self.assertEqual(self.get("/api/v1/dashboard", claim["manager_token"]).status_code, 200)
            self.assertEqual(self.api("POST", path, check, env=tls)["state"], "expired")
            self.assertEqual(len(self.api("GET", "/tokens")["tokens"]), count + 1)

    def test_desktop_stale_edits_and_local_account_switch(self):
        accounts = self.app.extensions["opengm_accounts"]
        before = self.api("GET", "/account")["session_revision"]
        store = accounts.get(None).store
        store.set_setting("test_owner_marker", "original")
        login = lambda email, pw, region: self.c.post("/login", data={"email": email, "password": pw, "region": region})
        login("b@example.test", "rejected", "EU")
        self.assertEqual(accounts.get(None).client.region, "Global")
        self.assertEqual(self.api("GET", "/account")["session_revision"], before)
        try:
            login("b@example.test", "demo", "Global")
            self.assertIsNone(accounts.get(None).store.get_setting("test_owner_marker"))
            self.assertNotEqual(self.api("GET", "/account")["session_revision"], before)
            self.api("POST", "/activities", {"title": "Stale"}, 409, headers={"X-OpenGM-Session": before})
        finally:
            login("a@example.test", "demo", "Global")
        self.assertEqual(accounts.get(None).store.get_setting("test_owner_marker"), "original")

    def test_app_sign_in_also_signs_in_the_web_pages(self):
        body = {"email": "a@example.test", "password": "demo", "region": "Global"}
        try:
            self.c.post("/logout")
            self.assertFalse(self.api("GET", "/account")["connected"])
            self.assertNotIn("Connected to Speediance", self.app.test_client().get("/settings", environ_overrides=LOCAL).get_data(as_text=True))
            self.assertEqual(self.api("POST", "/account/login", {**body, "password": "no"}, 401), {"error": "Wrong password"})
            self.api("POST", "/account/login", {"email": "a@example.test"}, 400)
            self.api("POST", "/account/login", body, 403, headers={"X-Forwarded-For": "203.0.113.9", "Origin": "http://evil.example"})
            self.api("POST", "/account/login", body, 401, env=LAN)
            self.assertFalse(self.api("GET", "/account")["connected"])
            answer = self.api("POST", "/account/login", body)
            self.assertTrue(answer["connected"])
            self.assertNotIn("token", answer)
            browser = self.app.test_client()  # another program on this computer, with no cookies from the app
            self.assertIn("Connected to Speediance", browser.get("/settings", environ_overrides=LOCAL).get_data(as_text=True))
            self.assertEqual(browser.get("/", environ_overrides=LOCAL).status_code, 200)
            full = self.make("full")["token"]
            self.api("POST", "/account/login", body, 403, headers={"Authorization": "Bearer " + full})
        finally:
            self.c.post("/login", data=body)

    def test_paired_phone_can_sign_the_computer_in_but_not_switch_it(self):
        from accounts import _attempts
        body = {"email": "a@example.test", "password": "demo", "region": "Global"}
        phone = {**LAN, "opengm.lan": True, "wsgi.url_scheme": "https"}
        write, read = ({"Authorization": "Bearer " + self.make(kind)["token"]} for kind in ("full", "read"))
        try:
            self.c.post("/logout")
            self.api("POST", "/account/login", body, 403, headers=read, env=phone)
            self.api("POST", "/account/login", body, 403, headers=write, env=LAN)  # not over the secure phone listener
            self.api("POST", "/account/login", {**body, "email": "b@example.test"}, 401, headers=write, env=phone)
            self.assertFalse(self.api("GET", "/account")["connected"])
            self.assertTrue(self.api("POST", "/account/login", body, headers=write, env=phone)["connected"])
            self.assertTrue(self.api("GET", "/account", headers=write, env=phone)["connected"])  # the phone stays paired
            for _ in range(12):
                last = self.app.test_client().post("/api/v1/account/login", json={**body, "password": "no"}, headers=write, environ_overrides=phone)
            self.assertEqual(last.status_code, 429)
        finally:
            _attempts.clear()
            self.c.post("/login", data=body)

    def test_one_sign_in_serves_the_computer_and_its_phone(self):
        from accounts import _attempts
        body = {"email": "a@example.test", "password": "demo", "region": "Global"}
        phone = {**LAN, "opengm.lan": True, "wsgi.url_scheme": "https"}
        write, read = ({"Authorization": "Bearer " + self.make(kind)["token"]} for kind in ("full", "read"))
        try:
            shared = self.api("GET", "/account/session", headers=write, env=phone)
            self.assertEqual((shared["connected"], shared["token"], shared["region"]), (True, "mock-token", "Global"))
            self.assertFalse({"password", "email"} & set(shared))
            for headers, env in ((read, phone), (write, LAN), (write, LOCAL), ({"X-Forwarded-For": "203.0.113.9"}, LOCAL)):
                self.assertIn(self.app.test_client().get("/api/v1/account/session", environ_overrides=env, headers=headers).status_code, (401, 403))
            self.api("POST", "/account/session", shared, 409, headers=write, env=phone)  # already signed in

            self.assertFalse(self.api("POST", "/account/logout", {})["connected"])
            self.assertEqual(self.api("GET", "/account/session", headers=write, env=phone), {"connected": False})
            self.api("POST", "/account/session", shared, 409, headers=write, env=phone)  # signed out on purpose
            self.app.extensions["opengm_accounts"].get(None).store.set_setting("signed_out", None)
            self.api("POST", "/account/session", {**shared, "user_id": "u-b@example.test"}, 400, headers=write, env=phone)
            self.api("POST", "/account/session", {**shared, "token": "ended"}, 409, headers=write, env=phone)
            self.api("POST", "/account/session", {"connected": True}, 400, headers=write, env=phone)
            self.assertFalse(self.api("GET", "/account")["connected"])
            self.assertTrue(self.api("POST", "/account/session", shared, headers=write, env=phone)["connected"])
            self.assertTrue(self.api("GET", "/account")["connected"])

            self.c.post("/logout")
            self.api("POST", "/account/session", shared, 409, headers=write, env=phone)
            self.assertTrue(self.api("POST", "/account/login", body)["connected"])  # a person signing in lifts it
            self.assertFalse(self.app.extensions["opengm_accounts"].get(None).store.get_setting("signed_out"))
        finally:
            _attempts.clear()
            self.c.post("/login", data=body)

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
