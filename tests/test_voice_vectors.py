"""Runs the grammar vectors shared by the Python, Swift and Kotlin parsers."""

import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from gm_features import VoiceCommandParser


class TestSharedVoiceVectors(unittest.TestCase):
    def test_every_vector(self):
        parser = VoiceCommandParser()
        vectors = json.loads((ROOT / "contracts" / "voice-test-vectors.json").read_text())["vectors"]
        for vec in vectors:
            with self.subTest(utterance=vec["utterance"], mode=vec["mode"], options=vec["options"]):
                got = parser.parse(vec["utterance"], mode=vec["mode"], **vec["options"])["actions"]
                self.assertEqual([a["action"] for a in got], [e["action"] for e in vec["expect"]])
                for actual, expected in zip(got, vec["expect"]):
                    for key, value in expected["params"].items():
                        self.assertEqual(actual["params"].get(key), value)


if __name__ == "__main__":
    unittest.main()
