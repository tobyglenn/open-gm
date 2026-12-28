"""Training history: copies finished Speediance sessions into the local database and works out trends.

Speediance reports weights in the unit the account is set to, so each session is stored with its unit and
converted when it is read.
"""

from __future__ import annotations

import json
from collections import defaultdict
from datetime import date, datetime, timedelta
from typing import Any

import muscles
from api_client import SpeedianceProtocolError

KIND_NAMES = {1: "Free Lift", 2: "Program", 5: "Custom", 7: "Quick"}
DETAIL_KINDS = {2: "course", 5: "custom"}  # the only kinds Speediance keeps set-by-set data for
LB_PER_KG = 2.20462
FIRST_SYNC_DAYS = 730


def convert(value: float, have: str, want: str) -> float:
    if have == want or not value:
        return value
    return value * LB_PER_KG if want == "lbs" else value / LB_PER_KG


def unit_of(client: Any) -> str:
    return "lbs" if int(client.credentials.get("unit") or 0) == 1 else "kg"


# Copying from Speediance

def read_sets(detail: Any, labels: dict[str, str]) -> list[dict[str, Any]]:
    """Flattens Speediance's per-exercise detail into one row per finished set."""
    out = []
    for ex in detail if isinstance(detail, list) else []:
        gid = str(ex.get("actionLibraryGroupId") or "")
        # When a set ends: 1 after a number of reps, 0 and 2 (row, ski) after a time, 5 (Vita) after a time in which reps are counted.
        method = ex.get("completionMethod")
        if isinstance(method, str) and method.isdigit():
            method = int(method)
        vita, timed = method == 5, method in (0, 2, 5)
        for n, s in enumerate(ex.get("finishedReps") or [], 1):
            info = s.get("trainingInfoDetail") or {}
            if isinstance(info, str):
                try:
                    info = json.loads(info)
                except ValueError:
                    info = {}
            if not isinstance(info, dict):
                info = {}
            side = {"1": "L", "2": "R"}.get(str(s.get("leftRight")), "") if str(ex.get("isLeftRight")) == "1" else ""
            weights = (info.get("leftWeights") if side == "L" else info.get("rightWeights") if side == "R" else None) or info.get("weights") or []
            if vita:  # "weights" is the pull on the cables here; the two sides hold the resistance
                weights = [*(info.get("leftWeights") or []), *(info.get("rightWeights") or [])]
            elif not side:
                sides = [*(info.get("leftWeights") or []), *(info.get("rightWeights") or [])]
                both = all(any(info.get(s + k) for k in ("Watts", "Amplitudes", "RopeSpeeds", "FinishedTimes")) for s in ("left", "right"))
                if sides or both:  # with both cables in use, "weights" can hold force spikes
                    weights = sides
            weights = [float(w) for w in weights if w]
            reps, volume = int(s.get("finishedCount") or 0), float(s.get("capacity") or 0)
            if timed:
                if s.get("time") is not None and not s["time"] and not reps:
                    continue  # skipped
                reps = reps if vita else 0
            elif not reps:
                continue
            # A set where the weight changed counts at its heaviest rep; without rep data, use the average.
            weight = max(weights) if weights else volume / reps if reps and volume else 0
            out.append({"exercise_id": gid, "exercise_name": ex.get("actionLibraryName") or "Exercise", "muscle": muscles.main_muscle(ex.get("actionLibraryName") or "", labels.get(gid, "")),
                        "set_no": n, "side": side, "reps": reps, "target": int(s.get("targetCount") or 0), "weight": round(weight, 2),
                        "volume": round(volume, 1), "seconds": float(s.get("time") or s.get("targetCount") or 0) if timed else 0})
    return out


