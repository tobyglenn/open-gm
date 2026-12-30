#!/usr/bin/env python3
"""MCP (Model Context Protocol) server for Open Manager.

It lets an AI assistant read your workouts, history and calendar, and save notes and workouts. There are two ways in:

- On this computer: run `python mcp_server.py` as a stdio server.
- Over the network: the app answers at /mcp with a token created in the hub (see register_http below).
"""

from __future__ import annotations

import json
import os
import sys
from datetime import date
from typing import Any

import coach
import history
import services
import workout_builder
from gm_features import (
    HelperClient,
    VoiceCommandParser,
    build_calendar_ics,
    build_home_assistant_payload,
    describe_nutrition,
)
from gm_store import GMStore

SERVER_INFO = {"name": "open-gm-manager", "version": "1.1.0"}
PROTOCOL_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"]
PROTOCOL_VERSION = "2024-11-05"

_SETS = {"type": "array", "minItems": 1, "items": {"type": "object", "required": ["reps"], "properties": {
    "reps": {"type": "integer", "description": "Repetitions or seconds according to unit"},
    "weight": {"type": "number", "description": "Custom load in the account unit, or an RM target when using a preset"},
    "unit": {"type": "string", "enum": ["reps", "sec"]},
    "mode": {"type": "integer", "enum": [1, 2, 3], "description": "1 Standard, 2 Chains, 3 Eccentric"},
    "rest": {"type": "integer", "description": "Seconds"}}}}

_EXERCISES = {"type": "array", "minItems": 1, "maxItems": 50, "items": {
    "type": "object", "required": ["exercise_id", "sets"], "properties": {
        "exercise_id": {"type": "string"}, "name": {"type": "string"}, "variant_id": {"type": ["integer", "string", "null"]},
        "preset_id": {"type": "integer", "description": "-1 for Custom weights (default), otherwise a rep maximum preset"},
        "both_sides_listed": {"type": "boolean", "description": "True for paired left and right sets. Otherwise one-sided sets are doubled automatically."},
        "sets": _SETS}}}


def _tool(name: str, description: str, required: list[str] | None = None, /, **props: Any) -> dict[str, Any]:
    schema: dict[str, Any] = {"type": "object", "properties": {k: v if isinstance(v, dict) else {"type": v} for k, v in props.items()}}
    if required:
        schema["required"] = required
    return {"name": name, "description": description, "inputSchema": schema}


# Tools that change something. A read-only token does not see them.
WRITES = {"save_workout_to_archive", "set_exercise_note", "log_manual_activity", "log_nutrition", "send_helper_command", "sync_notes_to_gym_monster",
          "create_workout", "schedule_workout", "talk_to_coach", "save_coach_plan", "sync_history"}

