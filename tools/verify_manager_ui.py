#!/usr/bin/env python3
"""Run the browser checks on an isolated manager and simulated Speediance.

Install the Python dependencies and Playwright for Node, including Chromium.
Use --evidence to keep screenshots. The browser and servers only use loopback.
"""
import argparse
import copy
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from urllib.parse import urlsplit

import requests
from werkzeug.serving import make_server

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "tools"))
import mock_speediance  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="opengm-browser-") as tmp:
        for key in list(os.environ):
            if key.startswith(("OPENGM_", "SPEEDIANCE_", "GM_API_")):
                del os.environ[key]
        upstream, world = mock_speediance.start()
        base = f"http://127.0.0.1:{upstream.server_port}"
        os.environ.update(OPENGM_DATA_DIR=tmp, SPEEDIANCE_BASE_URL=base, NO_PROXY="127.0.0.1,localhost")
        original = requests.Session.request

        def local(self, method, url, **kwargs):
            if urlsplit(url).netloc != urlsplit(base).netloc:
                raise RuntimeError("Only the simulated upstream is allowed in this test.")
            kwargs["allow_redirects"] = False
            return original(self, method, url, **kwargs)

        requests.Session.request = local
        from app import app
        import workout_builder
        # Never inspect or use a developer's real subscription.
        workout_builder.connected = lambda provider: provider == "Claude"
        workout_builder.interpret = lambda *_: (_ for _ in ()).throw(AssertionError("unexpected AI call"))
        # Include a deliberately unavailable movement and non-trivial export data.
        first = next(iter(world.templates.values()))
        first["actionLibraryList"][0].update(templatePresetId=0, counterweight2="8,8,8", breakTime2="0,5,0", completionMethod=2)
        old = copy.deepcopy(first)
        old.update(id=4998, name="Legacy plan with unavailable movement", code="RETIRED")
        old["actionLibraryList"][0].update(groupId=98765432, actionLibraryId=98765433, title="Retired row")
        world.templates[4998] = old
        sample = copy.deepcopy(first)
        sample.update(id=4997, name="Press & pull · a long workout title for a small screen", code="WIDE", actionInfoList=None)
        world.templates[4997] = sample
        evidence = (args.evidence or Path(tmp) / "shots").resolve()
        evidence.mkdir(parents=True, exist_ok=True)
        server = make_server("127.0.0.1", 0, app, threaded=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            result = subprocess.run(["node", str(ROOT / "tests/browser/manager.cjs"),
                                     f"http://127.0.0.1:{server.server_port}", str(evidence)], check=False, timeout=240)
        finally:
            for service in (server, upstream):
                service.shutdown()
                service.server_close()
            thread.join(3)
            requests.Session.request = original
        return result.returncode


if __name__ == "__main__":
    raise SystemExit(main())
