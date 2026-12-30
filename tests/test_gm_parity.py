"""Comprehensive tests for Open GM Manager parity features, MCP server, and mock Wi-Fi bridge."""

import json
import os
import sys
import tempfile
import threading
import unittest
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from gm_features import (
    HelperClient,
    VoiceCommandParser,
    build_calendar_ics,
    build_csv,
    build_garmin_tcx,
    build_home_assistant_payload,
    compute_auto_extra_weight,
    compute_dashboard_stats,
    describe_nutrition,
)
from gm_store import GMStore, MAX_NOTE_LENGTH
from mcp_server import OpenGMMCPServer
from nearby_pairing import NearbyPairingBroker
from bridge.gm_wifi_bridge import start_mock_server

try:
    from flask import Flask
    from api_v1 import create_api_v1_blueprint
    HAS_FLASK = True
except ImportError:
    HAS_FLASK = False


class TestVoiceCommandParser(unittest.TestCase):
    def setUp(self):
        self.parser = VoiceCommandParser()

    def test_wake_word_and_chained_command(self):
        res = self.parser.parse(
            "Fred, Change 5 to 10 pounds and then Turn on",
            mode="free_lift",
            wake_word_enabled=True,
        )
        self.assertTrue(res["matched"])
        self.assertTrue(res["wake_word_matched"])
        self.assertEqual([a["action"] for a in res["actions"]], ["change_weight", "turn_on"])
        self.assertEqual(res["actions"][0]["params"]["to_weight"], 10.0)
        self.assertEqual(res["actions"][0]["params"]["unit"], "lbs")

    def test_wake_word_required_rejects_without_prefix(self):
        res = self.parser.parse("turn on", mode="free_lift", wake_word_enabled=True)
        self.assertFalse(res["matched"])
        self.assertEqual(res["reason"], "missing_wake_word")

    def test_free_lift_vs_guided_modes(self):
        self.assertTrue(self.parser.parse("cancel turn off", mode="free_lift")["matched"])
        self.assertFalse(self.parser.parse("cancel turn off", mode="guided")["matched"])
        self.assertTrue(self.parser.parse("15 more seconds", mode="guided")["matched"])
        self.assertFalse(self.parser.parse("15 more seconds", mode="free_lift")["matched"])
        self.assertFalse(self.parser.parse("turn left", mode="free_lift", ring_mode=False)["matched"])
        self.assertTrue(self.parser.parse("turn left", mode="free_lift", ring_mode=True)["matched"])

    def test_pilates_bands_duplicates_and_custom_keyword(self):
        res = self.parser.parse(
            "Add Yellow Yellow Blue Orange Koala",
            mode="pilates",
            band_keyword="koala",
        )
        self.assertTrue(res["matched"])
        act = res["actions"][0]
        self.assertEqual(act["action"], "add_band")
        self.assertEqual(act["params"]["bands"], ["yellow", "yellow", "blue", "orange"])
        self.assertEqual(act["params"]["max_kg"], 30.0)

        set_res = self.parser.parse("Set Pink Blue Orange Band", mode="pilates")
        self.assertEqual(set_res["actions"][0]["action"], "set_bands")
        self.assertEqual(set_res["actions"][0]["params"]["bands"], ["pink", "blue", "orange"])
        self.assertFalse(self.parser.parse("cancel command", mode="pilates")["matched"])
        self.assertFalse(
            self.parser.parse("15 more seconds", mode="pilates", guided_pilates=False)["matched"]
        )

    def test_rowing_levels(self):
        res = self.parser.parse("add 2 levels", mode="rowing")
        self.assertTrue(res["matched"])
        self.assertEqual(res["actions"][0]["action"], "add_levels")
        self.assertEqual(res["actions"][0]["params"]["delta"], 2)

    def test_custom_phrase_override(self):
        res = self.parser.parse(
            "engage beast mode",
            mode="free_lift",
            custom_phrases={"engage beast mode": "turn_on"},
        )
        self.assertTrue(res["matched"])
        self.assertEqual(res["actions"][0]["action"], "turn_on")
        self.assertTrue(res["actions"][0]["custom"])


