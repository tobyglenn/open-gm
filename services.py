"""Things the web pages, the API, and AI assistants all need, in one place."""

from __future__ import annotations

import re
from datetime import date, timedelta
from typing import Any

import requests

import history
import muscles
from api_client import SpeedianceAPIError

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
                    "favorite": bool(p.get("is_favorite")), "hidden": bool(p.get("is_hidden")), "note": p.get("note") or "", "img": e.get("img") or ""})
    out.sort(key=lambda e: (not e["favorite"], e["name"] or ""))
    return out[:limit]


def _preset(value: Any) -> int:
    # Zero is a real rep-maximum preset. Only a missing value means custom.
    return -1 if value is None or value == "" else int(value)


def _number(value: Any, *, integer: bool = True) -> float | int:
    try:
        if not isinstance(value, bool):
            n = float(value)
            if not integer:
                return n
            if n.is_integer():
                return int(n)
    except (ValueError, TypeError, OverflowError):
        pass
    raise ValueError("Check the numbers in each set. Reps, seconds, mode and rest must be whole numbers.")


def _ready(client: Any, exercises: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Checks exercises and turns them into what SpeedianceClient.save_workout takes."""
    library = {str(e.get("id")): e for e in client.get_library() or []}
    ready = []
    for x in exercises:
        if not isinstance(x, dict) or not isinstance(x.get("sets"), list):
            raise ValueError("Each exercise needs a list of sets.")
        gid = str(x.get("exercise_id") or x.get("groupId") or "")
        e = library.get(gid) or (client.get_exercise_detail(gid) if gid.isdigit() else None)  # a workout can hold one the library no longer lists
        if not e:
            label = str(x.get("name") or gid or "Unknown exercise")[:100]
            raise ValueError(f"{label} is unavailable in your Speediance library. Replace or remove it before saving.")
        goal, sets = goal_of(e), []
        variant = x.get("variant_id")
        if variant is not None and str(variant) not in {str(v.get("id")) for v in e.get("actionLibraryList") or []}:
            raise ValueError(f"The selected coach is unavailable for {e.get('title')}. Choose another coach.")
        preset = _preset(x.get("preset_id"))
        for s in x.get("sets") or []:
            if not isinstance(s, dict):
                raise ValueError("Each set must include a target and weight or level.")
            reps = _number(s.get("reps"))
            rest = 60 if s.get("rest") in (None, "") else _number(s["rest"])
            mode = _number(s.get("mode", 1))
            weight = _number(s.get("weight", 0), integer=False)
            unit = "sec" if goal == "sec" or s.get("unit") == "sec" else "reps"
            most = 9999 if goal == "kcal" else 3600 if "sec" in (goal, unit) else 999
            if not (1 <= reps <= most and 0 <= rest <= 600 and 0 <= weight <= 250):
                raise ValueError(f"Check the sets of {e.get('title')}: {goal or unit} 1 to {most}, rest 0 to 600 seconds, weight 0 to 250.")
            if e.get("dataStatType") == 6 and (not 1 <= weight <= 10 or not weight.is_integer()):
                raise ValueError("Vita levels must be whole numbers from 1 to 10.")
            if preset != -1 and not weight.is_integer():
                raise ValueError("Rep maximums must be whole numbers.")
            if mode not in (1, 2, 3):
                raise ValueError("Select Standard, Chains or Eccentric mode.")
            one = {"reps": reps, "weight": weight, "rest": rest, "mode": mode, "unit": unit}
            sets += [one, dict(one)] if e.get("isLeftRight") == 1 and not x.get("both_sides_listed") else [one]
        if not sets:
            raise ValueError(f"{e.get('title')} has no sets.")
        ready.append({"groupId": int(gid), "sets": sets, "preset_id": preset, "variant_id": variant, "data_stat_type": e.get("dataStatType") or 0})
    return ready


def goal_of(e: dict[str, Any]) -> str:
    """What the sets of an exercise count: reps, sec or kcal. Empty when each set can choose."""
    if e.get("completionMethod") == 0:
        return "sec" if str(e.get("selectCompletionMethod")) == "1" else ""
    return {1: "reps", 2: "sec", 5: "kcal"}.get(e.get("completionMethod"), "")


def exercise_facts(client: Any, exercise_id: int) -> dict[str, Any] | None:
    """What a workout builder needs to know about one exercise. The weight is in the account's unit."""
    e = need_account(client).get_exercise_detail(exercise_id)
    if not e:
        return None
    kg = float(e.get("recommendedWeight") or 0)
    return {"exercise_id": str(e.get("id") or exercise_id), "name": e.get("title"), "muscle": muscles.of(e), "img": e.get("img") or "", "one_side_at_a_time": e.get("isLeftRight") == 1,
            "barbell": e.get("isBarbell") == 1, "vita": e.get("dataStatType") == 6, "goal": goal_of(e), "weight": round(kg * 2.2) if history.unit_of(client) == "lbs" else kg,
            "presets": [p["id"] for p in e.get("templatePresetList") or [] if p.get("id") is not None], "cable_position": e.get("outPosition"), "met": e.get("metValue"),
            "preferred_variant_id": client._select_action_library_variant(e),
            "coaches": [{"id": v.get("id"), "coach_id": v.get("coachId") or (v.get("coach") or {}).get("id"),
                         "name": (v.get("coach") or {}).get("name") or v.get("title") or "Coach"} for v in e.get("actionLibraryList") or []]}


def create_workout(client: Any, name: str, exercises: list[dict[str, Any]], workout_id: int | None = None) -> dict[str, Any]:
    """Saves a new workout, or replaces one that is already there.

    Each exercise is {exercise_id, sets: [{reps, weight, rest}]}, with the weight in the account's unit.
    """
    need_account(client)
    name = " ".join(str(name or "").split())[:60]
    if not name or not isinstance(exercises, list) or not exercises:
        raise ValueError("A name and at least one exercise are needed.")
    if workout_id is not None and workout_id <= 0:
        raise ValueError("A valid workout ID is required to edit a workout.")
    if len(exercises) > 50:
        raise ValueError("Speediance allows 50 exercises in one workout.")
    ready = _ready(client, exercises)
    before = {w.get("id") for w in client.get_user_workouts() or []}
    if workout_id and workout_id not in before:
        raise ValueError("That workout is no longer in your Speediance account.")
    if not workout_id and len(before) >= MAX_WORKOUTS:
        raise ValueError(f"Speediance allows {MAX_WORKOUTS} workouts. Delete one, or move it to the archive, and try again.")
    res = client.save_workout(name, ready, workout_id)
    if not res or res.get("code") not in (0, None) or res.get("data") is False:
        raise SpeedianceAPIError((res or {}).get("message") or "The workout was declined.")
    receipt = res.get("data") if isinstance(res.get("data"), dict) else {}
    # A second device can save at the same time. Never attach the first new ID
    # to our workout unless it identifies a single matching save.
    try:
        found = [w for w in client.get_user_workouts() or [] if w.get("name") == name and w.get("id") and w.get("code")
                 and (w["id"] == workout_id if workout_id else w["id"] not in before)
                 and (not receipt.get("id") or str(receipt["id"]) == str(w["id"]))]
    except Exception as exc:
        raise SpeedianceAPIError("Could not verify the save. Check My Workouts before trying again.") from exc
    if len(found) != 1:
        raise SpeedianceAPIError("Could not identify the saved workout. Check My Workouts before trying again.")
    return {"saved": True, "name": name, "code": found[0]["code"], "id": found[0]["id"]}


def _csv(value: Any) -> list[str]:
    return [] if value in (None, "") else str(value).rstrip(",").split(",")


def portable(detail: dict[str, Any], unit: str) -> dict[str, Any]:
    """A Speediance workout without anything tied to the account it came from."""
    exercises = []
    for a in detail.get("actionLibraryList") or []:
        reps, weights, rm = _csv(a.get("setsAndReps")), _csv(a.get("weights")), _csv(a.get("counterweight2"))
        rests = _csv(a.get("breakTime2")) or _csv(a.get("breakTime"))
        modes, kinds = _csv(a.get("sportMode")), _csv(a.get("completionMethod"))
        sides = _csv(a.get("leftRight"))
        side_flag = {"one_side_at_a_time": "1" in sides or "2" in sides} if sides else {}
        selected = _csv(a.get("selectCompletionMethod"))
        if kinds == ["0"] and selected:
            kinds = ["2" if value == "1" else "1" for value in selected]
        levels = _csv(a.get("level"))  # Vita exercises have a difficulty from 1 to 10 instead of a weight
        levels = levels if any(v not in ("0", "0.0") for v in levels) else []
        preset = _preset(a.get("templatePresetId"))
        def at(xs, i, default):
            # Real Speediance responses may supply one completion method for all sets.
            value = xs[i] if i < len(xs) else xs[0] if len(xs) == 1 else None
            return float(value) if value not in (None, "") else default
        exercises.append({"exercise_id": str(a.get("groupId") or a.get("actionLibraryId")), "name": a.get("title") or "Exercise", "preset_id": preset, "both_sides_listed": True,
                          "variant_id": a.get("actionLibraryId"), **side_flag, **({"level": True} if levels else {}),
                          "sets": [{"reps": int(float(r)), "weight": at(levels or (rm if preset != -1 else weights), i, 0), "rest": int(at(rests, i, 60)), "mode": int(at(modes, i, 1)),
                                    "unit": "sec" if at(kinds, i, 1) == 2 else "reps"} for i, r in enumerate(reps)]})
    return {"unit": unit, "exercises": exercises}


def in_unit(payload: dict[str, Any], unit: str) -> list[dict[str, Any]]:
    """Exercises with their weights converted. Presets use a rep maximum, which has no unit."""
    have, step = payload.get("unit") or "kg", 1 if unit == "lbs" else 0.5
    return [{**e, "sets": [{**s, "weight": s["weight"] if e.get("preset_id", -1) != -1 or e.get("level") or have == unit else round(history.convert(s["weight"], have, unit) / step) * step}
                           for s in e["sets"]]} for e in payload["exercises"]]


# My own exercises: one from the library with a name, cues and default sets of your own

def my_exercises(store: Any) -> list[dict[str, Any]]:
    return store.get_setting("my_exercises", []) or []


def save_my_exercise(client: Any, store: Any, data: dict[str, Any]) -> dict[str, Any]:
    base = next((e for e in need_account(client).get_library() or [] if str(e.get("id")) == str(data.get("base_id"))), None)
    name = " ".join(str(data.get("name") or "").split())[:60]
    if not base or not name:
        raise ValueError("Give it a name and pick the library exercise it is based on.")
    sets = [{"reps": max(1, min(99, int(s.get("reps") or 10))), "weight": max(0.0, min(250.0, float(s.get("weight") or 0))), "rest": max(0, min(600, int(60 if s.get("rest") in (None, "") else s["rest"]))), "mode": 1, "unit": "reps"}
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

def _flag(value: Any) -> bool:
    return value is True or value == 1 or str(value).lower() in {"true", "1"}


def _finished(p: dict[str, Any], day: str, today: str) -> bool:
    if p.get("isFinish") is not None:
        return _flag(p["isFinish"])
    return bool(p.get("finishTime") or p.get("trainingId")) or (day < today and not _flag(p.get("isReservation")))


def is_booking(plan: dict[str, Any], code: str, day: str) -> bool:
    return (str(plan.get("code") or plan.get("templateCode")) == str(code)
            and _flag(plan.get("isReservation")) and not _finished(plan, day, date.today().isoformat()))


def schedule(client: Any, day: Any, code: Any, scheduled: Any = True, from_date: Any = None) -> dict[str, Any]:
    """Only remove a booking after Speediance accepts its replacement."""
    client = need_account(client)
    if not isinstance(code, str) or not code.strip() or len(code) > 128:
        raise ValueError("Choose a saved workout.")
    if not isinstance(scheduled, bool):
        raise ValueError("Use true to schedule or false to remove.")
    target = as_day(day)
    source = as_day(from_date) if from_date is not None else None
    today = date.today().isoformat()
    if target < today or (source and source < today):
        raise ValueError("Past entries are part of your history and cannot be changed.")
    if source and (not scheduled or source == target):
        raise ValueError("Choose a different date for the move.")
    months = {}

    def booked(when: str) -> bool:
        key = when[:7]
        if key not in months:
            months[key] = client.get_calendar_month(key)
        return any(is_booking(p, code, when) for d in months[key] if str(d.get("date"))[:10] == when for p in d.get("trainingPlanList") or [])

    if (source and not booked(source)) or (not scheduled and not booked(target)):
        raise ValueError("That booking is no longer editable. Refresh the calendar.")
    if scheduled:
        if not any(str(w.get("code")) == code for w in client.get_user_workouts() or []):
            raise ValueError("That workout is no longer in your Speediance account.")
        if booked(target):
            if source:
                raise ValueError("The workout is already scheduled there. Both dates were kept.")
            return {"saved": True, "already": True}
    if not client.schedule_workout(target, code, int(scheduled)):
        raise SpeedianceAPIError("The calendar change was declined. No other dates were changed.")
    if source:
        try:
            removed = client.schedule_workout(source, code, 0)
        except (SpeedianceAPIError, requests.RequestException):
            removed = False
        if not removed:
            raise SpeedianceAPIError(f"The workout was added on {target}, but removal on {source} was not confirmed. Check both dates before retrying.")
    return {"saved": True}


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
            if not first.isoformat() <= day <= last.isoformat():
                continue
            planned = []
            for p in d.get("trainingPlanList") or []:
                item = {"title": p.get("title") or p.get("exclusivePlanName") or "Workout", "code": p.get("code") or p.get("templateCode"), "yours": _flag(p.get("isReservation"))}
                if _finished(p, day, today):
                    finished.setdefault(day, []).append(item["title"])
                else:
                    planned.append(item)
            if day >= today:
                if day == today and day in finished:
                    current = [p["title"] for p in planned]
                    planned += [p for p in kept.get(day, []) if p["title"] in finished[day] and p["title"] not in current]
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
                               for i, p in enumerate(d.get("trainingPlanList") or []) if not _finished(p, day, today.isoformat())]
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
