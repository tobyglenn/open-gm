"""Optional: Claude reads what you write to the coach.

This is off until you add your own Claude API key. Claude only turns your message into the operations listed in
coach.py. It never writes a workout itself, so the days, minutes, injuries and movements you ruled out still hold.
What is sent: your message, the last few chat messages, your coach settings, and the names and dates in your plan.
"""

from __future__ import annotations

import json
from datetime import date
from typing import Any

from coach import BODY, DAYS, GOALS

MODEL = "claude-opus-5-6"
OPS = ["plan", "skip", "move", "ease", "shorten", "set_days", "block_days", "unblock_days", "set_minutes", "set_goal", "avoid", "allow",
       "injury", "healed", "swap", "note", "recall", "progress", "urgent"]
SCHEMA = {
    "type": "object", "additionalProperties": False, "required": ["reply", "operations"],
    "properties": {
        "reply": {"type": "string"},
        "operations": {"type": "array", "items": {
            "type": "object", "additionalProperties": False, "required": ["op"],
            "properties": {"op": {"type": "string", "enum": OPS}, "date": {"type": "string"}, "to": {"type": "string"}, "text": {"type": "string"}, "note": {"type": "string"},
                           "days": {"type": "array", "items": {"type": "integer"}}, "count": {"type": "integer"}, "minutes": {"type": "integer"},
                           "goal": {"type": "string", "enum": list(GOALS)}, "next": {"type": "boolean"}}}},
    },
}
SYSTEM = f"""You read messages for the strength coach in a home gym app and turn them into operations. The app carries them out and tells the user what changed.

Dates are YYYY-MM-DD. Weekdays are numbers, 0 = {DAYS[0]} to 6 = {DAYS[6]}. Body parts are: {", ".join(BODY)}.
- plan: make a new week. Optional days, count (how many days), minutes, goal, next (true for next week).
- skip: cannot train on date. move: from date to another day. ease: slept badly, sore, tired or ill on date. shorten: only minutes available on date.
- set_days, block_days, unblock_days (days), set_minutes, set_goal: lasting preferences. Use set_days with count when they give only a number of days.
- avoid / allow (text): a movement to leave out, or bring back. Use the plain exercise name.
- injury / healed (text): one of the body parts above.
- swap (text): replace one planned exercise once. note (text, note): save a cue for an exercise.
- recall: what do you remember about me. progress: how am I doing.
- urgent: chest pain, fainting, trouble breathing, numbness, or anything that needs a doctor now. Use it alone.

In reply, answer questions the operations do not cover in at most three short sentences, using only the facts you are given. Leave it empty when the operations say it all,
because the app describes each change itself. Never claim a change that you did not include as an operation, and do not diagnose."""


def available() -> bool:
    try:
        import anthropic  # noqa: F401
        return True
    except ImportError:
        return False


def check(op: Any) -> dict[str, Any] | None:
    """Drops anything the coach could not carry out safely."""
    if not isinstance(op, dict) or op.get("op") not in OPS:
        return None
    out = {"op": op["op"]}
    for key in ("date", "to"):
        if op.get(key):
            try:
                out[key] = date.fromisoformat(op[key]).isoformat()
            except (TypeError, ValueError):
                return None
    if op.get("days"):
        out["days"] = sorted({d for d in op["days"] if isinstance(d, int) and 0 <= d <= 6})
    if op.get("count"):
        out["count"] = max(1, min(6, int(op["count"])))
    if op.get("minutes"):
        out["minutes"] = max(10, min(120, int(op["minutes"])))
    if op.get("goal") in GOALS:
        out["goal"] = op["goal"]
    out.update({k: str(op[k])[:500] for k in ("text", "note") if op.get(k)})
    if op.get("next"):
        out["next"] = True
    needs = {"move": "date to", "set_minutes": "minutes", "set_goal": "goal", "avoid": "text", "allow": "text", "injury": "text", "healed": "text", "swap": "text", "note": "text note",
             "block_days": "days", "unblock_days": "days"}
    if any(k not in out for k in needs.get(out["op"], "").split()) or (out["op"] in {"injury", "healed"} and out["text"] not in BODY):
        return None
    return out


def reader(api_key: str, recent: list[dict[str, Any]], *, base_url: str | None = None):
    """Returns the function coach.chat() calls with a message."""
    import anthropic
    api = anthropic.Anthropic(api_key=api_key, timeout=45.0, max_retries=1, **({"base_url": base_url} if base_url else {}))

    def read(message: str, coach: Any) -> tuple[list[dict[str, Any]], str]:
        plan = [{"date": s["date"], "focus": s["focus"], "minutes": s["minutes"], "status": s["status"], "exercises": [e["name"] for e in s["exercises"]]}
                for s in (coach.plan or {}).get("sessions", [])]
        facts = {"today": coach.today.isoformat(), "weekday": DAYS[coach.today.weekday()], "settings": coach.mem, "plan": plan,
                 "chat_before": [{"from": m["role"], "text": m["content"][:400]} for m in recent[-6:]], "message": message[:2000]}
        try:
            res = api.beta.messages.create(
                model=MODEL, max_tokens=8000, system=SYSTEM, messages=[{"role": "user", "content": json.dumps(facts)}],
                output_config={"effort": "low", "format": {"type": "json_schema", "schema": SCHEMA}},
                betas=["server-side-fallback-2026-07-01"], extra_body={"fallbacks": "default"})
        except anthropic.AuthenticationError:
            raise RuntimeError("the API key was refused") from None
        except anthropic.RateLimitError:
            raise RuntimeError("too many requests, try again in a minute") from None
        except anthropic.APIStatusError as exc:
            raise RuntimeError(f"error {exc.status_code}") from None
        except anthropic.APIConnectionError:
            raise RuntimeError("no connection") from None
        if res.stop_reason != "end_turn":
            raise RuntimeError(f"no usable answer ({res.stop_reason})")
        data = json.loads(next(b.text for b in reversed(res.content) if b.type == "text"))
        return [o for o in map(check, data["operations"]) if o], str(data["reply"]).strip()

    return read
