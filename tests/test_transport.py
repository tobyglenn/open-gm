"""Encrypted LAN pairing and helper checks. Loopback, synthetic state and fresh identities only."""
from contextlib import contextmanager
from pathlib import Path
import hashlib
import json
import os
import secrets
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest

import requests

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import lan_transport as lan
from bridge.gm_wifi_bridge import start_mock_server
from gm_features import HelperClient
from nearby_pairing import NearbyPairingBroker


@contextmanager
def desktop(folder):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("OPENGM_", "SPEEDIANCE_", "GM_API_", "GM_HELPER_"))}
    env.update(OPENGM_DATA_DIR=folder, SPEEDIANCE_BASE_URL="http://127.0.0.1:1", NO_PROXY="127.0.0.1,localhost")
    with subprocess.Popen([sys.executable, "-B", str(ROOT / "tools/desktop_manager.py"), "--port", "0", "--nearby"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env, cwd=folder) as process:
        try:
            ready = process.stdout.readline().split()
            if len(ready) != 2 or ready[0] != "OPENGM_READY":
                raise RuntimeError("Desktop manager did not start.")
            yield "http://127.0.0.1:" + ready[1]
        finally:
            process.stdin.close()
            try:
                process.wait(timeout=6)
            except subprocess.TimeoutExpired:
                process.terminate()
                process.wait(timeout=8)
                raise AssertionError("Desktop listener outlived its parent.")


class TestTransport(unittest.TestCase):
    def setUp(self):
        self.direct = requests.Session()
        self.direct.trust_env = False
        self.addCleanup(self.direct.close)

    def test_persistent_private_identity_and_ephemeral_simulator(self):
        with tempfile.TemporaryDirectory() as folder:
            secret = os.urandom(32)
            _, pinned = lan.server_identity(Path(folder), secret)
            self.assertEqual(lan.server_identity(Path(folder), secret)[1], pinned)
            self.assertNotEqual(lan.server_identity()[1], pinned)
            file = Path(folder) / "local-identity.pem"
            self.assertIn(b"ENCRYPTED PRIVATE KEY", file.read_bytes())
            if os.name != "nt":
                self.assertEqual(file.stat().st_mode & 0o077, 0)
            with self.assertRaises((ssl.SSLError, ValueError)):
                lan.server_identity(Path(folder), os.urandom(32))
            self.assertEqual(lan.server_identity(Path(folder), secret)[1], pinned)

    def test_bootstrap_binds_the_expected_certificate_and_port(self):
        token = secrets.token_urlsafe(24)
        pin = "58" * 32
        descriptor = lan.helper_descriptor(token, pin, 8766)
        self.assertEqual(lan.verify_helper(descriptor, 8765, token), (pin, 8766))
        self.assertNotIn(token, json.dumps(descriptor))
        for bad in [None, [], {}, {"port": 8765}, {"pin": "03" * 32}, {"proof": "x" * 64},
                    {"version": True}, {"port": 8766.0}, {"version": 0}]:
            with self.subTest(test=bad), self.assertRaises(RuntimeError):
                lan.verify_helper({**descriptor, **bad} if bad else bad, 8765, token)
        with self.assertRaises(RuntimeError):
            lan.verify_helper(descriptor, 8765, "wrong")

    def test_mock_tls_port_rejects_wrong_pin_before_sending(self):
        token = secrets.token_urlsafe(24)
        server, _ = start_mock_server("127.0.0.1", 0, token, encrypted_only=True)
        with server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                port = server.server_address[1]
                url = "http://127.0.0.1:" + str(port)
                self.assertEqual(self.direct.get(url + "/state", timeout=4).status_code, 404)
                self.assertNotEqual(self.direct.post(url + "/command", json={}, timeout=4).status_code, 200)
                self.assertTrue(HelperClient(url, token, encrypted=True).health()["mock"])
                self.assertFalse(HelperClient(url, token, encrypted=True).get_state()["weight_on"])
                with self.assertRaises(RuntimeError):
                    HelperClient(url, "incorrect", encrypted=True).get_state()
                with self.assertRaises(ssl.SSLCertVerificationError):
                    lan.PinnedConnection("127.0.0.1", port + 1, "0" * 64, 4).connect()
            finally:
                server.shutdown()
                thread.join(timeout=3)

    def test_request_cannot_cross_a_profile_switch_or_be_guessed_repeatedly(self):
        broker = NearbyPairingBroker()
        proof = secrets.token_urlsafe(32)
        digest = hashlib.sha256(proof.encode()).hexdigest()
        active = broker.begin("Phone", digest, "192.168.1.5", pin="a" * 64, owner_revision="a")
        self.assertFalse(broker.pending_for_host("b"))
        self.assertEqual(broker.decide(active["id"], True, owner_revision="b")["state"], "expired")
        for attempt in range(3):
            with self.assertRaises(ValueError):
                broker.decide(active["id"], True, owner_revision="a", verification_code="wrong")
        self.assertFalse(broker.pending_for_host("a"))
        self.assertEqual(broker.check(active["id"], proof, "192.168.1.5", claim=True, owner_revision="a")["state"], "expired")

    def test_desktop_api_separation_and_pairing(self):
        with tempfile.TemporaryDirectory() as folder, desktop(folder) as root:
            api = root + "/api/v1"
            pair = "/api/v1/nearby-pairing"
            meta = self.direct.get(root + pair + "/transport", timeout=5)
            self.assertEqual(meta.status_code, 200)
            desc = meta.json()
            host = "127.0.0.1"
            def phone(path, body=None, key=None, method=None):
                conn = lan.PinnedConnection(host, desc["port"], desc["pin"], 5)
                headers = {"Content-Type": "application/json"}
                if key:
                    headers["Authorization"] = "Bearer " + key
                try:
                    conn.request(method or ("GET" if body is None else "POST"), path,
                                 json.dumps(body) if body is not None else None, headers)
                    r = conn.getresponse()
                    return r.status, json.loads(r.read())
                finally:
                    conn.close()

            self.assertEqual(phone("/settings")[0], 404)
            self.assertEqual(phone("/api/v1/dashboard")[0], 401)
            self.assertEqual(phone(pair + "/pending")[0], 401)
            proof = secrets.token_urlsafe(32)
            digest = hashlib.sha256(proof.encode("ascii")).hexdigest()
            status, started = phone(pair, {"name":"Phone","proof":digest})
            self.assertEqual(status, 200)
            identifier = started["id"]
            pending = self.direct.get(root + pair + "/pending", timeout=5).json()["requests"]
            self.assertEqual((pending[0]["id"], pending[0]["requires_code"]), (identifier, True))
            self.assertNotIn("verification_code", pending[0])
            decision = {"id":identifier, "allow":True, "manager_only":True}
            self.assertEqual(self.direct.post(root + pair + "/decide", json=decision, timeout=5).status_code, 400)
            code = hashlib.sha256(f"opengm-manager-v1:{desc['pin']}:{identifier}:{digest}".encode("ascii")).hexdigest()[:8]
            decision["verification_code"] = code[:4] + "-" + code[4:]
            result = self.direct.post(root + pair + "/decide", json=decision, timeout=5)
            self.assertEqual(result.json().get("state"), "approved")
            check = {"action":"check","id":identifier,"claim":True,"proof":proof}
            status, paired = phone(pair, check)
            self.assertEqual((status, paired.get("state")), (200, "paired"))
            self.assertFalse(paired.get("helper_token"))
            self.assertEqual(phone(pair, check)[1]["state"], "expired")
            key = paired["manager_token"]
            self.assertEqual(phone("/api/v1/account", key=key)[0], 200)
            self.assertEqual(phone("/api/v1/tokens", key=key)[0], 403)
            self.assertEqual(phone(pair + "/decide", decision, key)[0], 403)
            self.assertEqual(phone(pair + "/transport", key=key)[0], 403)
            manual = self.direct.post(api + "/tokens", json={"kind":"phone","label":"Manual"}, timeout=10).json()
            self.assertEqual(manual["phone_token"], "opengm1." + desc["pin"] + "." + manual["token"])
            self.assertEqual(manual["manager_port"], desc["port"])
            self.assertTrue(all(u.startswith("https://") for u in manual["manager_urls"]))
            self.assertEqual(phone("/api/v1/account", key=manual["token"])[0], 200)
