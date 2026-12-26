"""Short-lived LAN enrollment requests for zero-typing controller auto-pairing.

Adapted from the author's AniimoControl `nearby_pairing.py` design:
- Phone discovers `_opengm._tcp.` via NsdManager / Bonjour (no IP typing)
- Phone submits `{action: "begin", name, proof_hash, credential_hash}`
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
from typing import Any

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
    issued_token: str | None = None
    helper_port: int = 8765
    helper_token: str = ""
    helper_host: str = ""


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

    def begin(self, name: str, proof_hash: str, address: str) -> dict[str, Any]:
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
            self._requests[ident] = PendingEnrollment(
                identifier=ident,
                name=clean_name,
                address=address,
                proof_hash=proof_hash.lower(),
                expires_at=time.monotonic() + self.ttl_seconds,
            )
            return {"id": ident, "state": "pending", "expires_in": int(self.ttl_seconds)}

    def pending_for_host(self) -> list[dict[str, Any]]:
        with self._lock:
            self._prune_locked()
            return [
                {"id": r.identifier, "name": r.name, "address": r.address, "state": r.state}
                for r in self._requests.values()
                if r.state == "pending"
            ]

    def decide(
        self,
        identifier: str,
        allow: bool,
        *,
        issued_token: str | None = None,
        helper_port: int = 8765,
        helper_token: str = "",
        helper_host: str = "",
    ) -> dict[str, Any]:
        with self._lock:
            self._prune_locked()
            req = self._requests.get(identifier)
            if not req or req.state != "pending":
                return {"state": "expired"}
            if allow:
                req.state = "approved"
                req.issued_token = issued_token
                req.helper_port = int(helper_port)
                req.helper_token = helper_token
                req.helper_host = helper_host
            else:
                req.state = "denied"
            return {"state": req.state}

    def check(self, identifier: str, raw_proof: str, address: str, *, claim: bool = False, cancel: bool = False) -> dict[str, Any]:
        if not TOKEN_RE.fullmatch(raw_proof or ""):
            raise ValueError("Invalid proof token")
        digest = hashlib.sha256(raw_proof.encode("ascii")).hexdigest()
        with self._lock:
            self._prune_locked()
            req = self._requests.get(identifier)
            if not req or req.address != address or not secrets.compare_digest(req.proof_hash, digest):
                return {"state": "expired"}
            if cancel:
                del self._requests[identifier]
                return {"state": "denied"}
            if req.state == "denied":
                del self._requests[identifier]
                return {"state": "denied"}
            if req.state == "approved" and claim:
                payload = {
                    "state": "paired",
                    "manager_token": req.issued_token or "",
                    "helper_port": req.helper_port,
                    "helper_token": req.helper_token,
                }
                if req.helper_host:  # left out when the helper runs on the computer the phone is pairing with
                    payload["helper_host"] = req.helper_host
                del self._requests[identifier]
                return payload
            return {"state": req.state}
