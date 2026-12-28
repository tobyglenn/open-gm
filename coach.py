"""The training coach.

It plans a week from your history, free days and time limit, changes the plan when you tell it what changed,
and remembers movements to avoid and days you cannot train. It works offline with fixed rules. If you add your
own Claude API key, Claude reads your message instead (see coach_claude.py), but the same code below still makes
every change, so the limits you set always hold.

A chat message becomes a list of operations. Each one is a dict with an "op" and the fields it needs:
  plan {days, minutes, goal} | skip {date} | move {date, to} | ease {date} | shorten {date, minutes}
  set_days {days} | block_days {days} | unblock_days {days} | set_minutes {minutes} | set_goal {goal}
  avoid {text} | allow {text} | injury {text} | healed {text} | swap {text} | note {text, note} | recall | progress | urgent
"""

from __future__ import annotations

import re
import uuid
from datetime import date, timedelta
from typing import Any

import history
import muscles
import services
from api_client import SpeedianceAPIError

DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
GOALS = {
    # reps to aim for, rest between sets, sets, Speediance preset and rep-max used before there is any history
    "muscle": {"reps": 10, "rest": 75, "sets": 3, "preset": 1, "rm": 10, "label": "build muscle"},
    "strength": {"reps": 5, "rest": 120, "sets": 4, "preset": 5, "rm": 5, "label": "get stronger"},
    "endurance": {"reps": 15, "rest": 45, "sets": 3, "preset": 3, "rm": 15, "label": "build endurance"},
}
SPLITS = {1: ["Full body"], 2: ["Full body", "Full body"], 3: ["Push", "Pull", "Legs"], 4: ["Upper", "Legs", "Upper", "Legs"],
          5: ["Push", "Pull", "Legs", "Upper", "Legs"], 6: ["Push", "Pull", "Legs", "Push", "Pull", "Legs"]}
SLOTS = {
    "Push": ["Chest", "Shoulders", "Chest", "Shoulders", "Triceps", "Triceps", "Core"],
    "Pull": ["Back", "Back", "Rear delts", "Biceps", "Back", "Biceps", "Core"],
    "Legs": ["Quadriceps", "Hamstrings", "Glutes", "Quadriceps", "Calves", "Hamstrings", "Core"],
    "Upper": ["Chest", "Back", "Shoulders", "Back", "Triceps", "Biceps", "Rear delts"],
    "Full body": ["Quadriceps", "Chest", "Back", "Hamstrings", "Shoulders", "Biceps", "Core"],
}
NEIGHBOURS = {"Rear delts": "Traps", "Traps": "Rear delts", "Adductors": "Glutes", "Glutes": "Hamstrings", "Hamstrings": "Glutes", "Forearms": "Biceps"}
# With hundreds of exercises to choose from, start from the ones most people know and leave balance drills to those who ask for them.
STAPLE = re.compile(r"bench press|chest press|squat(?!ting)|deadlift|(?<!upright )\brows?\b|lat pull ?down|shoulder press|overhead press|hip thrust|biceps curl|leg curl|leg extension|calf raise|lateral raise|triceps push ?down|face pull|crunch|chest fly")
BIG = re.compile(r"bench press|chest press|squat|deadlift|(?<!upright )\brows?\b|lat pull ?down|shoulder press|overhead press|hip thrust")
FANCY = re.compile(r"kneel|kneeing|stagger|single-|alternating|vita|plank|zercher|overhead squat|thruster|bayesian|twist|zottman|quarter|tripod|bird dog|archer|with |narrow stance|reverse.grip|rack|leaning|side-lying|l9|l0")
# A hurt body part rules out the muscles that load it, plus movements whose name shows they do.
BODY = {
    "shoulder": ({"Shoulders", "Rear delts", "Chest"}, r"overhead|shoulder|upright row|\bdips?\b|press|\bfly|(?:lateral|front|side) raise|high pull|face pull|snatch"),
    "elbow": ({"Triceps", "Biceps", "Forearms"}, r"curl|extension|pushdown|skull"),
    "wrist": ({"Forearms"}, r"curl|front squat|push.?up"),
    "back": (set(), r"deadlift|good morning|rdl|bent.?over|squat|row|hinge|swing"),
    "knee": ({"Quadriceps"}, r"squat|lunge|leg press|leg extension|step.?up|jump"),
    "hip": ({"Adductors", "Glutes"}, r"squat|lunge|deadlift|hip|abduct|adduct"),
    "ankle": ({"Calves"}, r"calf|jump|lunge"),
    "neck": ({"Traps"}, r"shrug|overhead|upright row"),
    "chest": ({"Chest"}, r"press|\bfly|\bdips?\b"),
    "hamstring": ({"Hamstrings"}, r"deadlift|rdl|leg curl|good morning"),
}
MEMORY = {"days": [], "blocked_days": [], "minutes": 45, "goal": "muscle", "avoid": [], "injuries": []}


_parse = date.fromisoformat  # some methods below take an argument called date


def memory(store: Any) -> dict[str, Any]:
    return {**{k: list(v) if isinstance(v, list) else v for k, v in MEMORY.items()}, **(store.get_setting("coach_memory") or {})}


def current_plan(store: Any) -> dict[str, Any] | None:
    return store.get_setting("coach_plan")


# Understanding a message

_DAY = r"mon(?:day)?s?|tue(?:s|sday)?s?|wed(?:nesday)?s?|thu(?:rs?|rsday)?s?|fri(?:day)?s?|sat(?:urday)?s?|sun(?:day)?s?"
_NUM = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7}
_HURT = r"hurts?|hurting|pain(?:ful)?|injur\w*|tweaked|strained|pulled|sprained|aches?|aching|bothering|acting up|flar\w+"


