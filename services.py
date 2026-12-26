"""Things the web pages, the API, and AI assistants all need, in one place."""

from __future__ import annotations

import re
from datetime import date, timedelta
from typing import Any

import history
import muscles

MAX_WORKOUTS = 50  # Speediance's own limit per account


class NotConnected(Exception):
    pass


def need_account(client: Any) -> Any:
    if not client or not client.credentials.get("token"):
        raise NotConnected("Sign in to Speediance in Settings first.")
    return client


def as_day(value: Any) -> str:
    try:
        return date.fromisoformat(str(value)).isoformat()
    except ValueError:
        raise ValueError("The date must look like 2026-01-31.") from None


# Exercises and workouts

def search_library(client: Any, store: Any, q: str = "", muscle: str = "", *, favorites: bool = False, hidden: bool = False, limit: int = 50) -> list[dict[str, Any]]:
    prefs = {p["exercise_id"]: p for p in store.list_exercise_prefs()}
    words = q.lower().split()
    out = []
    for e in need_account(client).get_library() or []:
        p = prefs.get(str(e.get("id")), {})
        text = f"{e.get('title') or ''} {muscles.of(e)} {e.get('mainMuscleGroupName') or ''}".lower()
        if (p.get("is_hidden") and not hidden) or (favorites and not p.get("is_favorite")) or not all(w in text for w in words):
            continue
        if muscle and muscle.lower() not in f"{muscles.of(e)} {e.get('mainMuscleGroupName') or ''}".lower():
            continue
        out.append({"exercise_id": str(e["id"]), "name": e.get("title"), "muscle": muscles.of(e), "one_side_at_a_time": e.get("isLeftRight") == 1,
                    "favorite": bool(p.get("is_favorite")), "note": p.get("note") or "", "img": e.get("img") or ""})
    out.sort(key=lambda e: (not e["favorite"], e["name"] or ""))
    return out[:limit]


def create_workout(client: Any, name: str, exercises: list[dict[str, Any]]) -> dict[str, Any]:
    """Saves a new workout. Each exercise is {exercise_id, sets: [{reps, weight, rest}]}, with the weight in the account's unit."""
    need_account(client)
    name = " ".join(str(name or "").split())[:60]
    if not name or not exercises:
        raise ValueError("A name and at least one exercise are needed.")
    library = {str(e.get("id")): e for e in client.get_library() or []}
    ready = []
    for x in exercises:
        gid = str(x.get("exercise_id") or x.get("groupId") or "")
        if gid not in library:
            raise ValueError(f"There is no exercise with id {gid or '(empty)'}. Search the library first.")
        sets = []
        for s in x.get("sets") or []:
            reps, rest = int(s.get("reps") or 0), int(s.get("rest", 60) or 0)
            weight = float(s.get("weight") or 0)
            if not (1 <= reps <= 999 and 0 <= rest <= 600 and 0 <= weight <= 250):
                raise ValueError(f"Check the sets of {library[gid].get('title')}: reps 1 to 999, rest 0 to 600 seconds, weight 0 to 250.")
            one = {"reps": reps, "weight": weight, "rest": rest, "mode": int(s.get("mode") or 1), "unit": "sec" if s.get("unit") == "sec" else "reps"}
            sets += [one, dict(one)] if library[gid].get("isLeftRight") == 1 and not x.get("both_sides_listed") else [one]
        if not sets:
            raise ValueError(f"{library[gid].get('title')} has no sets.")
        ready.append({"groupId": int(gid), "sets": sets, "preset_id": int(x.get("preset_id", -1) or -1), "data_stat_type": library[gid].get("dataStatType") or 0})
    before = {w.get("id") for w in client.get_user_workouts() or []}
    if len(before) >= MAX_WORKOUTS:
        raise ValueError(f"Speediance allows {MAX_WORKOUTS} workouts. Delete one, or move it to the archive, and try again.")
    res = client.save_workout(name, ready)
    if not res or res.get("code") not in (0, None):
        raise ValueError(f"Speediance did not accept the workout: {(res or {}).get('message') or 'no reason given'}")
    new = [w for w in client.get_user_workouts() or [] if w.get("id") not in before]
    return {"saved": True, "name": name, "code": new[0].get("code") if new else None, "id": new[0].get("id") if new else None}