def sync(client: Any, store: Any, *, today: date | None = None, max_details: int = 25) -> dict[str, Any]:
    """Fetches new sessions, then the sets of up to max_details of them. Call again while `remaining` is above 0."""
    today = today or date.today()
    unit = unit_of(client)
    last = store.get_setting("history_synced_to")
    # Go back a few days each time, because a session can reach Speediance late.
    start = min(date.fromisoformat(last), today) - timedelta(days=5) if last else today - timedelta(days=FIRST_SYNC_DAYS)
    max_details = max(1, min(100, int(max_details)))
    found = 0
    while start <= today:
        end = min(start + timedelta(days=89), today)
        rows = []
        records = client.get_training_records(start.isoformat(), end.isoformat())
        if not isinstance(records, list) or not all(isinstance(r, dict) for r in records):
            raise SpeedianceProtocolError("Training history is incomplete. Please sync again.")
        for r in records:
            if not r.get("trainingId"):
                continue
            ts = int(r.get("startTimestamp") or 0)
            if ts > 100_000_000_000:
                ts //= 1000
            kind = int(r.get("type") or 0)
            rows.append({"training_id": str(r["trainingId"]), "kind": kind, "title": r.get("title") or KIND_NAMES.get(kind, "Workout"),
                         "session_date": datetime.fromtimestamp(ts).date().isoformat() if ts else end.isoformat(), "started_at": ts,
                         "duration_sec": float(r.get("trainingTime") or 0), "calories": float(r.get("calorie") or 0),
                         "volume": float(r.get("totalCapacity") or 0), "unit": unit, "detail": "pending" if kind in DETAIL_KINDS else "none"})
        store.save_sessions(rows)
        found += len(rows)
        start = end + timedelta(days=1)
    # This cursor covers summaries only. A failed detail request stays pending.
    # Recent sessions may have no sets yet. Remember these separately so they
    # cannot keep older entries from being processed or cause an endless loop.
    pending = store.list_sessions(pending=True)
    delayed = set(store.get_setting("history_waiting", []) or []) & {s["training_id"] for s in pending}
    todo = [s for s in pending if s["training_id"] not in delayed]
    later = [s for s in pending if s["training_id"] in delayed]
    batch = (todo + later)[:max_details]
    read = 0
    if batch:
        labels = {str(e.get("id")): e.get("mainMuscleGroupName") or "" for e in client.get_library() or []}
        for s in batch:
            ident = s["training_id"]
            detail = client.get_training_detail(ident, DETAIL_KINDS[s["kind"]])
            if not isinstance(detail, list) or any(not isinstance(ex, dict) or not isinstance(ex.get("finishedReps", []), list) for ex in detail):
                raise SpeedianceProtocolError("The set details could not be read. Please sync again.")
            if not detail:
                if s["session_date"] < (today - timedelta(days=3)).isoformat():
                    store.save_session_sets(ident, [], "none")
                    delayed.discard(ident)
                else:
                    delayed.add(ident)
                continue
            sets = read_sets(detail, labels)
            if s["unit"] != unit:
                store.save_sessions([{**s, "volume": convert(s["volume"], s["unit"], unit), "unit": unit}])
            store.save_session_sets(ident, sets)
            delayed.discard(ident)
            read += 1
    left = {s["training_id"] for s in store.list_sessions(pending=True)}
    delayed.intersection_update(left)
    store.set_setting("history_waiting", sorted(delayed))
    store.set_setting("history_synced_to", today.isoformat())
    return {"found": found, "read": read, "remaining": len(left - delayed), "waiting": len(delayed),
            "sessions": len(store.list_sessions()), "synced_at": datetime.now().isoformat(timespec="seconds")}


# Reading it back

def one_rep_max(weight: float, reps: int) -> float:
    """Epley estimate. Above 12 reps it says little about strength, so those sets are left out."""
    return weight if reps == 1 else weight * (1 + reps / 30) if 1 < reps <= 12 else 0


def all_training(store: Any, unit: str, start: str | None = None, end: str | None = None) -> list[dict[str, Any]]:
    """Speediance sessions and logged activities in one list, newest first, in the shape the dashboard uses."""
    sets = defaultdict(list)
    for x in store.list_session_sets(start=start):
        sets[x["training_id"]].append(x)
    out, busy = [], defaultdict(list)
    for s in store.list_sessions(start, end):
        muscle, top = defaultdict(int), {}
        for x in sets[s["training_id"]]:
            if x["side"] != "R":  # left and right are one set
                muscle[x["muscle"] or "other"] += 1
            if x["weight"]:
                top[x["exercise_name"]] = max(top.get(x["exercise_name"], 0), round(convert(x["weight"], x["unit"], unit), 1))
        busy[s["session_date"]].append(s)
        out.append({"id": s["training_id"], "activity_type": "strength", "title": s["title"], "activity_date": s["session_date"],
                    "duration_min": round(s["duration_sec"] / 60, 1), "calories": round(s["calories"]), "volume": round(convert(s["volume"], s["unit"], unit), 1),
                    "distance_m": 0, "source": "speediance", "started_at": s["started_at"], "payload": {"muscle_sets": dict(muscle), "top_weights": top}})
    for a in store.list_activities(start, end):
        if not _same_as_session(a, busy.get(a["activity_date"], [])):
            out.append(a)
    return sorted(out, key=lambda a: a["activity_date"], reverse=True)


