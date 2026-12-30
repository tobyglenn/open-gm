"""Domain features for Open GM Manager & Voice parity.

Covers:
- Canonical offline voice-command parser (reads contracts/voice-commands.json)
- RFC 5545 .ics calendar feed export
- CSV exports (history, workouts, nutrition)
- Garmin Connect TCX XML export
- Home Assistant sensor/state payload generator
- Auto Extra Weight calculator (barbell vs non-barbell min/max + target %)
- Dashboard / 7-day muscle map / PR / streak aggregation
- Offline natural-language nutrition estimator ("Describe it")
- AI Coach proposal wrapper (integrates adaptive_training.py)
- Direct Wi-Fi Helper HTTP client
"""

from __future__ import annotations

import csv
import io
import ipaddress
import lan_transport
import socket
import uuid
from urllib.parse import urlsplit
import json
import os
import re
from collections import defaultdict
from datetime import date, datetime, timedelta, timezone
from typing import Any
from xml.sax.saxutils import escape as xml_escape

import requests

CONTRACTS_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "contracts")
VOICE_CONTRACT_PATH = os.path.join(CONTRACTS_DIR, "voice-commands.json")

_NUMBER_WORDS = {
    "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
    "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
    "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
    "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
}


def words_to_digits(text: str) -> str:
    """Rewrites spoken numbers as digits ("one hundred thirty five" -> "135", "two point five" -> "2.5")."""
    tokens = text.split(" ")
    out: list[str] = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        a_hundred = tok == "a" and i + 1 < len(tokens) and tokens[i + 1] == "hundred"
        if tok not in _NUMBER_WORDS and not a_hundred:
            out.append(tok)
            i += 1
            continue
        total = 1 if a_hundred else _NUMBER_WORDS[tok]
        last = total
        i += 1
        if i < len(tokens) and tokens[i] == "hundred" and 1 <= total <= 9:
            total *= 100
            last = 100
            i += 1
            if i + 1 < len(tokens) and tokens[i] == "and" and tokens[i + 1] in _NUMBER_WORDS:
                i += 1
            if i < len(tokens) and _NUMBER_WORDS.get(tokens[i], 0) > 0:
                last = _NUMBER_WORDS[tokens[i]]
                total += last
                i += 1
        if 20 <= last <= 90 and i < len(tokens) and 1 <= _NUMBER_WORDS.get(tokens[i], 0) <= 9:
            total += _NUMBER_WORDS[tokens[i]]
            i += 1
        text_value = str(total)
        if i + 1 < len(tokens) and tokens[i] == "point" and _NUMBER_WORDS.get(tokens[i + 1], 10) <= 9:
            text_value += f".{_NUMBER_WORDS[tokens[i + 1]]}"
            i += 2
        out.append(text_value)
    return " ".join(out)


_UNIT_ALIASES = {
    "kg": "kg", "kgs": "kg", "kilo": "kg", "kilos": "kg", "kilogram": "kg", "kilograms": "kg",
    "lb": "lbs", "lbs": "lbs", "pound": "lbs", "pounds": "lbs",
}

_FOOD_ESTIMATES_PER_UNIT = {
    "egg": (70, 6.0, 0.5, 5.0),
    "eggs": (70, 6.0, 0.5, 5.0),
    "toast": (95, 3.0, 17.0, 1.5),
    "chicken": (165, 31.0, 0.0, 3.6),
    "rice": (205, 4.3, 45.0, 0.4),
    "banana": (105, 1.3, 27.0, 0.4),
    "apple": (95, 0.5, 25.0, 0.3),
    "oatmeal": (150, 5.0, 27.0, 3.0),
    "oats": (150, 5.0, 27.0, 3.0),
    "shake": (130, 25.0, 3.0, 2.0),
    "protein shake": (130, 25.0, 3.0, 2.0),
    "yogurt": (100, 17.0, 6.0, 0.7),
    "steak": (250, 26.0, 0.0, 16.0),
    "salmon": (208, 20.0, 0.0, 13.0),
    "avocado": (240, 3.0, 12.0, 22.0),
    "coffee": (5, 0.0, 0.0, 0.0),
    "almonds": (164, 6.0, 6.0, 14.0),
    "bread": (80, 3.0, 15.0, 1.0),
    "pasta": (220, 8.0, 43.0, 1.3),
}


def load_voice_contract(path: str = VOICE_CONTRACT_PATH) -> dict[str, Any]:
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


