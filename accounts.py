"""Who is asking, and which Speediance account and database they get.

Two ways to run:

- Local (default): one person, one Speediance account, files next to the app.
- Hosted (OPENGM_HOSTED=1): many people on one server. Each Speediance account gets its own folder
  with its own encrypted credentials and database, and nothing is reachable without signing in.

The Speediance password is used once to sign in and is never written anywhere. What is stored is the
session token Speediance returns, encrypted with a key that lives outside the database.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import ipaddress
import os
import re
import secrets
import shutil
import sys
import threading
import time
from typing import Any
from urllib.parse import urlsplit

from flask import current_app, g, has_request_context, jsonify, redirect, request, session
from werkzeug.local import LocalProxy

from api_client import SpeedianceClient
from gm_store import GMStore

# Next to the program, also when it is packed as one file and unpacks its code somewhere temporary.
BASE_DIR = os.path.dirname(sys.executable if getattr(sys, "frozen", False) else os.path.abspath(__file__))
ACCOUNT_ID = re.compile(r"^[0-9a-f]{24}$")


def env_flag(name: str) -> bool:
    return os.environ.get(name, "").strip().lower() in {"1", "true", "yes", "on"}


def hosted() -> bool:
    return env_flag("OPENGM_HOSTED")


def data_dir() -> str:
    path = os.environ.get("OPENGM_DATA_DIR") or BASE_DIR
    os.makedirs(path, exist_ok=True)
    return path


def secret_key() -> bytes:
    """One random key per installation, from OPENGM_SECRET_KEY or a file only this user can read."""
    given = os.environ.get("OPENGM_SECRET_KEY", "")
    if given:
        if len(given) < 32:
            raise RuntimeError("OPENGM_SECRET_KEY must be at least 32 characters")
        return hashlib.sha256(given.encode()).digest()
    path = os.path.join(data_dir(), "secret.key")
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(secrets.token_bytes(32))
    except FileExistsError:
        pass
    with open(path, "rb") as f:
        key = f.read()
    if len(key) != 32:
        raise RuntimeError(f"{path} is damaged. Delete it and sign in again.")
    return key


class Vault:
    """Encrypts the Speediance session token.

    Uses Fernet (AES-128-CBC with HMAC-SHA256) from the `cryptography` package. When that package is not
    installed on a personal computer it falls back to a standard-library construction: HMAC-SHA256 in
    counter mode, then an HMAC-SHA256 tag over the result, with separate keys. Hosted mode requires Fernet.
    """

    def __init__(self, key: bytes, require_fernet: bool = False):
        self._enc = hmac.new(key, b"opengm/vault/encrypt", hashlib.sha256).digest()
        self._mac = hmac.new(key, b"opengm/vault/authenticate", hashlib.sha256).digest()
        try:
            from cryptography.fernet import Fernet
            self._fernet = Fernet(base64.urlsafe_b64encode(self._enc))
        except ImportError:
            if require_fernet:
                raise RuntimeError("Hosted mode needs the 'cryptography' package: pip install -r requirements.txt")
            self._fernet = None

    def _stream(self, nonce: bytes, data: bytes) -> bytes:
        out = bytearray()
        for i in range(0, len(data), 32):
            pad = hmac.new(self._enc, nonce + (i // 32).to_bytes(8, "big"), hashlib.sha256).digest()
            out += bytes(a ^ b for a, b in zip(data[i:i + 32], pad))
        return bytes(out)

    def encrypt(self, text: str) -> str:
        if self._fernet:
            return "f1:" + self._fernet.encrypt(text.encode()).decode()
        nonce = secrets.token_bytes(16)
        body = nonce + self._stream(nonce, text.encode())
        return "s1:" + base64.urlsafe_b64encode(body + hmac.new(self._mac, body, hashlib.sha256).digest()).decode()

    def decrypt(self, sealed: str) -> str | None:
        """The text, or None when the key does not match or the data was changed."""
        try:
            kind, data = sealed.split(":", 1)
            if kind == "f1" and self._fernet:
                return self._fernet.decrypt(data.encode()).decode()
            if kind == "s1":
                raw = base64.urlsafe_b64decode(data)
                body, tag = raw[:-32], raw[-32:]
                if len(body) >= 16 and hmac.compare_digest(tag, hmac.new(self._mac, body, hashlib.sha256).digest()):
                    return self._stream(body[:16], body[16:]).decode()
        except Exception:
            pass
        return None


class Account:
    def __init__(self, ident: str, client: SpeedianceClient, store: GMStore | None):
        self.id = ident
        self.client = client
        self._store = store

    @property
    def store(self) -> GMStore:
        if self._store is None:
            raise PermissionError("Sign in first")
        return self._store


class Accounts:
    def __init__(self):
        self.key = secret_key()
        self.vault = Vault(self.key, require_fernet=hosted())
        self._lock = threading.Lock()
        self._open: dict[str, Account] = {}
        self._local: Account | None = None
        if not hosted():
            self._primary = Account("local", SpeedianceClient(vault=self.vault, base_dir=data_dir()),
                                    GMStore(os.environ.get("GM_MANAGER_DB_PATH") or os.path.join(data_dir(), "gm_manager.db"), vault=self.vault))
            # The first account keeps all existing files and offline work.
            # Later accounts have separate notes, health records, tokens and history.
            if self._primary.client.credentials.get("user_id") and not self._primary.store.get_setting("profile_owner"):
                self._primary.store.set_setting("profile_owner", self._identity(self._primary.client))
            active = self._primary.store.get_setting("active_profile")
            self._local = self._local_profile(active) if active and ACCOUNT_ID.fullmatch(active) else self._primary

    def _identity(self, client: SpeedianceClient) -> str:
        return hmac.new(self.key, f"{client.region}:{client.credentials['user_id']}".encode(), hashlib.sha256).hexdigest()[:24]

    def _local_profile(self, ident: str) -> Account:
        if self._primary.store.get_setting("profile_owner") == ident:
            return self._primary
        folder = self.folder(ident)
        os.makedirs(folder, mode=0o700, exist_ok=True)
        return Account(ident, SpeedianceClient(vault=self.vault, base_dir=folder), GMStore(os.path.join(folder, "gm.db"), vault=self.vault))

    def use_local_login(self, signed_in: SpeedianceClient) -> Account:
        """Adopt a verified sign-in without crossing local account boundaries."""
        ident = self._identity(signed_in)
        with self._lock:
            if not self._primary.store.get_setting("profile_owner"):
                self._primary.store.set_setting("profile_owner", ident)
            account = self._local if self._local and self._local.id == ident else self._local_profile(ident)
            account.client.adopt_login(signed_in)
            account.client.session_revision = secrets.token_hex(16)
            account.store.set_setting("signed_out", None)
            self._primary.store.set_setting("active_profile", ident)
            self._local = account
            return account

    def folder(self, ident: str) -> str:
        if not ACCOUNT_ID.match(ident or ""):
            raise ValueError("bad account id")
        return os.path.join(data_dir(), "accounts", ident)

    def get(self, ident: str | None) -> Account | None:
        if self._local:
            return self._local
        if not ident or not ACCOUNT_ID.match(ident) or not os.path.isdir(self.folder(ident)):
            return None
        with self._lock:
            if ident not in self._open:
                if len(self._open) >= 64:
                    self._open.pop(next(iter(self._open)))
                folder = self.folder(ident)
                self._open[ident] = Account(ident, SpeedianceClient(vault=self.vault, base_dir=folder),
                                            GMStore(os.path.join(folder, "gm.db"), token_prefix=f"gm_{ident}.", vault=self.vault))
            return self._open[ident]

    def guest(self) -> Account:
        return Account("", SpeedianceClient(vault=self.vault, base_dir=None), None)

    def sign_in(self, email: str, password: str, region: str, *, only: Account | None = None) -> tuple[Account | None, str]:
        """Signs in at Speediance and returns the account it belongs to. With `only`, never switches to another account."""
        # A rejected login must not change the live client's region or cached data.
        client = self.guest().client
        client.set_region(region)
        ok, message, _ = client.login(email, password)
        if not ok:
            return None, message
        if self._local:
            if not self._may_adopt(client, only):
                return None, "This computer belongs to another Speediance account. Sign in on the computer to change it."
            return self.use_local_login(client), message
        ident = self._identity(client)
        os.makedirs(self.folder(ident), mode=0o700, exist_ok=True)
        account = self.get(ident)
        account.client.adopt_login(client)
        return account, message

    def _may_adopt(self, client: SpeedianceClient, only: Account | None) -> bool:
        if only is None:
            return True
        owner = self._primary.store.get_setting("profile_owner") if only.id == "local" else only.id
        return only is self._local and (not owner or owner == self._identity(client))

    def share_sign_in(self, data: dict[str, Any], *, only: Account | None = None) -> tuple[Account | None, str]:
        """Takes over the sign-in of the same person's phone or computer, after Speediance has accepted it. No password is involved."""
        user, token = data.get("user_id"), data.get("token")
        if not self._local or not all(isinstance(v, str) and 1 <= len(v) <= 4096 and v.isascii() and v.isprintable() for v in (user, token)):
            return None, "That is not a Speediance sign-in."
        client = self.guest().client
        client.set_region(data.get("region"))
        unit = data.get("unit")
        client.update_settings(user_id=user, token=token, region=client.region, unit=unit if unit in (0, 1) else 0)
        if not self._may_adopt(client, only):
            return None, "This computer belongs to another Speediance account. Sign in on the computer to change it."
        client.get_categories()  # refuses a sign-in that has ended
        account = self.use_local_login(client)
        account.client.update_settings(unit=client.credentials["unit"])
        return account, "Signed in"

    def delete(self, ident: str) -> None:
        """Removes everything kept for one hosted account."""
        folder = self.folder(ident)
        with self._lock:
            self._open.pop(ident, None)
        shutil.rmtree(folder, ignore_errors=True)

    def from_token(self, raw: str) -> tuple[Account | None, dict[str, Any] | None]:
        """Finds the account and the permissions behind an API token."""
        ident = None
        if not self._local:
            m = re.match(r"^gm_([0-9a-f]{24})\.", raw or "")
            ident = m.group(1) if m else None
        account = self.get(ident)
        info = account.store.verify_api_token(raw) if account else None
        return (account, info) if info else (None, None)