def _days(text: str) -> list[int]:
    if re.search(r"\bweekdays\b", text):
        return [0, 1, 2, 3, 4]
    found = [["mon", "tue", "wed", "thu", "fri", "sat", "sun"].index(d[:3]) for d in re.findall(rf"\b({_DAY})\b", text)]
    m = re.search(rf"\b({_DAY})\s*(?:-|to|through|thru)\s*({_DAY})\b", text)
    if m and len(found) == 2 and found[0] < found[1]:
        found = list(range(found[0], found[1] + 1))
    if re.search(r"\bweekends?\b", text):
        found += [5, 6]
    return sorted(set(found))


def _dates(text: str, today: date) -> list[date]:
    out = [today + timedelta(days=n) for word, n in (("yesterday", -1), ("today", 0), ("tonight", 0), ("tomorrow", 1)) if re.search(rf"\b{word}\b", text)]
    return out + [today + timedelta(days=(d - today.weekday()) % 7) for d in _days(text)]


def _minutes(text: str) -> int | None:
    m = re.search(r"(\d{2,3})\s*-?\s*(?:min|minutes?|mins)\b", text)
    if m:
        return max(10, min(120, int(m.group(1))))
    if re.search(r"half an hour|half hour", text):
        return 30
    if re.search(r"\b(?:an|one|1)\s*-?\s*hour\b", text):
        return 60
    return None


def _goal(text: str) -> str | None:
    for goal, words in (("strength", r"strength|stronger|powerlift|heavy"), ("endurance", r"endurance|stamina|conditioning|tone"), ("muscle", r"muscle|hypertrophy|bigger|mass|size")):
        if re.search(words, text):
            return goal
    return None


def _thing(text: str) -> str:
    text = re.split(r"[.!?;]|\b(?:because|since|please|anymore|any more|again|ever|from now on|for now|in my|on my|this week)\b", text)[0]
    return re.sub(r"^(?:any|the|all|doing|my|more|to do|do|me|those|program(?:ming)?)\s+", "", text.strip(" ,")).strip(" ,")


def understand(message: str, today: date | None = None) -> list[dict[str, Any]]:
    today = today or date.today()
    full = re.sub(r"[’`]", "'", message.lower()).strip()
    if re.search(r"chest pain|pain in my chest|can't breathe|cannot breathe|short of breath|faint(?:ed|ing)|numb\w*|dizzy", full):
        return [{"op": "urgent"}]
    m = re.match(r"(?:add |save |set |make |put )?(?:a )?note (?:for|on|to|about) (.+?)\s*[:,-]\s*(.+)", message.strip(), re.I | re.S)
    if m:
        return [{"op": "note", "text": m.group(1).strip(), "note": m.group(2).strip()}]
    ops: list[dict[str, Any]] = []
    for text in [p.strip() for p in re.split(r"(?<=[.!?])\s+|;|\bbut\b|,?\s+and (?=(?:i|my|avoid|skip|make|no|never|don't|build|plan|swap|move|keep)\b)", full) if p and p.strip()]:
        before, when, days, minutes = len(ops), _dates(text, today), _days(text), _minutes(text)
        if m := re.search(rf"\bmove\b.*?\b({_DAY}|today|tomorrow)\b.*?\bto\b\s*(?:the\s+)?\b({_DAY}|today|tomorrow)\b", text):
            ops.append({"op": "move", "date": _dates(m.group(1), today)[0].isoformat(), "to": _dates(m.group(2), today)[0].isoformat()})
            continue
        part = next((p for p in BODY if re.search(rf"\b{p}s?\b", text)), None)
        if part and re.search(r"\b(?:better|fine|healed|ok(?:ay)?|recovered|good) (?:now|again)|\bhealed\b|no longer hurt|stopped hurting|doesn't hurt", text):
            ops.append({"op": "healed", "text": part})
            continue
        if part and re.search(rf"\b(?:{_HURT})\b", text):
            ops.append({"op": "injury", "text": part})
            # "I tweaked my knee and slept badly" says two things, so look at what is left.
            text = ",".join(c for c in re.split(r",|\band\b|\bbecause\b|\bsince\b", text) if not re.search(rf"\b{part}s?\b", c)).strip(" ,")
            if not text:
                continue
        if re.search(r"\b(?:stop avoiding|allow|bring back)\b", text):
            ops.append({"op": "allow", "text": _thing(re.split(r"stop avoiding|allow|bring back", text)[1])})
        elif m := re.search(r"(.+?) (?:is|are) (?:ok(?:ay)?|fine|allowed) (?:again|now)", text):
            ops.append({"op": "allow", "text": _thing(m.group(1))})
        elif days and re.search(r"\b(?:never|don't|do not|can't|cannot|no)\b.*\b(?:train\w*|work ?outs?|working out|lift\w*|sessions?|schedule)\b", text) and re.search(r"\b(?:never|no|ever|every|any)\b|days\b|weekends?\b", text):
            ops.append({"op": "block_days", "days": days})
        elif days and re.search(r"\bcan (?:train|work ?out|lift) (?:on )?\w+days? (?:again|too|as well|now)", text):
            ops.append({"op": "unblock_days", "days": days})
        elif when and re.search(r"\b(?:skip\w*|miss(?:ed|ing)?|can't|cannot|won't|didn't|couldn't|no time|cancel|busy|away|travel\w*)\b", text) and not minutes:
            ops += [{"op": "skip", "date": d.isoformat()} for d in when]
        elif m := re.search(r"\b(?:swap(?: out)?|replace|change|substitute)\b\s+(.+)", text):
            ops.append({"op": "swap", "text": _thing(re.split(r"\b(?:for|with|to)\b", m.group(1))[0])})
        elif m := re.search(r"\b(?:avoid|never (?:give me|program|do|include)|don't (?:give me|program|include|want|like|do)|do not (?:give me|program|include|want)|no more|hate|can't do|remove|without)\b\s+(.+)", text):
            thing = _thing(m.group(1))
            if thing and not re.match(r"(?:know|think|have|feel|work|train)\b", thing):
                ops.append({"op": "avoid", "text": thing})
        elif re.search(r"slept (?:\w+ ){0,2}(?:bad\w*|poor\w*|terribl\w*|awful\w*|little|only|[0-5]\b)|(?:bad|poor|terrible|awful|no|little|rough) (?:night'?s? )?(?:sleep|night)|didn't sleep|couldn't sleep|exhausted|tired|worn out|drained|run ?down|sick|hungover|\bsore\b|low energy|stressed", text):
            ops.append({"op": "ease", "date": (when[0] if when and when[0] >= today else today).isoformat()})
        elif re.search(r"what (?:do|can) you (?:remember|know)|what have i told you|my (?:limits|preferences)", text):
            ops.append({"op": "recall"})
        elif re.search(r"how am i doing|my progress|progress so far|how (?:is|was) my (?:week|training)|am i improving", text):
            ops.append({"op": "progress"})
        elif re.search(r"\b(?:plan|build|make|create|generate|program|design|give me|schedule|set up|need|want)\b.*\b(?:week|split|plan|program|routine|schedule|days?)\b", text):
            n = re.search(r"\b([1-7]|one|two|three|four|five|six|seven)[ -]*(?:x|days?|times|sessions|workouts)\b", text)
            count = int(_NUM.get(n.group(1), n.group(1))) if n else 0
            ops.append({"op": "plan", "days": days, "count": count, "minutes": minutes, "goal": _goal(text), "next": bool(re.search(r"next week", text))})
        elif minutes and when and re.search(r"today|tonight|tomorrow|\bthis\b", text) or (minutes and len(days) == 1):
            ops.append({"op": "shorten", "date": when[0].isoformat(), "minutes": minutes})
        else:
            count = re.search(r"\b([1-7]|one|two|three|four|five|six|seven) (?:days?|times|sessions|workouts)(?: (?:a|per|each|this) week)?", text)
            if days and re.search(r"\b(?:only|just|can|train|available|free|prefer|on)\b", text):
                ops.append({"op": "set_days", "days": days})
            elif count:
                ops.append({"op": "set_days", "days": [], "count": int(_NUM.get(count.group(1), count.group(1)))})
            if minutes:
                ops.append({"op": "set_minutes", "minutes": minutes})
            elif len(ops) == before and _goal(text) and re.search(r"\b(?:want|goal|focus|get|build|train for)\b", text):
                ops.append({"op": "set_goal", "goal": _goal(text)})
    return ops