class VoiceCommandParser:
    """Offline deterministic parser matching contracts/voice-commands.json."""

    def __init__(self, contract: dict[str, Any] | None = None):
        self.contract = contract or load_voice_contract()
        self.band_colors = list(self.contract["pilates_bands"].keys())
        self.default_wake = self.contract["wake_word"]["default"].lower()
        self.default_band_kw = self.contract.get("default_band_keyword", "band").lower()
        self.max_actions = int(self.contract["chaining"]["max_actions"])
        self.separators = self.contract["chaining"]["separators"]
        self.soft_separator = self.contract["chaining"].get("soft_separator", " and ")

    def parse(
        self,
        utterance: str,
        *,
        mode: str = "free_lift",
        wake_word_enabled: bool = False,
        wake_word: str | None = None,
        band_keyword: str | None = None,
        custom_phrases: dict[str, str] | None = None,
        default_unit: str = "lbs",
        ring_mode: bool = False,
        predefined_guided: bool = True,
        guided_pilates: bool = True,
    ) -> dict[str, Any]:
        raw = (utterance or "").strip()
        text = self._normalize(raw)
        if not text:
            return {"matched": False, "reason": "empty", "wake_word_matched": False, "actions": [], "raw": raw}

        wake_target = (wake_word or self.default_wake).strip().lower()
        wake_matched = False
        wake_prefixes = [f"hey {wake_target}", wake_target]
        for alias in self.contract["wake_word"].get("aliases", []):
            if alias.lower() not in wake_prefixes:
                wake_prefixes.append(alias.lower())

        for prefix in sorted(wake_prefixes, key=len, reverse=True):
            if text == prefix:
                return {
                    "matched": False,
                    "reason": "wake_word_only",
                    "wake_word_matched": True,
                    "actions": [],
                    "raw": raw,
                }
            if text.startswith(prefix + " "):
                wake_matched = True
                text = text[len(prefix):].strip(" ,.")
                break

        if wake_word_enabled and not wake_matched:
            return {
                "matched": False,
                "reason": "missing_wake_word",
                "wake_word_matched": False,
                "actions": [],
                "raw": raw,
            }

        actions = []
        failed_segment = None
        custom_map = {self._normalize(k): v for k, v in (custom_phrases or {}).items()}
        active_band_kw = (band_keyword or self.default_band_kw).strip().lower()

        def parse_one(seg: str, custom: dict[str, str]) -> list[dict[str, Any]] | None:
            target = custom.get(seg)
            if target is not None:
                if target in self.contract["commands"]:
                    if not self._is_action_allowed(target, mode, ring_mode, predefined_guided, guided_pilates):
                        return None
                    return [{"action": target, "params": {}, "matched_phrase": seg, "custom": True}]
                # A custom phrase may also stand for a whole spoken command, amounts included.
                expanded = parse_all(self._normalize(target), {})
                return [{**a, "matched_phrase": seg, "custom": True} for a in expanded] if expanded else None
            parsed = self._parse_segment(
                seg,
                mode=mode,
                band_keyword=active_band_kw,
                default_unit=default_unit,
                ring_mode=ring_mode,
                predefined_guided=predefined_guided,
                guided_pilates=guided_pilates,
            )
            return [parsed] if parsed is not None else None

        def parse_all(whole: str, custom: dict[str, str]) -> list[dict[str, Any]] | None:
            nonlocal failed_segment
            found: list[dict[str, Any]] = []
            for seg in self._split_chained(whole):
                got = parse_one(seg, custom)
                if got is None and self.soft_separator in seg:
                    halves = [parse_one(h.strip(), custom) for h in seg.split(self.soft_separator)]
                    if all(h is not None for h in halves):
                        got = [a for h in halves for a in h]  # type: ignore[union-attr]
                if got is None:
                    failed_segment = seg
                    return None
                found.extend(got)
            return found

        parsed_actions = parse_all(text, custom_map)
        reason = "unrecognized_command"
        if parsed_actions and len(parsed_actions) > self.max_actions:
            reason = "too_many_actions"
        elif parsed_actions:
            # Never run half of a chain: "change 5 to <garbled> then turn on" must not turn on.
            actions = parsed_actions

        return {
            "matched": len(actions) > 0,
            "reason": None if actions else reason,
            "failed_segment": None if actions else failed_segment,
            "wake_word_matched": wake_matched,
            "mode": mode,
            "actions": actions,
            "raw": raw,
        }

    @staticmethod
    def _normalize(text: str) -> str:
        text = text.lower().strip()
        text = text.replace("\u2019", "'")
        text = re.sub(r"(?<=\d)\.(?=\d)", "\x00", text)  # keep decimal points
        text = re.sub(r"[.!?;:,]+", " ", text).replace("\x00", ".")
        text = re.sub(r"(?<=[a-z])-(?=[a-z])", " ", text)  # "twenty-five"
        text = re.sub(r"\s+", " ", text).strip()
        return words_to_digits(text)

    def _split_chained(self, text: str) -> list[str]:
        parts = [text]
        for sep in self.separators:
            next_parts = []
            for p in parts:
                if sep in p:
                    next_parts.extend([chunk.strip(" ,") for chunk in p.split(sep) if chunk.strip(" ,")])
                else:
                    next_parts.append(p)
            parts = next_parts
        return parts

    @staticmethod
    def _parse_number(token: str) -> float | None:
        try:
            return float(token)
        except ValueError:
            return None

    @staticmethod
    def _parse_unit(token: str | None, default_unit: str) -> str:
        if not token:
            return default_unit
        return _UNIT_ALIASES.get(token.strip().lower(), default_unit)

    def _is_action_allowed(
        self, action: str, mode: str, ring_mode: bool, predefined_guided: bool, guided_pilates: bool
    ) -> bool:
        spec = self.contract["commands"].get(action)
        if not spec:
            return False
        if mode not in spec.get("modes", []):
            return False
        if spec.get("requires_ring_mode") and not ring_mode:
            return False
        if action == "continue_training" and not predefined_guided:
            return False
        if action == "more_time_15s" and mode == "pilates" and not guided_pilates:
            return False
        return True

    def _band_list(self, text: str, band_keyword: str) -> list[str] | None:
        """"2 pink bands and a blue band" -> pink, pink, blue. None when it holds anything that is not a band."""
        out, count = [], 0
        for t in text.split():
            if t in self.band_colors:
                out += [t] * (count or 1)
                count = 0
            elif t.isdigit() and 1 <= int(t) <= 6:
                count = int(t)
            elif t in {"both", "double"}:
                count = 2
            elif t not in {"and", "a", "an", "the", "to", "another", "more", "band", "bands", band_keyword, f"{band_keyword}s"}:
                return None
        return out if out and not count else None

    def _parse_segment(self, seg: str, **how: Any) -> dict[str, Any] | None:
        """The exact wording first, then everyday ways of saying the same thing (the contract's "natural" rules)."""
        exact = self._parse_exact(seg, **how)
        if exact:
            return exact
        natural = self.contract.get("natural") or {}
        plain = seg.strip(" ,")
        for pattern in natural.get("strip", []):
            plain = re.sub(pattern, "", plain).strip()
        if plain != seg and (exact := self._parse_exact(plain, **how)):
            return {**exact, "matched_phrase": seg}
        for rule in natural.get("rules", []):
            if "modes" in rule and how["mode"] not in rule["modes"]:
                continue
            m = re.fullmatch(rule["say"], plain)
            if not m:
                continue
            means = re.sub(r"\$(\d)", lambda g: m.group(int(g.group(1))) or "", rule["means"])
            found = self._parse_exact(self._normalize(means), **how)
            if found:
                return {**found, "matched_phrase": seg}
        return None

    def _parse_exact(
        self,
        seg: str,
        *,
        mode: str,
        band_keyword: str,
        default_unit: str,
        ring_mode: bool,
        predefined_guided: bool,
        guided_pilates: bool,
    ) -> dict[str, Any] | None:
        seg = seg.strip(" ,")
        if not seg:
            return None

        # 2. Parameterized numeric commands: weight & levels
        m = re.fullmatch(
            r"(?:change|from)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?\s+to\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?",
            seg,
        )
        if m and self._is_action_allowed("change_weight", mode, ring_mode, predefined_guided, guided_pilates):
            v1 = self._parse_number(m.group(1))
            v2 = self._parse_number(m.group(3))
            if v1 is not None and v2 is not None:
                unit = self._parse_unit(m.group(4) or m.group(2), default_unit)
                return {
                    "action": "change_weight",
                    "params": {"from_weight": v1, "to_weight": v2, "unit": unit},
                    "matched_phrase": seg,
                }

        m = re.fullmatch(
            r"(?:set extra(?: weight)?(?: to)?|extra weight)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?",
            seg,
        )
        if m and self._is_action_allowed("set_extra_weight", mode, ring_mode, predefined_guided, guided_pilates):
            val = self._parse_number(m.group(1))
            if val is not None:
                return {
                    "action": "set_extra_weight",
                    "params": {"weight": val, "unit": self._parse_unit(m.group(2), default_unit)},
                    "matched_phrase": seg,
                }

        m = re.fullmatch(
            r"(?:set(?: the)?(?: weight)?(?: to)?|weight)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?",
            seg,
        )
        if m and self._is_action_allowed("set_weight", mode, ring_mode, predefined_guided, guided_pilates):
            val = self._parse_number(m.group(1))
            if val is not None:
                return {
                    "action": "set_weight",
                    "params": {"weight": val, "unit": self._parse_unit(m.group(2), default_unit)},
                    "matched_phrase": seg,
                }

        m = re.fullmatch(
            r"(?:add|increase by|up|plus)\s+(\d+(?:\.\d+)?)\s*(levels?)",
            seg,
        )
        if m and self._is_action_allowed("add_levels", mode, ring_mode, predefined_guided, guided_pilates):
            val = self._parse_number(m.group(1))
            if val is not None:
                return {"action": "add_levels", "params": {"delta": int(round(val))}, "matched_phrase": seg}

        m = re.fullmatch(
            r"(?:remove|decrease by|down|minus)\s+(\d+(?:\.\d+)?)\s*(levels?)",
            seg,
        )
        if m and self._is_action_allowed("remove_levels", mode, ring_mode, predefined_guided, guided_pilates):
            val = self._parse_number(m.group(1))
            if val is not None:
                return {"action": "remove_levels", "params": {"delta": int(round(val))}, "matched_phrase": seg}

        m = re.fullmatch(
            r"(?:add|increase by|up|plus)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?",
            seg,
        )
        if m and self._is_action_allowed("add_weight", mode, ring_mode, predefined_guided, guided_pilates):
            val = self._parse_number(m.group(1))
            if val is not None:
                return {
                    "action": "add_weight",
                    "params": {"delta": val, "unit": self._parse_unit(m.group(2), default_unit)},
                    "matched_phrase": seg,
                }

        m = re.fullmatch(
            r"(?:remove|decrease by|drop|down|minus)\s+(\d+(?:\.\d+)?)\s*(kg|kgs|kilo|kilos|kilograms?|lb|lbs|pounds?)?",
            seg,
        )
        if m and self._is_action_allowed("remove_weight", mode, ring_mode, predefined_guided, guided_pilates):
            val = self._parse_number(m.group(1))
            if val is not None:
                return {
                    "action": "remove_weight",
                    "params": {"delta": val, "unit": self._parse_unit(m.group(2), default_unit)},
                    "matched_phrase": seg,
                }

        # 3. Pilates bands (supports duplicates + custom keyword)
        if mode == "pilates":
            if seg in {"remove all bands", "clear bands", "all bands off", f"remove all {band_keyword}s"}:
                return {"action": "remove_all_bands", "params": {}, "matched_phrase": seg}
            bm = re.fullmatch(r"(add|remove|set)\s+(?:bands?\s+)?(.+)", seg)
            if bm:
                verb = bm.group(1)
                rest = bm.group(2).strip()
                tokens = self._band_list(rest, band_keyword)
                if tokens:
                    action = {"add": "add_band", "remove": "remove_band", "set": "set_bands"}[verb]
                    max_kg = sum(self.contract["pilates_bands"][c]["max_kg"] for c in tokens)
                    return {
                        "action": action,
                        "params": {"bands": tokens, "max_kg": round(max_kg, 1)},
                        "matched_phrase": seg,
                    }

        # 4. Resistance mode commands
        for mode_key, spec in self.contract["resistance_modes"].items():
            for alias in map(self._normalize, spec["aliases"]):
                if seg in {f"set {alias}", f"set {alias} mode", f"{alias} mode"}:
                    if self._is_action_allowed("set_mode", mode, ring_mode, predefined_guided, guided_pilates):
                        return {
                            "action": "set_mode",
                            "params": {"mode": mode_key, "api_value": spec["api_value"]},
                            "matched_phrase": seg,
                        }

        # 5. Assistance mode commands
        for level_key, spec in self.contract["assistance_modes"].items():
            for alias in map(self._normalize, spec["aliases"]):
                if seg in {f"set {alias}", alias}:
                    if self._is_action_allowed("set_assistance", mode, ring_mode, predefined_guided, guided_pilates):
                        return {
                            "action": "set_assistance",
                            "params": {"level": level_key, "level_value": spec["level"]},
                            "matched_phrase": seg,
                        }

        # 6. Exact phrases (longest phrase checked first so "cancel turn off" beats "turn off")
        phrase_pairs = []
        for action, spec in self.contract["commands"].items():
            for phrase in spec.get("phrases", []):
                phrase_pairs.append((self._normalize(phrase), action))
        phrase_pairs.sort(key=lambda item: len(item[0]), reverse=True)
        for phrase, action in phrase_pairs:
            if seg == phrase and self._is_action_allowed(
                action, mode, ring_mode, predefined_guided, guided_pilates
            ):
                return {"action": action, "params": {}, "matched_phrase": phrase}

        return None


