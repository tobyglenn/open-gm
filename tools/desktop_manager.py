"""Start the copy of Open Manager owned by a desktop app.

The parent holds stdin open and reads one readiness line on stdout. A port
number is published only after our own server has bound it. Never probe an
unknown service on the preferred port, even when the manager is restarting.
"""

from __future__ import annotations

import argparse
import contextlib
import io
import os
import ssl
from pathlib import Path
import sys
import threading


def _watch_parent() -> None:
    # Works after a crash as well as a normal quit, even without Windows job
    # objects. Neither app sends commands (or credentials) over this pipe.
    try:
        while os.read(sys.stdin.fileno(), 1):
            pass
    finally:
        os._exit(0)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", default=5001, type=int)
    parser.add_argument("--nearby", action="store_true", help="Allow phones to request pairing over authenticated HTTPS.")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("Use a valid TCP port.")
    threading.Thread(target=_watch_parent, daemon=True).start()

    # Keep stdout reserved for the parent. Never write request URLs, tokens,
    # or the contents of application responses into the desktop logs.
    ready = sys.stdout
    sys.stdout = open(os.devnull, "w", encoding="utf-8")
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from werkzeug.serving import ThreadedWSGIServer, WSGIRequestHandler, make_server
    from app import app, all_accounts
    import accounts
    import lan_transport

    class DesktopHandler(WSGIRequestHandler):
        def log_request(self, code="-", size="-"):
            pass

    if os.name == "nt":
        # Windows SO_REUSEADDR allows two listeners to share the same port.
        ThreadedWSGIServer.allow_reuse_address = False
    host = "127.0.0.1"
    try:
        # A busy port is expected when the app is run alongside a local
        # development server. Suppress Werkzeug's suggestion to stop it.
        with contextlib.redirect_stderr(io.StringIO()):
            server = make_server(host, args.port, app, threaded=True, request_handler=DesktopHandler)
    except SystemExit as err:
        # Werkzeug signals an unavailable address by exiting with status 1.
        # Let the OS select a port without a check-then-bind race.
        if err.code != 1 or args.port == 0:
            raise
        server = make_server(host, 0, app, threaded=True, request_handler=DesktopHandler)
    class PhoneServer(ThreadedWSGIServer):
        """TLS handshakes run on worker threads and cannot stall the desktop browser."""
        def verify_request(self, request, address):
            return lan_transport.local_address(address[0])

        def finish_request(self, request, client_address):
            request.settimeout(10)
            try:
                with self.ssl_context.wrap_socket(request, server_side=True) as secure:
                    super().finish_request(secure, client_address)
            except (OSError, ssl.SSLError):
                return

    def phone_app(environ, respond):
        # No web UI, desktop privilege, cookie session or local-only services
        # on the LAN listener, even for an incoming connection from this host.
        environ["opengm.lan"] = True
        for key in ("HTTP_COOKIE", "HTTP_X_FORWARDED_FOR", "HTTP_FORWARDED", "HTTP_X_REAL_IP",
                    "HTTP_X_FORWARDED_HOST", "HTTP_X_FORWARDED_PROTO"):
            environ.pop(key, None)
        return app(environ, respond)

    with server, contextlib.ExitStack() as stack:
        if args.nearby and not accounts.hosted():
            try:
                ctx, pin = lan_transport.server_identity(Path(accounts.data_dir()), all_accounts.key)
                with contextlib.redirect_stderr(io.StringIO()):
                    try:
                        phone = PhoneServer("0.0.0.0", 5002, phone_app, handler=DesktopHandler)
                    except SystemExit as err:
                        if err.code != 1:
                            raise
                        phone = PhoneServer("0.0.0.0", 0, phone_app, handler=DesktopHandler)
                stack.enter_context(phone)
                phone.ssl_context = ctx
                app.extensions["opengm_transport"] = {"port": phone.server_port, "pin": pin}
                listener = threading.Thread(target=phone.serve_forever, daemon=True)
                listener.start()
                stack.callback(phone.shutdown)
            except (ImportError, OSError, ValueError, RuntimeError, SystemExit):
                # Editing workouts locally still works. No insecure fallback.
                app.extensions.pop("opengm_transport", None)
                print("Open GM could not start secure phone access. Check dependencies, system date and data folder permissions.", file=sys.stderr, flush=True)
        print(f"OPENGM_READY {server.server_port}", file=ready, flush=True)
        server.serve_forever()


if __name__ == "__main__":
    main()
