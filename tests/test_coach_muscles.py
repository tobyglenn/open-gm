"""The coach against Speediance's real exercise names and labels, taken from llm_prompt.txt."""
import os
import re
import sys
import tempfile
import unittest
from datetime import date

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
import coach
import muscles
from gm_store import GMStore

LIBRARY = []
with open(os.path.join(ROOT, "llm_prompt.txt"), encoding="utf-8") as f:
    for line in f:
        if m := re.match(r"\[(\d+)\] (.*) \(([^()]*)\)\s*$", line):
            LIBRARY.append({"id": int(m[1]), "title": m[2].strip(), "mainMuscleGroupName": m[3], "accessories": "1" if "Barbell" in m[2] else "3"})


class Client:
    credentials = {"unit": 0}

    def get_library(self):
        return LIBRARY


class RealNames(unittest.TestCase):
    def test_mislabelled_lifts(self):
        for name, label, want in [("Barbell Bench Press", "Triceps", "Chest"), ("Barbell Squat", "Hamstrings", "Quadriceps"), ("Seated Barbell Row", "Rear Delts", "Back"),
                                  ("Standing Barbell Biceps Curl", "Forearms", "Biceps"), ("Tricep Rope Goblet Squat", "Hamstrings", "Quadriceps"), ("Floor Leg Curl", "Hamstrings", "Hamstrings"),
                                  ("Standing Tricep Rope Triceps Pushdown", "Triceps", "Triceps"), ("Incline Barbell Straight Arm Pushdown", "Rear Delts", "Back"),
                                  ("Barbell Hip Thrust", "Hamstrings", "Glutes"), ("Kniebeuge", "Quadriceps", "Quadriceps"), ("未知", "", "")]:
            self.assertEqual(muscles.main_muscle(name, label), want, name)

    def plan(self, **mem):
        store = GMStore(os.path.join(tempfile.mkdtemp(), "t.db"))
        picker = coach.Picker(Client(), store, {**coach.MEMORY, **mem})
        return {f: coach.build_session(picker, f, date(2027, 1, 4), 45, "muscle")["exercises"] for f in coach.SLOTS}

    def test_every_session_trains_what_it_says(self):
        plans = self.plan()
        for focus, need in {"Push": {"Chest", "Shoulders"}, "Pull": {"Back"}, "Legs": {"Quadriceps", "Hamstrings"}, "Upper": {"Chest", "Back"}, "Full body": {"Quadriceps", "Chest", "Back"}}.items():
            got = [e["name"] for e in plans[focus]]
            self.assertLessEqual(need, {e["muscle"] for e in plans[focus]}, got)
            self.assertGreaterEqual(len(got), 4)

    def test_injury_still_leaves_a_session(self):
        for part in coach.BODY:
            for focus, ex in self.plan(injuries=[part]).items():
                self.assertGreaterEqual(len(ex), 4, (part, focus))
                self.assertFalse([e["name"] for e in ex if coach.blocked(e, {**coach.MEMORY, "injuries": [part]})])
        self.assertFalse([e["name"] for ex in self.plan(injuries=["shoulder"]).values() for e in ex if re.search("press|fly|(?:lateral|front) raise", e["name"].lower())])

    def test_two_reasons_in_one_sentence(self):
        self.assertEqual([(o["op"], o["text"]) for o in coach.understand("avoid deadlifts because my back hurts")], [("injury", "back"), ("avoid", "deadlifts")])


if __name__ == "__main__":
    unittest.main()
