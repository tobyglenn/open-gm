"""Health import checks with invented data only."""
import tempfile
import unittest
from pathlib import Path
from gm_store import GMStore


class ImportTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.store = GMStore(str(Path(folder.name) / "health.db"))
        self.activity = {"external_id": "test-1", "activity_type": "walk", "title": "Walk", "activity_date": "2026-12-20",
                         "duration_min": 28, "started_at": "2026-12-20T14:18:00Z", "distance_m": 2150}
        self.measure = {"metric_key": "steps", "recorded_at": "2026-12-20T12:00:00Z", "value": 3000, "unit": "steps"}

    def test_retry_updates_only_own_provider(self):
        for source in ("apple_health", "health_connect"):
            self.store.import_health(source, [self.measure], [self.activity])
        self.store.import_health("health_connect", [{**self.measure, "value": 4000}], [{**self.activity, "duration_min": 30}])
        self.assertEqual({r["source"]: r["duration_min"] for r in self.store.list_activities()},
                         {"apple_health": 28, "health_connect": 30})
        with self.store._conn() as conn:
            self.assertEqual(dict(conn.execute("SELECT source,value FROM health_metrics")), {"apple_health":3000,"health_connect":4000})

    def test_bad_records_do_not_erase_a_synced_workout(self):
        self.store.import_health("apple_health", [self.measure], [self.activity])
        invalid = [None, [], False, {"external_id":"test-1"}, {**self.activity,"activity_date":"tomorrow"},
                   {**self.activity,"duration_min":-1}, {**self.activity,"title":" "}, {**self.activity,"calories":float("nan")}]
        metrics = [None, {**self.measure, "value":float("inf")}, {**self.measure,"recorded_at":None}, {**self.measure,"value":True}]
        result = self.store.import_health("apple_health", metrics, invalid)
        self.assertEqual((result["skipped"],result["imported_metrics"],result["imported_activities"]), (12,0,0))
        self.assertEqual(self.store.list_activities()[0]["title"], "Walk")
        self.assertEqual(self.store.get_latest_health_metrics()["steps"]["value"], 3000)

    def test_bad_envelopes_do_not_insert(self):
        for args in [("manual", [], []),("apple_health", {}, []),("health_connect",[], "wrong")]:
            with self.assertRaises(ValueError):
                self.store.import_health(*args)
        self.assertFalse(self.store.list_activities())
