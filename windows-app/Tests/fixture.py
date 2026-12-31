"""Windows test package only. No addresses, credentials or profiles from the host."""

from datetime import date, timedelta
import os
from pathlib import Path
import secrets
import sys
import threading


def main():
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from bridge.gm_wifi_bridge import start_mock_server
    from tools import desktop_manager, mock_speediance

    connected = "--signed-in" in sys.argv
    if connected:
        sys.argv.remove("--signed-in")
    for name in list(os.environ):
        if name != "OPENGM_DATA_DIR" and name.startswith(("OPENGM_", "SPEEDIANCE_", "GM_", "ANTHROPIC_")):
            del os.environ[name]
    if not os.environ.get("OPENGM_DATA_DIR"):
        raise RuntimeError("No isolated test folder")
    root = Path(os.environ["OPENGM_DATA_DIR"])
    if not root.name.startswith("OpenGM-test-") or (root / "secret.key").exists():
        raise RuntimeError("A fresh Open GM self-test folder is required")
    token = secrets.token_hex(16)
    provider, _ = mock_speediance.start()
    machine, pretend = start_mock_server(host="127.0.0.1", port=0, token=token)
    pretend.state.update(controller_ready=True, touch_ready=True)  # as the real helper reports, so the weight can be turned on
    threading.Thread(target=machine.serve_forever, daemon=True).start()
    port = machine.server_address[1]
    os.environ.update(SPEEDIANCE_BASE_URL=f"http://127.0.0.1:{provider.server_port}", NO_PROXY="*")

    def guard(event, args):
        if event == "socket.connect" and args[1] not in {("127.0.0.1", provider.server_port), ("127.0.0.1", port), ("127.0.0.1", port + 1)}:
            raise ConnectionRefusedError("Only self-test connections are permitted")

    sys.addaudithook(guard)
    from app import app
    with app.test_client() as local:
        if connected:
            local.post("/login", data={"email": "desktop@example.test", "password": "demo", "region": "Global"})
            if not local.get("/api/v1/account").get_json().get("connected"):
                raise RuntimeError("Test account sign-in failed")
            revision = {"X-OpenGM-Session": local.get("/api/v1/account").get_json().get("session_revision") or ""}
            for ago in range(30):
                day = (date.today() - timedelta(days=29 - ago)).isoformat()
                for key, value, unit in (("sleep_hours", 6.5 + ago % 4 * 0.4, "h"), ("resting_hr", 52 + ago % 5, "bpm")):
                    saved = local.post("/api/v1/health/metrics", json={"metric_key": key, "value": value, "unit": unit, "recorded_at": day + "T07:00:00"}, headers=revision)
                    if saved.status_code >= 300:
                        raise RuntimeError(f"Sample health data was refused: {saved.get_data(as_text=True)}")
        config = local.put("/api/v1/helper/config", json={"host": "127.0.0.1", "port": port, "token": token, "encrypted": False})
        if not config.get_json().get("saved"):
            raise RuntimeError("Test machine setup failed")
    desktop_manager.main()


if __name__ == "__main__":
    main()