def _csv(value: Any) -> list[str]:
    return [v for v in str(value or "").split(",") if v != ""]


def portable(detail: dict[str, Any], unit: str) -> dict[str, Any]:
    """A Speediance workout without anything tied to the account it came from."""
    exercises = []
    for a in detail.get("actionLibraryList") or []:
        reps, weights, rm = _csv(a.get("setsAndReps")), _csv(a.get("weights")), _csv(a.get("counterweight2"))
        rests, modes, kinds = _csv(a.get("breakTime2")), _csv(a.get("sportMode")), _csv(a.get("completionMethod"))
        preset = int(a.get("templatePresetId") or -1)
        at = lambda xs, i, d: float(xs[i]) if i < len(xs) else d  # noqa: E731
        exercises.append({"exercise_id": str(a.get("groupId") or a.get("actionLibraryId")), "name": a.get("title") or "Exercise", "preset_id": preset, "both_sides_listed": True,
                          "sets": [{"reps": int(float(r)), "weight": at(rm if preset != -1 else weights, i, 0), "rest": int(at(rests, i, 60)), "mode": int(at(modes, i, 1)),
                                    "unit": "sec" if at(kinds, i, 1) == 2 else "reps"} for i, r in enumerate(reps)]})
    return {"unit": unit, "exercises": exercises}


def in_unit(payload: dict[str, Any], unit: str) -> list[dict[str, Any]]:
    """Exercises with their weights converted. Presets use a rep maximum, which has no unit."""
    have, step = payload.get("unit") or "kg", 1 if unit == "lbs" else 0.5
    return [{**e, "sets": [{**s, "weight": s["weight"] if e.get("preset_id", -1) != -1 or have == unit else round(history.convert(s["weight"], have, unit) / step) * step}
                           for s in e["sets"]]} for e in payload["exercises"]]


# My own exercises: one from the library with a name, cues and default sets of your own

def my_exercises(store: Any) -> list[dict[str, Any]]:
    return store.get_setting("my_exercises", []) or []


def save_my_exercise(client: Any, store: Any, data: dict[str, Any]) -> dict[str, Any]:
    base = next((e for e in need_account(client).get_library() or [] if str(e.get("id")) == str(data.get("base_id"))), None)
    name = " ".join(str(data.get("name") or "").split())[:60]
    if not base or not name:
        raise ValueError("Give it a name and pick the library exercise it is based on.")
    sets = [{"reps": max(1, min(99, int(s.get("reps") or 10))), "weight": max(0.0, min(250.0, float(s.get("weight") or 0))), "rest": max(0, min(600, int(s.get("rest") or 60))), "mode": 1, "unit": "reps"}
            for s in (data.get("sets") or [{}] * 3)[:20]]
    items = my_exercises(store)
    number = data.get("id") or max((i["id"] for i in items), default=0) + 1
    item = {"id": int(number), "name": name, "base_id": str(base["id"]), "base_name": base.get("title"), "muscle": muscles.of(base), "img": base.get("img") or "",
            "cues": str(data.get("cues") or "").strip()[:500], "unit": history.unit_of(client), "sets": sets}
    store.set_setting("my_exercises", [i for i in items if i["id"] != item["id"]] + [item])
    return item


def delete_my_exercise(store: Any, number: int) -> bool:
    items = my_exercises(store)
    kept = [i for i in items if i["id"] != number]
    store.set_setting("my_exercises", kept)
    return len(kept) < len(items)


# Calendar

