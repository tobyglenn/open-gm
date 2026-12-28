"""TLS for the desktop phone listener, simulated Gym Monster and helper client.

A phone confirms the local Manager fingerprint during enrollment. A real or
simulated helper authenticates its certificate with the out-of-band pairing
code. Discovery does not need any credentials. Never retry over cleartext.
"""
from __future__ import annotations

import hashlib
import hmac
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import socket
import ssl
import tempfile
from datetime import datetime, timedelta, timezone
from typing import Any

PIN = re.compile(r"[a-f0-9]{64}")
BOOTSTRAP = "/opengm-tls"
PRIVATE_V4 = tuple(ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8"))


def local_address(host: str) -> bool:
    try:
        address = ipaddress.IPv4Address(host)
        return any(address in net for net in PRIVATE_V4)
    except ValueError:
        return False


def server_identity(folder: Path | None = None, secret: bytes | None = None) -> tuple[ssl.SSLContext, str]:
    """Load the local installation's identity, or an ephemeral simulator identity.

    The key file has no release-signing role. Keep the desktop pin stable across
    launches. Never publish an unencrypted key, even in a temporary directory.
    """
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

    if folder is not None and not secret:
        raise ValueError("A saved TLS identity requires the local installation key.")
    password = hmac.digest(secret or os.urandom(32), b"opengm/local-tls-v1", "sha256").hex().encode("ascii")
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.set_alpn_protocols(["http/1.1"])
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        temp_path = Path(temp) / "identity.pem"
        identity = folder / "local-identity.pem" if folder is not None else temp_path
        if not identity.is_file():
            now = datetime.now(timezone.utc)
            key = ec.generate_private_key(ec.SECP256R1())
            name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Open GM local device")])
            cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                    .public_key(key.public_key()).serial_number(x509.random_serial_number())
                    .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=3650))
                    .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
                    .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]), critical=False)
                    .add_extension(x509.SubjectAlternativeName([x509.DNSName("opengm.local")]), critical=False)
                    .sign(key, hashes.SHA256()))
            pem = cert.public_bytes(serialization.Encoding.PEM) + key.private_bytes(
                serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.BestAvailableEncryption(password))
            with os.fdopen(os.open(temp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as out:
                out.write(pem)
            if folder is not None:
                try:
                    # Atomically install the certificate only if another instance hasn't already done so.
                    os.link(temp_path, identity)
                except FileExistsError:
                    pass
        if identity.is_symlink():
            raise RuntimeError("The local TLS identity must be a regular file.")
        ctx.load_cert_chain(identity, password=password)
        cert = x509.load_pem_x509_certificate(identity.read_bytes())
        if not cert.not_valid_before_utc <= datetime.now(timezone.utc) < cert.not_valid_after_utc:
            raise RuntimeError("Check the system date and the local Open GM certificate.")
        return ctx, cert.fingerprint(hashes.SHA256()).hex()


def helper_descriptor(token: str, pin: str, tls_port: int) -> dict[str, Any]:
    if not token or not PIN.fullmatch(pin) or not 1 <= tls_port <= 65535:
        raise ValueError("Invalid helper TLS configuration.")
    message = f"opengm-helper-v1:{pin}:{tls_port}".encode("ascii")
    return {"version": 1, "port": tls_port, "pin": pin, "proof": hmac.digest(token.encode("utf-8"), message, "sha256").hex()}


def verify_helper(data: Any, port: int, token: str) -> tuple[str, int]:
    if (not isinstance(data, dict) or type(data.get("version")) is not int or data["version"] != 1 or
            type(data.get("port")) is not int or data["port"] != port + 1 or not 1 <= port < 65535 or
            any(not isinstance(data.get(k), str) or not PIN.fullmatch(data[k]) for k in ("pin", "proof"))):
        raise RuntimeError("Update Open GM Helper on the Gym Monster to use a secure connection.")
    expected = helper_descriptor(token, data["pin"], data["port"])
    if not hmac.compare_digest(expected["proof"], data["proof"]):
        raise RuntimeError("The pairing code could not verify this helper. Check the address and code.")
    return data["pin"], data["port"]


class PinnedConnection(http.client.HTTPSConnection):
    """Authenticate the exact enrolled leaf certificate before writing HTTP bytes."""

    def __init__(self, host: str, port: int, pin: str, timeout: float):
        if not PIN.fullmatch(pin):
            raise ValueError("An enrolled TLS certificate is required.")
        # This is a self-signed identity. The independently authenticated digest
        # replaces CA and host-name validation for this one connection only.
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        super().__init__(host, port, timeout=timeout, context=ctx)
        self._pin = pin

    def connect(self) -> None:
        super().connect()
        try:
            leaf = self.sock.getpeercert(binary_form=True)
            if not leaf or not hmac.compare_digest(hashlib.sha256(leaf).hexdigest(), self._pin):
                raise ssl.SSLCertVerificationError("The Open GM certificate has changed. Pair again.")
        except Exception:
            self.close()
            raise


def request_helper(host: str, port: int, token: str, pin: str, method: str, path: str,
                   data: Any, timeout: float) -> tuple[int, dict[str, Any]]:
    """No redirection, proxy configuration, URL credentials or automatic retries."""
    body = None if data is None else json.dumps(data, allow_nan=False).encode("utf-8")
    headers = {"Content-Type": "application/json", "Connection": "close"}
    if path != "/health":
        headers["X-GM-Token"] = token
    conn = PinnedConnection(host, port, pin, timeout)
    try:
        conn.connect()
        if path == "/command":
            conn.sock.settimeout(max(timeout, 45))
        conn.request(method, path, body=body, headers=headers)
        response = conn.getresponse()
        if 300 <= response.status < 400:
            raise RuntimeError("The helper address changed. Check the address and pairing code.")
        if response.status == 401:
            raise RuntimeError("The pairing code was not accepted. Check the code on the Gym Monster.")
        try:
            value = json.loads(response.read(2_000_001))
        except (ValueError, UnicodeError):
            value = None
        if not isinstance(value, dict):
            raise RuntimeError("The helper returned an unreadable reply.")
        return response.status, value
    except ssl.SSLCertVerificationError as exc:
        raise RuntimeError("The Open GM certificate changed. Check the helper and pair again.") from exc
    except (OSError, http.client.HTTPException) as exc:
        message = ("No command confirmation. Check the machine before trying again." if path == "/command"
                   else "Check the helper and confirm both devices are on the same Wi-Fi.")
        raise RuntimeError(message) from exc
    finally:
        conn.close()


def local_addresses() -> list[str]:
    """Offer nearby phone addresses without querying an external service."""
    hosts = {socket.gethostname(), socket.gethostname().split(".")[0] + ".local"}
    addresses: set[str] = set()
    for name in hosts:
        try:
            addresses.update(r[4][0] for r in socket.getaddrinfo(name, None, socket.AF_INET, socket.SOCK_STREAM))
        except OSError:
            pass
    return sorted(ip for ip in addresses if local_address(ip) and not ip.startswith("127."))
