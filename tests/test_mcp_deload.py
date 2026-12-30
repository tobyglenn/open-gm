"""Exercise the read-only MCP preview with simulated templates and cable readings."""

import json
import unittest
from copy import deepcopy
from unittest.mock import Mock

from mcp_server import OpenGMMCPServer


def action(group, name, *, sides="0", rest="30", bar=False):
    count = len(sides.split(","))
    return {
        "groupId": group, "actionLibraryId": group + 1000, "title": name,
        "templatePresetId": 3, "counterweight2": "20", "weights": "3.5",
        "setsAndReps": ",".join(["3"] * count), "breakTime2": rest,
        "leftRight": sides, "isLeftRight": int(sides != "0"), "isBarbell": int(bar),
        "sportMode": "3", "completionMethod": "1", "isUseDevice": 1,
    }


def recorded(left, right, side=0):
    return {
        "finishedCount": 3, "targetCount": 3, "leftRight": side,
        "trainingInfoDetail": {"leftWeights": left, "rightWeights": right, "weights": [99, 99, 99]},
    }


def performed(group, sets, *, bar=False, unilateral=False):
    return {
        "actionLibraryGroupId": group, "isBarbell": int(bar),
        "isLeftRight": int(unilateral), "completionMethod": 1, "finishedReps": sets,
    }