def compute_auto_extra_weight(
    main_weight: float,
    implement: str,
    config: dict[str, Any],
) -> dict[str, Any]:
    """Calculates Eccentric/Chain extra lowering-phase weight after a main change."""
    if not config.get("enabled", False):
        return {"enabled": False, "extra_weight": 0.0}
    target_pct = max(0.0, min(100.0, float(config.get("target_pct", 50.0))))
    is_barbell = str(implement).lower() == "barbell"
    prefix = "barbell" if is_barbell else "non_barbell"
    w_min = float(config.get(f"{prefix}_min", 2.0))
    w_max = float(config.get(f"{prefix}_max", 20.0))
    if w_max < w_min:
        w_max = w_min
    raw = main_weight * (target_pct / 100.0)
    clamped = max(w_min, min(w_max, raw))
    # Snap to nearest 0.5
    snapped = round(clamped * 2) / 2
    return {
        "enabled": True,
        "implement": "barbell" if is_barbell else "non_barbell",
        "target_pct": target_pct,
        "raw_extra_weight": round(raw, 2),
        "extra_weight": snapped,
        "unit": config.get("unit", "lbs"),
    }


def _ics_escape(value: str) -> str:
    return (
        str(value or "")
        .replace("\\", "\\\\")
        .replace(";", "\\;")
        .replace(",", "\\,")
        .replace("\r\n", "\\n")
        .replace("\n", "\\n")
    )