# Choosing exercises

def _words(text: str) -> set[str]:
    return {re.sub(r"(?<=[a-z]{3})s$", "", w) for w in re.findall(r"[a-z]+", text.lower())} - {"the", "a", "an", "and", "with", "on", "exercise", "movement", "stuff"}


def matches(text: str, exercise: dict[str, Any]) -> bool:
    """True when every word the person used appears in the exercise's name or muscle ("deadlifts" covers every deadlift)."""
    said = _words(text)
    have = _words(f"{exercise.get('title') or exercise.get('name') or ''} {exercise.get('mainMuscleGroupName') or exercise.get('muscle') or ''}")
    joined = "".join(sorted(have))
    return bool(said) and all(w in have or (len(w) > 4 and w in joined) for w in said)


def blocked(ex: dict[str, Any], mem: dict[str, Any]) -> str | None:
    """Why this exercise must not be used, or None."""
    title, muscle = str(ex.get("title") or ex.get("name") or "").lower(), muscles.of(ex)
    for a in mem["avoid"]:
        if matches(a, ex):
            return f"you asked to avoid {a}"
    for part in mem["injuries"]:
        loaded, names = BODY.get(part, (set(), part))
        if muscle in loaded or re.search(names, title):
            return f"your {part}"
    return None


class Picker:
    def __init__(self, client: Any, store: Any, mem: dict[str, Any]):
        self.store, self.mem = store, mem
        self.unit = history.unit_of(client)
        prefs = {p["exercise_id"]: p for p in store.list_exercise_prefs()}
        self.favorites = {k for k, p in prefs.items() if p["is_favorite"]}
        hidden = {k for k, p in prefs.items() if p["is_hidden"]}
        owned = {str(a) for a in client.credentials.get("owned_accessories") or []}
        self.library = [e for e in client.get_library() or [] if e.get("id") and not e.get("isCustom") and e.get("isUseDevice", 1)
                        and e.get("dataStatType") != 6 and e.get("completionMethod") not in {0, 2, 5} and str(e["id"]) not in hidden
                        and (not owned or {a.strip() for a in str(e.get("accessories") or "").split(",") if a.strip() not in {"", "0"}} <= owned)]
        self.muscle = {int(e["id"]): muscles.of(e) for e in self.library}
        self.done = {r["exercise_id"]: r for r in history.records(store, self.unit)}

    def pick(self, muscle: str, taken: set[int], implement: str | None, seed: int, lead: bool = False) -> dict[str, Any] | None:
        for m in (muscle, NEIGHBOURS.get(muscle)):
            options = [e for e in self.library if self.muscle[int(e["id"])] == m and int(e["id"]) not in taken and not blocked(e, self.mem)]
            if options:
                def score(e):
                    gid, name = str(e["id"]), str(e.get("title") or "").lower()
                    return ((2 if STAPLE.search(name) else 0) + (2 if lead and BIG.search(name) else 0) - (3 if FANCY.search(name) else 0) + (4 if gid in self.favorites else 0) + (2 if gid in self.done else 0) + (2 if implement and str(e.get("accessories")) == implement else 0),
                            -((int(e["id"]) * 7919 + seed * 104729) % 1009))  # the same week always gives the same answer; another week varies
                return max(options, key=score)
        return None

    def prescribe(self, ex: dict[str, Any], goal: str, *, easy: bool = False) -> dict[str, Any]:
        g, gid = GOALS[goal], str(ex["id"])
        reps, count = g["reps"], g["sets"] - (1 if easy else 0)
        past = history.exercise_series(self.store, gid, self.unit)["sessions"][-3:] if gid in self.done else []
        past = [p for p in past if p["top_weight"]]
        out = {"groupId": int(ex["id"]), "name": ex.get("title") or "Exercise", "muscle": self.muscle[int(ex["id"])], "img": ex.get("img") or "",
               "unilateral": ex.get("isLeftRight") == 1, "preset_id": -1, "accessories": str(ex.get("accessories") or "")}
        if past:
            last = past[-1]
            work = [s for s in last["sets"] if s["weight"] >= last["top_weight"] * 0.9]
            low = min(s["reps"] for s in work)
            # Weight that allows the target reps with about two to spare, from the best recent set.
            best = max((history.one_rep_max(s["weight"], min(s["reps"], 12)) for p in past for s in p["sets"]), default=0)
            weight = best / (1 + (reps + 2) / 30)
            if abs(low - reps) <= 2:  # same kind of work as last time, so progress from what was lifted
                weight = last["top_weight"] * (1.025 if low >= reps else 1)
            weight = min(weight, last["top_weight"] * 1.1)
            if easy:
                weight *= 0.85
            step = 1 if self.unit == "lbs" else 0.5
            weight = max(step * 5 if self.unit == "lbs" else 3.5, round(weight / step) * step)
            if not easy and abs(low - reps) <= 2 and low >= reps:
                weight = max(weight, last["top_weight"] + step)
            change = weight - last["top_weight"]
            out["why"] = f"Last time {low} × {last['top_weight']:g} {self.unit}" + (", so a little more" if change > 0 and low >= reps else ", lighter today" if easy else "")
        else:
            out["preset_id"], weight = g["preset"], g["rm"] + (5 if easy else 0)
            out["why"] = f"New to you, so the machine picks a weight for about {weight} reps"
        out["sets"] = [{"reps": reps, "weight": weight, "rest": g["rest"], "mode": 1} for _ in range(max(2, count))]
        return out