def current_account() -> Account:
    accounts: Accounts = current_app.extensions["opengm_accounts"] if has_request_context() else _fallback()
    if has_request_context() and getattr(g, "account", None):
        return g.account
    return accounts.get(None) or accounts.guest()


_shared: Accounts | None = None


def _fallback() -> Accounts:
    if _shared is None:
        raise RuntimeError("accounts are not set up")
    return _shared


client_proxy = LocalProxy(lambda: current_account().client)
store_proxy = LocalProxy(lambda: current_account().store)


# Who may reach what

_attempts: dict[str, list[float]] = {}


def too_many_attempts(addr: str | None, limit: int = 10, window: float = 600) -> bool:
    """Slows down password guessing through a hosted sign-in form."""
    now = time.monotonic()
    recent = [t for t in _attempts.get(addr or "", []) if now - t < window]
    if len(_attempts) > 10_000:
        _attempts.clear()
    _attempts[addr or ""] = [*recent, now]
    return len(recent) >= limit


def on_this_computer() -> bool:
    """True for the person at this computer. A request passed on by another web server only looks local."""
    return not request.environ.get("opengm.lan") and is_loopback(request.remote_addr) and not any(h in request.headers for h in ("X-Forwarded-For", "Forwarded", "X-Real-IP"))


def is_loopback(addr: str | None) -> bool:
    try:
        return addr is None or ipaddress.ip_address(addr).is_loopback
    except ValueError:
        return addr == "localhost"