def build_calendar_ics(events: list[dict[str, Any]], calendar_name: str = "Open GM Workouts") -> str:
    """RFC 5545 iCalendar (.ics) generator for scheduled/completed workouts."""
    dtstamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    lines = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//OpenGM//WorkoutManager//EN",
        "CALSCALE:GREGORIAN",
        f"X-WR-CALNAME:{_ics_escape(calendar_name)}",
    ]
    for idx, ev in enumerate(events):
        date_str = str(ev.get("date") or "")[:10].replace("-", "")
        if len(date_str) != 8 or not date_str.isdigit():
            continue
        start_d = datetime.strptime(date_str, "%Y%m%d").date()
        end_d = start_d + timedelta(days=1)
        uid = ev.get("uid") or f"opengm-{date_str}-{idx}@localhost"
        summary = ev.get("title") or ev.get("name") or "Workout"
        desc = ev.get("description") or ""
        lines.extend(
            [
                "BEGIN:VEVENT",
                f"UID:{_ics_escape(uid)}",
                f"DTSTAMP:{dtstamp}",
                f"DTSTART;VALUE=DATE:{start_d.strftime('%Y%m%d')}",
                f"DTEND;VALUE=DATE:{end_d.strftime('%Y%m%d')}",
                f"SUMMARY:{_ics_escape(summary)}",
                f"DESCRIPTION:{_ics_escape(desc)}",
                "END:VEVENT",
            ]
        )
    lines.append("END:VCALENDAR")
    return "\r\n".join(lines) + "\r\n"