def session_minutes(exercises: list[dict[str, Any]]) -> int:
    """About four seconds per rep, the rests, and a minute to change over between exercises."""
    total = 180
    for e in exercises:
        sides = 2 if e.get("unilateral") else 1
        total += 60 + sum(s["reps"] * 4 * sides + s["rest"] for s in e["sets"])
    return round(total / 60)


def fit(exercises: list[dict[str, Any]], minutes: int) -> list[dict[str, Any]]:
    """Drops the last exercises, then sets, until the session fits."""
    kept = list(exercises)
    while session_minutes(kept) > minutes and len(kept) > 3:
        kept.pop()
    while session_minutes(kept) > minutes and any(len(e["sets"]) > 2 for e in kept):
        longest = max(kept, key=lambda e: len(e["sets"]))
        longest["sets"].pop()
    while session_minutes(kept) > minutes and len(kept) > 1:
        kept.pop()
    return kept


FILL = ["Core", "Back", "Chest", "Biceps", "Triceps", "Quadriceps", "Hamstrings", "Glutes", "Calves"]


def top_up(picker: Picker, exercises: list[dict[str, Any]], focus: str, goal: str, minutes: int, *, easy: bool = False, busy: set[str] | None = None, seed: int = 0) -> list[dict[str, Any]]:
    """Injuries and avoided movements can empty a session. Fill it to four with safe work: first the session's own muscles, then
    others, leaving muscles trained the day before or after (`busy`) for last."""
    out, busy = list(exercises), busy or set()
    order = SLOTS[focus] + sorted(FILL, key=lambda m: m in busy)
    for muscle in order + order:
        if len(out) >= 4:
            break
        ex = picker.pick(muscle, {e["groupId"] for e in out}, None, seed)
        if ex and session_minutes(out + [new := picker.prescribe(ex, goal, easy=easy)]) <= minutes:
            out.append(new)
    return out


def build_session(picker: Picker, focus: str, day: date, minutes: int, goal: str, *, easy: bool = False, used: set[int] | None = None) -> dict[str, Any]:
    seed, taken, chosen, implement = day.isocalendar()[1] + day.weekday(), set(used or ()), [], None
    for muscle in SLOTS[focus]:
        lead = muscle not in {c["muscle"] for c in chosen}  # the first exercise for a muscle is a big lift
        ex = picker.pick(muscle, taken, implement, seed, lead) or picker.pick(muscle, {c["groupId"] for c in chosen}, implement, seed, lead)
        if not ex:
            continue
        implement = implement or str(ex.get("accessories"))
        taken.add(int(ex["id"]))
        chosen.append(picker.prescribe(ex, goal, easy=easy))
    chosen = top_up(picker, fit(chosen, minutes), focus, goal, minutes, easy=easy, seed=seed)
    return {"id": uuid.uuid4().hex[:8], "date": day.isoformat(), "focus": focus, "title": f"Coach {focus} {day:%b} {day.day}", "limit": minutes,
            "minutes": session_minutes(chosen) if chosen else 0, "easy": easy, "exercises": chosen, "status": "draft", "template_id": None, "template_code": None, "scheduled_on": None}


def spread(count: int, allowed: list[int]) -> list[int]:
    """Picks `count` of the allowed weekdays with the most rest between them."""
    from itertools import combinations
    count = max(1, min(count, len(allowed)))
    def gaps(c):
        g = [(c[(i + 1) % len(c)] - c[i]) % 7 or 7 for i in range(len(c))]
        return (min(g), -sum(x * x for x in g), -c[0])
    return list(max(combinations(allowed, count), key=gaps)) if allowed else []


def usual_days(store: Any, today: date) -> int:
    """How many days a week this person has trained lately, between 2 and 5. Three when there is no history."""
    recent = {s["session_date"] for s in store.list_sessions((today - timedelta(days=28)).isoformat())}
    return max(2, min(5, round(len(recent) / 4))) if recent else 3


