"""Persistent local SQLite store for Open GM Manager parity features.

Stores archived workouts (bypassing Speediance's 50-custom-workout limit),
super/compound/giant set groupings, favorites/hidden flags, custom exercise
notes (max 500 chars), manual/Health activities, Wellness+ metrics, nutrition
entries/targets, coach chat history, SHA-256 hashed personal API tokens, and
Direct Wi-Fi helper settings.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import secrets
import sqlite3
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from typing import Any

MAX_NOTE_LENGTH = 500
VALID_SET_GROUP_TYPES = {"superset", "compound", "giant"}
VALID_HEALTH_METRICS = {
    "wellness_monitor",
    "wellness_age",
    "strength_score",
    "crf",
    "vo2max",
    "resting_hr",
    "hrv",
    "sleep_score",
    "body_weight",
    "body_fat",
    "sleep_hours",
    "steps",
    "recovery",
}


def _number(value: Any) -> float:
    if isinstance(value, bool):
        raise ValueError("Use a nonnegative number.")
    try:
        n = float(value)
    except (TypeError, ValueError, OverflowError):
        raise ValueError("Use a nonnegative number.") from None
    if not math.isfinite(n) or not 0 <= n <= 1e12:
        raise ValueError("Use a finite, nonnegative value in the expected unit.")
    return n


def _text(value: Any, limit: int, required: bool = True) -> str:
    if not isinstance(value, str) or (required and not value.strip()) or len(value.strip()) > limit:
        raise ValueError("Check the text and length of the entry.")
    return value.strip()


def _date(value: Any, timestamp: bool = False) -> str:
    raw = _text(value, 50)
    try:
        if timestamp:
            datetime.fromisoformat(raw.replace("Z", "+00:00"))
        elif datetime.strptime(raw, "%Y-%m-%d").date().isoformat() != raw:
            raise ValueError
    except ValueError:
        raise ValueError("Use an ISO calendar date or timestamp.") from None
    return raw


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def default_db_path() -> str:
    env_path = os.environ.get("GM_MANAGER_DB_PATH")
    if env_path:
        return env_path
    return os.path.join(os.environ.get("OPENGM_DATA_DIR") or os.path.dirname(os.path.abspath(__file__)), "gm_manager.db")


def hash_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


class GMStore:
    """Thread-safe-per-call SQLite repository for Open GM Manager."""

    def __init__(self, db_path: str | None = None, token_prefix: str = "gm_", *, vault: Any = None):
        self._vault = vault
        self.token_prefix = token_prefix
        self.db_path = db_path or default_db_path()
        parent = os.path.dirname(os.path.abspath(self.db_path))
        if parent:
            os.makedirs(parent, exist_ok=True)
        self._init_schema()
        if self._vault is not None:
            legacy = self.get_setting("helper")
            if isinstance(legacy, dict) and "token" in legacy:
                self.save_helper_config(legacy)

    @contextmanager
    def _conn(self):
        conn = sqlite3.connect(self.db_path, timeout=10)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA foreign_keys=ON")
        try:
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    def _init_schema(self) -> None:
        with self._conn() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS archived_workouts (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL,
                    exercises_json TEXT NOT NULL,
                    set_groups_json TEXT NOT NULL DEFAULT '[]',
                    coach_voice TEXT NOT NULL DEFAULT 'liz',
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    tags_json TEXT NOT NULL DEFAULT '[]',
                    remote_template_id INTEGER,
                    remote_code TEXT,
                    source TEXT NOT NULL DEFAULT 'local',
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS exercise_prefs (
                    exercise_id TEXT PRIMARY KEY,
                    exercise_name TEXT NOT NULL DEFAULT '',
                    is_favorite INTEGER NOT NULL DEFAULT 0,
                    is_hidden INTEGER NOT NULL DEFAULT 0,
                    note TEXT NOT NULL DEFAULT '',
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS activities (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    activity_type TEXT NOT NULL,
                    title TEXT NOT NULL,
                    activity_date TEXT NOT NULL,
                    duration_min REAL NOT NULL DEFAULT 0,
                    calories REAL NOT NULL DEFAULT 0,
                    volume REAL NOT NULL DEFAULT 0,
                    distance_m REAL NOT NULL DEFAULT 0,
                    source TEXT NOT NULL DEFAULT 'manual',
                    payload_json TEXT NOT NULL DEFAULT '{}',
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS health_metrics (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    metric_key TEXT NOT NULL,
                    value REAL NOT NULL,
                    unit TEXT NOT NULL DEFAULT '',
                    recorded_at TEXT NOT NULL,
                    source TEXT NOT NULL DEFAULT 'manual'
                );

                CREATE TABLE IF NOT EXISTS nutrition_entries (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    entry_date TEXT NOT NULL,
                    meal TEXT NOT NULL DEFAULT 'snack',
                    description TEXT NOT NULL,
                    calories REAL NOT NULL DEFAULT 0,
                    protein_g REAL NOT NULL DEFAULT 0,
                    carbs_g REAL NOT NULL DEFAULT 0,
                    fat_g REAL NOT NULL DEFAULT 0,
                    barcode TEXT,
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS nutrition_targets (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    calories REAL NOT NULL DEFAULT 2200,
                    protein_g REAL NOT NULL DEFAULT 160,
                    carbs_g REAL NOT NULL DEFAULT 220,
                    fat_g REAL NOT NULL DEFAULT 70,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS api_tokens (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    label TEXT NOT NULL,
                    token_hash TEXT NOT NULL UNIQUE,
                    token_prefix TEXT NOT NULL,
                    scopes_json TEXT NOT NULL DEFAULT '["read","write"]',
                    created_at TEXT NOT NULL,
                    last_used_at TEXT
                );

                CREATE TABLE IF NOT EXISTS coach_messages (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    role TEXT NOT NULL,
                    content TEXT NOT NULL,
                    metadata_json TEXT NOT NULL DEFAULT '{}',
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS settings (
                    key TEXT PRIMARY KEY,
                    value_json TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS sessions (
                    training_id TEXT PRIMARY KEY,
                    kind INTEGER NOT NULL DEFAULT 0,
                    title TEXT NOT NULL,
                    session_date TEXT NOT NULL,
                    started_at INTEGER NOT NULL DEFAULT 0,
                    duration_sec REAL NOT NULL DEFAULT 0,
                    calories REAL NOT NULL DEFAULT 0,
                    volume REAL NOT NULL DEFAULT 0,
                    unit TEXT NOT NULL DEFAULT 'kg',
                    detail TEXT NOT NULL DEFAULT 'pending'
                );
                CREATE INDEX IF NOT EXISTS sessions_by_date ON sessions(session_date);

                CREATE TABLE IF NOT EXISTS session_sets (
                    training_id TEXT NOT NULL REFERENCES sessions(training_id) ON DELETE CASCADE,
                    seq INTEGER NOT NULL,
                    exercise_id TEXT NOT NULL,
                    exercise_name TEXT NOT NULL,
                    muscle TEXT NOT NULL DEFAULT '',
                    set_no INTEGER NOT NULL,
                    side TEXT NOT NULL DEFAULT '',
                    reps INTEGER NOT NULL DEFAULT 0,
                    target INTEGER NOT NULL DEFAULT 0,
                    weight REAL NOT NULL DEFAULT 0,
                    volume REAL NOT NULL DEFAULT 0,
                    seconds REAL NOT NULL DEFAULT 0,
                    PRIMARY KEY (training_id, seq)
                );
                CREATE INDEX IF NOT EXISTS sets_by_exercise ON session_sets(exercise_id);
                CREATE INDEX IF NOT EXISTS metrics_by_key ON health_metrics(metric_key, recorded_at);
                """
            )
            columns = {r["name"] for r in conn.execute("PRAGMA table_info(activities)")}
            for name in ("external_id", "started_at"):
                if name not in columns:
                    conn.execute(f"ALTER TABLE activities ADD COLUMN {name} TEXT")
            conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS activities_source_id ON activities(source,external_id) WHERE external_id IS NOT NULL")
            conn.execute("DROP INDEX IF EXISTS activities_external")

    # --- Archived workouts (unlimited beyond Speediance 50-workout limit) ---

    def list_archived_workouts(self, query: str | None = None) -> list[dict[str, Any]]:
        with self._conn() as conn:
            if query:
                rows = conn.execute(
                    "SELECT * FROM archived_workouts WHERE name LIKE ? ORDER BY sort_order ASC, id DESC",
                    (f"%{query}%",),
                ).fetchall()
            else:
                rows = conn.execute(
                    "SELECT * FROM archived_workouts ORDER BY sort_order ASC, id DESC"
                ).fetchall()
        return [self._row_to_workout(r) for r in rows]

    def get_archived_workout(self, workout_id: int) -> dict[str, Any] | None:
        with self._conn() as conn:
            row = conn.execute(
                "SELECT * FROM archived_workouts WHERE id = ?", (int(workout_id),)
            ).fetchone()
        return self._row_to_workout(row) if row else None

    def save_archived_workout(
        self,
        name: str,
        exercises: list[dict[str, Any]],
        *,
        workout_id: int | None = None,
        set_groups: list[dict[str, Any]] | None = None,
        coach_voice: str = "liz",
        tags: list[str] | None = None,
        remote_template_id: int | None = None,
        remote_code: str | None = None,
        source: str = "local",
    ) -> dict[str, Any]:
        clean_name = (name or "").strip()
        if not clean_name:
            raise ValueError("Workout name is required")
        groups = self._validate_set_groups(set_groups or [])
        now = _utc_now_iso()
        with self._conn() as conn:
            if workout_id is not None:
                existing = conn.execute(
                    "SELECT id FROM archived_workouts WHERE id = ?", (int(workout_id),)
                ).fetchone()
                if not existing:
                    raise KeyError(f"Archived workout {workout_id} not found")
                conn.execute(
                    """
                    UPDATE archived_workouts
                    SET name=?, exercises_json=?, set_groups_json=?, coach_voice=?,
                        tags_json=?, remote_template_id=?, remote_code=?, source=?, updated_at=?
                    WHERE id=?
                    """,
                    (
                        clean_name,
                        json.dumps(exercises),
                        json.dumps(groups),
                        coach_voice or "liz",
                        json.dumps(tags or []),
                        remote_template_id,
                        remote_code,
                        source,
                        now,
                        int(workout_id),
                    ),
                )
                row = conn.execute(
                    "SELECT * FROM archived_workouts WHERE id = ?", (int(workout_id),)
                ).fetchone()
            else:
                max_order = conn.execute(
                    "SELECT COALESCE(MAX(sort_order), -1) FROM archived_workouts"
                ).fetchone()[0]
                cur = conn.execute(
                    """
                    INSERT INTO archived_workouts
                        (name, exercises_json, set_groups_json, coach_voice, sort_order,
                         tags_json, remote_template_id, remote_code, source, created_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        clean_name,
                        json.dumps(exercises),
                        json.dumps(groups),
                        coach_voice or "liz",
                        int(max_order) + 1,
                        json.dumps(tags or []),
                        remote_template_id,
                        remote_code,
                        source,
                        now,
                        now,
                    ),
                )
                row = conn.execute(
                    "SELECT * FROM archived_workouts WHERE id = ?", (cur.lastrowid,)
                ).fetchone()
        return self._row_to_workout(row)

    def delete_archived_workout(self, workout_id: int) -> bool:
        with self._conn() as conn:
            cur = conn.execute(
                "DELETE FROM archived_workouts WHERE id = ?", (int(workout_id),)
            )
            return cur.rowcount > 0

    def reorder_archived_workouts(self, ordered_ids: list[int]) -> list[dict[str, Any]]:
        now = _utc_now_iso()
        with self._conn() as conn:
            for idx, wid in enumerate(ordered_ids):
                conn.execute(
                    "UPDATE archived_workouts SET sort_order=?, updated_at=? WHERE id=?",
                    (idx, now, int(wid)),
                )
        return self.list_archived_workouts()

    def update_workout_set_groups(
        self, workout_id: int, set_groups: list[dict[str, Any]]
    ) -> dict[str, Any]:
        validated = self._validate_set_groups(set_groups)
        now = _utc_now_iso()
        with self._conn() as conn:
            cur = conn.execute(
                "UPDATE archived_workouts SET set_groups_json=?, updated_at=? WHERE id=?",
                (json.dumps(validated), now, int(workout_id)),
            )
            if cur.rowcount == 0:
                raise KeyError(f"Archived workout {workout_id} not found")
            row = conn.execute(
                "SELECT * FROM archived_workouts WHERE id = ?", (int(workout_id),)
            ).fetchone()
        return self._row_to_workout(row)

    @staticmethod
    def _validate_set_groups(set_groups: list[dict[str, Any]]) -> list[dict[str, Any]]:
        cleaned = []
        for idx, g in enumerate(set_groups):
            gtype = str(g.get("type", "superset")).lower()
            if gtype not in VALID_SET_GROUP_TYPES:
                raise ValueError(f"Invalid set group type '{gtype}' (expected {sorted(VALID_SET_GROUP_TYPES)})")
            indices = [int(i) for i in g.get("exercise_indices", [])]
            if len(indices) < 2:
                raise ValueError("A superset/compound/giant set must include at least 2 exercises")
            if gtype == "giant" and len(indices) < 3:
                raise ValueError("A giant set must include at least 3 exercises")
            cleaned.append(
                {
                    "id": str(g.get("id") or f"{gtype}-{idx + 1}"),
                    "type": gtype,
                    "label": str(g.get("label") or gtype.title()),
                    "exercise_indices": indices,
                    "rest_after_sec": int(g.get("rest_after_sec", 60)),
                }
            )
        return cleaned

    @staticmethod
    def _row_to_workout(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "name": row["name"],
            "exercises": json.loads(row["exercises_json"]),
            "set_groups": json.loads(row["set_groups_json"]),
            "coach_voice": row["coach_voice"],
            "sort_order": row["sort_order"],
            "tags": json.loads(row["tags_json"]),
            "remote_template_id": row["remote_template_id"],
            "remote_code": row["remote_code"],
            "source": row["source"],
            "created_at": row["created_at"],
            "updated_at": row["updated_at"],
        }

    # --- Exercise favorites, hidden flags, and custom notes (max 500 chars) ---

    def _get_or_default_pref(self, conn: sqlite3.Connection, exercise_id: str) -> dict[str, Any]:
        row = conn.execute(
            "SELECT * FROM exercise_prefs WHERE exercise_id = ?", (str(exercise_id),)
        ).fetchone()
        if row:
            return {
                "exercise_id": row["exercise_id"],
                "exercise_name": row["exercise_name"],
                "is_favorite": bool(row["is_favorite"]),
                "is_hidden": bool(row["is_hidden"]),
                "note": row["note"],
                "updated_at": row["updated_at"],
            }
        return {
            "exercise_id": str(exercise_id),
            "exercise_name": "",
            "is_favorite": False,
            "is_hidden": False,
            "note": "",
            "updated_at": None,
        }

    def set_exercise_pref(
        self,
        exercise_id: str | int,
        *,
        exercise_name: str | None = None,
        is_favorite: bool | None = None,
        is_hidden: bool | None = None,
        note: str | None = None,
    ) -> dict[str, Any]:
        eid = str(exercise_id).strip()
        if not eid:
            raise ValueError("exercise_id is required")
        if note is not None and len(note) > MAX_NOTE_LENGTH:
            raise ValueError(f"Exercise note exceeds {MAX_NOTE_LENGTH} characters")
        now = _utc_now_iso()
        with self._conn() as conn:
            cur_pref = self._get_or_default_pref(conn, eid)
            new_name = cur_pref["exercise_name"] if exercise_name is None else str(exercise_name)
            new_fav = cur_pref["is_favorite"] if is_favorite is None else bool(is_favorite)
            new_hid = cur_pref["is_hidden"] if is_hidden is None else bool(is_hidden)
            new_note = cur_pref["note"] if note is None else str(note)
            conn.execute(
                """
                INSERT INTO exercise_prefs (exercise_id, exercise_name, is_favorite, is_hidden, note, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(exercise_id) DO UPDATE SET
                    exercise_name=excluded.exercise_name,
                    is_favorite=excluded.is_favorite,
                    is_hidden=excluded.is_hidden,
                    note=excluded.note,
                    updated_at=excluded.updated_at
                """,
                (eid, new_name, int(new_fav), int(new_hid), new_note, now),
            )
            return self._get_or_default_pref(conn, eid)

    def get_exercise_pref(self, exercise_id: str | int) -> dict[str, Any]:
        with self._conn() as conn:
            return self._get_or_default_pref(conn, str(exercise_id))

    def list_exercise_prefs(self, *, favorites_only: bool = False, notes_only: bool = False) -> list[dict[str, Any]]:
        clauses = []
        if favorites_only:
            clauses.append("is_favorite = 1")
        if notes_only:
            clauses.append("note != ''")
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        with self._conn() as conn:
            rows = conn.execute(
                f"SELECT * FROM exercise_prefs {where} ORDER BY updated_at DESC"
            ).fetchall()
        return [
            {
                "exercise_id": r["exercise_id"],
                "exercise_name": r["exercise_name"],
                "is_favorite": bool(r["is_favorite"]),
                "is_hidden": bool(r["is_hidden"]),
                "note": r["note"],
                "updated_at": r["updated_at"],
            }
            for r in rows
        ]

    def get_notes_map(self) -> dict[str, str]:
        return {
            p["exercise_id"]: p["note"]
            for p in self.list_exercise_prefs(notes_only=True)
        }

    # --- Activities & Health (Apple Health / Health Connect / Wellness+) ---

    def add_activity(
        self,
        activity_type: str,
        title: str,
        activity_date: str,
        *,
        duration_min: float = 0,
        calories: float = 0,
        volume: float = 0,
        distance_m: float = 0,
        source: str = "manual",
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        now = _utc_now_iso()
        with self._conn() as conn:
            cur = conn.execute(
                """
                INSERT INTO activities
                    (activity_type, title, activity_date, duration_min, calories, volume, distance_m, source, payload_json, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    _text(activity_type, 50),
                    _text(title, 200),
                    _date(activity_date),
                    _number(duration_min),
                    _number(calories),
                    _number(volume),
                    _number(distance_m),
                    _text(source, 40),
                    json.dumps(payload or {}, allow_nan=False),
                    now,
                ),
            )
            row = conn.execute("SELECT * FROM activities WHERE id = ?", (cur.lastrowid,)).fetchone()
        return self._row_to_activity(row)

    def list_activities(self, start_date: str | None = None, end_date: str | None = None) -> list[dict[str, Any]]:
        clauses, params = [], []
        if start_date:
            clauses.append("activity_date >= ?")
            params.append(start_date)
        if end_date:
            clauses.append("activity_date <= ?")
            params.append(end_date)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        with self._conn() as conn:
            rows = conn.execute(
                f"SELECT * FROM activities {where} ORDER BY activity_date DESC, id DESC", params
            ).fetchall()
        return [self._row_to_activity(r) for r in rows]

    @staticmethod
    def _row_to_activity(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "activity_type": row["activity_type"],
            "title": row["title"],
            "activity_date": row["activity_date"],
            "duration_min": row["duration_min"],
            "calories": row["calories"],
            "volume": row["volume"],
            "distance_m": row["distance_m"],
            "source": row["source"],
            "started_at": row["started_at"],
            "payload": json.loads(row["payload_json"]),
            "created_at": row["created_at"],
        }

    def record_health_metric(
        self,
        metric_key: str,
        value: float,
        *,
        unit: str = "",
        recorded_at: str | None = None,
        source: str = "manual",
    ) -> dict[str, Any]:
        key = _text(metric_key, 64).lower()
        if key not in VALID_HEALTH_METRICS:
            raise ValueError(f"Unsupported metric '{metric_key}' (expected {sorted(VALID_HEALTH_METRICS)})")
        ts = _date(recorded_at, True) if recorded_at is not None else _utc_now_iso()
        with self._conn() as conn:
            cur = conn.execute(
                "INSERT INTO health_metrics (metric_key, value, unit, recorded_at, source) VALUES (?, ?, ?, ?, ?)",
                (key, _number(value), _text(unit, 30, False), ts, _text(source, 40)),
            )
            row = conn.execute("SELECT * FROM health_metrics WHERE id = ?", (cur.lastrowid,)).fetchone()
        return dict(row)

    def import_health(self, source: str, metrics: list[dict[str, Any]], activities: list[dict[str, Any]]) -> dict[str, int]:
        """Saves a phone's health data. Sending the same data again updates it and adds nothing."""
        if not isinstance(source, str) or source not in ("apple_health", "health_connect"):
            raise ValueError("Choose apple_health or health_connect as the source.")
        if not isinstance(metrics, list) or not isinstance(activities, list):
            raise ValueError("Send arrays of measurements and activities.")
        now, saved, logged, skipped = _utc_now_iso(), 0, 0, 0
        with self._conn() as conn:
            for m in metrics:
                try:
                    if not isinstance(m, dict):
                        raise ValueError
                    key = _text(m["metric_key"], 64).lower()
                    value = _number(m["value"])
                    if key not in VALID_HEALTH_METRICS:
                        raise ValueError
                    at, unit = _date(m["recorded_at"], True), _text(m.get("unit", ""), 30, False)
                except (KeyError, ValueError):
                    skipped += 1
                    continue
                hit = conn.execute("UPDATE health_metrics SET value=?, unit=? WHERE metric_key=? AND recorded_at=? AND source=?",
                                   (value, unit, key, at, source))
                if not hit.rowcount:
                    conn.execute("INSERT INTO health_metrics (metric_key, value, unit, recorded_at, source) VALUES (?,?,?,?,?)",
                                 (key, value, unit, at, source))
                saved += 1
            for a in activities:
                try:
                    if not isinstance(a, dict) or not isinstance(a.get("payload", {}), dict):
                        raise ValueError
                    ext = _text(a["external_id"], 300)
                    row = (_text(a["activity_type"], 50), _text(a["title"], 200), _date(a["activity_date"]),
                           _number(a["duration_min"]), _number(a.get("calories", 0)), _number(a.get("volume", 0)),
                           _number(a.get("distance_m", 0)), source, json.dumps(a.get("payload", {}), allow_nan=False),
                           _date(a["started_at"], True) if a.get("started_at") is not None else None)
                except (KeyError, TypeError, ValueError):
                    skipped += 1
                    continue
                conn.execute("""
                    INSERT INTO activities (activity_type, title, activity_date, duration_min, calories, volume, distance_m,
                                             source, payload_json, started_at, external_id, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(source,external_id) WHERE external_id IS NOT NULL DO UPDATE SET
                        activity_type=excluded.activity_type, title=excluded.title, activity_date=excluded.activity_date,
                        duration_min=excluded.duration_min, calories=excluded.calories, volume=excluded.volume,
                        distance_m=excluded.distance_m, payload_json=excluded.payload_json, started_at=excluded.started_at
                    """, (*row, ext, now))
                logged += 1
        return {"imported_metrics": saved, "imported_activities": logged, "skipped": skipped}

    def health_series(self, key: str, since: str) -> list[dict[str, Any]]:
        with self._conn() as conn:
            rows = conn.execute("SELECT value, unit, recorded_at, source FROM health_metrics WHERE metric_key=? AND recorded_at>=? "
                                "ORDER BY recorded_at", (key, since)).fetchall()
        return [dict(r) for r in rows]

    def delete_activity(self, activity_id: int) -> bool:
        with self._conn() as conn:
            return conn.execute("DELETE FROM activities WHERE id=?", (int(activity_id),)).rowcount > 0

    # --- Finished Speediance sessions, kept set by set ---

    def save_sessions(self, rows: list[dict[str, Any]]) -> None:
        with self._conn() as conn:
            conn.executemany(
                "INSERT INTO sessions (training_id, kind, title, session_date, started_at, duration_sec, calories, volume, unit, detail) "
                "VALUES (:training_id,:kind,:title,:session_date,:started_at,:duration_sec,:calories,:volume,:unit,:detail) "
                "ON CONFLICT(training_id) DO UPDATE SET title=excluded.title, session_date=excluded.session_date, started_at=excluded.started_at, "
                "duration_sec=excluded.duration_sec, calories=excluded.calories, "
                # A session's sets and its total must stay in the unit they arrived in together.
                "volume=CASE WHEN sessions.detail='done' THEN sessions.volume ELSE excluded.volume END, "
                "unit=CASE WHEN sessions.detail='done' THEN sessions.unit ELSE excluded.unit END", rows)

    def save_session_sets(self, training_id: str, sets: list[dict[str, Any]], state: str = "done") -> None:
        with self._conn() as conn:
            conn.execute("DELETE FROM session_sets WHERE training_id=?", (training_id,))
            conn.executemany(
                "INSERT INTO session_sets (training_id, seq, exercise_id, exercise_name, muscle, set_no, side, reps, target, weight, volume, seconds) "
                "VALUES (:training_id,:seq,:exercise_id,:exercise_name,:muscle,:set_no,:side,:reps,:target,:weight,:volume,:seconds)",
                [{**x, "training_id": training_id, "seq": i} for i, x in enumerate(sets)])
            conn.execute("UPDATE sessions SET detail=? WHERE training_id=?", (state, training_id))

    def list_sessions(self, start: str | None = None, end: str | None = None, *, pending: bool = False) -> list[dict[str, Any]]:
        with self._conn() as conn:
            rows = conn.execute(
                "SELECT * FROM sessions WHERE session_date>=? AND session_date<=? " + ("AND detail='pending' " if pending else "") +
                "ORDER BY session_date DESC, started_at DESC", (start or "", end or "9999")).fetchall()
        return [dict(r) for r in rows]

    def list_session_sets(self, *, training_id: str | None = None, exercise_id: str | None = None, start: str | None = None) -> list[dict[str, Any]]:
        where, args = ["s.session_date>=?"], [start or ""]
        if training_id:
            where.append("x.training_id=?"); args.append(str(training_id))
        if exercise_id:
            where.append("x.exercise_id=?"); args.append(str(exercise_id))
        with self._conn() as conn:
            rows = conn.execute(
                "SELECT x.*, s.session_date, s.started_at, s.unit, s.title FROM session_sets x JOIN sessions s USING (training_id) "
                f"WHERE {' AND '.join(where)} ORDER BY s.session_date, s.started_at, x.seq", args).fetchall()
        return [dict(r) for r in rows]

    def get_latest_health_metrics(self) -> dict[str, dict[str, Any]]:
        with self._conn() as conn:
            rows = conn.execute(
                "SELECT * FROM health_metrics ORDER BY recorded_at DESC, id DESC"
            ).fetchall()
        latest: dict[str, dict[str, Any]] = {}
        for row in rows:
            if row["metric_key"] not in latest:
                latest[row["metric_key"]] = dict(row)
        return latest

    # --- Nutrition diary & targets ---

    def add_nutrition_entry(
        self,
        entry_date: str,
        description: str,
        *,
        meal: str = "snack",
        calories: float = 0,
        protein_g: float = 0,
        carbs_g: float = 0,
        fat_g: float = 0,
        barcode: str | None = None,
    ) -> dict[str, Any]:
        now = _utc_now_iso()
        with self._conn() as conn:
            cur = conn.execute(
                """
                INSERT INTO nutrition_entries
                    (entry_date, meal, description, calories, protein_g, carbs_g, fat_g, barcode, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    entry_date,
                    meal,
                    description,
                    float(calories),
                    float(protein_g),
                    float(carbs_g),
                    float(fat_g),
                    barcode,
                    now,
                ),
            )
            row = conn.execute("SELECT * FROM nutrition_entries WHERE id = ?", (cur.lastrowid,)).fetchone()
        return dict(row)

    def list_nutrition_entries(self, entry_date: str | None = None) -> list[dict[str, Any]]:
        with self._conn() as conn:
            if entry_date:
                rows = conn.execute(
                    "SELECT * FROM nutrition_entries WHERE entry_date = ? ORDER BY id DESC",
                    (entry_date,),
                ).fetchall()
            else:
                rows = conn.execute(
                    "SELECT * FROM nutrition_entries ORDER BY entry_date DESC, id DESC LIMIT 200"
                ).fetchall()
        return [dict(r) for r in rows]

    def delete_nutrition_entry(self, entry_id: int) -> bool:
        with self._conn() as conn:
            cur = conn.execute("DELETE FROM nutrition_entries WHERE id = ?", (int(entry_id),))
            return cur.rowcount > 0

    def get_nutrition_targets(self) -> dict[str, Any]:
        with self._conn() as conn:
            row = conn.execute("SELECT * FROM nutrition_targets WHERE id = 1").fetchone()
        if row:
            return dict(row)
        return {"id": 1, "calories": 2200.0, "protein_g": 160.0, "carbs_g": 220.0, "fat_g": 70.0, "updated_at": None}

    def set_nutrition_targets(
        self, calories: float, protein_g: float, carbs_g: float, fat_g: float
    ) -> dict[str, Any]:
        now = _utc_now_iso()
        with self._conn() as conn:
            conn.execute(
                """
                INSERT INTO nutrition_targets (id, calories, protein_g, carbs_g, fat_g, updated_at)
                VALUES (1, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    calories=excluded.calories,
                    protein_g=excluded.protein_g,
                    carbs_g=excluded.carbs_g,
                    fat_g=excluded.fat_g,
                    updated_at=excluded.updated_at
                """,
                (float(calories), float(protein_g), float(carbs_g), float(fat_g), now),
            )
            row = conn.execute("SELECT * FROM nutrition_targets WHERE id = 1").fetchone()
        return dict(row)

    # --- Coach chat ---

    def add_coach_message(self, role: str, content: str, metadata: dict[str, Any] | None = None) -> dict[str, Any]:
        now = _utc_now_iso()
        with self._conn() as conn:
            cur = conn.execute(
                "INSERT INTO coach_messages (role, content, metadata_json, created_at) VALUES (?, ?, ?, ?)",
                (role, content, json.dumps(metadata or {}), now),
            )
            row = conn.execute("SELECT * FROM coach_messages WHERE id = ?", (cur.lastrowid,)).fetchone()
        return {
            "id": row["id"],
            "role": row["role"],
            "content": row["content"],
            "metadata": json.loads(row["metadata_json"]),
            "created_at": row["created_at"],
        }

    def list_coach_messages(self, limit: int = 50) -> list[dict[str, Any]]:
        with self._conn() as conn:
            rows = conn.execute(
                "SELECT * FROM coach_messages ORDER BY id DESC LIMIT ?", (int(limit),)
            ).fetchall()
        return [
            {
                "id": r["id"],
                "role": r["role"],
                "content": r["content"],
                "metadata": json.loads(r["metadata_json"]),
                "created_at": r["created_at"],
            }
            for r in reversed(rows)
        ]

    # --- Personal API tokens (SHA-256 hashed) ---

    def create_api_token(self, label: str, scopes: list[str] | None = None) -> dict[str, Any]:
        raw = f"{self.token_prefix}{secrets.token_urlsafe(32)}"
        digest = hash_token(raw)
        now = _utc_now_iso()
        scope_list = scopes or ["read", "write"]
        with self._conn() as conn:
            cur = conn.execute(
                "INSERT INTO api_tokens (label, token_hash, token_prefix, scopes_json, created_at) VALUES (?, ?, ?, ?, ?)",
                (label.strip() or "personal-token", digest, raw[:len(self.token_prefix) + 6], json.dumps(scope_list), now),
            )
            token_id = cur.lastrowid
        return {
            "id": token_id,
            "label": label.strip() or "personal-token",
            "token": raw,  # returned once only
            "token_prefix": raw[:len(self.token_prefix) + 6],
            "scopes": scope_list,
            "created_at": now,
        }

    def list_api_tokens(self) -> list[dict[str, Any]]:
        with self._conn() as conn:
            rows = conn.execute(
                "SELECT id, label, token_prefix, scopes_json, created_at, last_used_at FROM api_tokens ORDER BY id DESC"
            ).fetchall()
        return [
            {
                "id": r["id"],
                "label": r["label"],
                "token_prefix": r["token_prefix"],
                "scopes": json.loads(r["scopes_json"]),
                "created_at": r["created_at"],
                "last_used_at": r["last_used_at"],
            }
            for r in rows
        ]

    def verify_api_token(self, raw_token: str) -> dict[str, Any] | None:
        if not raw_token:
            return None
        digest = hash_token(raw_token)
        with self._conn() as conn:
            row = conn.execute(
                "SELECT id, label, scopes_json FROM api_tokens WHERE token_hash = ?", (digest,)
            ).fetchone()
            if not row:
                return None
            conn.execute(
                "UPDATE api_tokens SET last_used_at = ? WHERE id = ?",
                (_utc_now_iso(), row["id"]),
            )
        return {
            "id": row["id"],
            "label": row["label"],
            "scopes": json.loads(row["scopes_json"]),
        }

    def revoke_api_token(self, token_id: int) -> bool:
        with self._conn() as conn:
            cur = conn.execute("DELETE FROM api_tokens WHERE id = ?", (int(token_id),))
            return cur.rowcount > 0

    def permits_browser(self, reference: str) -> bool:
        """Signed browser sessions hold only the non-secret ID and displayed prefix."""
        with self._conn() as conn:
            row = conn.execute("SELECT scopes_json FROM api_tokens WHERE id || ':' || token_prefix = ?", (reference,)).fetchone()
        scopes = json.loads(row[0]) if row else []
        return "write" in scopes and "link" not in scopes

    def clear_coach_messages(self) -> None:
        with self._conn() as conn:
            conn.execute("DELETE FROM coach_messages")

    def has_api_tokens(self) -> bool:
        with self._conn() as conn:
            count = conn.execute("SELECT COUNT(*) FROM api_tokens").fetchone()[0]
        return count > 0

    # --- Generic settings ---

    def _helper_vault(self):
        if self._vault is None:
            # Standalone API and stdio clients share the installation key with the web app.
            from accounts import Vault, hosted, secret_key
            self._vault = Vault(secret_key(), require_fernet=hosted())
        return self._vault

    def helper_config(self) -> dict[str, Any]:
        """For authenticated helper connections only. HTTP responses must omit the code."""
        cfg = dict(self.get_setting("helper", {}) or {})
        sealed = cfg.pop("sealed_token", "")
        if sealed:
            cfg["token"] = self._helper_vault().decrypt(sealed) or ""
        return cfg

    def save_helper_config(self, config: dict[str, Any]) -> None:
        cfg = dict(config)
        token = cfg.pop("token", "")
        cfg.pop("sealed_token", None)
        if token:
            cfg["sealed_token"] = self._helper_vault().encrypt(token)
        self.set_setting("helper", cfg)

    def get_setting(self, key: str, default: Any = None) -> Any:
        with self._conn() as conn:
            row = conn.execute("SELECT value_json FROM settings WHERE key = ?", (key,)).fetchone()
        return json.loads(row["value_json"]) if row else default

    def set_setting(self, key: str, value: Any) -> Any:
        now = _utc_now_iso()
        with self._conn() as conn:
            conn.execute(
                """
                INSERT INTO settings (key, value_json, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET value_json=excluded.value_json, updated_at=excluded.updated_at
                """,
                (key, json.dumps(value), now),
            )
        return value