def build_csv(rows: list[dict[str, Any]], fieldnames: list[str]) -> str:
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=fieldnames, extrasaction="ignore")
    writer.writeheader()
    for row in rows:
        writer.writerow(row)
    return buf.getvalue()


def build_garmin_tcx(sessions: list[dict[str, Any]]) -> str:
    """Exports completed workouts as Garmin Connect-compatible TCX XML."""
    parts = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">',
        "  <Activities>",
    ]
    for sess in sessions:
        start_iso = str(sess.get("start_time") or f"{sess.get('date', date.today().isoformat())}T12:00:00Z")
        if len(start_iso) == 10:
            start_iso += "T12:00:00Z"
        duration_sec = int(float(sess.get("duration_sec") or float(sess.get("duration_min") or 0) * 60))
        calories = int(round(float(sess.get("calories") or 0)))
        distance_m = float(sess.get("distance_m") or 0)
        sport = "Running" if "run" in str(sess.get("activity_type", "")).lower() else "Other"
        notes = xml_escape(str(sess.get("title") or sess.get("name") or "Speediance Workout"))
        parts.extend(
            [
                f'    <Activity Sport="{sport}">',
                f"      <Id>{xml_escape(start_iso)}</Id>",
                f'      <Lap StartTime="{xml_escape(start_iso)}">',
                f"        <TotalTimeSeconds>{duration_sec}</TotalTimeSeconds>",
                f"        <DistanceMeters>{distance_m:.1f}</DistanceMeters>",
                f"        <Calories>{calories}</Calories>",
                "        <Intensity>Active</Intensity>",
                "        <TriggerMethod>Manual</TriggerMethod>",
                "      </Lap>",
                f"      <Notes>{notes}</Notes>",
                "    </Activity>",
            ]
        )
    parts.extend(["  </Activities>", "</TrainingCenterDatabase>"])
    return "\n".join(parts) + "\n"