TOOLS = [
    {
        "name": "list_archived_workouts",
        "description": "List workouts stored in the local unlimited archive (beyond Speediance's 50-workout cap).",
        "inputSchema": {
            "type": "object",
            "properties": {"query": {"type": "string"}},
        },
    },
    {
        "name": "save_workout_to_archive",
        "description": "Create or update a workout (including supersets/compound/giant sets & coach voice) in the archive.",
        "inputSchema": {
            "type": "object",
            "required": ["name", "exercises"],
            "properties": {
                "name": {"type": "string"},
                "exercises": {"type": "array", "items": {"type": "object"}},
                "set_groups": {"type": "array", "items": {"type": "object"}},
                "coach_voice": {"type": "string"},
            },
        },
    },
    {
        "name": "set_exercise_note",
        "description": "Save a private exercise note (max 500 chars) shown on the Gym Monster screen via Helper APK.",
        "inputSchema": {
            "type": "object",
            "required": ["exercise_id", "note"],
            "properties": {
                "exercise_id": {"type": "string"},
                "exercise_name": {"type": "string"},
                "note": {"type": "string", "maxLength": 500},
            },
        },
    },
    {
        "name": "get_exercise_note",
        "description": "Fetch the saved note and favorite/hidden state for an exercise.",
        "inputSchema": {
            "type": "object",
            "required": ["exercise_id"],
            "properties": {"exercise_id": {"type": "string"}},
        },
    },
    {
        "name": "list_favorites",
        "description": "List favorite exercises.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "log_manual_activity",
        "description": "Log a manual cardio/BJJ/strength activity for dashboard stats, streak, and calendar exports.",
        "inputSchema": {
            "type": "object",
            "required": ["title", "activity_type"],
            "properties": {
                "title": {"type": "string"},
                "activity_type": {"type": "string"},
                "activity_date": {"type": "string"},
                "duration_min": {"type": "number"},
                "calories": {"type": "number"},
                "volume": {"type": "number"},
            },
        },
    },
    {
        "name": "log_nutrition",
        "description": "Estimate macros from a natural-language meal description and optionally save it.",
        "inputSchema": {
            "type": "object",
            "required": ["description"],
            "properties": {
                "description": {"type": "string"},
                "meal": {"type": "string"},
                "save": {"type": "boolean"},
            },
        },
    },
    {
        "name": "get_dashboard_stats",
        "description": "Return Today & 7-day Stats (volume, PRs, streak, sets per muscle, Wellness+ metrics).",
        "inputSchema": {
            "type": "object",
            "properties": {"window_days": {"type": "integer", "default": 7}},
        },
    },
    _tool("get_account", "Whether Speediance is connected, and whether weights are in kg or lbs."),
    _tool("search_exercises", "Search the Speediance exercise library. Returns the exercise_id that other tools need.", query="string", muscle="string", favorites_only="boolean", limit="integer"),
    _tool("list_workouts", "List the workouts saved in the Speediance account, with the code that other tools need."),
    _tool("get_workout", "One saved workout in order. For presets other than -1 the set weight is an RM target. Use preview_workout_deload to scale recorded loads.", ["code"], code="string"),
    _tool("preview_workout_deload", "Preview a Custom copy using a percentage of each set's median recorded resistance as the base load, rounded down. Use a code from list_workouts and the id of a matching complete session from get_training_history. Does not save or control the machine.",
          ["code", "training_id", "percent"], code="string", training_id="string", percent={"type": "integer", "minimum": 1, "maximum": 100},
          mode={"type": "integer", "enum": [1, 2, 3], "description": "Override all sets with 1 Standard, 2 Chains or 3 Eccentric. Otherwise retain saved modes. Extra resistance is set on the machine."},
          whole_units={"type": "boolean", "description": "Round down to whole units even when the manager supports half steps. Does not convert units."}),
    _tool("create_workout", "Save a separate Speediance workout. For a deload, pass the preview exercises unchanged with the requested new name. Keep repeated exercises in order.",
          ["name", "exercises"], name="string", exercises=_EXERCISES),
    _tool("get_calendar", "Planned and finished training for a month (YYYY-MM), day by day.", month="string"),
    _tool("schedule_workout", "Schedule a workout, move it from from_date, or remove it with scheduled=false.", ["code", "date"], code="string", date={"type": "string", "description": "YYYY-MM-DD"}, scheduled="boolean", from_date="string"),
    _tool("sync_history", "Copy newly finished sessions from Speediance. Call again while remaining is above 0."),
    _tool("get_training_history", "Finished sessions and other activities between two dates, newest first.", start="string", end="string"),
    _tool("get_session", "One finished session, set by set.", ["training_id"], training_id="string"),
    _tool("get_exercise_progress", "Every session of one exercise with top weight, estimated one-rep max and sets.", ["exercise_id"], exercise_id="string"),
    _tool("get_progress", "Weekly totals, personal records and sets per muscle.", weeks="integer"),
    _tool("get_readiness", "Today's readiness score, body metrics and cardio."),
    _tool("get_coach_plan", "The coach's plan for the week and what it remembers about the user."),
    _tool("talk_to_coach", "Tell the coach what changed (skipped a day, slept badly, an injury, a movement to avoid) or ask it to plan a week. Changes a draft plan only.", ["message"], message="string"),
    _tool("save_coach_plan", "Save the coach's draft plan to Speediance as workouts on the calendar. Ask the user first."),
    {
        "name": "get_calendar_ics",
        "description": "Export scheduled/completed activities as an RFC 5545 .ics calendar feed.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "export_home_assistant",
        "description": "Export sensor states formatted for Home Assistant dashboards.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "parse_voice_command",
        "description": "Parse a spoken utterance using the canonical offline grammar (Free Lift, Guided, Pilates, Rowing).",
        "inputSchema": {
            "type": "object",
            "required": ["utterance"],
            "properties": {
                "utterance": {"type": "string"},
                "mode": {"type": "string", "default": "free_lift"},
                "wake_word_enabled": {"type": "boolean", "default": False},
            },
        },
    },
    {
        "name": "send_helper_command",
        "description": "Send a control command over Direct Wi-Fi to the On-Machine Helper APK.",
        "inputSchema": {
            "type": "object",
            "required": ["action"],
            "properties": {"action": {"type": "string"}, "params": {"type": "object"}},
        },
    },
    {
        "name": "sync_notes_to_gym_monster",
        "description": "Push all saved exercise notes over Direct Wi-Fi to the Gym Monster Helper APK.",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


for _t in TOOLS:
    _t["annotations"] = {"readOnlyHint": _t["name"] not in WRITES}


class OpenGMMCPServer:
    def __init__(self, store: GMStore | None = None, client: Any = None, can_write: bool = True):
        self.store = GMStore() if store is None else store
        self.client = client
        self.can_write = can_write
        self.unit = history.unit_of(client) if client else "kg"
        self.parser = VoiceCommandParser()

    def _helper(self) -> HelperClient:
        import accounts
        if accounts.hosted():
            raise RuntimeError("This server cannot reach a Gym Monster on a home network. The phone app passes notes on when it is on the same Wi-Fi.")
        return HelperClient.from_config(self.store.helper_config())

    def handle_request(self, req: dict[str, Any]) -> dict[str, Any] | None:
        method = req.get("method", "")
        req_id = req.get("id")
        params = req.get("params") or {}

        if method == "notifications/initialized":
            return None
        if method == "initialize":
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": params.get("protocolVersion") if params.get("protocolVersion") in PROTOCOL_VERSIONS else PROTOCOL_VERSION,
                    "capabilities": {"tools": {}, "resources": {}},
                    "serverInfo": SERVER_INFO,
                },
            }
        if method == "ping":
            return {"jsonrpc": "2.0", "id": req_id, "result": {}}
        if method == "tools/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": [t for t in TOOLS if self.can_write or t["name"] not in WRITES]}}
        if method == "resources/list":
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "resources": [
                        {
                            "uri": "opengm://dashboard",
                            "name": "Open GM Dashboard",
                            "mimeType": "application/json",
                        },
                        {
                            "uri": "opengm://calendar.ics",
                            "name": "Workout Calendar Feed",
                            "mimeType": "text/calendar",
                        },
                    ]
                },
            }
        if method == "resources/read":
            uri = params.get("uri", "")
            if uri == "opengm://dashboard":
                payload = services.dashboard(self.client, self.store)
                text = json.dumps(payload, indent=2)
                mime = "application/json"
            elif uri == "opengm://calendar.ics":
                text = build_calendar_ics(services.calendar_events(self.client, self.store))
                mime = "text/calendar"
            else:
                return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32002, "message": f"Unknown resource {uri}"}}
            return {"jsonrpc": "2.0", "id": req_id, "result": {"contents": [{"uri": uri, "mimeType": mime, "text": text}]}}
        if method == "tools/call":
            name = params.get("name", "")
            args = params.get("arguments") or {}
            try:
                result = self._call_tool(name, args)
                return {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"content": [{"type": "text", "text": json.dumps(result, indent=2)}]},
                }
            except Exception as exc:
                return {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "isError": True,
                        "content": [{"type": "text", "text": str(exc)}],
                    },
                }
        if req_id is None:
            return None
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}

    def _call_tool(self, name: str, args: dict[str, Any]) -> Any:
        if name in WRITES and not self.can_write:
            raise PermissionError("This token can only read.")
        if name == "get_account":
            return {"connected": bool(self.client and self.client.credentials.get("token")), "unit": self.unit, "today": date.today().isoformat()}
        if name == "search_exercises":
            return {"exercises": services.search_library(self.client, self.store, args.get("query") or "", args.get("muscle") or "", favorites=bool(args.get("favorites_only")),
                                                         limit=max(1, min(200, int(args.get("limit") or 30))))}
        if name == "list_workouts":
            return {"workouts": [{"code": w.get("code"), "name": w.get("name"), "minutes": w.get("durationMinute"), "exercises": w.get("actionNum")}
                                 for w in services.need_account(self.client).get_user_workouts() or []]}
        if name == "get_workout":
            detail = services.need_account(self.client).get_workout_detail(str(args["code"]))
            if not detail:
                raise ValueError("No workout has that code.")
            return {"code": args["code"], "name": detail.get("name"), **services.portable(detail, self.unit)}
        if name == "preview_workout_deload":
            return workout_builder.preview_deload(self.client, self.store, args["code"], args["training_id"], args["percent"],
                                                  mode=args.get("mode"), whole_units=args.get("whole_units", False))
        if name == "create_workout":
            return services.create_workout(self.client, args["name"], args["exercises"])
        if name == "get_calendar":
            return services.month(self.client, self.store, args.get("month") or date.today().strftime("%Y-%m"))
        if name == "schedule_workout":
            return services.schedule(self.client, args["date"], args["code"], args.get("scheduled", True), args.get("from_date"))
        if name == "sync_history":
            return history.sync(services.need_account(self.client), self.store)
        if name == "get_training_history":
            return {"unit": self.unit, "sessions": history.all_training(self.store, self.unit, args.get("start"), args.get("end"))[:200]}
        if name == "get_session":
            found = history.session_detail(self.store, str(args["training_id"]), self.unit)
            if not found:
                raise ValueError("No session has that id. Try sync_history first.")
            return found
        if name == "get_exercise_progress":
            return history.exercise_series(self.store, str(args["exercise_id"]), self.unit)
        if name == "get_progress":
            data = history.analytics(self.store, self.unit, weeks=max(4, min(104, int(args.get("weeks") or 12))))
            return {k: v for k, v in data.items() if k != "heatmap"}
        if name == "get_readiness":
            return history.health_summary(self.store, self.unit)
        if name == "get_coach_plan":
            return {"plan": coach.current_plan(self.store), "memory": coach.memory(self.store)}
        if name == "talk_to_coach":
            reply = coach.chat(services.need_account(self.client), self.store, str(args["message"]))
            return {k: reply[k] for k in ("reply", "plan", "memory", "unsaved")}
        if name == "save_coach_plan":
            return coach.Coach(services.need_account(self.client), self.store).push()
        if name == "list_archived_workouts":
            return {"workouts": self.store.list_archived_workouts(query=args.get("query"))}
        if name == "save_workout_to_archive":
            return self.store.save_archived_workout(
                args["name"],
                args["exercises"],
                set_groups=args.get("set_groups") or [],
                coach_voice=args.get("coach_voice", "liz"),
            )
        if name == "set_exercise_note":
            return self.store.set_exercise_pref(
                args["exercise_id"],
                exercise_name=args.get("exercise_name"),
                note=args["note"],
            )
        if name == "get_exercise_note":
            return self.store.get_exercise_pref(args["exercise_id"])
        if name == "list_favorites":
            return {"favorites": self.store.list_exercise_prefs(favorites_only=True)}
        if name == "log_manual_activity":
            return self.store.add_activity(
                args["activity_type"],
                args["title"],
                args.get("activity_date", date.today().isoformat()),
                duration_min=float(args.get("duration_min", 0)),
                calories=float(args.get("calories", 0)),
                volume=float(args.get("volume", 0)),
            )
        if name == "log_nutrition":
            est = describe_nutrition(args["description"])
            if args.get("save", False):
                est["saved"] = self.store.add_nutrition_entry(
                    date.today().isoformat(),
                    est["description"],
                    meal=args.get("meal", "snack"),
                    calories=est["calories"],
                    protein_g=est["protein_g"],
                    carbs_g=est["carbs_g"],
                    fat_g=est["fat_g"],
                )
            return est
        if name == "get_dashboard_stats":
            return services.dashboard(self.client, self.store, int(args.get("window_days", 7)))
        if name == "get_calendar_ics":
            return {"ics": build_calendar_ics(services.calendar_events(self.client, self.store))}
        if name == "export_home_assistant":
            dash = services.dashboard(self.client, self.store)
            return build_home_assistant_payload(dash, health_metrics=self.store.get_latest_health_metrics())
        if name == "parse_voice_command":
            return self.parser.parse(
                args["utterance"],
                mode=args.get("mode", "free_lift"),
                wake_word_enabled=bool(args.get("wake_word_enabled", False)),
            )
        if name == "send_helper_command":
            return self._helper().send_command(args["action"], args.get("params") or {})
        if name == "sync_notes_to_gym_monster":
            data = history.machine_context(self.client, self.store, self.unit) if self.client else {"notes": self.store.get_notes_map(), "names": {}, "exercises": {}}
            helper = self._helper()
            res = helper.sync_notes(data["notes"], data["names"], True)
            helper.set_exercise_context(data["exercises"])
            return {"synced_count": len(data["notes"]), "helper": res}
        raise ValueError(f"Unknown tool: {name}")