def _host_allowed(host: str) -> bool:
    """Refuses names that merely resolve to this computer, so a website cannot reach it through DNS tricks."""
    name = (urlsplit("//" + host).hostname or "").lower()
    allowed = {h.strip().lower() for h in os.environ.get("OPENGM_ALLOWED_HOSTS", "").split(",") if h.strip()}
    if hosted():
        return not allowed or name in allowed
    try:
        ipaddress.ip_address(name)
        return True
    except ValueError:
        return name == "localhost" or name.endswith((".local", ".localhost")) or "." not in name or name in allowed


def same_origin() -> bool:
    """False when another website is trying to act through this browser."""
    origin = request.headers.get("Origin")
    if origin and origin != "null":
        return urlsplit(origin).netloc.lower() == request.host.lower()
    return origin is None and request.headers.get("Sec-Fetch-Site", "same-origin") in {"same-origin", "same-site", "none"}


def wants_json() -> bool:
    return request.path.startswith(("/api/", "/mcp", "/debug/"))


OPEN_PATHS = ("/static/", "/favicon.ico", "/api/v1/openapi.json", "/api/v1/nearby-pairing")


def guard_request():
    """Runs before every request. Picks the account and turns away anyone who should not be here."""
    accounts: Accounts = current_app.extensions["opengm_accounts"]
    if not _host_allowed(request.host):
        return "This address is not allowed. Add it to OPENGM_ALLOWED_HOSTS.", 421

    auth = request.headers.get("Authorization", "")
    if request.environ.get("opengm.lan"):
        if not request.is_secure or not request.path.startswith("/api/v1/"):
            return jsonify({"error": "Only the secure phone API is available here."}), 404
        if request.path != "/api/v1/nearby-pairing" and not auth.lower().startswith("bearer "):
            return jsonify({"error": "Pair the phone with Open Manager first."}), 401
    if auth.lower().startswith("bearer "):
        g.account, g.token = accounts.from_token(auth[7:].strip())
        if not g.account:
            return jsonify({"error": "This token is not valid, or it was revoked."}), 401
        if not (request.path.startswith("/api/v1/") or request.path == "/mcp"):
            return jsonify({"error": "Tokens work on /api/v1 and /mcp only."}), 403
        return None

    link = request.path.startswith("/mcp/t/")  # carries its own secret and is called by other companies' servers
    if request.path == "/api/v1/calendar.ics" and request.args.get("token"):
        g.account, g.token = accounts.from_token(request.args["token"])
        if not g.account or not {"calendar", "read"} & set(g.token["scopes"]):
            g.account = None
            return "This calendar address is not valid, or it was revoked.", 401
        return None
    if request.method not in {"GET", "HEAD", "OPTIONS"} and not link and not same_origin():
        return jsonify({"error": "Request came from another website."}), 403
    if request.path.startswith(OPEN_PATHS) or request.path == "/unlock" or request.path == "/mcp" or link:
        g.account = accounts.get(session.get("uid"))
        return None

    if hosted():
        g.account = accounts.get(session.get("uid"))
        if request.path.startswith("/debug"):
            return "Not available on a hosted server.", 404
        if g.account or request.path in {"/settings", "/login"}:
            return None
        return (jsonify({"error": "Sign in first."}), 401) if wants_json() else redirect(f"{request.script_root}/settings")

    g.account = accounts.get(None)
    local = on_this_computer()
    if request.path.startswith("/debug") and not local:
        return "Debugging is available on the local computer only.", 404
    # Revoke an unlocked browser as soon as its source token is revoked.
    browser_key = session.get("hub_token")
    unlocked = bool(browser_key and g.account.store.permits_browser(browser_key))
    if browser_key and not unlocked:
        session.pop("hub_token", None)
    if env_flag("GM_API_REQUIRE_TOKEN") and request.path.startswith("/api/v1/") and not (unlocked or (local and session.get("hub"))):
        return jsonify({"error": "Unauthorized. Send Authorization: Bearer <token>."}), 401
    if local or env_flag("OPENGM_ALLOW_LAN") or unlocked:
        if local and not wants_json():
            session["hub"] = True  # lets the pages opened here use the API without a token
            session.permanent = True
        return None
    if wants_json():
        return jsonify({"error": "Unauthorized. Send Authorization: Bearer <token>."}), 401
    return redirect(f"{request.script_root}/unlock")