def compute_dashboard_stats(
    activities: list[dict[str, Any]],
    *,
    today: date | None = None,
    window_days: int = 7,
) -> dict[str, Any]:
    ref_day = today or date.today()
    cutoff = ref_day - timedelta(days=window_days - 1)
    today_iso = ref_day.isoformat()

    today_items = []
    week_volume = 0.0
    week_duration = 0.0
    week_calories = 0.0
    week_sessions = 0
    muscle_sets: dict[str, int] = defaultdict(int)
    prs: dict[str, float] = {}
    active_days: set[str] = set()

    for act in activities:
        d_str = str(act.get("activity_date") or act.get("date") or "")[:10]
        if not d_str:
            continue
        active_days.add(d_str)
        if d_str == today_iso:
            today_items.append(act)
        try:
            d_obj = date.fromisoformat(d_str)
        except ValueError:
            continue
        if cutoff <= d_obj <= ref_day:
            week_sessions += 1
            week_volume += float(act.get("volume") or 0)
            week_duration += float(act.get("duration_min") or 0)
            week_calories += float(act.get("calories") or 0)
            payload = act.get("payload") or {}
            for muscle, sets in (payload.get("muscle_sets") or {}).items():
                muscle_sets[str(muscle).lower()] += int(sets)
            for ex_name, weight in (payload.get("top_weights") or {}).items():
                w = float(weight)
                if w > prs.get(ex_name, -1.0):
                    prs[ex_name] = w

    # Consecutive-day streak ending today (or yesterday)
    streak = 0
    cursor = ref_day if ref_day.isoformat() in active_days else ref_day - timedelta(days=1)
    while cursor.isoformat() in active_days:
        streak += 1
        cursor -= timedelta(days=1)

    return {
        "date": today_iso,
        "window_days": window_days,
        "today": {
            "sessions": len(today_items),
            "volume": round(sum(float(i.get("volume") or 0) for i in today_items), 1),
            "duration_min": round(sum(float(i.get("duration_min") or 0) for i in today_items), 1),
            "calories": round(sum(float(i.get("calories") or 0) for i in today_items), 1),
        },
        "stats": {
            "sessions_this_week": week_sessions,
            "volume_this_week": round(week_volume, 1),
            "duration_min_this_week": round(week_duration, 1),
            "calories_this_week": round(week_calories, 1),
            "streak_days": streak,
            "sets_per_muscle": dict(sorted(muscle_sets.items())),
            "prs": dict(sorted(prs.items())),
        },
    }


def build_home_assistant_payload(
    dashboard: dict[str, Any],
    helper_state: dict[str, Any] | None = None,
    health_metrics: dict[str, Any] | None = None,
) -> dict[str, Any]:
    stats = dashboard.get("stats", {})
    today_s = dashboard.get("today", {})
    sensors = {
        "sensor.opengm_streak_days": stats.get("streak_days", 0),
        "sensor.opengm_weekly_sessions": stats.get("sessions_this_week", 0),
        "sensor.opengm_weekly_volume": stats.get("volume_this_week", 0),
        "sensor.opengm_today_volume": today_s.get("volume", 0),
        "sensor.opengm_today_calories": today_s.get("calories", 0),
        "sensor.opengm_machine_mode": (helper_state or {}).get("mode") or "offline",
        "sensor.opengm_machine_weight": (helper_state or {}).get("weight_value") or 0,
    }
    for k, v in (health_metrics or {}).items():
        sensors[f"sensor.opengm_{k}"] = v.get("value") if isinstance(v, dict) else v
    return {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "sensors": sensors,
    }