class TestStoreAndFeatures(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db_path = os.path.join(self.tmp.name, "gm_test.db")
        self.store = GMStore(self.db_path)

    def tearDown(self):
        self.tmp.cleanup()

    def test_archive_exceeds_50_limit_and_reorders(self):
        ids = []
        for i in range(55):
            w = self.store.save_archived_workout(
                f"Workout {i}",
                [{"groupId": 100 + i, "sets": [{"reps": 10, "weight": 20}]}],
                coach_voice="liz",
            )
            ids.append(w["id"])
        all_w = self.store.list_archived_workouts()
        self.assertEqual(len(all_w), 55)
        reordered = self.store.reorder_archived_workouts([ids[54], ids[0]])
        self.assertEqual(reordered[0]["id"], ids[54])

    def test_superset_and_giant_set_validation(self):
        w = self.store.save_archived_workout(
            "Push Superset",
            [{"groupId": 1}, {"groupId": 2}, {"groupId": 3}],
            set_groups=[{"type": "superset", "exercise_indices": [0, 1]}],
        )
        self.assertEqual(w["set_groups"][0]["type"], "superset")
        with self.assertRaises(ValueError):
            self.store.update_workout_set_groups(w["id"], [{"type": "giant", "exercise_indices": [0, 1]}])

    def test_notes_max_length_and_prefs(self):
        p = self.store.set_exercise_pref("101", exercise_name="Bench", is_favorite=True, note="Keep elbows 45 deg")
        self.assertTrue(p["is_favorite"])
        self.assertEqual(self.store.get_notes_map()["101"], "Keep elbows 45 deg")
        with self.assertRaises(ValueError):
            self.store.set_exercise_pref("101", note="x" * (MAX_NOTE_LENGTH + 1))

    def test_auto_extra_weight_barbell_vs_non_barbell(self):
        cfg = {
            "enabled": True,
            "target_pct": 50.0,
            "barbell_min": 5.0,
            "barbell_max": 30.0,
            "non_barbell_min": 2.0,
            "non_barbell_max": 10.0,
            "unit": "lbs",
        }
        self.assertEqual(compute_auto_extra_weight(100, "barbell", cfg)["extra_weight"], 30.0)
        self.assertEqual(compute_auto_extra_weight(6, "barbell", cfg)["extra_weight"], 5.0)
        self.assertEqual(compute_auto_extra_weight(40, "dumbbell", cfg)["extra_weight"], 10.0)

    def test_exports_ics_csv_garmin_ha_and_nutrition(self):
        today = date.today().isoformat()
        act = self.store.add_activity(
            "strength",
            "Upper A, Heavy",
            today,
            duration_min=45,
            calories=320,
            volume=12000,
            payload={"muscle_sets": {"chest": 6}, "top_weights": {"Bench": 185}},
        )
        ics = build_calendar_ics([{"date": today, "title": act["title"], "uid": "u1"}])
        self.assertIn("BEGIN:VCALENDAR", ics)
        self.assertIn("Upper A\\, Heavy", ics)
        csv_text = build_csv([act], ["title", "duration_min"])
        self.assertIn("Upper A, Heavy", csv_text)
        tcx = build_garmin_tcx([act])
        self.assertIn("<TrainingCenterDatabase", tcx)
        dash = compute_dashboard_stats([act])
        self.assertEqual(dash["stats"]["streak_days"], 1)
        self.assertEqual(dash["stats"]["prs"]["Bench"], 185.0)
        ha = build_home_assistant_payload(dash, {"mode": "free_lift", "weight_value": 50})
        self.assertEqual(ha["sensors"]["sensor.opengm_machine_weight"], 50)
        meal = describe_nutrition("2 eggs and toast with coffee")
        self.assertEqual(meal["calories"], 240.0)

    def test_api_token_hashing_and_verification(self):
        created = self.store.create_api_token("Claude")
        self.assertTrue(created["token"].startswith("gm_"))
        self.assertIsNotNone(self.store.verify_api_token(created["token"]))
        self.assertIsNone(self.store.verify_api_token("gm_wrong"))
        self.assertTrue(self.store.revoke_api_token(created["id"]))
        self.assertIsNone(self.store.verify_api_token(created["token"]))

    def test_mcp_server_protocol(self):
        srv = OpenGMMCPServer(self.store)
        init = srv.handle_request({"jsonrpc": "2.0", "id": 1, "method": "initialize"})
        self.assertEqual(init["result"]["serverInfo"]["name"], "open-gm-manager")
        tools = srv.handle_request({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        self.assertGreaterEqual(len(tools["result"]["tools"]), 12)
        call = srv.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": {"name": "set_exercise_note", "arguments": {"exercise_id": "202", "note": "Slow eccentric"}},
            }
        )
        self.assertIn("Slow eccentric", call["result"]["content"][0]["text"])
        res = srv.handle_request(
            {"jsonrpc": "2.0", "id": 4, "method": "resources/read", "params": {"uri": "opengm://calendar.ics"}}
        )
        self.assertIn("BEGIN:VCALENDAR", res["result"]["contents"][0]["text"])

    def test_mock_helper_bridge_end_to_end(self):
        server, _mock = start_mock_server("127.0.0.1", 0, token="secret-test")
        port = server.server_address[1]
        t = threading.Thread(target=server.serve_forever, daemon=True)
        t.start()
        try:
            client = HelperClient(f"http://127.0.0.1:{port}", token="secret-test")
            self.assertTrue(client.health()["mock"])
            client.sync_notes({"101": "Pause 1s on chest"})
            client.set_auto_extra_weight({"enabled": True, "target_pct": 50, "barbell_min": 5, "barbell_max": 30})
            self.assertFalse(client.get_state()["auto_skip_rest"]["enabled"])
            self.assertTrue(client.set_auto_skip_rest(True)["ok"])
            self.assertTrue(client.get_state()["auto_skip_rest"]["enabled"])
            for wrong in ("yes", 1, None):
                self.assertRaises(ValueError, client.set_auto_skip_rest, wrong)
            client.send_command("set_mode", {"mode": "eccentric"})
            client.send_command("change_weight", {"from_weight": 25, "to_weight": 50, "unit": "lbs"})
            client.send_command("turn_on")
            st = client.get_state()
            self.assertTrue(st["weight_on"])
            self.assertEqual(st["weight_value"], 50.0)
            self.assertEqual(st["extra_weight_value"], 25.0)
            self.assertEqual(st["active_note"], "Pause 1s on chest")
        finally:
            server.shutdown()
            server.server_close()

    @unittest.skipUnless(HAS_FLASK, "Flask not installed in this Python interpreter")
    def test_api_v1_endpoints_and_token_auth(self):
        app = Flask(__name__)
        app.register_blueprint(create_api_v1_blueprint(None, self.store))
        tc = app.test_client()
        self.assertEqual(tc.get("/api/v1/openapi.json").status_code, 200)
        tok = tc.post("/api/v1/tokens", json={"label": "test"}).get_json()["token"]
        self.assertEqual(tc.get("/api/v1/workouts/archive").status_code, 401)
        hdr = {"Authorization": f"Bearer {tok}"}
        created = tc.post("/api/v1/workouts/archive", headers=hdr, json={"name": "Leg Day", "exercises": []})
        self.assertEqual(created.status_code, 201)
        self.assertEqual(tc.get("/api/v1/calendar.ics", headers=hdr).status_code, 200)
        self.assertEqual(tc.get("/api/v1/exports/garmin.tcx", headers=hdr).status_code, 200)
        self.assertEqual(tc.post("/api/v1/voice/parse", headers=hdr, json={"utterance": "turn on"}).status_code, 200)

    def test_nearby_auto_pairing_flow(self):
        import hashlib, secrets
        broker = NearbyPairingBroker()
        raw_proof = secrets.token_urlsafe(32)
        proof_hash = hashlib.sha256(raw_proof.encode("ascii")).hexdigest()
        begun = broker.begin("Motorola Razr Ultra", proof_hash, "192.168.1.99")
        self.assertEqual(begun["state"], "pending")
        self.assertEqual(len(broker.pending_for_host()), 1)
        self.assertEqual(broker.check(begun["id"], raw_proof, "192.168.1.100")["state"], "expired")
        broker.decide(begun["id"], True, helper_port=18765, helper_token="dev-token")
        claimed = broker.check(begun["id"], raw_proof, "192.168.1.99", claim=True, issue_token=lambda name: "gm_test_tok")
        self.assertEqual(claimed["state"], "paired")
        self.assertEqual(claimed["manager_token"], "gm_test_tok")
        self.assertEqual(claimed["helper_port"], 18765)


if __name__ == "__main__":
    unittest.main()
