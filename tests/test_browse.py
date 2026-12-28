"""Catalog, entitlement and calendar checks against an isolated Speediance fixture."""
from datetime import date, timedelta
import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

import requests

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools import mock_speediance  # noqa: E402


class BrowseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Do not import the shared app singleton or leave it pointed at a
        # deleted data directory when the other manager suites run after us.
        env = patch.dict(os.environ)
        env.start()
        cls.addClassCleanup(env.stop)
        for key in list(os.environ):
            if key.startswith(("OPENGM_", "GM_", "SPEEDIANCE_")):
                del os.environ[key]
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        server, cls.world = mock_speediance.start()
        cls.addClassCleanup(server.server_close)
        cls.addClassCleanup(server.shutdown)
        base = f"http://127.0.0.1:{server.server_port}"
        os.environ.update(SPEEDIANCE_BASE_URL=base, OPENGM_DATA_DIR=tmp.name, NO_PROXY="*")
        original = requests.Session.request

        def local(session, method, url, **kwargs):
            if urlsplit(url).netloc != urlsplit(base).netloc:
                raise AssertionError("Unexpected external connection")
            return original(session, method, url, **kwargs)

        guard = patch.object(requests.Session, "request", local)
        guard.start()
        cls.addClassCleanup(guard.stop)
        import accounts
        previous = getattr(accounts, "_shared", None)
        cls.addClassCleanup(setattr, accounts, "_shared", previous)
        spec = importlib.util.spec_from_file_location("_opengm_browse_test", ROOT / "app.py")
        module = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = module
        cls.addClassCleanup(sys.modules.pop, spec.name)
        spec.loader.exec_module(module)
        cls.app = module.app
        cls.app.testing = True
        response = cls.app.test_client().post("/login", data={"email": "browse@example.test", "password": "demo"})
        assert response.status_code == 302 and response.location == "/"
        cls.client = module.all_accounts.get(None).client

    def setUp(self):
        self.c = self.app.test_client()
        self.headers = {"X-OpenGM-Session": self.client.session_revision}
        self.day = (date.today() + timedelta(days=3)).isoformat()
        self.body = {"courseId": "702", "date": self.day, "status": 1, "title": "Core reset"}
        self.world.course_bookings.clear()
        self.world.course_requests.clear()

    def post(self, **changes):
        return self.c.post("/api/schedule_course", json={**self.body, **changes}, headers=self.headers)

    def test_browse_is_private_and_prefix_aware(self):
        r = self.c.get("/browse", environ_overrides={"SCRIPT_NAME": "/open"})
        self.assertEqual(r.status_code, 200)
        self.assertIn("/open/static/browse.js", r.get_data(as_text=True))
        self.assertNotIn(b"mock-token", r.data)
        self.assertNotIn(b"browse@example.test", r.data)
        self.assertEqual(r.headers["Cache-Control"], "no-store")
        for path in ("courses", "programs", "course/701", "program/801"):
            url = "/api/browse/" + path
            self.assertEqual(self.c.get(url, headers={"X-OpenGM-Session": "expired"}).status_code, 409)
            with patch.dict(self.client.credentials, token=""):
                self.assertEqual(self.c.get(url).status_code, 401)
                self.assertEqual(self.post().status_code, 401)
        self.assertEqual(self.world.course_requests, [])

    def test_program_entitlement_comes_from_detail(self):
        programs = self.c.get("/api/browse/programs?page=1").json
        self.assertFalse(programs["hasMore"])
        self.assertEqual(programs["programs"][0]["tagList"][0]["name"], "Foundation")
        program = self.c.get("/api/browse/program/801").json
        days = program["exclusivePlanWeekList"][0]["exclusivePlanDayList"]
        self.assertEqual(days[0]["courseList"][0]["id"], "702")
        self.assertEqual(days[1]["courseList"], [])
        self.assertEqual(self.c.get("/api/browse/course/702").json["actionLibraryList"][0]["setsAndReps"], "30,30")
        with patch.dict(self.world.program_details[801], isPermission=False):
            r = self.c.get("/api/browse/program/801")
            self.assertEqual(r.status_code, 403)
            self.assertNotIn("exclusivePlanWeekList", r.json)
        self.assertEqual(self.world.course_requests, [])

    def test_pagination_dedup_and_large_ids(self):
        rows = [{**self.world.courses[0], "id": 10**17+i} for i in range(201)]
        rows.insert(1, rows[0])
        with patch.object(self.world, "courses", rows):
            one = self.c.get("/api/browse/courses?page=1").json
            self.assertTrue(one["hasMore"])
            self.assertEqual(len(one["courses"]), 199)
            two = self.c.get("/api/browse/courses?page=2").json
            self.assertEqual(two["courses"][-1]["id"], str(10**17+200))
            self.assertFalse(two["hasMore"])
            self.assertEqual(len(self.c.get("/api/browse/courses").json["courses"]), 201)
        for page in ("-1", "0", "1.1", "all", "10000"):
            for path in ("courses", "programs"):
                self.assertEqual(self.c.get(f"/api/browse/{path}?page={page}").status_code, 400)

    def test_redaction_and_image_sources(self):
        row = self.world.courses[0]
        for url in ("javascript:alert(9)", "http://192.168.1.1/x", "https://x.speediance.com@evil.example/img",
                    "https://x.speediance.com/?token=secret", "https://x.speediance.com.evil.example/img"):
            with patch.dict(row, videoPath="secret", trainingUserAvatars=["secret"], courseImg=url,
                            categoryList=[{"categoryName": "Power", "token": "secret"}]):
                r = self.c.get("/api/browse/courses")
                self.assertNotIn(b"secret", r.data)
                self.assertNotIn("courseImg", r.json["courses"][0])
        with patch.dict(row, courseImg="https://us-image.speediance.com/image.jpg"):
            self.assertEqual(self.c.get("/api/browse/courses").json["courses"][0]["courseImg"], row["courseImg"])
        exercise = self.world.course_details[701]["actionLibraryList"][0]
        with patch.dict(exercise, isPermission=False, title="private", videoPath="secret", token="secret"):
            item = self.c.get("/api/browse/course/701").json["actionLibraryList"][0]
            self.assertEqual(item, {"restricted": True})

    def test_removed_restricted_missing_or_replaced_never_write(self):
        self.assertTrue(self.c.get("/api/browse/courses").json["courses"][-1]["inactive"])
        for number, status in ((706, 410), (705, 403)):
            r = self.c.get(f"/api/browse/course/{number}")
            self.assertEqual(r.status_code, status)
            self.assertNotIn("actionLibraryList", r.json)
            self.assertEqual(self.post(courseId=number).status_code, status)
        for change, status in (({"isDeprecated": 1}, 410), ({"id": 704}, 502), ({"courseTitle": "Different"}, 409),
                               ({"isPermission": None}, 403)):
            with patch.dict(self.world.course_details[702], change):
                self.assertEqual(self.post().status_code, status)
        with patch.dict(self.world.course_details, clear=True):
            self.assertEqual(self.post().status_code, 410)
        self.assertFalse(self.world.course_requests)

    def test_stale_missing_cross_origin_and_invalid_requests(self):
        url = "/api/schedule_course"
        self.assertEqual(self.c.post(url, json=self.body).status_code, 409)
        self.assertEqual(self.c.post(url, json=self.body, headers={"X-OpenGM-Session": "expired"}).status_code, 409)
        self.assertEqual(self.c.post(url, json=self.body, headers={**self.headers, "Origin": "https://evil.example"}).status_code, 403)
        self.assertEqual(self.c.post(url, json=[], headers=self.headers).status_code, 400)
        for field, values in {"courseId": [True, "0", -1, "0702", "2.1", {}, [], 2**63],
                              "date": [False, (date.today() - timedelta(days=1)).isoformat(), "2099-02-29", "20990228"],
                              "status": [None, True, False, -1, 2, 1.0, "yes"]}.items():
            for value in values:
                self.assertEqual(self.post(**{field: value}).status_code, 400, (field, value))
        self.assertFalse(self.world.course_requests)

    def test_booking_and_removal_round_trip(self):
        self.assertEqual(self.post(status=0).status_code, 409)
        self.assertTrue(self.post().json["success"])
        self.assertTrue(self.post().json["already"])
        self.assertEqual(self.world.course_requests, [{"courseId": 702, "status": 1, "thatDay": self.day, "deviceType": 1}])
        self.assertEqual(self.world.course_bookings[self.day], [702])
        self.assertTrue(self.post(status=0).json["success"])
        self.assertEqual(self.world.course_bookings[self.day], [])
        self.assertEqual(len(self.world.course_requests), 2)

    def test_unknown_write_outcome_is_not_replayed_or_reported_as_success(self):
        for result in (False, None, "true", {"saved": True}, requests.Timeout("mock-token")):
            with patch.object(self.client, "schedule_course", return_value=result,
                              side_effect=result if isinstance(result, Exception) else None) as send:
                r = self.post()
                self.assertEqual(r.status_code, 502)
                self.assertNotIn(b"mock-token", r.data)
                send.assert_called_once()
        with patch.object(self.client, "get_calendar_month", side_effect=requests.Timeout("mock-token")):
            self.assertEqual(self.post().status_code, 502)
            self.assertFalse(self.world.course_requests)

    def test_bad_page_does_not_look_empty(self):
        with patch.object(self.world, "courses", [None]):
            self.assertEqual(self.c.get("/api/browse/courses").status_code, 502)
        with patch.object(self.world, "courses", []):
            self.assertEqual(self.c.get("/api/browse/courses").json["courses"], [])
        with patch.object(self.client, "get_programs_page", side_effect=RuntimeError("mock-token")):
            r = self.c.get("/api/browse/programs")
            self.assertEqual(r.status_code, 502)
            self.assertNotIn(b"mock-token", r.data)