def describe_nutrition(text: str) -> dict[str, Any]:
    """Offline natural-language meal estimator (editable before saving)."""
    clean = (text or "").lower().strip()
    if not clean:
        return {"description": "", "calories": 0, "protein_g": 0, "carbs_g": 0, "fat_g": 0, "items": []}

    matched_items = []
    tot_cal = tot_p = tot_c = tot_f = 0.0
    consumed_spans: list[tuple[int, int]] = []

    for food in sorted(_FOOD_ESTIMATES_PER_UNIT.keys(), key=len, reverse=True):
        pattern = rf"(?:(\d+(?:\.\d+)?|a|an|two|three|four|five)\s+)?\b{re.escape(food)}\b"
        for m in re.finditer(pattern, clean):
            span = m.span()
            if any(not (span[1] <= s[0] or span[0] >= s[1]) for s in consumed_spans):
                continue
            consumed_spans.append(span)
            qty_raw = m.group(1)
            if qty_raw in (None, "a", "an"):
                qty = 1.0
            elif qty_raw in _NUMBER_WORDS:
                qty = float(_NUMBER_WORDS[qty_raw])
            else:
                qty = float(qty_raw)
            cal, p, c, f = _FOOD_ESTIMATES_PER_UNIT[food]
            item = {
                "food": food,
                "qty": qty,
                "calories": round(cal * qty, 1),
                "protein_g": round(p * qty, 1),
                "carbs_g": round(c * qty, 1),
                "fat_g": round(f * qty, 1),
            }
            matched_items.append(item)
            tot_cal += item["calories"]
            tot_p += item["protein_g"]
            tot_c += item["carbs_g"]
            tot_f += item["fat_g"]

    return {
        "description": text.strip(),
        "calories": round(tot_cal, 1),
        "protein_g": round(tot_p, 1),
        "carbs_g": round(tot_c, 1),
        "fat_g": round(tot_f, 1),
        "items": matched_items,
        "confidence": "estimated_offline" if matched_items else "unknown_needs_manual_edit",
    }


