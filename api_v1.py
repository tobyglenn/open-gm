"""REST API v1 Blueprint for Open GM Manager & Direct Wi-Fi Voice parity."""

from __future__ import annotations

import os
import threading
from datetime import date
from typing import Any

import requests
from flask import Blueprint, Response, current_app, g, jsonify, request

import accounts
import coach
import coach_claude
import history
import services
from api_client import SpeedianceAPIError, SpeedianceAuthError

from gm_features import (
    HelperClient,
    VoiceCommandParser,
    build_calendar_ics,
    build_csv,
    build_garmin_tcx,
    build_home_assistant_payload,
    compute_auto_extra_weight,
    describe_nutrition,
)
from gm_store import GMStore, MAX_NOTE_LENGTH
from nearby_pairing import NearbyPairingBroker


_is_loopback = accounts.is_loopback

# What a token may do. "calendar" and "link" tokens travel inside an address, so each opens one thing only.
TOKEN_KINDS = {
    "full": ["read", "write"],
    "read": ["read"],
    "calendar": ["calendar"],
    "link": ["link", "read", "write"],
    "link_read": ["link", "read"],
}
READ_ONLY_POSTS = ("/voice/parse", "/nutrition/describe")


def create_api_v1_blueprint(speediance_client: Any = None, store: GMStore | None = None) -> Blueprint:
    bp = Blueprint("api_v1", __name__, url_prefix="/api/v1")
    db = GMStore() if store is None else store
    parser = VoiceCommandParser()
    pairing = NearbyPairingBroker()

    def _managed() -> bool:
        """True inside the full app, where accounts.guard_request has already checked who this is."""
        return "opengm_accounts" in current_app.extensions

    def _account_id() -> str:
        return g.account.id if _managed() and getattr(g, "account", None) else "local"

    def _auth_ok() -> bool:
        auth = request.headers.get("Authorization", "")
        if auth.lower().startswith("bearer "):
            raw = auth[7:].strip()
            return db.verify_api_token(raw) is not None
        alt_token = request.args.get("token", "").strip()
        if alt_token:
            return db.verify_api_token(alt_token) is not None
        require_token = os.environ.get("GM_API_REQUIRE_TOKEN", "").lower() in {"1", "true", "yes"}
        if not require_token and _is_loopback(request.remote_addr) and not db.has_api_tokens():
            return True
        return False

    @bp.before_request
    def _enforce_auth():
        if request.path.endswith("/openapi.json"):
            return None
        if "/nearby-pairing" in request.path and accounts.hosted():
            return jsonify({"error": "Pairing works on your own network. For this site, create a token and enter it in the phone app."}), 404
        if request.path.endswith("/nearby-pairing"):
            return None
        if request.path.endswith("/nearby-pairing/pending") or request.path.endswith("/nearby-pairing/decide"):
            if accounts.on_this_computer():
                return None
            return jsonify({"error": "Host loopback only"}), 403
        if _managed():
            token = getattr(g, "token", None)
            if not token:
                return None
            if "calendar" in token["scopes"] and request.path.endswith("/calendar.ics"):
                return None
            if "link" in token["scopes"] or "read" not in token["scopes"]:
                return jsonify({"error": "This token cannot be used here."}), 403
            if request.path.split("/api/v1", 1)[-1].startswith("/tokens") or request.path.endswith("/coach/key"):
                return jsonify({"error": "Manage tokens and keys in the browser, signed in."}), 403
            if request.method not in {"GET", "HEAD", "OPTIONS"} and "write" not in token["scopes"] and not request.path.endswith(READ_ONLY_POSTS):
                return jsonify({"error": "This token can only read."}), 403
            return None
        if not _auth_ok():
            return jsonify({"error": "Unauthorized. Provide Authorization: Bearer <personal-token>."}), 401
        return None

    @bp.errorhandler(services.NotConnected)
    def _not_connected(exc):
        return jsonify({"error": str(exc)}), 409

    @bp.errorhandler(SpeedianceAuthError)
    def _expired(exc):
        return jsonify({"error": "Your Speediance sign-in has expired. Sign in again in Settings."}), 409

    @bp.errorhandler(SpeedianceAPIError)
    def _refused(exc):
        return jsonify({"error": f"Speediance did not accept this: {exc}"}), 502

    @bp.errorhandler(requests.RequestException)
    def _unreachable(exc):
        return jsonify({"error": "Speediance did not answer. Check the internet connection and try again."}), 502

    @bp.errorhandler(ValueError)
    def _bad_value(exc):
        return jsonify({"error": str(exc)}), 400

    def _body() -> dict[str, Any]:
        data = request.get_json(force=True, silent=True)
        return data if isinstance(data, dict) else {}

    def _unit() -> str:
        return history.unit_of(speediance_client) if speediance_client else "kg"

    # --- Zero-typing Nearby Auto-Pairing (adapted from AniimoControl) ---

    @bp.route("/nearby-pairing", methods=["POST"])
    def nearby_pairing_public():
        data = request.get_json(force=True, silent=True) or {}
        action = str(data.get("action", "begin")).lower()
        addr = request.remote_addr or "unknown"
        try:
            if action == "begin":
                return jsonify(pairing.begin(str(data.get("name", "")), str(data.get("proof", "")), addr))
            if action == "check":
                return jsonify(
                    pairing.check(
                        str(data.get("id", "")),
                        str(data.get("proof", "")),
                        addr,
                        claim=bool(data.get("claim", False)),
                        cancel=bool(data.get("cancel", False)),
                    )
                )
            return jsonify({"error": "Invalid action"}), 400
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400

    @bp.route("/nearby-pairing/pending", methods=["GET"])
    def nearby_pairing_pending():
        return jsonify({"requests": pairing.pending_for_host()})

    @bp.route("/nearby-pairing/decide", methods=["POST"])
    def nearby_pairing_decide():
        data = request.get_json(force=True, silent=True) or {}
        ident = str(data.get("id", ""))
        allow = bool(data.get("allow", False))
        issued = None
        # The Mac app sends the helper it is running. Otherwise hand over the Gym Monster set up in the hub.
        saved = db.get_setting("helper", {}) or {}
        helper_port = int(data.get("helper_port") or saved.get("port") or 8765)
        helper_token = str(data.get("helper_token") or saved.get("token") or "")
        helper_host = "" if data.get("helper_port") else str(saved.get("host") or "")
        if allow:
            label = str(data.get("device_name") or "Mobile Controller")
            issued = db.create_api_token(label, ["read", "write"])["token"]
        return jsonify(
            pairing.decide(
                ident,
                allow,
                issued_token=issued,
                helper_port=helper_port,
                helper_token=helper_token,
                helper_host=helper_host,
            )
        )

    def _helper_client() -> HelperClient:
        if accounts.hosted():
            # This server is on the internet and the Gym Monster is on a home network, so the phone passes things on.
            raise RuntimeError("open the phone app on the same Wi-Fi as the Gym Monster; it brings your notes across")
        cfg = db.get_setting("helper", {}) or {}
        host = cfg.get("host") or os.environ.get("GM_HELPER_HOST", "127.0.0.1")
        port = int(cfg.get("port") or os.environ.get("GM_HELPER_PORT", 8765))
        token = cfg.get("token") or os.environ.get("GM_HELPER_TOKEN", "")
        return HelperClient(f"http://{host}:{port}", token=token)

    def _push_to_machine(store: Any, client: Any) -> dict[str, Any]:
        """Sends notes, setup and history to the Gym Monster, so its overlay needs nothing else."""
        helper = _helper_client()
        data = history.machine_context(client, store, history.unit_of(client) if client else "kg") if client else {
            "notes": store.get_notes_map(), "names": {}, "exercises": {}}
        res = helper.sync_notes(data["notes"], data["names"], True)
        if data["exercises"]:
            helper.set_exercise_context(data["exercises"])
        return {"synced_count": len(data["notes"]), "exercises": len(data["exercises"]), "helper": res}

    def _push_later() -> None:
        """After a note changes, sends it to the machine without making anyone wait or press a button."""
        if accounts.hosted() or not (db.get_setting("helper", {}) or {}).get("host"):
            return
        store = db._get_current_object() if hasattr(db, "_get_current_object") else db
        client = speediance_client._get_current_object() if hasattr(speediance_client, "_get_current_object") else speediance_client

        def run():
            try:
                _push_to_machine(store, client)
                store.set_setting("helper_last_push", {"ok": True})
            except Exception as exc:  # the machine is often switched off; the next push catches up
                store.set_setting("helper_last_push", {"ok": False, "error": str(exc)[:200]})

        threading.Thread(target=run, daemon=True).start()

    @bp.route("/openapi.json", methods=["GET"])
    def openapi_spec():
        """Built from the routes themselves, so it cannot drift from what the server does."""
        paths: dict[str, Any] = {}
        for rule in current_app.url_map.iter_rules():
            if not rule.endpoint.startswith(f"{bp.name}."):
                continue
            path = rule.rule.replace("/api/v1", "", 1)
            for arg in rule.arguments:
                path = path.replace(f"<int:{arg}>", f"{{{arg}}}").replace(f"<{arg}>", f"{{{arg}}}")
            view = current_app.view_functions[rule.endpoint]
            for method in sorted(rule.methods - {"HEAD", "OPTIONS"}):
                paths.setdefault(path, {})[method.lower()] = {
                    "operationId": f"{method.lower()}_{rule.endpoint.split('.')[-1]}",
                    "summary": (view.__doc__ or rule.endpoint.split(".")[-1].replace("_", " ").capitalize()).strip().split("\n")[0],
                    "parameters": [{"name": a, "in": "path", "required": True, "schema": {"type": "string"}} for a in sorted(rule.arguments)],
                    "responses": {"200": {"description": "OK"}, "401": {"description": "Missing or revoked token"}},
                }
        return jsonify({"openapi": "3.1.0", "info": {"title": "Open Manager API", "version": "1.1.0"}, "servers": [{"url": f"{request.script_root}/api/v1"}],
                        "security": [{"bearer": []}], "components": {"securitySchemes": {"bearer": {"type": "http", "scheme": "bearer"}}}, "paths": dict(sorted(paths.items()))})

    @bp.route("/account", methods=["GET"])
    def account_info():
        """Whether Speediance is connected, and the weight unit."""
        return jsonify({"connected": bool(speediance_client and speediance_client.credentials.get("token")), "unit": _unit(), "hosted": accounts.hosted()})

    # --- Archive (>50 workouts) & grouping ---

    @bp.route("/workouts/archive", methods=["GET"])
    def list_archive():
        items = db.list_archived_workouts(query=request.args.get("q"))
        return jsonify({"count": len(items), "workouts": items})

    @bp.route("/workouts/archive", methods=["POST"])
    def create_archive():
        data = request.get_json(force=True, silent=True) or {}
        try:
            saved = db.save_archived_workout(
                data.get("name", ""),
                data.get("exercises") or [],
                set_groups=data.get("set_groups") or [],
                coach_voice=data.get("coach_voice", "liz"),
                tags=data.get("tags") or [],
                source=data.get("source", "local"),
            )
            return jsonify(saved), 201
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400

    @bp.route("/workouts/archive/<int:workout_id>", methods=["GET"])
    def get_archive(workout_id: int):
        item = db.get_archived_workout(workout_id)
        return (jsonify(item), 200) if item else (jsonify({"error": "Not found"}), 404)

    @bp.route("/workouts/archive/<int:workout_id>", methods=["PUT"])
    def update_archive(workout_id: int):
        data = request.get_json(force=True, silent=True) or {}
        existing = db.get_archived_workout(workout_id)
        if not existing:
            return jsonify({"error": "Not found"}), 404
        try:
            saved = db.save_archived_workout(
                data.get("name", existing["name"]),
                data.get("exercises", existing["exercises"]),
                workout_id=workout_id,
                set_groups=data.get("set_groups", existing["set_groups"]),
                coach_voice=data.get("coach_voice", existing["coach_voice"]),
                tags=data.get("tags", existing["tags"]),
                remote_template_id=data.get("remote_template_id", existing["remote_template_id"]),
                remote_code=data.get("remote_code", existing["remote_code"]),
                source=data.get("source", existing["source"]),
            )
            return jsonify(saved)
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400

    @bp.route("/workouts/archive/<int:workout_id>", methods=["DELETE"])
    def delete_archive(workout_id: int):
        ok = db.delete_archived_workout(workout_id)
        return (jsonify({"deleted": True}), 200) if ok else (jsonify({"error": "Not found"}), 404)

    @bp.route("/workouts/reorder", methods=["PUT"])
    def reorder_archive():
        data = request.get_json(force=True, silent=True) or {}
        ordered_ids = data.get("ordered_ids") or []
        return jsonify({"workouts": db.reorder_archived_workouts(ordered_ids)})

    @bp.route("/workouts/archive/<int:workout_id>/groups", methods=["PUT"])
    def set_workout_groups(workout_id: int):
        data = request.get_json(force=True, silent=True) or {}
        try:
            return jsonify(db.update_workout_set_groups(workout_id, data.get("set_groups") or []))
        except KeyError:
            return jsonify({"error": "Not found"}), 404
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400

    @bp.route("/workouts/archive/<int:workout_id>/push", methods=["POST"])
    def push_archive_to_speediance(workout_id: int):
        item = db.get_archived_workout(workout_id)
        if not item:
            return jsonify({"error": "Not found"}), 404
        if not speediance_client or not speediance_client.credentials.get("token"):
            return jsonify({"error": "Speediance account not connected"}), 409
        have = {w.get("id"): w for w in speediance_client.get_user_workouts() or []}
        old = item.get("remote_template_id") if item.get("remote_template_id") in have else None
        if not old and len(have) >= services.MAX_WORKOUTS:
            return jsonify({"error": f"Speediance allows {services.MAX_WORKOUTS} workouts. Delete one there first."}), 409
        res = speediance_client.save_workout(item["name"], item["exercises"], old)
        if not res or res.get("code") not in (0, None):
            return jsonify({"error": f"Speediance did not accept it: {(res or {}).get('message') or 'no reason given'}"}), 502
        new = next((w for w in speediance_client.get_user_workouts() or [] if w.get("id") not in have or w.get("id") == old), None)
        if new:
            db.save_archived_workout(item["name"], item["exercises"], workout_id=workout_id, set_groups=item["set_groups"], coach_voice=item["coach_voice"],
                                     tags=item["tags"], remote_template_id=new.get("id"), remote_code=new.get("code"), source=item["source"])
        return jsonify({"status": "pushed", "response": res})

    @bp.route("/workouts/archive/from-speediance", methods=["POST"])
    def archive_from_speediance():
        """Copies a Speediance workout into the archive, which has no limit."""
        detail = services.need_account(speediance_client).get_workout_detail(str(_body().get("code") or ""))
        if not detail:
            return jsonify({"error": "That workout was not found."}), 404
        exercises = [{**e, "groupId": int(e["exercise_id"])} for e in services.portable(detail, _unit())["exercises"]]
        return jsonify(db.save_archived_workout(detail.get("name") or "Workout", exercises, source="speediance")), 201

    # --- Library, workouts and calendar on the Speediance account ---

    @bp.route("/library", methods=["GET"])
    def library():
        """Search the exercise library by name or muscle."""
        flag = lambda n: request.args.get(n, "").lower() in {"1", "true"}  # noqa: E731
        items = services.search_library(speediance_client, db, request.args.get("q", ""), request.args.get("muscle", ""), favorites=flag("favorites"),
                                        hidden=flag("hidden"), limit=max(1, min(2000, request.args.get("limit", 50, int))))
        return jsonify({"count": len(items), "exercises": items})

    @bp.route("/workouts", methods=["GET"])
    def list_workouts():
        """Workouts saved in the Speediance account."""
        rows = services.need_account(speediance_client).get_user_workouts() or []
        return jsonify({"workouts": [{"id": w.get("id"), "code": w.get("code"), "name": w.get("name"), "minutes": w.get("durationMinute"), "exercises": w.get("actionNum")} for w in rows]})

    @bp.route("/workouts/<code>", methods=["GET"])
    def get_workout(code: str):
        """One saved workout with its exercises and sets."""
        detail = services.need_account(speediance_client).get_workout_detail(code)
        return (jsonify({"code": code, "name": detail.get("name"), **services.portable(detail, _unit())}), 200) if detail else (jsonify({"error": "Not found"}), 404)

    @bp.route("/workouts", methods=["POST"])
    def create_workout():
        """Save a new workout: {name, exercises: [{exercise_id, sets: [{reps, weight, rest}]}]}."""
        data = _body()
        return jsonify(services.create_workout(speediance_client, data.get("name"), data.get("exercises") or [])), 201

    @bp.route("/calendar", methods=["GET"])
    def calendar_month():
        """Planned and finished training for ?month=YYYY-MM."""
        return jsonify(services.month(speediance_client, db, request.args.get("month") or date.today().strftime("%Y-%m")))

    @bp.route("/calendar", methods=["POST"])
    def calendar_schedule():
        """Put a workout on a day, or take it off: {date, code, scheduled}."""
        data = _body()
        if not data.get("code"):
            raise ValueError("Which workout? Send its code.")
        ok = services.need_account(speediance_client).schedule_workout(services.as_day(data.get("date")), str(data["code"]), 1 if data.get("scheduled", True) else 0)
        return (jsonify({"saved": True}), 200) if ok else (jsonify({"error": "Speediance did not accept the change."}), 502)

    # --- My own exercises ---

    @bp.route("/exercises/mine", methods=["GET"])
    def my_exercises():
        """Your own exercises: a library exercise with your name, cues and default sets."""
        return jsonify({"exercises": services.my_exercises(db)})

    @bp.route("/exercises/mine", methods=["POST"])
    def save_my_exercise():
        """Create or change one of your own exercises."""
        return jsonify(services.save_my_exercise(speediance_client, db, _body())), 201

    @bp.route("/exercises/mine/<int:number>", methods=["DELETE"])
    def delete_my_exercise(number: int):
        """Delete one of your own exercises."""
        return (jsonify({"deleted": True}), 200) if services.delete_my_exercise(db, number) else (jsonify({"error": "Not found"}), 404)

    # --- Shared library ---

    def _community() -> Any:
        if "opengm_community" not in current_app.extensions:
            raise ValueError("The shared library is not available here.")
        return current_app.extensions["opengm_community"]

    @bp.route("/community", methods=["GET"])
    def community_list():
        """Browse shared workouts and exercises."""
        a = request.args
        return jsonify({"items": _community().list(_account_id(), q=a.get("q", ""), kind=a.get("kind", ""), sort=a.get("sort", "new"),
                                                   mine=a.get("mine", "") in {"1", "true"}, limit=a.get("limit", 60, int))})

    @bp.route("/community/<int:item_id>", methods=["GET"])
    def community_get(item_id: int):
        """One shared item with all its sets."""
        item = _community().get(_account_id(), item_id)
        return (jsonify(item), 200) if item else (jsonify({"error": "Not found"}), 404)

    @bp.route("/community", methods=["POST"])
    def community_publish():
        """Share a workout ({kind: workout, code or archive_id}) or one of your exercises ({kind: exercise, my_exercise_id})."""
        data = _body()
        kind = data.get("kind") or "workout"
        if data.get("payload"):  # from another install that uses this server's library
            raw = data["payload"]
            if not isinstance(raw, dict) or not isinstance(raw.get("exercises"), list):
                raise ValueError("The shared item is not in the right format.")
            payload = {"unit": "lbs" if raw.get("unit") == "lbs" else "kg", "exercises": [_clean_exercise(e) for e in raw["exercises"][:60]]}
        elif kind == "exercise":
            mine = next((x for x in services.my_exercises(db) if x["id"] == data.get("my_exercise_id")), None)
            if not mine:
                raise ValueError("Pick one of your own exercises.")
            payload = {"unit": mine["unit"], "exercises": [_clean_exercise({"exercise_id": mine["base_id"], "name": mine["name"], "base_name": mine["base_name"], "cues": mine["cues"], "sets": mine["sets"]})]}
        elif data.get("archive_id"):
            item = db.get_archived_workout(int(data["archive_id"]))
            if not item:
                raise ValueError("That workout is not in your archive.")
            payload = {"unit": _unit(), "exercises": [_clean_exercise({**e, "exercise_id": e.get("exercise_id") or e.get("groupId")}) for e in item["exercises"]]}
        else:
            detail = services.need_account(speediance_client).get_workout_detail(str(data.get("code") or ""))
            if not detail:
                raise ValueError("That workout was not found.")
            payload = services.portable(detail, _unit())
        return jsonify(_community().publish(_account_id(), kind, str(data.get("title") or ""), str(data.get("description") or ""), str(data.get("author") or ""),
                                            [str(t) for t in data.get("tags") or []], payload)), 201

    def _clean_exercise(e: dict[str, Any]) -> dict[str, Any]:
        sets = [{"reps": int(s.get("reps") or 0), "weight": float(s.get("weight") or 0), "rest": int(s.get("rest") or 60), "mode": int(s.get("mode") or 1),
                 "unit": "sec" if s.get("unit") == "sec" else "reps"} for s in (e.get("sets") or [])[:60]]
        return {"exercise_id": str(int(e.get("exercise_id") or 0)), "name": str(e.get("name") or e.get("title") or "Exercise")[:80], "base_name": str(e.get("base_name") or "")[:80],
                "cues": str(e.get("cues") or "")[:500], "preset_id": int(e.get("preset_id", -1) or -1), "both_sides_listed": bool(e.get("both_sides_listed")), "sets": sets}

    @bp.route("/community/<int:item_id>/copy", methods=["POST"])
    def community_copy(item_id: int):
        """Copy a shared item into your account, where you can edit it."""
        item = _community().get(_account_id(), item_id)
        if not item:
            return jsonify({"error": "Not found"}), 404
        exercises = services.in_unit(item["payload"], _unit())
        if item["kind"] == "exercise":
            e = exercises[0]
            res = services.save_my_exercise(speediance_client, db, {"name": e["name"], "base_id": e["exercise_id"], "cues": e.get("cues"), "sets": e["sets"]})
            out = {"copied": True, "exercise": res}
        else:
            out = {"copied": True, "workout": services.create_workout(speediance_client, _body().get("name") or item["title"], exercises)}
        _community().copied(item_id)
        return jsonify(out), 201

    @bp.route("/community/<int:item_id>/copied", methods=["POST"])
    def community_copied(item_id: int):
        """Counts a copy made by another install."""
        _community().copied(item_id)
        return jsonify({"ok": True})

    @bp.route("/community/<int:item_id>/report", methods=["POST"])
    def community_report(item_id: int):
        """Report a shared item. Five reports hide it."""
        ok = _community().report(_account_id(), item_id, str(_body().get("reason") or ""))
        return (jsonify({"reported": True}), 200) if ok else (jsonify({"error": "Not found"}), 404)

    @bp.route("/community/<int:item_id>", methods=["DELETE"])
    def community_delete(item_id: int):
        """Take down something you shared."""
        return (jsonify({"deleted": True}), 200) if _community().remove(_account_id(), item_id) else (jsonify({"error": "Not found"}), 404)

    # --- History and progress ---

    @bp.route("/history/sync", methods=["POST"])
    def history_sync():
        """Copy finished sessions from Speediance. Repeat while `remaining` is above 0."""
        res = history.sync(services.need_account(speediance_client), db)
        if not res["remaining"]:
            _push_later()
        return jsonify(res)

    @bp.route("/history/analytics", methods=["GET"])
    def history_analytics():
        """Weekly totals, records, muscles trained and the training heatmap."""
        return jsonify({**history.analytics(db, _unit(), weeks=max(4, min(104, request.args.get("weeks", 12, int)))), "synced_to": db.get_setting("history_synced_to")})

    @bp.route("/history/sessions", methods=["GET"])
    def history_sessions():
        """Finished sessions and logged activities, newest first."""
        return jsonify({"unit": _unit(), "sessions": history.all_training(db, _unit(), request.args.get("start"), request.args.get("end"))})

    @bp.route("/history/sessions/<training_id>", methods=["GET"])
    def history_session(training_id: str):
        """One finished session, set by set."""
        item = history.session_detail(db, training_id, _unit())
        return (jsonify(item), 200) if item else (jsonify({"error": "Not found"}), 404)

    @bp.route("/history/exercises/<exercise_id>", methods=["GET"])
    def history_exercise(exercise_id: str):
        """Every session of one exercise."""
        return jsonify(history.exercise_series(db, exercise_id, _unit()))

    # --- Exercise prefs & custom notes ---

    @bp.route("/exercises/prefs", methods=["GET"])
    def list_prefs():
        fav_only = request.args.get("favorites_only", "").lower() in {"1", "true"}
        notes_only = request.args.get("notes_only", "").lower() in {"1", "true"}
        return jsonify({"items": db.list_exercise_prefs(favorites_only=fav_only, notes_only=notes_only)})

    @bp.route("/exercises/<exercise_id>/favorite", methods=["POST"])
    def set_favorite(exercise_id: str):
        data = request.get_json(force=True, silent=True) or {}
        pref = db.set_exercise_pref(
            exercise_id,
            exercise_name=data.get("exercise_name"),
            is_favorite=bool(data.get("is_favorite", True)),
        )
        return jsonify(pref)

    @bp.route("/exercises/<exercise_id>/hidden", methods=["POST"])
    def set_hidden(exercise_id: str):
        data = request.get_json(force=True, silent=True) or {}
        pref = db.set_exercise_pref(
            exercise_id,
            exercise_name=data.get("exercise_name"),
            is_hidden=bool(data.get("is_hidden", True)),
        )
        return jsonify(pref)

    @bp.route("/exercises/<exercise_id>/note", methods=["GET"])
    def get_note(exercise_id: str):
        return jsonify(db.get_exercise_pref(exercise_id))

    @bp.route("/exercises/<exercise_id>/note", methods=["PUT"])
    def put_note(exercise_id: str):
        data = request.get_json(force=True, silent=True) or {}
        note = str(data.get("note", ""))
        if len(note) > MAX_NOTE_LENGTH:
            return jsonify({"error": f"Note must be <= {MAX_NOTE_LENGTH} characters"}), 400
        saved = db.set_exercise_pref(exercise_id, exercise_name=data.get("exercise_name"), note=note)
        _push_later()
        return jsonify(saved)

    # --- Dashboard, Activities & Health ---

    @bp.route("/dashboard", methods=["GET"])
    def dashboard():
        return jsonify(services.dashboard(speediance_client, db, request.args.get("window_days", 7, int)))

    @bp.route("/activities", methods=["GET"])
    def list_activities():
        return jsonify(
            {
                "activities": db.list_activities(
                    start_date=request.args.get("start"),
                    end_date=request.args.get("end"),
                )
            }
        )

    @bp.route("/activities", methods=["POST"])
    def add_activity():
        data = request.get_json(force=True, silent=True) or {}
        if not data.get("title"):
            return jsonify({"error": "title is required"}), 400
        item = db.add_activity(
            data.get("activity_type", "strength"),
            data["title"],
            data.get("activity_date", date.today().isoformat()),
            duration_min=float(data.get("duration_min", 0)),
            calories=float(data.get("calories", 0)),
            volume=float(data.get("volume", 0)),
            distance_m=float(data.get("distance_m", 0)),
            source=data.get("source", "manual"),
            payload=data.get("payload") or {},
        )
        return jsonify(item), 201

    @bp.route("/health/import", methods=["POST"])
    def import_health():
        data = request.get_json(force=True, silent=True) or {}
        return jsonify(db.import_health(str(data.get("source") or "apple_health")[:40], data.get("metrics") or [], data.get("activities") or []))

    @bp.route("/health/summary", methods=["GET"])
    def health_summary():
        """Readiness, the latest body metrics with their history, and cardio."""
        return jsonify(history.health_summary(db, _unit(), max(7, min(730, request.args.get("days", 90, int)))))

    @bp.route("/activities/<int:activity_id>", methods=["DELETE"])
    def delete_activity(activity_id: int):
        """Delete a logged activity."""
        return (jsonify({"deleted": True}), 200) if db.delete_activity(activity_id) else (jsonify({"error": "Not found"}), 404)

    @bp.route("/health/metrics", methods=["GET"])
    def get_health_metrics():
        return jsonify({"metrics": db.get_latest_health_metrics()})

    @bp.route("/health/metrics", methods=["POST"])
    def post_health_metric():
        data = request.get_json(force=True, silent=True) or {}
        try:
            saved = db.record_health_metric(
                data.get("metric_key", ""),
                float(data["value"]),
                unit=data.get("unit", ""),
                recorded_at=data.get("recorded_at"),
                source=data.get("source", "manual"),
            )
            return jsonify(saved), 201
        except (KeyError, ValueError) as exc:
            return jsonify({"error": str(exc)}), 400

    # --- Calendar & Exports ---

    @bp.route("/calendar.ics", methods=["GET"])
    def calendar_ics():
        """Calendar feed of planned and finished training."""
        events = services.calendar_events(speediance_client, db)
        ics = build_calendar_ics(events)
        return Response(ics, mimetype="text/calendar; charset=utf-8")

    @bp.route("/exports/workouts.csv", methods=["GET"])
    def export_workouts_csv():
        rows = [
            {
                "id": w["id"],
                "name": w["name"],
                "coach_voice": w["coach_voice"],
                "exercise_count": len(w["exercises"]),
                "set_group_count": len(w["set_groups"]),
                "updated_at": w["updated_at"],
            }
            for w in db.list_archived_workouts()
        ]
        body = build_csv(rows, ["id", "name", "coach_voice", "exercise_count", "set_group_count", "updated_at"])
        return Response(body, mimetype="text/csv; charset=utf-8")

    @bp.route("/exports/history.csv", methods=["GET"])
    def export_history_csv():
        rows = history.all_training(db, _unit())
        body = build_csv(
            rows,
            ["id", "activity_date", "activity_type", "title", "duration_min", "calories", "volume", "distance_m", "source"],
        )
        return Response(body, mimetype="text/csv; charset=utf-8")

    @bp.route("/exports/sets.csv", methods=["GET"])
    def export_sets_csv():
        """Every finished set."""
        rows = [{**x, "weight": round(history.convert(x["weight"], x["unit"], _unit()), 1), "unit": _unit()} for x in db.list_session_sets()]
        return Response(build_csv(rows, ["session_date", "title", "exercise_name", "muscle", "set_no", "side", "reps", "weight", "unit", "seconds"]), mimetype="text/csv; charset=utf-8")

    @bp.route("/exports/nutrition.csv", methods=["GET"])
    def export_nutrition_csv():
        rows = db.list_nutrition_entries()
        body = build_csv(
            rows, ["id", "entry_date", "meal", "description", "calories", "protein_g", "carbs_g", "fat_g", "barcode"]
        )
        return Response(body, mimetype="text/csv; charset=utf-8")

    @bp.route("/exports/garmin.tcx", methods=["GET"])
    def export_garmin_tcx():
        xml = build_garmin_tcx(history.all_training(db, _unit()))
        return Response(xml, mimetype="application/vnd.garmin.tcx+xml; charset=utf-8")

    @bp.route("/exports/home-assistant", methods=["GET"])
    def export_home_assistant():
        dash = services.dashboard(speediance_client, db)
        helper_state = None
        try:
            helper_state = _helper_client().get_state()
        except Exception:
            helper_state = {"mode": "offline", "weight_value": 0}
        return jsonify(build_home_assistant_payload(dash, helper_state, db.get_latest_health_metrics()))

    # --- Nutrition ---

    @bp.route("/nutrition/entries", methods=["GET"])
    def list_nutrition():
        d = request.args.get("date")
        entries = db.list_nutrition_entries(d)
        targets = db.get_nutrition_targets()
        totals = {
            "calories": round(sum(e["calories"] for e in entries), 1),
            "protein_g": round(sum(e["protein_g"] for e in entries), 1),
            "carbs_g": round(sum(e["carbs_g"] for e in entries), 1),
            "fat_g": round(sum(e["fat_g"] for e in entries), 1),
        }
        return jsonify({"entries": entries, "totals": totals, "targets": targets})

    @bp.route("/nutrition/entries", methods=["POST"])
    def add_nutrition():
        data = request.get_json(force=True, silent=True) or {}
        if not data.get("description"):
            return jsonify({"error": "description is required"}), 400
        saved = db.add_nutrition_entry(
            data.get("entry_date", date.today().isoformat()),
            data["description"],
            meal=data.get("meal", "snack"),
            calories=float(data.get("calories", 0)),
            protein_g=float(data.get("protein_g", 0)),
            carbs_g=float(data.get("carbs_g", 0)),
            fat_g=float(data.get("fat_g", 0)),
            barcode=data.get("barcode"),
        )
        return jsonify(saved), 201

    @bp.route("/nutrition/entries/<int:entry_id>", methods=["DELETE"])
    def delete_nutrition(entry_id: int):
        ok = db.delete_nutrition_entry(entry_id)
        return (jsonify({"deleted": True}), 200) if ok else (jsonify({"error": "Not found"}), 404)

    @bp.route("/nutrition/describe", methods=["POST"])
    def nutrition_describe():
        data = request.get_json(force=True, silent=True) or {}
        return jsonify(describe_nutrition(data.get("text", "")))

    @bp.route("/nutrition/targets", methods=["GET"])
    def get_targets():
        return jsonify(db.get_nutrition_targets())

    @bp.route("/nutrition/targets", methods=["PUT"])
    def put_targets():
        data = request.get_json(force=True, silent=True) or {}
        return jsonify(
            db.set_nutrition_targets(
                float(data.get("calories", 2200)),
                float(data.get("protein_g", 160)),
                float(data.get("carbs_g", 220)),
                float(data.get("fat_g", 70)),
            )
        )

    # --- AI Coach ---

    def _vault() -> Any:
        return current_app.extensions["opengm_accounts"].vault if _managed() else None

    @bp.route("/coach", methods=["GET"])
    def coach_state():
        """The plan, what the coach remembers, and today's readiness."""
        c = coach.Coach(speediance_client, db)
        return jsonify({"plan": c.plan, "memory": c.mem, "readiness": history.readiness(db, _unit()), "unsaved": coach.unsaved(c.plan), "connected": bool(speediance_client.credentials.get("token")),
                        "claude": {"available": coach_claude.available(), "on": bool(db.get_setting("claude_key"))}})

    @bp.route("/coach/chat", methods=["GET"])
    def list_coach():
        return jsonify({"messages": db.list_coach_messages()})

    @bp.route("/coach/chat", methods=["DELETE"])
    def clear_coach():
        """Clear the conversation. The plan and what the coach remembers stay."""
        db.clear_coach_messages()
        return jsonify({"cleared": True})

    @bp.route("/coach/chat", methods=["POST"])
    def coach_chat():
        """Say what changed, and the coach updates the plan."""
        msg = str(_body().get("message") or "").strip()[:2000]
        if not msg:
            return jsonify({"error": "message is required"}), 400
        reader = None
        sealed = db.get_setting("claude_key")
        if sealed and _vault() and coach_claude.available():
            key = _vault().decrypt(sealed)
            reader = coach_claude.reader(key, db.list_coach_messages()) if key else None
        reply = coach.chat(speediance_client, db, msg, reader=reader)
        db.add_coach_message("user", msg)
        saved = db.add_coach_message("assistant", reply["reply"], metadata={"ops": reply["ops"], "source": reply["source"]})
        if any(o["op"] == "note" for o in reply["ops"]):
            _push_later()
        return jsonify({"reply": reply, "message": saved})

    @bp.route("/coach/plan/save", methods=["POST"])
    def coach_save():
        """Save the plan to Speediance as normal workouts, on their days."""
        return jsonify(coach.Coach(services.need_account(speediance_client), db).push())

    @bp.route("/coach/memory", methods=["PUT"])
    def coach_memory():
        """Change what the coach remembers."""
        return jsonify({"memory": coach.set_memory(db, _body())})

    @bp.route("/coach/key", methods=["PUT", "DELETE"])
    def coach_key():
        """Turn on Claude with your own API key, or turn it off."""
        key = str(_body().get("key") or "").strip() if request.method == "PUT" else ""
        if request.method == "PUT" and (not _vault() or not key.startswith("sk-ant-")):
            raise ValueError("That does not look like a Claude API key. It starts with sk-ant-.")
        db.set_setting("claude_key", _vault().encrypt(key) if key else None)
        return jsonify({"on": bool(key)})

    # --- Personal API tokens ---

    @bp.route("/tokens", methods=["GET"])
    def list_tokens():
        return jsonify({"tokens": db.list_api_tokens()})

    @bp.route("/tokens", methods=["POST"])
    def create_token():
        data = request.get_json(force=True, silent=True) or {}
        kind = data.get("kind")
        scopes = TOKEN_KINDS.get(kind) if kind else data.get("scopes") or TOKEN_KINDS["full"]
        if not scopes or not set(scopes) <= {"read", "write", "calendar", "link"}:
            raise ValueError("kind must be one of: " + ", ".join(TOKEN_KINDS))
        token = db.create_api_token(str(data.get("label") or "Token")[:60], scopes)
        root = os.environ.get("OPENGM_PUBLIC_URL", "").rstrip("/") or request.host_url.rstrip("/") + request.script_root
        if "calendar" in scopes:
            token["url"] = f"{root}/api/v1/calendar.ics?token={token['token']}"
        elif "link" in scopes:
            token["url"] = f"{root}/mcp/t/{token['token']}"
        else:
            token["mcp_url"] = f"{root}/mcp"
        return jsonify(token), 201

    @bp.route("/tokens/<int:token_id>", methods=["DELETE"])
    def revoke_token(token_id: int):
        ok = db.revoke_api_token(token_id)
        return (jsonify({"revoked": True}), 200) if ok else (jsonify({"error": "Not found"}), 404)

    # --- Offline Voice Parser & Direct Wi-Fi Helper Bridge ---

    @bp.route("/voice/parse", methods=["POST"])
    def parse_voice():
        data = request.get_json(force=True, silent=True) or {}
        result = parser.parse(
            data.get("utterance", ""),
            mode=data.get("mode", "free_lift"),
            wake_word_enabled=bool(data.get("wake_word_enabled", False)),
            wake_word=data.get("wake_word"),
            band_keyword=data.get("band_keyword"),
            custom_phrases=data.get("custom_phrases") or db.get_setting("custom_phrases", {}),
            default_unit=data.get("unit", "lbs"),
            ring_mode=bool(data.get("ring_mode", False)),
            predefined_guided=bool(data.get("predefined_guided", True)),
            guided_pilates=bool(data.get("guided_pilates", True)),
        )
        return jsonify(result)

    @bp.route("/helper/config", methods=["GET"])
    def get_helper_cfg():
        cfg = dict(db.get_setting("helper", {}) or {})
        has_token = bool(cfg.get("token"))
        cfg["token"] = "***configured***" if has_token else ""
        cfg["last_push"] = db.get_setting("helper_last_push")
        return jsonify(cfg)

    @bp.route("/helper/config", methods=["PUT"])
    def put_helper_cfg():
        data = request.get_json(force=True, silent=True) or {}
        existing = db.get_setting("helper", {}) or {}
        updated = {
            "host": data.get("host", existing.get("host", "127.0.0.1")),
            "port": int(data.get("port", existing.get("port", 8765))),
            "token": data["token"] if "token" in data and data["token"] != "***configured***" else existing.get("token", ""),
            "model": data.get("model", existing.get("model", "gm1")),
            "firmware": data.get("firmware", existing.get("firmware", "3.16")),
            "auto_extra_weight": data.get("auto_extra_weight", existing.get("auto_extra_weight", {"enabled": False})),
        }
        db.set_setting("helper", updated)
        return jsonify({"saved": True, "host": updated["host"], "port": updated["port"], "model": updated["model"], "firmware": updated["firmware"]})

    @bp.route("/helper/state", methods=["GET"])
    def helper_state():
        try:
            return jsonify(_helper_client().get_state())
        except Exception as exc:
            return jsonify({"error": f"Helper unreachable: {exc}"}), 502

    @bp.route("/helper/command", methods=["POST"])
    def helper_command():
        data = request.get_json(force=True, silent=True) or {}
        try:
            if data.get("type") == "tap":
                return jsonify(_helper_client().send_tap(data["nx"], data["ny"]))
            return jsonify(_helper_client().send_command(data.get("action", ""), data.get("params") or {}))
        except Exception as exc:
            return jsonify({"error": f"Helper unreachable: {exc}"}), 502

    @bp.route("/helper/notes/sync", methods=["POST"])
    def helper_sync_notes():
        """Send notes, setup and history to the Gym Monster now."""
        try:
            return jsonify(_push_to_machine(db, speediance_client))
        except Exception as exc:
            return jsonify({"error": f"Helper unreachable: {exc}", "notes_count": len(db.get_notes_map())}), 502

    @bp.route("/helper/payload", methods=["GET"])
    def helper_payload():
        """Everything the Gym Monster overlay shows, for a phone to pass on when this server cannot reach the machine."""
        return jsonify(history.machine_context(speediance_client, db, _unit()))

    @bp.route("/helper/overlays", methods=["GET", "PUT"])
    def helper_overlays():
        """Which overlays the Gym Monster shows."""
        try:
            return jsonify(_helper_client().set_overlays(_body()) if request.method == "PUT" else _helper_client().get_overlays())
        except Exception as exc:
            return jsonify({"error": f"Helper unreachable: {exc}"}), 502

    @bp.route("/helper/auto-extra-weight", methods=["POST"])
    def helper_auto_extra_weight():
        data = request.get_json(force=True, silent=True) or {}
        cfg = db.get_setting("helper", {}) or {}
        aew_cfg = data.get("config") or cfg.get("auto_extra_weight") or {}
        if "main_weight" in data:
            return jsonify(
                compute_auto_extra_weight(float(data["main_weight"]), data.get("implement", "barbell"), aew_cfg)
            )
        cfg["auto_extra_weight"] = aew_cfg
        db.set_setting("helper", cfg)
        try:
            res = _helper_client().set_auto_extra_weight(aew_cfg)
            return jsonify({"saved": True, "helper": res})
        except Exception as exc:
            return jsonify({"saved": True, "helper_error": str(exc)})

    return bp
