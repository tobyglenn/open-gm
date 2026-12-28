"""Closed-loop profile, subscription, preview and one-time save checks. No AI network."""
from datetime import date
import json
import os
from pathlib import Path
import random
import sys
import tempfile
import unittest
from unittest.mock import patch

from flask import Flask
import accounts
import api_v1
import workout_builder as wb
from tools import mock_speediance

PLAN = dict(source="last", match="", exercises=[], percent=50, sets=0, reps=0, rest=-1)
BASE = "/api/v1/workout-builder/"
REQUEST = {"consent": True, "provider": "Claude", "prompt": "Repeat my last workout, custom at 50%."}


class BuilderTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        server, self.world = mock_speediance.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        env = patch.dict(os.environ, {"OPENGM_DATA_DIR": tmp.name, "NO_PROXY": "*",
                                     "SPEEDIANCE_BASE_URL": f"http://127.0.0.1:{server.server_port}"}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        app = Flask(__name__)
        app.testing = True
        self.addCleanup(setattr, accounts, "_shared", accounts._shared)
        profiles = accounts.install(app)
        self.client = profiles.get(None).client
        self.db = profiles.get(None).store
        self.client.update_settings(token="mock-token", unit=0)
        app.register_blueprint(api_v1.create_api_v1_blueprint(self.client, self.db))
        self.c = app.test_client()
        self.phone = self.device()
        self.world.finish(date.today(), "Private title", ["Barbell Bench Press", "Single Arm Row"], 0, random.Random(4))
        sets = self.world.details[self.world.records[-1]["trainingId"]][0]["finishedReps"]
        for row, weight in zip(sets, [40, 36, 32]):
            row["trainingInfoDetail"]["weights"] = [weight] * row["finishedCount"]
        self.cli = self.folder / "claude"
        self.cli.write_text(f"#!{sys.executable}\n" + '''
import json,os,sys
assert "ANTHROPIC_API_KEY" not in os.environ
if sys.argv[1] == "auth":
 print(json.dumps(dict(loggedIn=True,authMethod="claude.ai",apiProvider="firstParty",subscriptionType="pro")))
else:
 assert "--restricted" in sys.argv and sys.argv[sys.argv.index("--tools")+1]==""
 prompt=sys.stdin.read()
 assert "Private title" not in prompt and "Barbell Bench Press" not in prompt and "mock-token" not in prompt
 print(json.dumps({"structured_output": ''' + repr(PLAN) + '''}))
''')
        self.cli.chmod(0o700)
        binary = patch.object(wb, "_binary", return_value=str(self.cli))
        binary.start()
        self.addCleanup(binary.stop)
        if os.name == "nt":
            for name, result in (("connected", True), ("interpret", PLAN)):
                mock = patch.object(wb, name, return_value=result)
                mock.start()
                self.addCleanup(mock.stop)

    def device(self, scopes=None):
        raw = self.db.create_api_token("test", scopes)["token"]
        return {"headers": {"Authorization": "Bearer " + raw}, "base_url": "https://localhost",
                "environ_overrides": {"opengm.lan": True}}

    def enable(self):
        reply = self.c.put(BASE+"providers", json={"provider": "Claude"})
        self.assertEqual(reply.status_code, 200, reply.data)
        self.assertTrue(reply.json["enabled"])

    def draft(self):
        result = self.c.post(BASE+"draft", json=REQUEST, **self.phone)
        self.assertEqual(result.status_code, 200, result.data)
        return result.json

    def test_subscription_gate_and_consent(self):
        self.assertFalse(self.c.get(BASE+"status", **self.phone).json["enabled"])
        self.assertEqual(self.c.post(BASE+"draft", json=REQUEST, **self.phone).status_code, 409)
        self.assertEqual(self.c.get(BASE+"status", **self.device(["read"])).status_code, 403)
        self.assertEqual(self.c.put(BASE+"providers", json={"provider": "Claude"}, **self.phone).status_code, 403)
        self.assertEqual(self.c.put(BASE+"providers", json={"provider": "Google Antigravity"}).status_code, 400)
        self.assertEqual(self.c.put(BASE+"providers", json={"provider": "/tmp/fake"}).status_code, 400)
        self.enable()
        with patch.object(wb, "interpret", side_effect=AssertionError):
            for change in [{"consent": 1}, {"prompt": ""}, {"prompt": "x"*2001}, {"provider": "ChatGPT"}]:
                self.assertGreaterEqual(self.c.post(BASE+"draft", json={**REQUEST, **change}, **self.phone).status_code, 400)
        with patch.object(wb, "connected", return_value=False):
            self.assertFalse(self.c.get(BASE+"status", **self.phone).json["enabled"])
            self.assertEqual(self.c.post(BASE+"draft", json=REQUEST, **self.phone).status_code, 409)
        with patch.dict(self.client.credentials, token=""):
            self.assertFalse(self.c.get(BASE+"status", **self.phone).json["enabled"])

    def test_custom_half_confirm_and_read_back(self):
        self.enable()
        before = len(self.world.templates)
        p = self.draft()
        self.assertEqual(before, len(self.world.templates))
        self.assertEqual([s["weight"] for s in p["exercises"][0]["sets"]], [20, 18, 16])
        self.assertEqual(len(p["exercises"][1]["sets"]), 6)
        self.assertTrue(all(e["preset_id"] == -1 for e in p["exercises"]))
        body = {"draft_id": p["draft_id"]}
        self.assertEqual(self.c.post(BASE+"save", json={**body, "exercises": []}, **self.phone).status_code, 400)
        self.assertEqual(self.c.post(BASE+"save", json=body, **self.device()).status_code, 400)
        receipt = self.c.post(BASE+"save", json=body, **self.phone)
        self.assertEqual(receipt.status_code, 200, receipt.data)
        saved = self.client.get_workout_detail(receipt.json["code"])["actionLibraryList"]
        self.assertEqual(saved[0]["templatePresetId"], -1)
        self.assertEqual(saved[0]["weights"], "20.0,18.0,16.0")
        self.assertEqual(saved[1]["leftRight"], "1,2,1,2,1,2")
        self.assertEqual(self.c.post(BASE+"save", json=body, **self.phone).status_code, 400)
        self.assertEqual(before + 1, len(self.world.templates))

    def test_disconnect_invalidates_preview(self):
        self.enable()
        body = {"draft_id": self.draft()["draft_id"]}
        self.c.put(BASE+"providers", json={"provider": ""})
        self.enable()
        self.assertEqual(self.c.post(BASE+"save", json=body, **self.phone).status_code, 400)
        with patch.object(wb, "interpret", return_value={**PLAN, "percent": 100}):
            self.assertEqual(self.c.post(BASE+"draft", json=REQUEST, **self.phone).status_code, 400)

    def test_narrow_or_unsafe_requests(self):
        for change in [{"sets": True}, {"percent": 150}, {"percent": 0}, {"reps": -2}, {"code": "no"}, {"source": "unsupported"}]:
            with self.assertRaises(ValueError):
                wb.validate({**PLAN, **change})
        self.enable()
        self.draft()
        draft = wb.build(self.client, self.db, {**PLAN, "source": "exercises", "exercises": ["Single Arm Row"], "sets": 2, "rest": 0})
        self.assertEqual(len(draft["exercises"][0]["sets"]), 4)
        self.assertEqual(draft["exercises"][0]["sets"][0]["rest"], 0)
        with self.assertRaises(ValueError):
            wb.build(self.client, self.db, {**PLAN, "percent": 1})
        with self.assertRaises(ValueError):
            wb.build(self.client, self.db, {**PLAN, "source": "named", "match": "missing"})

    def test_helper_default_persistence_and_pairing_code(self):
        url = "/api/v1/helper/config"
        self.assertIs(self.c.get(url).json["encrypted"], False)
        self.assertTrue(self.c.put(url, json=dict(host="127.0.0.1", token="test-private", encrypted=True)).json["encrypted"])
        self.assertEqual(self.c.put(url, json={"encrypted": "false"}).status_code, 400)
        self.assertEqual(self.c.put(url, json={"host": "192.168.1.2"}).status_code, 400)
        self.assertTrue(self.c.put(url, json={"port": 8765}).json["encrypted"])
        self.assertNotIn("test-private", str(self.c.get(url).json))
        self.assertIs(self.c.put(url, json={"encrypted": False}).json["encrypted"], False)

    def test_draft_ttl_and_binding(self):
        d = wb.Drafts()
        with patch.object(wb.time, "monotonic", return_value=42):
            key = d.add(("session", 1), {})["draft_id"]
            with self.assertRaises(ValueError):
                d.take(("session", 2), key)
        with patch.object(wb.time, "monotonic", return_value=945), self.assertRaises(ValueError):
            d.take(("session", 1), key)


@unittest.skipIf(os.name == "nt", "Executable fixtures use a POSIX shebang")
class ProviderProcessTests(unittest.TestCase):
    def test_chatgpt_and_google_contracts(self):
        with tempfile.TemporaryDirectory() as tmp:
            cli = Path(tmp) / "test-provider"
            cli.write_text(f"#!{sys.executable}\n" + '''
import json, os, sys
from pathlib import Path
assert not any(k in os.environ for k in ["OPENAI_API_KEY","ANTHROPIC_API_KEY","GEMINI_API_KEY"])
reply = ''' + repr(PLAN) + '''
args=sys.argv[1:]
if args[0]=="app-server":
 assert json.loads(input())["method"]=="initialize"
 print('{"id":0,"result":{}}',flush=True)
 assert json.loads(input())["method"]=="initialized"
 assert json.loads(input())["method"]=="account/read"
 print(json.dumps({"id":1,"result":{"account":{"type":"chatgpt","planType":"plus"}}}),flush=True)
elif args[0]=="login":
 print("Signed in as fixture (Google OAuth).")
elif args[0]=="usage":
 print(json.dumps({"status":"SUCCESS","command":{"data":{"groups":[{}]}}}))
else:
 assert "Repeat" not in " ".join(args)
 assert "Repeat" in sys.stdin.read()
 if args[0]=="exec":
  assert "--ignore-user-config" in args and "--ephemeral" in args and "read-only" in args
  assert "shell_tool" in args and "forced_login_method=\\"chatgpt\\"" in args
  Path(args[args.index("--output-last-message")+1]).write_text(json.dumps(reply))
 else:
  assert "--print" in args and "--sandbox" in args and "--mode" in args
  print(json.dumps({"status":"SUCCESS","response":json.dumps(reply)}))
''')
            cli.chmod(0o700)
            with patch.object(wb, "_binary", return_value=str(cli)), patch.dict(os.environ, OPENAI_API_KEY="fixture"):
                for provider in ("ChatGPT", "Google Antigravity"):
                    self.assertTrue(wb.connected(provider))
                    self.assertEqual(wb.interpret(provider, REQUEST["prompt"]), PLAN)
                cli.write_text(f"#!{sys.executable}\nprint('sensitive fixture text')\n")
                self.assertFalse(wb.connected("ChatGPT"))
                with self.assertRaisesRegex(ValueError, "^No usable plan"):
                    wb.interpret("Google Antigravity", REQUEST["prompt"])