def month(client: Any, store: Any, ym: str) -> dict[str, Any]:
    """What was planned and what was done, day by day."""
    if not re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])", ym or ""):
        raise ValueError("The month must look like 2026-01.")
    unit = history.unit_of(client) if client else "kg"
    first = date.fromisoformat(ym + "-01")
    last = (first + timedelta(days=32)).replace(day=1) - timedelta(days=1)
    today = date.today().isoformat()
    days: dict[str, dict[str, list]] = {}
    finished: dict[str, list[str]] = {}
    # Speediance replaces a booking with the finished workout. To compare the two later, what was planned is kept here while the day is still ahead.
    kept = store.get_setting(f"planned:{ym}", {}) or {}
    before = dict(kept)
    if client and client.credentials.get("token"):
        for d in client.get_calendar_month(ym) or []:
            day = str(d.get("date"))[:10]
            planned = []
            for p in d.get("trainingPlanList") or []:
                item = {"title": p.get("title") or p.get("exclusivePlanName") or "Workout", "code": p.get("code") or p.get("templateCode"), "yours": bool(p.get("isReservation"))}
                if day < today and not item["yours"]:
                    finished.setdefault(day, []).append(item["title"])
                else:
                    planned.append(item)
            if day >= today:
                kept.pop(day, None)
                if planned:
                    kept[day] = planned
            else:
                have = [p["title"] for p in planned]
                planned += [p for p in kept.get(day, []) if p["title"] not in have]
            if planned:
                days[day] = {"planned": planned, "done": []}
        if kept != before:
            store.set_setting(f"planned:{ym}", kept)
    for a in history.all_training(store, unit, first.isoformat(), last.isoformat()):
        days.setdefault(a["activity_date"], {"planned": [], "done": []})["done"].append(
            {k: a[k] for k in ("id", "title", "activity_type", "duration_min", "calories", "volume", "source")})
    for key, titles in finished.items():  # finished, but its details are not copied here yet
        day = days.setdefault(key, {"planned": [], "done": []})
        have = [x["title"] for x in day["done"]]
        day["done"] += [{"id": None, "title": t, "activity_type": "strength", "duration_min": 0, "calories": 0, "volume": 0, "source": "calendar"} for t in titles if t not in have]
    for key, d in days.items():
        done = [x["title"].strip().lower() for x in d["done"]]
        lifted = any(x["activity_type"] in {"strength", "row", "rowing", "pilates"} for x in d["done"])
        for p in d["planned"]:
            p["status"] = "done" if p["title"].strip().lower() in done else "different" if lifted else "missed" if key < today else "planned"
    return {"month": ym, "unit": unit, "days": dict(sorted(days.items()))}


def calendar_events(client: Any, store: Any, today: date | None = None) -> list[dict[str, Any]]:
    """Finished sessions, and what is planned from today through the next two months."""
    today = today or date.today()
    unit = history.unit_of(client) if client else "kg"
    events = [{"date": a["activity_date"], "title": f"✓ {a['title']}", "uid": f"opengm-done-{a['source']}-{a['id']}@opengm",
               "description": ", ".join(x for x in (f"{a['duration_min']:g} min" if a["duration_min"] else "", f"{a['calories']:g} kcal" if a["calories"] else "",
                                                    f"{a['volume']:,.0f} {unit}" if a["volume"] else "") if x)}
              for a in history.all_training(store, unit, (today - timedelta(days=365)).isoformat())]
    if client and client.credentials.get("token"):
        first = today.replace(day=1)
        for _ in range(3):
            try:
                found = client.get_calendar_month(first.strftime("%Y-%m")) or []
            except Exception:
                break  # an expired sign-in must not empty the whole feed
            for d in found:
                day = str(d.get("date"))[:10]
                if day >= today.isoformat():
                    events += [{"date": day, "title": p.get("title") or "Workout", "uid": f"opengm-plan-{day}-{p.get('code') or p.get('templateCode') or i}@opengm", "description": "Planned"}
                               for i, p in enumerate(d.get("trainingPlanList") or [])]
            first = (first + timedelta(days=32)).replace(day=1)
    return events


def dashboard(client: Any, store: Any, window: int = 7) -> dict[str, Any]:
    from gm_features import compute_dashboard_stats
    unit = history.unit_of(client) if client else "kg"
    stats = compute_dashboard_stats(history.all_training(store, unit), window_days=max(1, min(365, window)))
    stats["unit"] = unit
    stats["archived_workouts_count"] = len(store.list_archived_workouts())
    stats["health_metrics"] = store.get_latest_health_metrics()
    stats["readiness"] = history.readiness(store, unit)
    since = (date.today() - timedelta(days=window - 1)).isoformat()
    # A best only counts as a record here when it was set inside the window.
    stats["stats"]["prs"] = {r["name"]: r["weight"] for r in history.records(store, unit) if r["weight_date"] >= since and r["days"] > 1}
    return stats