class DeloadPreviewTests(unittest.TestCase):
    def setUp(self):
        self.actions = [
            action(1, "Pull", rest="0"), action(2, "Single arm row", sides="1,2", rest="15,25"),
            action(1, "Pull", rest="45"), action(3, "Bar press", bar=True),
        ]
        self.records = [
            performed(1, [recorded([21.5, 21.5, 35], [21.5, 21.5, 35]),
                          recorded([28, 28, 28], [28, 28, 28])]),
            performed(2, [recorded([30, 30, 30], [], 1), recorded([], [32, 32, 32], 2)], unilateral=True),
            performed(3, [recorded([22, 22, 22], [22, 22, 22])], bar=True),
        ]
        self.session = {"training_id": "42", "kind": 5, "title": "Test circuit", "session_date": "2026-01-02"}
        self.store = Mock(spec_set=["list_sessions"])
        self.store.list_sessions.return_value = [dict(self.session, training_id="43", session_date="2026-01-03"), self.session]
        self.client = Mock(spec_set=["credentials", "get_workout_detail", "get_training_detail"])
        self.client.credentials = {"token": "simulated", "unit": 0}
        self.client.get_workout_detail.return_value = {"name": "Test circuit", "code": "T1", "actionLibraryList": self.actions}
        self.client.get_training_detail.return_value = self.records

    def request(self, method="tools/call", **overrides):
        server = OpenGMMCPServer(store=self.store, client=self.client, can_write=False)
        args = {"code": "T1", "training_id": "42", "percent": 50, **overrides}
        params = {"name": "preview_workout_deload", "arguments": args} if method == "tools/call" else {}
        return server.handle_request({"jsonrpc": "2.0", "id": 1, "method": method, "params": params})["result"]

    def preview(self, **overrides):
        result = self.request(**overrides)
        self.assertFalse(result.get("isError"), result)
        return json.loads(result["content"][0]["text"])

    def test_read_only_tool_preserves_circuit_and_uses_each_recorded_set(self):
        tools = {t["name"]: t for t in self.request("tools/list")["tools"]}
        self.assertTrue(tools["preview_workout_deload"]["annotations"]["readOnlyHint"])
        self.assertNotIn("create_workout", tools)
        originals = deepcopy((self.actions, self.records))
        preview = self.preview()
        self.assertEqual(preview["unit"], "kg")
        rows = preview["exercises"]
        self.assertEqual([x["exercise_id"] for x in rows], ["1", "2", "1", "3"])
        self.assertEqual([x["variant_id"] for x in rows], [1001, 1002, 1001, 1003])
        self.assertTrue(all(x["preset_id"] == -1 and x["both_sides_listed"] for x in rows))
        sets = [s for x in rows for s in x["sets"]]
        # Half the median cable reading, including the two cables together for the bar.
        self.assertEqual([s["weight"] for s in sets], [10.5, 15, 16, 14, 22])
        self.assertEqual([s["rest"] for s in sets], [0, 15, 25, 45, 30])
        self.assertTrue(all(s["mode"] == 3 and s["reps"] == 3 for s in sets))
        self.client.get_workout_detail.assert_called_once_with("T1")
        self.client.get_training_detail.assert_called_once_with("42", "custom")
        self.assertEqual((self.actions, self.records), originals)

    def test_eccentric_override_only_changes_mode(self):
        self.actions[0]["sportMode"] = "1"
        first = self.preview()["exercises"][0]["sets"][0]
        self.assertEqual(first["mode"], 1)
        self.assertEqual(self.preview(mode=3)["exercises"][0]["sets"][0], {**first, "mode": 3})
        self.assertTrue(self.request(mode=4).get("isError"))

    def test_whole_increments_keep_the_same_unit(self):
        preview = self.preview(mode=3, whole_units=True)
        self.assertEqual(preview["unit"], "kg")
        self.assertEqual(preview["exercises"][0]["sets"][0]["weight"], 10)
        self.assertTrue(self.request(whole_units="false").get("isError"))

    def test_pounds_round_down_to_whole_units(self):
        self.client.credentials["unit"] = 1
        preview = self.preview(percent=80)
        self.assertEqual(preview["unit"], "lbs")
        self.assertEqual(preview["exercises"][0]["sets"][0]["weight"], 17)

    def test_create_schema_exposes_custom_workout_fields(self):
        server = OpenGMMCPServer(store=self.store, client=self.client, can_write=True)
        response = server.handle_request({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
        create = next(t for t in response["result"]["tools"] if t["name"] == "create_workout")
        row = create["inputSchema"]["properties"]["exercises"]["items"]["properties"]
        self.assertTrue({"exercise_id", "variant_id", "preset_id", "both_sides_listed", "sets"} <= row.keys())
        self.assertTrue({"reps", "weight", "unit", "mode", "rest"} <= row["sets"]["items"]["properties"].keys())

    def test_invalid_percentages(self):
        for percent in (0, 101, True, "50", 50.5):
            with self.subTest(percent=percent):
                self.assertTrue(self.request(percent=percent).get("isError"))

    def test_missing_or_different_session(self):
        self.assertTrue(self.request(training_id="41").get("isError"))
        self.session["title"] = "Different circuit"
        self.assertTrue(self.request().get("isError"))

    def test_partial_session_cannot_supply_missing_occurrence(self):
        self.records[0]["finishedReps"].pop()
        self.assertTrue(self.request().get("isError"))

    def test_skipped_set_cannot_supply_a_weight(self):
        self.records[0]["finishedReps"][0]["finishedCount"] = 0
        self.assertTrue(self.request().get("isError"))

    def test_missing_readings_cannot_fall_back_to_template_rm(self):
        self.records[0]["finishedReps"][0]["trainingInfoDetail"] = {}
        self.assertTrue(self.request().get("isError"))

    def test_cross_body_move_with_only_the_opposite_cable_active(self):
        first = self.records[1]["finishedReps"][0]
        first["trainingInfoDetail"] = json.dumps({"rightWeights": [26, 26, 26]})
        self.assertEqual(self.preview()["exercises"][1]["sets"][0]["weight"], 13)

    def test_barbell_requires_both_cables(self):
        self.records[2]["finishedReps"][0]["trainingInfoDetail"]["rightWeights"] = []
        self.assertTrue(self.request().get("isError"))

    def test_deload_below_device_minimum_is_not_increased_silently(self):
        self.assertTrue(self.request(percent=10).get("isError"))

    def test_wrong_side(self):
        self.records[1]["finishedReps"][1]["leftRight"] = 1
        self.assertTrue(self.request().get("isError"))

    def test_vita_level_is_not_a_weight(self):
        self.actions[0]["level"] = "7"
        self.assertTrue(self.request().get("isError"))
