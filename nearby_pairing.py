"""Short-lived LAN enrollment requests for zero-typing controller auto-pairing.

Adapted from the author's AniimoControl `nearby_pairing.py` design:
- Phone discovers `_opengm._tcp.` via NsdManager / Bonjour (no IP typing)
- Phone submits `{action: "begin", name, proof}` with a digest of its proof
- Mac app (`OpenGM.app`) displays an Approve / Deny prompt (loopback-only endpoint)
- Once approved, phone claims & receives a freshly minted Manager API token
  plus active Helper token, storing them encrypted in AndroidKeyStore / Keychain.
"""

from __future__ import annotations

import hashlib
import re
import secrets
import threading
import time
from dataclasses import dataclass
from typing import Any, Callable

TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{32,128}$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")


@dataclass
class PendingEnrollment:
    identifier: str
    name: str
    address: str
    proof_hash: str
    expires_at: float
    state: str = "pending"
    helper_port: int = 8765
    helper_token: str = ""
    helper_encrypted: bool = False
    helper_host: str = ""
    verification_code: str = ""
    owner_revision: str = ""
    failures: int = 0


class NearbyPairingBroker:
    def __init__(self, ttl_seconds: float = 90.0):
        self.ttl_seconds = ttl_seconds
        self._lock = threading.Lock()
        self._requests: dict[str, PendingEnrollment] = {}

    def _prune_locked(self) -> None:
        now = time.monotonic()
        expired = [k for k, v in self._requests.items() if v.expires_at <= now]
        for k in expired:
            del self._requests[k]

    def begin(self, name: str, proof_hash: str, address: str, *, pin: str = "", owner_revision: str = "") -> dict[str, Any]:
        clean_name = (name or "").strip()
        if not (1 <= len(clean_name) <= 64 and clean_name.isprintable()):
            raise ValueError("Invalid device name")
        if not HEX64_RE.fullmatch((proof_hash or "").lower()):
            raise ValueError("proof must be a 64-char lowercase sha256 hex digest")
        with self._lock:
            self._prune_locked()
            if len(self._requests) >= 12 or sum(r.address == address for r in self._requests.values()) >= 3:
                return {"state": "busy"}
            ident = secrets.token_urlsafe(24)
            # Bound to this pending request and to the exact TLS certificate
            # used by the computer. The phone alone shows the comparison code.
            if pin and not HEX64_RE.fullmatch(pin):
                raise ValueError("No secure phone connection is available.")
            challenge = f"opengm-manager-v1:{pin}:{ident}:{proof_hash.lower()}"
            code = hashlib.sha256(challenge.encode("ascii")).hexdigest()[:8].upper() if pin else ""
            self._requests[ident] = PendingEnrollment(
                identifier=ident,
                name=clean_name,
                address=address,
                proof_hash=proof_hash.lower(), verification_code=code, owner_revision=owner_revision,
                expires_at=time.monotonic() + self.ttl_seconds,
            )
            return {"id": ident, "state": "pending", "expires_in": int(self.ttl_seconds)}

    def pending_for_host(self, owner_revision: str = "") -> list[dict[str, Any]]:
        with self._lock:
            self._prune_locked()
            return [
                {"id": r.identifier, "name": r.name, "address": r.address, "state": r.state, "requires_code": bool(r.verification_code)}
                for r in self._requests.values()
                if r.state == "pending" and r.owner_revision == owner_revision
            ]

    def decide(
        self,
        identifier: str,
        allow: bool,
        *,
        helper_port: int = 8765,
        helper_token: str = "",
        helper_encrypted: bool = False,
        helper_host: str = "",
        verification_code: str = "",
        owner_revision: str = "",
    ) -> dict[str, Any]:
        with self._lock:
            self._prune_locked()
            req = self._requests.get(identifier)
            if not req or req.state != "pending" or req.owner_revision != owner_revision:
                return {"state": "expired"}
            if allow:
                if req.verification_code:
                    entered = verification_code.strip().replace(" ", "").replace("-", "").upper()
                    if not entered.isascii() or not secrets.compare_digest(entered, req.verification_code):
                        req.failures += 1
                        if req.failures >= 3:
                            del self._requests[identifier]
                            raise ValueError("Start pairing again from your phone.")
                        raise ValueError("Enter the eight characters shown in Open GM on your phone.")
                req.state = "approved"
                req.helper_port = int(helper_port)
                req.helper_token = helper_token
                req.helper_encrypted = helper_encrypted
                req.helper_host = helper_host
            else:
                req.state = "denied"
            return {"state": req.state}

    def check(self, identifier: str, raw_proof: str, address: str, *, claim: bool = False, cancel: bool = False,
              issue_token: Callable[[str], str] | None = None, owner_revision: str = "") -> dict[str, Any]:
        if not TOKEN_RE.fullmatch(raw_proof or ""):
            raise ValueError("Invalid proof token")
        digest = hashlib.sha256(raw_proof.encode("ascii")).hexdigest()
        with self._lock:
            self._prune_locked()
            req = self._requests.get(identifier)
            if not req or req.owner_revision != owner_revision or req.address != address or not secrets.compare_digest(req.proof_hash, digest):
                return {"state": "expired"}
            if cancel:
                del self._requests[identifier]
                return {"state": "denied"}
            if req.state == "denied":
                del self._requests[identifier]
                return {"state": "denied"}
            if req.state == "approved" and claim:
                # Issue only once the requesting phone actually claims its approval. An
                # abandoned, cancelled or expired enrollment must leave no live API key.
                if issue_token is None:
                    raise ValueError("No token issuer is available.")
                payload = {
                    "state": "paired",
                    "manager_token": issue_token(req.name),
                    "helper_port": req.helper_port,
                    "helper_token": req.helper_token,
                    "helper_encrypted": req.helper_encrypted,
                }
                if req.helper_host:  # left out when the helper runs on the computer the phone is pairing with
                    payload["helper_host"] = req.helper_host
                del self._requests[identifier]
                return payload
            return {"state": req.state}