# Changing the plan

class Coach:
    def __init__(self, client: Any, store: Any, today: date | None = None):
        self.client, self.store, self.today = client, store, today or date.today()
        self.mem = memory(store)
        self.plan = current_plan(store)
        self.said: list[str] = []
        self._picker: Picker | None = None
        self._refresh()

    @property
    def picker(self) -> Picker:
        if not self._picker:
            self._picker = Picker(self.client, self.store, self.mem)
            if not self._picker.library:
                raise ValueError("The exercise library is empty. Sign in to Speediance in Settings and open the Library page once.")
        return self._picker

    def _save(self) -> None:
        self.store.set_setting("coach_memory", self.mem)
        self.store.set_setting("coach_plan", self.plan)

    def _refresh(self) -> None:
        """Marks what was trained and what was missed."""
        if not self.plan:
            return
        trained = {s["session_date"] for s in self.store.list_sessions(self.plan["week_start"])}
        for s in self.plan["sessions"]:
            if s["status"] in {"draft", "saved"} and s["date"] in trained:
                s["status"] = "done"
            elif s["status"] in {"draft", "saved"} and s["date"] < self.today.isoformat():
                s["status"] = "missed"
        self.store.set_setting("coach_plan", self.plan)

    def upcoming(self) -> list[dict[str, Any]]:
        return sorted((s for s in (self.plan or {}).get("sessions", []) if s["status"] in {"draft", "saved"} and s["date"] >= self.today.isoformat()), key=lambda s: s["date"])

    def _at(self, day: str, statuses=("draft", "saved")) -> dict[str, Any] | None:
        return next((s for s in (self.plan or {}).get("sessions", []) if s["date"] == day and s["status"] in statuses), None)

    def _touch(self, s: dict[str, Any]) -> None:
        s["minutes"] = session_minutes(s["exercises"]) if s["exercises"] else 0
        s["status"] = "draft"  # keeps template_id, so saving updates the same workout

    def _name(self, day: str) -> str:
        d = date.fromisoformat(day)
        return "today" if d == self.today else "tomorrow" if d == self.today + timedelta(days=1) else d.strftime("%A")

    def allowed(self) -> list[int]:
        return [d for d in (self.mem["days"] or range(7)) if d not in self.mem["blocked_days"]]

    # Operations

    def op_plan(self, days=(), count=0, minutes=None, goal=None, next=False, **_):
        if minutes:
            self.mem["minutes"] = minutes
        if goal in GOALS:
            self.mem["goal"] = goal
        if days:
            self.mem["days"] = sorted(set(days))
        allowed = self.allowed()
        if not allowed:
            self.said.append("Every day is blocked, so there is nowhere to put a session. Tell me a day you can train.")
            return
        monday = self.today - timedelta(days=self.today.weekday())
        # After Thursday most of the week is gone, so plan the seven days ahead instead of leftovers.
        if next:
            first = monday + timedelta(days=7)
        else:
            first = monday if self.today.weekday() <= 3 else self.today
        window = [first + timedelta(days=i) for i in range(7)]
        want = count or (len(self.mem["days"]) if self.mem["days"] else usual_days(self.store, self.today))
        chosen = spread(min(want, 6), allowed)
        dates = [d for d in window if d.weekday() in chosen and d >= self.today]
        if len(dates) < len(chosen) and first == monday:  # some of this week's days have passed
            window = [self.today + timedelta(days=i) for i in range(7)]
            dates = [d for d in window if d.weekday() in chosen]
        old = [s for s in (self.plan or {}).get("sessions", []) if s.get("template_code") and s["status"] in {"draft", "saved"} and s["date"] >= self.today.isoformat()]
        ready = history.readiness(self.store, self.picker.unit, self.today)
        sessions, used = [], set()
        for i, (day, focus) in enumerate(zip(dates, SPLITS[len(dates)])):
            easy = i == 0 and day <= self.today + timedelta(days=1) and ready["score"] is not None and ready["score"] < 50
            s = build_session(self.picker, focus, day, self.mem["minutes"], self.mem["goal"], easy=easy, used=used)
            used |= {e["groupId"] for e in s["exercises"]}
            if s["exercises"]:
                sessions.append(s)
        self.plan = {"week_start": dates[0].isoformat(), "unit": self.picker.unit, "sessions": sessions,
                     "removed": (self.plan or {}).get("removed", []) + [{"date": s["scheduled_on"], "code": s["template_code"], "title": s["title"]} for s in old if s["scheduled_on"]]}
        g = GOALS[self.mem["goal"]]
        self.said.append(f"Here is a {len(sessions)}-day plan to {g['label']}, up to {self.mem['minutes']} minutes each: "
                         + ", ".join(f"{date.fromisoformat(s['date']).strftime('%a')} {s['focus'].lower()}" for s in sessions) + ".")
        if sessions and sessions[0]["easy"]:
            self.said.append(f"The first one is lighter, because your readiness is {ready['score']} ({ready['reasons'][0].lower()}).")
        known = sum(e["preset_id"] == -1 for s in sessions for e in s["exercises"])
        total = sum(len(s["exercises"]) for s in sessions)
        if not known:
            self.said.append("I have no history to work from yet, so the machine will pick the starting weights.")
        elif known < total:
            self.said.append(f"{known} of {total} exercises use weights from your own history.")

    def _need_plan(self) -> bool:
        if not self.plan or not self.upcoming():
            self.said.append("There is no upcoming plan to change. Say \"plan my week\" to make one.")
            return False
        return True

    def _drop(self, s: dict[str, Any]) -> None:
        s["status"] = "skipped"

    def op_skip(self, date=None, **_):
        day = date or self.today.isoformat()
        s = self._at(day, ("draft", "saved", "missed"))
        if not s:
            self.said.append(f"Nothing was planned for {self._name(day)}, so there is nothing to move.")
            return
        start = max(day, (self.today - timedelta(days=1)).isoformat())
        end = max((_parse(self.plan["week_start"]) + timedelta(days=6)).isoformat(), (self.today + timedelta(days=2)).isoformat())
        taken = {x["date"] for x in self.upcoming()}
        allowed = [d for d in range(7) if d not in self.mem["blocked_days"]]
        free = [d for d in (_parse(start) + timedelta(days=i) for i in range(1, 8))
                if d.isoformat() <= end and d.isoformat() not in taken and d.weekday() in allowed and d.isoformat() >= self.today.isoformat() and d.isoformat() != day]
        # Prefer the days this person said they can train.
        free.sort(key=lambda d: (d.weekday() not in self.allowed(), d))
        if free:
            s["date"] = free[0].isoformat()
            self._touch(s)
            self.said.append(f"Moved {s['focus'].lower()} from {self._name(day)} to {self._name(s['date'])}.")
        else:
            self._drop(s)
            self.said.append(f"Dropped {s['focus'].lower()} on {self._name(day)}. The rest of the week is full, and squeezing it in would cost you recovery.")

    def op_move(self, date=None, to=None, **_):
        s = self._at(date or "", ("draft", "saved", "missed"))
        if not s:
            self.said.append(f"Nothing is planned for {self._name(date)}.")
        elif to < self.today.isoformat():
            self.said.append("That day has passed.")
        else:
            other = self._at(to)
            if other and other is not s:
                other["date"] = max(date, self.today.isoformat())
                self._touch(other)
            s["date"] = to
            self._touch(s)
            self.said.append(f"Moved {s['focus'].lower()} to {self._name(to)}" + (f" and {other['focus'].lower()} to {self._name(other['date'])}." if other and other is not s else "."))

    def op_ease(self, date=None, **_):
        s = self._at(date or self.today.isoformat()) or next(iter(self.upcoming()), None)
        if not s:
            self.said.append("Take it easy today. There is nothing planned that I need to change.")
            return
        lib = {int(e["id"]): e for e in self.picker.library}
        s["exercises"] = [self.picker.prescribe(lib[e["groupId"]], self.mem["goal"], easy=True) if e["groupId"] in lib else e for e in s["exercises"]]
        s["easy"] = True
        self._touch(s)
        self.said.append(f"Made {self._name(s['date'])}'s {s['focus'].lower()} session lighter: one set fewer per exercise and about 15% less weight. If you still feel bad after the warm-up, stop there.")

    def op_shorten(self, date=None, minutes=30, **_):
        s = self._at(date or self.today.isoformat())
        if not s:
            self.said.append(f"Nothing is planned for {self._name(date or self.today.isoformat())}.")
            return
        s["exercises"], s["limit"] = fit(s["exercises"], minutes), minutes
        self._touch(s)
        self.said.append(f"Cut {self._name(s['date'])}'s session to {len(s['exercises'])} exercises, about {s['minutes']} minutes.")

    def _replan(self) -> None:
        """Rebuilds what is left after a lasting change of days or time."""
        if self.upcoming():
            self.op_plan()

    def op_set_days(self, days=(), count=0, **_):
        if days:
            self.mem["days"] = sorted(set(days))
            self.said.append("I will plan for " + _join([DAYS[d] for d in self.mem["days"]]) + ".")
            self._replan()
        elif count:
            self.mem["days"] = spread(count, [d for d in range(7) if d not in self.mem["blocked_days"]])
            self.said.append(f"{count} days a week, on " + _join([DAYS[d] for d in self.mem["days"]]) + " so you get rest between them.")
            self._replan()

    def op_block_days(self, days=(), **_):
        self.mem["blocked_days"] = sorted({*self.mem["blocked_days"], *days})
        self.mem["days"] = [d for d in self.mem["days"] if d not in days]
        self.said.append("I will never plan training on " + _join([DAYS[d] + "s" for d in self.mem["blocked_days"]]) + ".")
        for s in [s for s in self.upcoming() if date.fromisoformat(s["date"]).weekday() in days]:
            self.op_skip(date=s["date"])

    def op_unblock_days(self, days=(), **_):
        self.mem["blocked_days"] = [d for d in self.mem["blocked_days"] if d not in days]
        self.said.append(_join([DAYS[d] for d in days]) + " can have training again.")

    def op_set_minutes(self, minutes=45, **_):
        self.mem["minutes"] = minutes
        lengthened = any(s["limit"] < minutes for s in self.upcoming())
        for s in self.upcoming():
            s["exercises"], s["limit"] = fit(s["exercises"], minutes), minutes
            self._touch(s)
        self.said.append(f"Sessions will be {minutes} minutes or less from now on.")
        if lengthened:
            self._replan()

    def op_set_goal(self, goal="muscle", **_):
        self.mem["goal"] = goal
        self.said.append(f"The goal is now to {GOALS[goal]['label']}.")
        self._replan()

    def _swap_blocked(self) -> None:
        changed, added, touched = [], [], set()
        for s in self.upcoming():
            for i, e in enumerate(list(s["exercises"])):
                if not blocked(e, self.mem):
                    continue
                touched.add(s["id"])
                new = self.picker.pick(e["muscle"], {x["groupId"] for x in s["exercises"]}, None, i)
                if not new:  # nothing safe for that muscle, so train another one from the same session
                    new = next((n for m in SLOTS[s["focus"]] + ["Core"] if (n := self.picker.pick(m, {x["groupId"] for x in s["exercises"]}, None, i))), None)
                changed.append(f"{e['name']} → {new['title']}" if new else f"{e['name']} removed")
                s["exercises"][s["exercises"].index(e)] = self.picker.prescribe(new, self.mem["goal"], easy=s["easy"]) if new else None
                s["exercises"] = [x for x in s["exercises"] if x]
                self._touch(s)
            if len(s["exercises"]) < 4 and s["id"] in touched:
                near = {(date.fromisoformat(s["date"]) + timedelta(days=d)).isoformat() for d in (-1, 1)}
                busy = {e["muscle"] for o in self.plan["sessions"] if o["date"] in near and o["status"] != "skipped" for e in o["exercises"]}
                before = {e["groupId"] for e in s["exercises"]}
                s["exercises"] = top_up(self.picker, s["exercises"], s["focus"], self.mem["goal"], s["limit"], easy=s["easy"], busy=busy)
                added += [e["name"] for e in s["exercises"] if e["groupId"] not in before]
                self._touch(s)
            if not s["exercises"]:
                self._drop(s)
        if added:
            changed.append(f"added {_join(list(dict.fromkeys(added)))} to fill the gap")
        if changed:
            self.said.append("Changed: " + "; ".join(dict.fromkeys(changed)) + ".")
        elif self.upcoming():
            self.said.append("Nothing in the current plan needed to change.")

    def op_avoid(self, text="", **_):
        text = text.strip()[:60]
        if not text:
            return
        if text not in self.mem["avoid"]:
            self.mem["avoid"].append(text)
        hits = sum(matches(text, e) for e in self.client.get_library() or [])
        self.said.append(f"I will leave out {text} from now on" + (f" ({hits} exercise{'s' if hits != 1 else ''})." if hits else ", though no exercise in the library has that name. Check the spelling."))
        self._swap_blocked()

    def op_allow(self, text="", **_):
        gone = [a for a in self.mem["avoid"] if _words(a) & _words(text)]
        self.mem["avoid"] = [a for a in self.mem["avoid"] if a not in gone]
        self.said.append(f"{_join(gone).capitalize()} can come back." if gone else f"I was not avoiding {text}.")

    def op_injury(self, text="", **_):
        if text not in self.mem["injuries"]:
            self.mem["injuries"].append(text)
        self.said.append(f"Sorry about your {text}. I will work around it until you tell me it is better. If it is sharp, swollen, or not improving in a few days, see a doctor or physio.")
        self._swap_blocked()

    def op_healed(self, text="", **_):
        self.mem["injuries"] = [i for i in self.mem["injuries"] if i != text]
        self.said.append(f"Good. Your {text} exercises can come back from the next plan. Start lighter than before.")

    def op_swap(self, text="", **_):
        for s in self.upcoming():
            for i, e in enumerate(s["exercises"]):
                if matches(text, e):
                    new = self.picker.pick(e["muscle"], {x["groupId"] for x in s["exercises"]}, None, i + 1)
                    if new:
                        s["exercises"][i] = self.picker.prescribe(new, self.mem["goal"], easy=s["easy"])
                        self._touch(s)
                        self.said.append(f"Swapped {e['name']} for {new['title']} on {self._name(s['date'])}.")
                    else:
                        self.said.append(f"There is no other {e['muscle']} exercise you have not ruled out.")
                    return
        self.said.append(f"I could not find {text} in your upcoming sessions.")

    def op_note(self, text="", note="", **_):
        found = [e for e in self.client.get_library() or [] if matches(text, e)]
        if not found:
            self.said.append(f"No exercise in the library matches \"{text}\".")
            return
        ex = min(found, key=lambda e: len(e["title"]))
        self.store.set_exercise_pref(ex["id"], exercise_name=ex["title"], note=note[:500])
        self.said.append(f"Saved your note for {ex['title']}. It shows on the Gym Monster when that exercise comes up.")

    def op_recall(self, **_):
        m = self.mem
        self.said.append("; ".join(filter(None, [
            "You train on " + _join([DAYS[d] for d in m["days"]]) if m["days"] else "You have not told me which days suit you",
            f"never on {_join([DAYS[d] + 's' for d in m['blocked_days']])}" if m["blocked_days"] else "", f"up to {m['minutes']} minutes", f"to {GOALS[m['goal']]['label']}",
            f"leaving out {_join(m['avoid'])}" if m["avoid"] else "", f"working around your {_join(m['injuries'])}" if m["injuries"] else ""])) + ".")

    def op_progress(self, **_):
        unit = history.unit_of(self.client)
        a = history.analytics(self.store, unit, weeks=8, today=self.today)
        if not any(w["sessions"] for w in a["weeks"]):
            self.said.append("I have no training history yet. Open the Progress page to copy it from Speediance.")
            return
        now, before = a["weeks"][-5:-1], a["weeks"][:4]
        vol, old = sum(w["volume"] for w in now), sum(w["volume"] for w in before)
        self.said.append(f"In the last four full weeks you trained {sum(w['sessions'] for w in now)} times and lifted {vol:,} {unit}"
                         + (f", {abs(vol / old - 1) * 100:.0f}% {'more' if vol >= old else 'less'} than the weeks before that." if old else "."))
        recent = [r for r in a["records"] if r["weight_date"] >= (self.today - timedelta(days=28)).isoformat() and r["days"] > 1][:3]
        if recent:
            self.said.append("New bests: " + ", ".join(f"{r['name']} {r['weight']:g} {unit}" for r in recent) + ".")

    def op_urgent(self, **_):
        self.said.append("Stop training and get medical help now. If it is severe or getting worse, call your emergency number. I have not changed your plan, and I would not train until a doctor says it is fine.")

    def run(self, ops: list[dict[str, Any]]) -> str:
        for o in ops:
            handler = getattr(self, "op_" + str(o.get("op")), None)
            if handler:
                handler(**{k: v for k, v in o.items() if k != "op" and v not in (None, "")})
                self._picker = self._picker and Picker(self.client, self.store, self.mem)
        self._save()
        return " ".join(self.said)

    # Saving to Speediance

    def push(self) -> dict[str, Any]:
        """Saves draft sessions as normal Speediance workouts and puts them on the calendar."""
        if not self.plan:
            raise ValueError("There is no plan to save yet.")
        drafts = [s for s in self.upcoming() if s["status"] == "draft"]
        existing = self.client.get_user_workouts() or []
        known = {w.get("id") for w in existing}
        new = sum(1 for s in drafts if s["template_id"] not in known)
        if len(existing) + new > 50:
            raise ValueError(f"Speediance allows 50 workouts and you have {len(existing)}. Delete {len(existing) + new - 50} (or move them to the archive) and try again.")
        # Preserve existing bookings until all replacements are on the calendar.
        # Each successful write is remembered even if the next network call fails.
        removed = self.plan.setdefault("removed", [])
        saved = 0
        try:
            for s in drafts:
                day = date.fromisoformat(s["date"])
                s["title"] = f"Coach {s['focus']} {day:%b} {day.day}"
                unit = history.unit_of(self.client)
                exercises = services.in_unit({"unit": self.plan["unit"], "exercises": s["exercises"]}, unit)
                w = services.create_workout(self.client, s["title"], exercises, s["template_id"] if s["template_id"] in known else None)
                known.add(w["id"])
                if s["scheduled_on"] and (s["scheduled_on"] != s["date"] or s["template_code"] != w["code"]):
                    removed.append({"date": s["scheduled_on"], "code": s["template_code"], "title": s["title"]})
                    s["scheduled_on"] = None
                s["template_id"], s["template_code"] = w["id"], w["code"]
                self._save()
                if not s["scheduled_on"]:
                    services.schedule(self.client, s["date"], w["code"])
                    s["scheduled_on"] = s["date"]
                s["status"] = "saved"
                saved += 1
                self._save()
            for s in self.plan["sessions"]:
                if s["status"] == "skipped" and s["scheduled_on"]:
                    removed.append({"date": s["scheduled_on"], "code": s["template_code"], "title": s["title"]})
                    s["scheduled_on"] = None
            active = {(s["scheduled_on"], s["template_code"]) for s in self.plan["sessions"] if s["status"] == "saved"}
            for r in list(removed):
                if r["date"] >= self.today.isoformat() and (r["date"], r["code"]) not in active:
                    # A retry after a lost response must not remove a completed session.
                    booked = any(str(d.get("date"))[:10] == r["date"] and
                                 any(services.is_booking(p, r["code"], r["date"]) for p in d.get("trainingPlanList") or [])
                                 for d in self.client.get_calendar_month(r["date"][:7]))
                    if booked and not self.client.schedule_workout(r["date"], r["code"], 0):
                        raise SpeedianceAPIError(f"The previous booking on {r['date']} is still pending. Check the calendar and save the plan again.")
                removed.remove(r)
        finally:
            self._save()  # what did work is remembered even when a later step fails
        return {"saved": saved, "plan": self.plan}