_HELPER_NETWORKS = tuple(ipaddress.ip_network(net) for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8"))


class HelperClient:
    """Direct local Wi-Fi, optionally with authenticated TLS and no downgrade."""

    @staticmethod
    def endpoint(host: Any, port: Any) -> tuple[str, int]:
        if not isinstance(host, str) or not str(port).isascii() or not str(port).isdigit() or not 1 <= int(port) <= 65535:
            raise ValueError("Use a local address and a port from 1 to 65535.")
        name = host.strip().lower()
        if name == "localhost":
            name = "127.0.0.1"
        if re.fullmatch(r"[a-z0-9][a-z0-9-]{0,62}\.local", name):
            return name, int(port)
        try:
            address = ipaddress.IPv4Address(name)
            if any(address in net for net in _HELPER_NETWORKS):
                return str(address), int(port)
        except ValueError:
            pass
        raise ValueError("Enter the Gym Monster’s local network IP address or .local name without a URL or path.")

    @classmethod
    def from_config(cls, cfg: dict[str, Any]) -> "HelperClient":
        # Never send an environment credential to a different saved destination.
        if cfg.get("host"):
            host, port = cls.endpoint(cfg["host"], cfg.get("port", 8765))
            token = cfg.get("token", "")
        else:
            host, port = cls.endpoint(os.environ.get("GM_HELPER_HOST", "127.0.0.1"), os.environ.get("GM_HELPER_PORT", 8765))
            token = os.environ.get("GM_HELPER_TOKEN", "")
        if not token:
            raise ValueError("Enter the pairing code shown by the helper on the Gym Monster.")
        return cls(f"http://{host}:{port}", token, encrypted=cfg.get("encrypted", False))

    def __init__(self, base_url: str, token: str = "", timeout_sec: float = 5.0, *, encrypted: bool = False):
        if type(encrypted) is not bool:
            raise ValueError("Choose original or encrypted Wi-Fi.")
        self.encrypted = encrypted
        target = urlsplit(base_url)
        if (target.scheme != "http" or target.username is not None or target.password is not None or
                target.path not in ("", "/") or target.query or target.fragment):
            raise ValueError("Use the direct HTTP address of the Gym Monster helper.")
        host, port = self.endpoint(target.hostname, target.port if target.port is not None else 8765)
        if host.endswith(".local"):
            # Pin a checked address for this operation rather than resolving it again during a write.
            host, port = self.endpoint(socket.gethostbyname(host), port)
        self.base_url = f"http://{host}:{port}"
        self.token = token or ""
        self.timeout_sec = timeout_sec

    def _request(self, method: str, path: str, data: Any = None) -> dict[str, Any]:
        if not self.token:
            raise ValueError("Enter the pairing code shown on the Gym Monster.")
        target = urlsplit(self.base_url)
        with requests.Session() as session:
            session.trust_env = False
            try:
                if not self.encrypted:
                    headers = {} if path == "/health" else {"X-GM-Token": self.token}
                    resp = session.request(method, self.base_url + path, headers=headers, json=data,
                                           timeout=self.timeout_sec, allow_redirects=False)
                    if 300 <= resp.status_code < 400:
                        raise RuntimeError("The helper address changed. Check the address and pairing code.")
                    if resp.status_code == 401:
                        raise RuntimeError("Check the pairing code on the Gym Monster.")
                    if resp.status_code == 404:
                        raise RuntimeError("Check whether the helper requires encrypted Wi-Fi.")
                    if not 200 <= resp.status_code < 300:
                        raise RuntimeError(self._detail(resp) or f"The helper declined the request ({resp.status_code}).")
                    result = resp.json()
                    if not isinstance(result, dict):
                        raise RuntimeError("Invalid helper response.")
                    return result
                # In encrypted mode only public signed metadata goes over HTTP.
                resp = session.request("GET", self.base_url + lan_transport.BOOTSTRAP, timeout=self.timeout_sec,
                                       allow_redirects=False, stream=True)
                try:
                    if 300 <= resp.status_code < 400:
                        raise RuntimeError("The helper address changed. Check the address and pairing code.")
                    if resp.status_code != 200:
                        raise RuntimeError("Update Open GM Helper on the Gym Monster to use a secure connection.")
                    record = json.loads(resp.raw.read(4097))
                finally:
                    resp.close()
            except (ValueError, OSError, requests.RequestException) as exc:
                raise RuntimeError("Check that the current Open GM Helper is running on the same Wi-Fi.") from exc
        pin, port = lan_transport.verify_helper(record, target.port, self.token)
        status, reply = lan_transport.request_helper(target.hostname, port, self.token, pin, method, path, data, self.timeout_sec)
        if not 200 <= status < 300:
            raise RuntimeError(reply.get("detail") or f"The helper declined the request ({status}).")
        return reply

    @staticmethod
    def _detail(resp: Any) -> str:
        try:
            detail = resp.json().get("detail")
        except (ValueError, AttributeError):
            return ""
        return detail[:300] if isinstance(detail, str) else ""

    def health(self) -> dict[str, Any]:
        return self._request("GET", "/health")

    def set_debugging(self, enabled: bool) -> dict[str, Any]:
        """Opens Android's Wireless debugging for a moment, or closes it again. Android still admits only paired computers."""
        if type(enabled) is not bool:
            raise ValueError("Send enabled as true or false.")
        return self._request("POST", "/debugging", {"enabled": enabled})

    def start_touch(self) -> dict[str, Any]:
        """The helper connects to itself for this, which can take a minute."""
        self.timeout_sec = max(self.timeout_sec, 90.0)
        return self._request("POST", "/touch/start", {})

    def scan(self, method: str = "GET", only_current: bool = True) -> dict[str, Any]:
        if method not in {"GET", "POST", "DELETE"} or type(only_current) is not bool:
            raise ValueError("Choose which languages to scan.")
        return self._request(method, "/scan", {"only_current": only_current} if method == "POST" else None)

    def get_state(self) -> dict[str, Any]:
        return self._request("GET", "/state")

    def send_command(self, action: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        if not isinstance(action, str) or not action or (params is not None and not isinstance(params, dict)):
            raise ValueError("A command needs a name and an object of parameters.")
        return self._request("POST", "/command", {"type": "command", "command_id": uuid.uuid4().hex, "action": action, "params": params or {}})

    def send_tap(self, nx: float, ny: float) -> dict[str, Any]:
        if not all(type(v) in (int, float) and 0 <= v <= 1 for v in (nx, ny)):
            raise ValueError("Choose a point inside the mirrored screen.")
        return self._request("POST", "/command", {"type": "tap", "command_id": uuid.uuid4().hex, "nx": nx, "ny": ny})

    def sync_notes(self, notes_map: dict[str, str], names: dict[str, str] | None = None, replace: bool = False) -> dict[str, Any]:
        return self._request("PUT", "/notes", {"notes": notes_map, "names": names or {}, "replace": replace})

    def set_exercise_context(self, exercises: dict[str, Any]) -> dict[str, Any]:
        return self._request("PUT", "/exercise-context", {"exercises": exercises})

    def get_overlays(self) -> dict[str, Any]:
        return self._request("GET", "/overlays")

    def set_overlays(self, overlays: dict[str, Any]) -> dict[str, Any]:
        return self._request("PUT", "/overlays", overlays)

    def set_auto_skip_rest(self, enabled: bool) -> dict[str, Any]:
        if type(enabled) is not bool:
            raise ValueError("Choose on or off.")
        return self._request("PUT", "/auto-skip-rest", {"enabled": enabled})

    def set_auto_extra_weight(self, config: dict[str, Any]) -> dict[str, Any]:
        return self._request("PUT", "/auto-extra-weight", config)
