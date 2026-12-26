"""The shared library: workouts and custom exercises people publish for others to copy.

Everyone on one server shares one database. A local install can join a server's library by setting
OPENGM_COMMUNITY_URL to its address and OPENGM_COMMUNITY_TOKEN to a token created there.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import sqlite3
from contextlib import contextmanager
from datetime import datetime, timezone
from typing import Any

import requests

KINDS = {"workout", "exercise"}
REPORTS_TO_HIDE = 5
MAX_ITEMS_PER_AUTHOR = 200


class Community:
    def __init__(self, path: str, key: bytes):
        self.path, self.key = path, key
        with self._conn() as c:
            c.executescript("""
                CREATE TABLE IF NOT EXISTS items (
                    id INTEGER PRIMARY KEY, kind TEXT NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL, author TEXT NOT NULL,
                    author_key TEXT NOT NULL, tags TEXT NOT NULL, search TEXT NOT NULL, payload TEXT NOT NULL, copies INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS reports (item_id INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE, who TEXT NOT NULL, reason TEXT NOT NULL,
                    PRIMARY KEY (item_id, who));
            """)

    @contextmanager
    def _conn(self):
        c = sqlite3.connect(self.path, timeout=10)
        c.row_factory = sqlite3.Row
        c.execute("PRAGMA foreign_keys=ON")
        try:
            with c:
                yield c
        finally:
            c.close()

    def _who(self, account: str) -> str:
        return hmac.new(self.key, f"community:{account}".encode(), hashlib.sha256).hexdigest()[:32]

    def _view(self, r: sqlite3.Row, who: str, full: bool = False) -> dict[str, Any]:
        out = {k: r[k] for k in ("id", "kind", "title", "description", "author", "copies", "created_at")}
        payload = json.loads(r["payload"])
        out.update(tags=json.loads(r["tags"]), mine=r["author_key"] == who, exercise_count=len(payload.get("exercises", [])),
                   exercises=[e.get("name", "") for e in payload.get("exercises", [])][:12])
        if full:
            out["payload"] = payload
        return out

    def list(self, account: str, *, q: str = "", kind: str = "", sort: str = "new", mine: bool = False, limit: int = 60) -> list[dict[str, Any]]:
        who = self._who(account)
        where, args = ["((SELECT COUNT(*) FROM reports WHERE item_id=items.id)<? OR author_key=?)"], [REPORTS_TO_HIDE, who]
        if kind in KINDS:
            where.append("kind=?"); args.append(kind)
        if mine:
            where.append("author_key=?"); args.append(who)
        for word in q.lower().split()[:8]:
            where.append("search LIKE ? ESCAPE '\\'")
            args.append("%" + word.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%")
        with self._conn() as c:
            rows = c.execute(f"SELECT * FROM items WHERE {' AND '.join(where)} ORDER BY {'copies DESC, id DESC' if sort == 'popular' else 'id DESC'} LIMIT ?",
                             (*args, max(1, min(200, limit)))).fetchall()
        return [self._view(r, who) for r in rows]

    def get(self, account: str, item_id: int) -> dict[str, Any] | None:
        with self._conn() as c:
            r = c.execute("SELECT * FROM items WHERE id=?", (item_id,)).fetchone()
        return self._view(r, self._who(account), True) if r else None

    def publish(self, account: str, kind: str, title: str, description: str, author: str, tags: list[str], payload: dict[str, Any]) -> dict[str, Any]:
        title, who = " ".join(title.split())[:80], self._who(account)
        if kind not in KINDS or not title or not payload.get("exercises"):
            raise ValueError("A title and at least one exercise are needed.")
        text = json.dumps(payload)
        if len(text) > 100_000:
            raise ValueError("This workout is too large to share.")
        tags = [t.strip().lower()[:24] for t in tags if t.strip()][:8]
        description, author = description.strip()[:1000], (" ".join(author.split()) or "Anonymous")[:40]
        search = " ".join([title, description, author, *tags, *(e.get("name", "") for e in payload["exercises"])]).lower()
        with self._conn() as c:
            if c.execute("SELECT COUNT(*) FROM items WHERE author_key=?", (who,)).fetchone()[0] >= MAX_ITEMS_PER_AUTHOR:
                raise ValueError("You have reached the limit for shared items. Remove one first.")
            # Publishing the same title again replaces your earlier version.
            c.execute("DELETE FROM items WHERE author_key=? AND kind=? AND title=?", (who, kind, title))
            new = c.execute("INSERT INTO items (kind,title,description,author,author_key,tags,search,payload,created_at) VALUES (?,?,?,?,?,?,?,?,?)",
                            (kind, title, description, author, who, json.dumps(tags), search, text, datetime.now(timezone.utc).isoformat(timespec="seconds"))).lastrowid
        return self.get(account, new)

    def copied(self, item_id: int) -> None:
        with self._conn() as c:
            c.execute("UPDATE items SET copies=copies+1 WHERE id=?", (item_id,))

    def remove(self, account: str, item_id: int) -> bool:
        with self._conn() as c:
            return c.execute("DELETE FROM items WHERE id=? AND author_key=?", (item_id, self._who(account))).rowcount > 0

    def remove_all(self, account: str) -> None:
        with self._conn() as c:
            c.execute("DELETE FROM items WHERE author_key=?", (self._who(account),))

    def report(self, account: str, item_id: int, reason: str) -> bool:
        if not self.get(account, item_id):
            return False
        with self._conn() as c:
            c.execute("INSERT OR REPLACE INTO reports VALUES (?,?,?)", (item_id, self._who(account), reason[:300]))
        return True


class RemoteCommunity:
    """The same library, kept on another Open Manager server."""

    def __init__(self, url: str, token: str):
        self.url, self.token = url.rstrip("/") + "/api/v1/community", token

    def _call(self, method: str, path: str = "", **kw) -> Any:
        try:
            r = requests.request(method, self.url + path, headers={"Authorization": f"Bearer {self.token}"}, timeout=15, allow_redirects=False, **kw)
            data = r.json()
        except (requests.RequestException, ValueError):
            raise ValueError("The shared library server did not answer.") from None
        if r.status_code == 404:
            return None
        if r.status_code >= 400:
            raise ValueError(str(data.get("error") or "The shared library server refused this."))
        return data

    def list(self, account, *, q="", kind="", sort="new", mine=False, limit=60):
        return (self._call("GET", params={"q": q, "kind": kind, "sort": sort, "mine": int(mine), "limit": limit}) or {}).get("items", [])

    def get(self, account, item_id):
        return self._call("GET", f"/{int(item_id)}")

    def publish(self, account, kind, title, description, author, tags, payload):
        return self._call("POST", json={"kind": kind, "title": title, "description": description, "author": author, "tags": tags, "payload": payload})

    def copied(self, item_id):
        self._call("POST", f"/{int(item_id)}/copied")

    def remove(self, account, item_id):
        return bool(self._call("DELETE", f"/{int(item_id)}"))

    def remove_all(self, account):
        for i in self.list(account, mine=True, limit=200):
            self.remove(account, i["id"])

    def report(self, account, item_id, reason):
        return bool(self._call("POST", f"/{int(item_id)}/report", json={"reason": reason}))


def open_community(folder: str, key: bytes) -> Any:
    url = os.environ.get("OPENGM_COMMUNITY_URL", "").strip()
    return RemoteCommunity(url, os.environ.get("OPENGM_COMMUNITY_TOKEN", "")) if url else Community(os.path.join(folder, "community.db"), key)