def payload(s: dict[str, Any]) -> list[dict[str, Any]]:
    """One-sided exercises need a left and a right set for each planned set."""
    return [{"groupId": e["groupId"], "preset_id": e["preset_id"], "data_stat_type": 0,
             "sets": [{**x, "unit": "reps"} for x in e["sets"] for _ in range(2 if e["unilateral"] else 1)]} for e in s["exercises"]]


def unsaved(plan: dict[str, Any] | None) -> bool:
    """True when Speediance does not yet match the plan."""
    plan, today = plan or {}, date.today().isoformat()
    return bool(plan.get("removed")) or any((s["status"] == "draft" and s["date"] >= today) or (s["status"] == "skipped" and s["scheduled_on"]) for s in plan.get("sessions", []))


def set_memory(store: Any, changes: dict[str, Any]) -> dict[str, Any]:
    m = memory(store)
    for key in ("days", "blocked_days"):
        if isinstance(changes.get(key), list):
            m[key] = sorted({int(d) for d in changes[key] if 0 <= int(d) <= 6})
    m["days"] = [d for d in m["days"] if d not in m["blocked_days"]]
    if changes.get("minutes"):
        m["minutes"] = max(10, min(120, int(changes["minutes"])))
    if changes.get("goal") in GOALS:
        m["goal"] = changes["goal"]
    if isinstance(changes.get("avoid"), list):
        m["avoid"] = list(dict.fromkeys(str(a).strip().lower()[:60] for a in changes["avoid"] if str(a).strip()))[:50]
    if isinstance(changes.get("injuries"), list):
        m["injuries"] = [i for i in BODY if i in changes["injuries"]]
    store.set_setting("coach_memory", m)
    return m