class PrefixMiddleware:
    """Serves the app below a path such as /opengm, whether or not the web server strips it."""

    def __init__(self, app, prefix: str):
        self.app = app
        self.prefix = "/" + prefix.strip("/") if prefix.strip("/") else ""

    def __call__(self, environ, start_response):
        if self.prefix:
            path = environ.get("PATH_INFO", "")
            if path == self.prefix or path.startswith(self.prefix + "/"):
                environ["PATH_INFO"] = path[len(self.prefix):] or "/"
            environ["SCRIPT_NAME"] = self.prefix
        return self.app(environ, start_response)


def install(app) -> Accounts:
    global _shared
    accounts = _shared = Accounts()
    app.extensions["opengm_accounts"] = accounts
    app.secret_key = hmac.new(accounts.key, b"opengm/session", hashlib.sha256).digest()
    prefix = os.environ.get("OPENGM_BASE_PATH", "")
    app.config.update(SESSION_COOKIE_NAME="opengm", SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE="Lax",
                      SESSION_COOKIE_SECURE=hosted() and not env_flag("OPENGM_INSECURE_COOKIES"),
                      SESSION_COOKIE_PATH="/" + prefix.strip("/"), MAX_CONTENT_LENGTH=8 * 1024 * 1024)
    app.wsgi_app = PrefixMiddleware(app.wsgi_app, prefix)
    if env_flag("OPENGM_TRUST_PROXY"):
        from werkzeug.middleware.proxy_fix import ProxyFix
        app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)
    app.before_request(guard_request)

    @app.before_request
    def _check_session():
        if request.method in {"GET", "HEAD", "OPTIONS"} or not getattr(g, "account", None):
            return None
        expected = request.headers.get("X-OpenGM-Session") or request.form.get("_session_revision")
        if expected and expected != g.account.client.session_revision:
            message = "The account or weight unit changed. Reload before making changes."
            return jsonify({"error": message, "message": message}), 409

    @app.after_request
    def _headers(resp):
        resp.headers.setdefault("X-Content-Type-Options", "nosniff")
        resp.headers.setdefault("X-Frame-Options", "SAMEORIGIN")
        resp.headers.setdefault("Referrer-Policy", "same-origin")
        if not request.path.startswith("/static/"):
            resp.headers.setdefault("Cache-Control", "no-store")
        return resp

    return accounts
