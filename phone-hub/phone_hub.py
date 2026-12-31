"""Runs Open Manager inside the phone app, for a phone with no computer around.

No network port is opened, so no other app can reach it. The app hands each request straight to `call`.
"""
from __future__ import annotations

import os
import sys

_client = None


def start(folder: str, key: str) -> None:
    """`folder` is the app's private storage. `key` comes from the phone's secure store and locks the saved sign-in."""
    global _client
    if _client:
        return
    os.makedirs(os.path.join(folder, "tmp"), mode=0o700, exist_ok=True)
    os.environ.update(OPENGM_DATA_DIR=folder, OPENGM_SECRET_KEY=key, HOME=folder, TMPDIR=os.path.join(folder, "tmp"), NO_PROXY="*")
    for name in ("OPENGM_HOSTED", "SPEEDIANCE_EMAIL", "SPEEDIANCE_PASSWORD"):
        os.environ.pop(name, None)
    sys.dont_write_bytecode = True
    from werkzeug.test import Client
    from app import app
    _client = Client(app, use_cookies=False)


def call(method: str, path: str, body: bytes | None, revision: str) -> tuple[int, bytes]:
    if not _client or not path.startswith("/api/v1/"):
        return 503, b'{"error": "The Hub on this phone has not started."}'
    headers = {"X-OpenGM-Session": revision} if revision else {}
    answer = _client.open(path, method=method, data=body, content_type="application/json" if body is not None else None,
                          headers=headers, base_url="http://localhost")
    try:
        return answer.status_code, answer.get_data()
    finally:
        answer.close()