def _join(items: list[str]) -> str:
    return items[0] if len(items) == 1 else ", ".join(items[:-1]) + " and " + items[-1] if items else ""


HELP = ("I did not understand that. You can say things like \"plan my week, Monday Wednesday Friday, 40 minutes\", \"skip Tuesday\", \"I slept badly\", "
        "\"my shoulder hurts\", \"avoid deadlifts\", \"never train on Sundays\", \"swap bench press\", or \"note for squat: chest up\".")


def chat(client: Any, store: Any, message: str, *, reader: Any = None, today: date | None = None) -> dict[str, Any]:
    """Answers one message. `reader` turns text into operations; without one the built-in rules do."""
    coach = Coach(client, store, today)
    ops, lead, source = understand(message, coach.today), "", "rules"
    if reader and ops != [{"op": "urgent"}]:
        try:
            ops, lead = reader(message, coach)
            source = "claude"
        except Exception as exc:
            lead = f"(Claude was not available: {exc}. Using the built-in rules.)"
    try:
        said = coach.run(ops)
    except ValueError as exc:
        coach._save()
        said = " ".join([*coach.said, str(exc)])
    ready = history.readiness(store, history.unit_of(client), coach.today)
    return {"reply": " ".join(x for x in (lead, said) if x) or HELP, "ops": ops, "source": source, "plan": coach.plan, "memory": coach.mem,
            "readiness": ready, "unsaved": unsaved(coach.plan)}
