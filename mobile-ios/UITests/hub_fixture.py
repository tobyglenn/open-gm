"""A real Open Manager with sample data, for the iPhone screen tests. Loopback only; it never reaches Speediance or a machine.

Prints "PORT <n>" and the sample Speediance's "PROVIDER <n>", and runs until its input closes. The simulator signs in with the test-only token the app accepts there.
"""
import os
import sys
import tempfile
import threading
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
sys.dont_write_bytecode = True


def main():
    for name in list(os.environ):
        if name.startswith(("OPENGM_", "SPEEDIANCE_", "GM_", "ANTHROPIC_")):
            del os.environ[name]
    with tempfile.TemporaryDirectory(prefix="OpenGM-test-") as folder:
        os.environ["OPENGM_DATA_DIR"] = folder
        from tools import mock_speediance
        provider, _ = mock_speediance.start()
        os.environ.update(SPEEDIANCE_BASE_URL=f"http://127.0.0.1:{provider.server_port}", NO_PROXY="*")
        from werkzeug.serving import make_server
        from app import app
        from gm_store import hash_token
        store = app.extensions["opengm_accounts"].get(None).store
        made = store.create_api_token("Test phone", ["read", "write"])
        with store._conn() as conn:
            conn.execute("UPDATE api_tokens SET token_hash = ? WHERE token_hash = ?",
                         (hash_token("demo-manager"), hash_token(made["token"])))

        def as_phone(environ, start_response):  # what the pinned HTTPS listener adds for a paired phone
            environ["opengm.lan"], environ["wsgi.url_scheme"] = True, "https"
            return app(environ, start_response)

        server = make_server("127.0.0.1", 0, as_phone, threaded=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        print("PORT", server.server_port, flush=True)
        print("PROVIDER", provider.server_port, flush=True)
        sys.stdin.read()
        server.shutdown()


if __name__ == "__main__":
    main()