def register_http(app: Any, client: Any, store: Any) -> None:
    """MCP over HTTP: one JSON answer per request, no session kept.

    Clients that can send a header use /mcp with a bearer token. Clients that only take an address use the private link /mcp/t/<token>.
    """
    from flask import g, jsonify, request

    def answer():
        origin = request.headers.get("Origin")
        if origin and origin.split("://", 1)[-1].lower() != request.host.lower() and not request.headers.get("Authorization") and "link" not in g.token["scopes"]:
            return jsonify({"error": "Request came from another website."}), 403
        body = request.get_json(force=True, silent=True)
        if not isinstance(body, (dict, list)):
            return jsonify({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Send one JSON-RPC message."}}), 400
        server = OpenGMMCPServer(store, client, "write" in g.token["scopes"])
        many = body if isinstance(body, list) else [body]
        out = [r for r in (server.handle_request(m) for m in many[:20] if isinstance(m, dict)) if r is not None]
        if not out:
            return "", 202
        return jsonify(out if isinstance(body, list) else out[0])

    @app.route("/mcp", methods=["POST"])
    def mcp_http():
        if not getattr(g, "token", None) or not {"read", "write"} & set(g.token["scopes"]) or "link" in g.token["scopes"]:
            return jsonify({"error": "Create a token in the hub and send it as Authorization: Bearer <token>."}), 401, {"WWW-Authenticate": "Bearer"}
        return answer()

    @app.route("/mcp/t/<token>", methods=["POST"])
    def mcp_link(token: str):
        g.account, g.token = app.extensions["opengm_accounts"].from_token(token)
        if not g.token or "link" not in g.token["scopes"]:
            g.account = None
            return jsonify({"error": "This link is not valid, or it was revoked."}), 401
        return answer()


def main() -> int:
    import accounts
    if accounts.hosted():
        sys.exit("A hosted server answers at /mcp. Use that address with a token.")
    me = accounts.Accounts().get(None)
    server = OpenGMMCPServer(me.store, me.client)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError as exc:
            sys.stdout.write(
                json.dumps({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(exc)}}) + "\n"
            )
            sys.stdout.flush()
            continue
        resp = server.handle_request(req)
        if resp is not None:
            sys.stdout.write(json.dumps(resp) + "\n")
            sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
