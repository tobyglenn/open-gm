"""Regression checks for interrupted sync, helper pairing and platform boundaries."""
from datetime import date, datetime, timedelta
import os
from pathlib import Path
import tempfile
from unittest import TestCase
from unittest.mock import MagicMock, patch

import requests

import accounts
import history
from api_client import SpeedianceClient, SpeedianceAuthError, SpeedianceProtocolError
from gm_features import HelperClient
from gm_store import GMStore


class ReleaseChecks(TestCase):
    def setUp(self):
        data = tempfile.TemporaryDirectory()
        self.addCleanup(data.cleanup)
        self.db = str(Path(data.name) / "test.db")
        self.vault = accounts.Vault(os.urandom(32))
        self.store = GMStore(self.db, vault=self.vault)
        self.client = SpeedianceClient(base_dir=None)
        self.client.credentials.update(token="fake-token", user_id="fixture")
        self.client.session = MagicMock()

    def response(self, data, code=0, status=200):
        r = MagicMock(status_code=status)
        r.json.return_value = {"code":code,"data":data}
        r.request.headers = {"Token":"private"}
        self.client.session.request.return_value = r
        return r

    def test_malformed_list_is_not_an_empty_account_or_a_successful_sync(self):
        for bad in [None, {}, [None], ["not a record"]]:
            self.response(bad)
            with self.assertRaises(SpeedianceProtocolError):
                self.client.get_user_workouts()
            with self.assertRaises(SpeedianceProtocolError):
                history.sync(self.client, self.store)
            self.assertIsNone(self.store.get_setting("history_synced_to"))

    def test_pending_sets_do_not_starve_older_sessions(self):
        today = date.today()
        stamp = lambda day: int(datetime.combine(day, datetime.min.time()).timestamp())
        self.store.set_setting("history_synced_to", today.isoformat())
        self.client.get_training_records = lambda *_: [
            {"type":5,"trainingId":"new","startTimestamp":stamp(today) * 1000},
            {"type":5,"trainingId":"old","startTimestamp":stamp(today - timedelta(days=1))}]
        self.client.get_library = lambda: []
        sets = [{"actionLibraryGroupId": 44, "finishedReps":[{"finishedCount": 2,"capacity":60}]}]
        self.client.get_training_detail = lambda i, _: [] if i == "new" else sets
        first = history.sync(self.client, self.store, max_details=1)
        self.assertEqual((first["read"], first["remaining"], first["waiting"]), (0,1,1))
        second = history.sync(self.client, self.store, max_details=1)
        self.assertEqual((second["read"], second["remaining"], second["waiting"]), (1,0,1))
        self.assertEqual(self.store.list_session_sets()[0]["weight"], 30)
        self.client.get_training_detail = lambda *_: sets
        self.assertEqual(history.sync(self.client, self.store)["waiting"],0)
        self.assertEqual(history.sync(self.client, self.store)["read"],0)
        self.assertEqual(len(self.store.list_session_sets()),2)

    def test_bad_or_interrupted_detail_stays_pending(self):
        before = (date.today() - timedelta(days=1)).isoformat()
        self.store.set_setting("history_synced_to", before)
        self.client.get_training_records = lambda *_: [{"type":5, "trainingId":1, "startTimestamp":int(datetime.now().timestamp())}]
        self.client.get_library = lambda: []
        for failure in [None, {"error":""}, [{"finishedReps":{}}]]:
            self.client.get_training_detail = lambda *_: failure
            with self.assertRaises(SpeedianceProtocolError):
                history.sync(self.client, self.store)
            self.assertEqual(len(self.store.list_sessions(pending=True)),1)
            self.assertEqual(self.store.get_setting("history_synced_to"), before)

    def test_never_resend_a_mutation_on_unauthorized(self):
        self.response({}, code=91)
        self.client._relogin_from_environment = MagicMock(return_value=True)
        with self.assertRaises(SpeedianceAuthError):
            self.client.schedule_workout("2030-12-05","T5",1)
        self.client.session.request.assert_called_once()
        self.client._relogin_from_environment.assert_not_called()
        self.assertNotIn("private", str(self.client.last_debug_info))

    def test_helper_pairing_migration(self):
        self.store.set_setting("helper", {"host":"127.0.0.1", "port":8765, "token":"test-value"})
        reopened = GMStore(self.db, vault=self.vault)
        self.assertEqual(reopened.helper_config()["token"], "test-value")
        self.assertNotIn("test-value", str(reopened.get_setting("helper")))
        self.assertFalse(GMStore(self.db, vault=accounts.Vault(os.urandom(32))).helper_config()["token"])

    def test_direct_helper_refuses_redirects_and_invalid_destinations(self):
        with patch("requests.Session.request", return_value=MagicMock(status_code=302)) as send:
            target = HelperClient("http://127.0.0.1:8765", "fixture")
            with self.assertRaisesRegex(RuntimeError, "address changed"):
                target.get_state()
            self.assertFalse(send.call_args.kwargs["allow_redirects"])
            for pair in [(-1.0, .5), (0.5, 1.01), (0.0, float("nan")), (True, 1.0)]:
                with self.assertRaises(ValueError):
                    target.send_tap(*pair)
            for u in ["https://example.org", "http://127.0.0.1@192.168.1.20", "http://192.168.1.20/extra", "http://192.168.1.1:0", "http://127.0.0.1?query"]:
                with self.assertRaises(ValueError):
                    HelperClient(u,"test")
            with patch("socket.gethostbyname",return_value="203.0.113.1"), self.assertRaises(ValueError):
                HelperClient("http://trainer.local","test")
            send.assert_called_once()

    def test_environment_token_is_only_used_with_its_own_address(self):
        with patch.dict(os.environ, {"GM_HELPER_HOST":"192.168.1.33", "GM_HELPER_TOKEN":"first-target"}):
            with self.assertRaises(ValueError):
                HelperClient.from_config({"host":"192.168.1.34"})
            self.assertEqual(HelperClient.from_config({}).base_url,"http://192.168.1.33:8765")