def _same_as_session(a: dict[str, Any], sessions: list[dict[str, Any]]) -> bool:
    """A watch often records the Speediance workout too. Counting both would double the training time."""
    if a["source"] not in {"apple_health", "health_connect"} or a["activity_type"] not in {"strength", "workout", "row"} or not a.get("started_at"):
        return False
    try:
        begin = datetime.fromisoformat(str(a["started_at"]).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return False
    end = begin + a["duration_min"] * 60
    return any(min(end, s["started_at"] + s["duration_sec"]) - max(begin, s["started_at"]) > 0.5 * min(s["duration_sec"], end - begin)
               for s in sessions if s["started_at"] and s["duration_sec"])


def analytics(store: Any, unit: str, *, weeks: int = 12, today: date | None = None) -> dict[str, Any]:
    today = today or date.today()
    monday = today - timedelta(days=today.weekday())
    first = monday - timedelta(weeks=weeks - 1)
    year_ago = monday - timedelta(weeks=52)
    by_week = {(first + timedelta(weeks=i)).isoformat(): {"sessions": 0, "volume": 0.0, "calories": 0.0, "minutes": 0.0} for i in range(weeks)}
    heat: dict[str, dict[str, float]] = {}
    per_muscle: dict[str, int] = defaultdict(int)
    for a in all_training(store, unit, min(first, year_ago).isoformat(), today.isoformat()):
        d = heat.setdefault(a["activity_date"], {"sessions": 0, "minutes": 0, "volume": 0})
        d["sessions"] += 1
        d["minutes"] = round(d["minutes"] + a["duration_min"], 1)
        d["volume"] = round(d["volume"] + a["volume"], 1)
        day = date.fromisoformat(a["activity_date"])
        w = by_week.get((day - timedelta(days=day.weekday())).isoformat())
        if w:
            w["sessions"] += 1
            w["volume"] += a["volume"]
            w["calories"] += a["calories"]
            w["minutes"] += a["duration_min"]
            for m, n in (a["payload"].get("muscle_sets") or {}).items():
                per_muscle[m] += n
    return {"unit": unit, "weeks": [{"week": k, **{n: round(v) for n, v in w.items()}} for k, w in by_week.items()],
            "heatmap": {"start": year_ago.isoformat(), "end": today.isoformat(), "days": heat},
            "muscles": dict(sorted(per_muscle.items(), key=lambda m: -m[1])), "records": records(store, unit)}


def records(store: Any, unit: str) -> list[dict[str, Any]]:
    """Best set per exercise, most recent record first."""
    best: dict[str, dict[str, Any]] = {}
    for x in store.list_session_sets():
        r = best.setdefault(x["exercise_id"], {"exercise_id": x["exercise_id"], "name": x["exercise_name"], "muscle": x["muscle"], "days": set(),
                                               "weight": 0, "weight_reps": 0, "weight_date": "", "one_rep_max": 0, "one_rep_max_date": "", "last": ""})
        r["days"].add(x["training_id"])
        r["last"] = x["session_date"]
        if x["seconds"]:
            continue  # a timed set is not a strength record
        w = convert(x["weight"], x["unit"], unit)
        if (round(w, 1), x["reps"]) > (round(r["weight"], 1), r["weight_reps"]) and w:
            r.update(weight=w, weight_reps=x["reps"], weight_date=x["session_date"])
        e = one_rep_max(w, x["reps"])
        if e > r["one_rep_max"] + 0.05:
            r.update(one_rep_max=e, one_rep_max_date=x["session_date"])
    out = [{**r, "days": len(r["days"]), "weight": round(r["weight"], 1), "one_rep_max": round(r["one_rep_max"], 1)} for r in best.values()]
    return sorted(out, key=lambda r: (r["weight_date"], r["last"]), reverse=True)


def exercise_series(store: Any, exercise_id: str, unit: str) -> dict[str, Any]:
    days: dict[str, dict[str, Any]] = {}
    name = ""
    for x in store.list_session_sets(exercise_id=exercise_id):
        name = x["exercise_name"]
        d = days.setdefault(x["training_id"], {"date": x["session_date"], "title": x["title"], "top_weight": 0, "one_rep_max": 0, "volume": 0, "sets": []})
        w = convert(x["weight"], x["unit"], unit)
        d["top_weight"] = round(max(d["top_weight"], w), 1)
        d["one_rep_max"] = round(max(d["one_rep_max"], 0 if x["seconds"] else one_rep_max(w, x["reps"])), 1)
        d["volume"] = round(d["volume"] + convert(x["volume"], x["unit"], unit), 1)
        d["sets"].append({"reps": x["reps"], "weight": round(w, 1), "side": x["side"], "seconds": x["seconds"]})
    return {"exercise_id": exercise_id, "name": name, "unit": unit, "sessions": list(days.values())}


def session_detail(store: Any, training_id: str, unit: str) -> dict[str, Any] | None:
    s = next((s for s in store.list_sessions() if s["training_id"] == str(training_id)), None)
    if not s:
        return None
    exercises: dict[str, dict[str, Any]] = {}
    for x in store.list_session_sets(training_id=training_id):
        e = exercises.setdefault(x["exercise_id"], {"exercise_id": x["exercise_id"], "name": x["exercise_name"], "sets": []})
        e["sets"].append({"reps": x["reps"], "target": x["target"], "weight": round(convert(x["weight"], x["unit"], unit), 1), "side": x["side"], "seconds": x["seconds"]})
    return {"training_id": s["training_id"], "title": s["title"], "date": s["session_date"], "kind": KIND_NAMES.get(s["kind"], "Workout"),
            "minutes": round(s["duration_sec"] / 60), "calories": round(s["calories"]), "volume": round(convert(s["volume"], s["unit"], unit)),
            "unit": unit, "exercises": list(exercises.values())}


# Health

def readiness(store: Any, unit: str, today: date | None = None) -> dict[str, Any]:
    """A plain score out of 100 from sleep, heart signals and recent training. It is a rule of thumb, not a diagnosis."""
    today = today or date.today()
    since = (today - timedelta(days=30)).isoformat()

    def latest_and_usual(key: str, max_age: int = 2) -> tuple[float | None, float | None]:
        by_day = defaultdict(list)
        for m in store.health_series(key, since):
            by_day[m["recorded_at"][:10]].append(m["value"])
        days = sorted(by_day)
        if not days or days[-1] < (today - timedelta(days=max_age)).isoformat():
            return None, None
        mean = [sum(by_day[d]) / len(by_day[d]) for d in days]
        return mean[-1], sum(mean[:-1]) / len(mean[:-1]) if len(mean) >= 6 else None

    score, reasons, used = 70.0, [], 0
    sleep, _ = latest_and_usual("sleep_hours")
    if sleep is not None:
        used += 1
        score += max(-30, min(12, (sleep - 7) * 12))
        reasons.append(f"{sleep:.1f} hours of sleep" + (", which is short" if sleep < 6.5 else ""))
    hrv, usual = latest_and_usual("hrv")
    if hrv is not None and usual:
        used += 1
        change = (hrv / usual - 1) * 100
        score += max(-20, min(12, change * 0.8))
        reasons.append(f"Heart rate variability {abs(change):.0f}% {'above' if change >= 0 else 'below'} your usual")
    rhr, usual = latest_and_usual("resting_hr")
    if rhr is not None and usual:
        used += 1
        change = rhr - usual
        score -= max(-6, min(18, change * 2.5))
        if abs(change) >= 2:
            reasons.append(f"Resting heart rate {abs(change):.0f} bpm {'above' if change > 0 else 'below'} your usual")
    own, _ = latest_and_usual("recovery", 1)
    if own is not None:
        used += 1
        score = (score + own) / 2
        reasons.append(f"Your recovery score is {own:.0f}")
    load = defaultdict(float)
    for a in all_training(store, unit, (today - timedelta(days=28)).isoformat(), today.isoformat()):
        load[(today - date.fromisoformat(a["activity_date"])).days] += a["duration_min"]
    week, month = sum(v for d, v in load.items() if d < 7), sum(load.values()) / 4
    if month >= 30 and max(load) >= 14:
        used += 1
        if week > month * 1.4:
            score -= 12
            reasons.append("This week is much heavier than your last month")
        elif week < month * 0.6:
            score += 5
            reasons.append("A lighter week than usual, so you are rested")
    if not used:
        return {"score": None, "label": "No data yet", "reasons": ["Sync Apple Health or Health Connect from the phone app, or log your sleep."]}
    score = round(max(0, min(100, score)))
    return {"score": score, "label": "Ready to push" if score >= 75 else "Train as planned" if score >= 50 else "Take it easy", "reasons": reasons}


def health_summary(store: Any, unit: str, days: int = 90) -> dict[str, Any]:
    since = (date.today() - timedelta(days=days)).isoformat()
    metrics, series = {}, {}
    for key, m in store.get_latest_health_metrics().items():
        value, label = m["value"], m["unit"]
        points = [[p["recorded_at"][:10], p["value"]] for p in store.health_series(key, since)]
        if key == "body_weight" and label in {"kg", "lbs", "lb"}:
            have = "kg" if label == "kg" else "lbs"
            value, points, label = convert(value, have, unit), [[d, round(convert(v, have, unit), 1)] for d, v in points], unit
        metrics[key] = {"value": round(value, 1), "unit": label, "recorded_at": m["recorded_at"], "source": m["source"]}
        series[key] = [[d, round(v, 1)] for d, v in {d: v for d, v in points}.items()]  # the last reading of each day
    return {"readiness": readiness(store, unit), "metrics": metrics, "series": series,
            "cardio": [a for a in store.list_activities(since) if a["activity_type"] in {"run", "ride", "walk", "hike", "row", "swim", "cardio", "rowing"}][:50]}


# What the Gym Monster shows beside an exercise

SETUP = {"high": "High", "chest": "Middle", "base": "Low"}


def machine_context(client: Any, store: Any, unit: str) -> dict[str, Any]:
    """Notes and history for the overlay on the Gym Monster, keyed by exercise name."""
    from adaptive_training import _out_position_to_setup
    accessories = {}
    try:
        library = client.library_cache or client.get_library() or []
    except Exception:  # offline: notes and history still go through, without the setup details
        library = []
    if library:
        try:
            accessories = {str(a["id"]): a.get("name") or "" for a in client.get_accessories()}
        except Exception:
            pass
    by_id = {str(e.get("id")): e for e in library}
    exercises = {}
    done = {r["exercise_id"]: r for r in records(store, unit)}
    prefs = store.list_exercise_prefs(notes_only=True)
    for gid in {*done, *(p["exercise_id"] for p in prefs)}:
        e, r = by_id.get(gid, {}), done.get(gid)
        name = (r or {}).get("name") or e.get("title")
        if not name:
            continue
        item: dict[str, Any] = {"name": name, "unit": unit}
        if e:
            item["accessories"] = ", ".join(n for n in (accessories.get(a.strip()) for a in str(e.get("accessories") or "").split(",")) if n)
            if e.get("outPosition") is not None and e.get("isUseDevice", 1):
                item["cable_position"] = f"{SETUP.get(_out_position_to_setup(int(e['outPosition'])), '')} (position {e['outPosition']})"
            for key in ("benchAngle", "bench_angle"):
                if e.get(key) is not None:
                    item["bench_angle"] = f"{e[key]}°"
        if r:
            past = exercise_series(store, gid, unit)["sessions"][-8:]
            item["best"] = f"{r['weight']:g} {unit} × {r['weight_reps']}" if r["weight"] else ""
            item["last_sets"] = [f"{s['reps']} in {s['seconds']:g} s" if s["reps"] and s["seconds"] else f"{s['reps']} × {s['weight']:g}" if s["reps"] else f"{s['seconds']:g} s" for s in past[-1]["sets"] if s["side"] != "R"][:6]
            item["weight_trend"] = [p["top_weight"] for p in past]
            item["volume_trend"] = [p["volume"] for p in past]
        exercises[name] = item
    return {"notes": {p["exercise_id"]: p["note"] for p in prefs},
            "names": {p["exercise_id"]: p["exercise_name"] or by_id.get(p["exercise_id"], {}).get("title") or p["exercise_id"] for p in prefs},
            "replace": True, "exercises": exercises}
