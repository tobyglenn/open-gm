from flask import Flask, g, render_template, request, redirect, session, url_for, flash, jsonify, send_from_directory, Response
import accounts
import services
from api_client import SpeedianceAuthError
from api_v1 import create_api_v1_blueprint
from debug_routes import init_debug
from community import open_community
from mcp_server import register_http
import ipaddress
import json
import os
import socket
import sys
import webbrowser
from threading import Timer, Thread
import requests
try:
    import tkinter as tk
    from tkinter import scrolledtext
except Exception:
    tk = None
    scrolledtext = None
from urllib.parse import urlparse

# Determine if running as a script or frozen exe (PyInstaller)
if getattr(sys, 'frozen', False):
    # If frozen, use the temporary folder created by PyInstaller
    base_dir = sys._MEIPASS
    template_folder = os.path.join(base_dir, 'templates')
    static_folder = os.path.join(base_dir, 'static')
    app = Flask(__name__, template_folder=template_folder, static_folder=static_folder)
else:
    # If running as script, use default paths
    app = Flask(__name__)

all_accounts = accounts.install(app)
# These two point at whichever account the current request belongs to.
client = accounts.client_proxy
gm_store = accounts.store_proxy
app.extensions["opengm_community"] = open_community(accounts.data_dir(), all_accounts.key)
app.register_blueprint(init_debug(client))
app.register_blueprint(create_api_v1_blueprint(client, gm_store))
register_http(app, client, gm_store)


@app.context_processor
def _page_basics():
    """`base` goes in front of every address in a page, so the app also works below a path such as /opengm."""
    return {"base": request.script_root, "hosted": accounts.hosted(), "signed_in": bool(client.credentials.get("token")),
            "secure_phone": bool(app.extensions.get("opengm_transport")) and accounts.on_this_computer(),
            "local_owner": not accounts.hosted() and accounts.on_this_computer(), "session_revision": client.session_revision}


def _prefs(kind):
    try:
        return [p["exercise_id"] for p in gm_store.list_exercise_prefs() if p[kind]]
    except PermissionError:
        return []


def _is_auth_error(error):
    return isinstance(error, SpeedianceAuthError) or str(error) == "Unauthorized"

# --- Media Caching Logic ---
# Define local cache path
# Use base_dir to ensure it works in exe mode (though usually we want cache outside the temp exe folder)
# For the cache, we actually want it next to the executable, not inside the temp folder
if getattr(sys, 'frozen', False):
    # If exe, store cache next to the exe file
    current_dir = os.path.dirname(sys.executable)
else:
    current_dir = app.root_path
    
CACHE_ROOT = os.path.join(current_dir, 'static', 'media_cache')
if os.environ.get("OPENGM_DATA_DIR"):  # the program's own folder may be read-only, as it is inside the Mac app
    CACHE_ROOT = os.path.join(accounts.data_dir(), 'media_cache')

def get_cache_path(url):
    """Determines local path and subfolder based on URL extension."""
    parsed = urlparse(url)
    filename = os.path.basename(parsed.path)
    if not filename: return None, None

    ext = os.path.splitext(filename)[1].lower()
    if ext in ['.jpg', '.jpeg', '.png', '.gif', '.webp']:
        subfolder = 'images'
    elif ext in ['.mp4', '.mov', '.webm']:
        subfolder = 'videos'
    elif ext in ['.mp3', '.wav', '.aac']:
        subfolder = 'audio'
    else:
        subfolder = 'misc'
    
    return os.path.join(CACHE_ROOT, subfolder, filename), subfolder

@app.template_filter('local_cache')
def local_cache_filter(url, force=False):
    """Jinja filter to rewrite remote URLs to local proxy URLs."""
    if not url: return ""
    if accounts.hosted(): return url  # one person's cache is no use to a server full of people
    
    # Check if file exists locally
    local_path, _ = get_cache_path(url)
    if local_path and os.path.exists(local_path):
        return url_for('media_proxy', url=url)
    
    # If forced (e.g. on detail page), use proxy to trigger download
    if force:
        return url_for('media_proxy', url=url)
    
    # If not cached and not forced, return original URL to let browser fetch directly
    return url

def _is_public_media(url):
    """Stops this address from being used to reach devices on the home network."""
    parsed = urlparse(url)
    if parsed.scheme not in ('http', 'https') or not parsed.hostname or (get_cache_path(url)[1] or 'misc') == 'misc':
        return False
    try:
        found = {ipaddress.ip_address(i[4][0].split('%')[0]) for i in socket.getaddrinfo(parsed.hostname, None)}
    except (OSError, ValueError):
        return False
    return bool(found) and all(a.is_global for a in found)

@app.route('/media_proxy')
def media_proxy():
    """Downloads and serves media files locally."""
    remote_url = request.args.get('url')
    if not remote_url:
        return "No URL provided", 400
    if accounts.hosted() or not _is_public_media(remote_url):
        return "Only pictures, videos and sounds from public addresses can be cached.", 400

    local_path, subfolder = get_cache_path(remote_url)

    filename = os.path.basename(local_path)

    # Serve from cache if exists
    if os.path.exists(local_path):
        size = os.path.getsize(local_path)
        print(f"[CACHE HIT] Served {filename} from disk. Saved {size/1024:.2f} KB of CDN traffic.")
        return send_from_directory(os.path.dirname(local_path), filename)

    # Download if missing
    try:
        # Ensure directory exists
        os.makedirs(os.path.dirname(local_path), exist_ok=True)
        
        # Stream download
        print(f"[CACHE MISS] Downloading {filename} from CDN...")
        resp = requests.get(remote_url, stream=True, timeout=10, allow_redirects=False)
        if resp.status_code == 200:
            with open(local_path, 'wb') as f:
                for chunk in resp.iter_content(chunk_size=8192):
                    f.write(chunk)
            
            size = os.path.getsize(local_path)
            print(f"[DOWNLOAD] Saved {filename} ({size/1024:.2f} KB) to cache.")
            return send_from_directory(os.path.dirname(local_path), filename)
        else:
            # If download fails, redirect to original URL
            print(f"[ERROR] Failed to download {remote_url} (Status {resp.status_code})")
            return redirect(remote_url)
    except Exception as e:
        print(f"[ERROR] Cache download failed for {remote_url}: {e}")
        return redirect(remote_url)

@app.route('/')
def index():
    if not client.credentials.get("token"):
        return redirect(url_for('settings'))

    try:
        workouts = client.get_user_workouts()
        # Keep pinned plans first, then the most recently created workouts.
        workouts.sort(key=lambda w: (not w.get("pinned"), -int(w.get("id") or 0)))
    except Exception as e:
        if _is_auth_error(e):
            client.logout()
            flash("Session expired. Please login again.", "error")
            return redirect(url_for('settings'))
        flash(f"Error loading workouts: {e}", "error")
        workouts = []

    unit = client.credentials.get('unit', 0)
    return render_template('index.html', workouts=workouts, unit=unit)

@app.route('/settings', methods=['GET', 'POST'])
def settings():
    if request.method == 'POST':
        if accounts.hosted() or not accounts.on_this_computer():
            return "Manual sign-in is available on the local computer only.", 403
        candidate = all_accounts.guest().client
        user_id = request.form.get('user_id', '').strip()
        token = request.form.get('token', '').strip()
        if not user_id or not token:
            flash("Enter your Speediance user ID and session token.", "error")
            return redirect(url_for('settings'))
        candidate.update_settings(user_id=user_id, token=token, region=request.form.get('region', 'Global'))
        try:
            candidate.get_user_workouts()
        except Exception:
            flash("Speediance could not verify this sign-in. Your previous settings are unchanged.", "error")
            return redirect(url_for('settings'))
        g.account = all_accounts.use_local_login(candidate)
        flash("Connected to Speediance.", "success")
        return redirect(url_for('index'))
    
    creds = dict(client.credentials)
    # Ensure new fields exist for older configs
    if 'owned_accessories' not in creds:
        creds['owned_accessories'] = []
    if 'owned_devices' not in creds:
        creds['owned_devices'] = []
    accessories = []
    if creds.get('token'):
        try:
            accessories = client.get_accessories()
        except Exception as e:
            flash(f"Error loading accessories: {e}", "error")
    creds["token"] = bool(creds.get("token"))
    return render_template('settings.html', creds=creds, accessories=accessories)

@app.route('/settings/custom_instruction', methods=['POST'])
def update_custom_instruction():
    data = request.json
    instruction = data.get('instruction', '')
    
    client.update_settings(custom_instruction=instruction)
    return jsonify({"status": "success"})

@app.route('/settings/unit', methods=['POST'])
def update_unit():
    unit = request.form.get('unit')
    if not client.credentials.get("token") or unit not in ("0", "1"):
        flash("Sign in and select kilograms or pounds.", "error")
        return redirect(url_for('settings'))
    success, msg = client.update_unit(unit)
    if success:
        flash("Unit preference updated!", "success")
    else:
        flash(f"Error updating unit: {msg}", "error")
    return redirect(url_for('settings'))

@app.route('/settings/accessories', methods=['POST'])
def update_accessories():
    selected = request.form.getlist('accessories')
    owned = [int(x) for x in selected]
    client.update_settings(owned_accessories=owned)
    flash("Accessory settings updated!", "success")
    return redirect(url_for('settings'))

@app.route('/settings/owned_devices', methods=['POST'])
def update_owned_devices():
    selected = request.form.getlist('owned_devices')
    owned = [int(x) for x in selected]
    client.update_settings(owned_devices=owned)
    flash("Owned devices updated!", "success")
    return redirect(url_for('settings'))

@app.route('/login', methods=['POST'])
def login():
    email = request.form.get('email')
    password = request.form.get('password')
    region = request.form.get('region', 'Global')
    
    if not email or not password:
        flash("Email and password required", "error")
        return redirect(url_for('settings'))
    
    if accounts.hosted() and accounts.too_many_attempts(request.remote_addr):
        flash("Too many attempts. Wait ten minutes and try again.", "error")
        return redirect(url_for('settings'))

    account, message = all_accounts.sign_in(email.strip(), password, region)
    if account:
        g.account = account
        if accounts.hosted():
            session.clear()
            session["uid"] = account.id
            session.permanent = True
        flash("Login successful!", "success")
        return redirect(url_for('index'))
    flash(message, "error")
    return redirect(url_for('settings'))

@app.route('/logout', methods=['POST'])
def logout():
    if accounts.hosted():
        session.clear()  # this browser only; tokens and calendar feeds work until they are revoked
    else:
        client.logout()
        gm_store.set_setting("signed_out", True)  # a paired phone must not quietly sign this computer in again
    flash("Logged out successfully", "success")
    return redirect(url_for('settings'))

@app.route('/account/delete', methods=['POST'])
def delete_account():
    """Hosted servers only: removes the stored sign-in, history, notes, tokens and shared items."""
    if not accounts.hosted() or request.form.get('confirm') != 'DELETE':
        flash("Type DELETE to confirm.", "error")
        return redirect(url_for('settings'))
    app.extensions["opengm_community"].remove_all(g.account.id)
    all_accounts.delete(g.account.id)
    session.clear()
    g.account = None
    flash("Everything kept here for your account was deleted. Your Speediance account itself was not changed.", "success")
    return redirect(url_for('settings'))

@app.route('/unlock', methods=['GET', 'POST'])
def unlock():
    """Lets another device on the network open the pages, once, with a token made on the computer that runs the app."""
    if accounts.hosted():
        return redirect(url_for('settings'))
    if request.method == 'POST':
        if accounts.too_many_attempts(request.remote_addr):
            flash("Too many attempts. Wait ten minutes and try again.", "error")
            return redirect(url_for('unlock'))
        account, token = all_accounts.from_token((request.form.get('token') or '').strip())
        if token and "write" in token["scopes"] and "link" not in token["scopes"]:
            prefix = next((t["token_prefix"] for t in account.store.list_api_tokens() if t["id"] == token["id"]), "")
            session["hub_token"] = f"{token['id']}:{prefix}"
            session.permanent = True
            return redirect(url_for('index'))
        flash("That token is not valid. Create a full-access token in the hub on the computer that runs Open Manager.", "error")
    return render_template('unlock.html')

@app.route('/settings/preload', methods=['POST'])
def preload_assets():
    """Streamed response that downloads all assets."""
    if not client.credentials.get("token"): return "Unauthorized", 401
    if accounts.hosted() or not accounts.on_this_computer(): return "Only available on the local computer.", 404
    speediance = client._get_current_object()  # the download goes on after this request ends

    def download_url(url):
        if not url or not url.startswith('http'): return "Skipped (Invalid URL)"
        
        local_path, subfolder = get_cache_path(url)
        if not local_path: return "Skipped (Path error)"
        
        if os.path.exists(local_path) and os.path.getsize(local_path) > 0:
            return "Skipped (Already exists)"
            
        try:
            os.makedirs(os.path.dirname(local_path), exist_ok=True)
            resp = requests.get(url, stream=True, timeout=20)
            if resp.status_code == 200:
                with open(local_path, 'wb') as f:
                    for chunk in resp.iter_content(chunk_size=8192):
                        f.write(chunk)
                return "Downloaded"
            else:
                return f"Failed (Status {resp.status_code})"
        except Exception as e:
            return f"Error: {e}"

    def extract_urls_from_exercise(ex):
        urls = set()
        if ex.get('img'): urls.add(ex['img'])
        
        # Variants
        for variant in ex.get('actionLibraryList', []):
            if variant.get('videoPath'): urls.add(variant['videoPath'])
            if variant.get('leftVideo'): urls.add(variant['leftVideo'])
            if variant.get('rightVideo'): urls.add(variant['rightVideo'])
            if variant.get('endVideo'): urls.add(variant['endVideo'])
            
            if variant.get('startVideo'):
                for v in variant['startVideo'].split(','):
                    if v.strip(): urls.add(v.strip())
            
            if variant.get('coach', {}).get('avatar'):
                urls.add(variant['coach']['avatar'])
                
            for key in ['actionNameVoice', 'completionTimeVoice', 'completionNumberVoice', 'goVoice', 'restConfigVoice']:
                if variant.get(key): urls.add(variant[key])
            
            for i in range(1, 7):
                key = f'guideVoice{i}'
                if variant.get(key): urls.add(variant[key])

        # Steps
        try:
            if ex.get('showDetails'):
                steps = json.loads(ex['showDetails'])
                for step in steps:
                    if step.get('img'): urls.add(step['img'])
        except:
            pass
        return urls

    def generate():
        yield "Starting deep discovery and download of assets...\n"
        yield "This process fetches full details for every exercise to ensure no video is missed.\n"
        yield "It may take several minutes. Please do not close this tab.\n\n"
        
        # 1. Accessories
        yield "--- Processing Accessories ---\n"
        try:
            accessories = speediance.get_accessories()
            for acc in accessories:
                if acc.get('img'): 
                    res = download_url(acc['img'])
                    yield f"Accessory {acc.get('name', 'Unknown')}: {res}\n"
        except Exception as e:
            yield f"Error scanning accessories: {e}\n"

        # 2. Library
        yield "\n--- Processing Exercise Library ---\n"
        try:
            # Get the list of groups first
            library_groups = speediance.get_library()
            total_groups = len(library_groups)
            
            for i, group in enumerate(library_groups):
                group_id = group.get('id')
                group_title = group.get('title', f'ID {group_id}')
                yield f"[{i+1}/{total_groups}] Processing: {group_title} ... "
                
                # Fetch FULL details for this exercise group
                # This ensures we get all variants and videos even if the list endpoint was incomplete
                try:
                    detail = speediance.get_exercise_detail(group_id)
                    if not detail:
                        yield "Failed to fetch details.\n"
                        continue
                        
                    urls = extract_urls_from_exercise(detail)
                    yield f"Found {len(urls)} assets.\n"
                    
                    for url in urls:
                        filename = os.path.basename(urlparse(url).path)
                        res = download_url(url)
                        if "Downloaded" in res:
                            yield f"    -> {filename}: {res}\n"
                            
                except Exception as e:
                    yield f"Error fetching details: {e}\n"
                    
        except Exception as e:
            yield f"Error scanning library: {e}\n"
        
        yield "\nDone! All assets have been processed."

    return Response(generate(), mimetype='text/plain')

@app.route('/api/stats/<int:group_id>')
def api_stats(group_id):
    """Returns user statistics for a specific exercise."""
    if not client.credentials.get("token"): 
        return jsonify({"error": "Unauthorized"}), 401
    
    try:
        # Fetch stats using the client
        result = client.get_user_action_stats(group_id)
        return jsonify(result)
    except Exception as e:
        return jsonify({"error": str(e)}), 500

@app.route('/library')
def library():
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    try:
        exercises = client.get_library()
        accessories = client.get_accessories()
        categories = client.get_categories()
    except Exception as e:
        if _is_auth_error(e):
            client.logout()
            flash("Session expired. Please login again.", "error")
            return redirect(url_for('settings'))
        flash(f"Error loading library: {e}", "error")
        exercises = []
        accessories = []
        categories = []

    accessory_map = {str(acc['id']): acc['name'] for acc in accessories}
    
    # Enrich exercises with equipment names
    for ex in exercises:
        acc_ids = str(ex.get('accessories', '')).split(',')
        names = [accessory_map.get(aid, 'Standard') for aid in acc_ids if aid]
        ex['equipment_name'] = ', '.join(names) if names else 'Standard'
        
    owned_accessories = client.credentials.get('owned_accessories', [])
    owned_devices = client.credentials.get('owned_devices', [])
    return render_template(
        'library.html',
        exercises=exercises,
        categories=categories,
        device_type=client.device_type,
        allow_monster_moves=client.allow_monster_moves,
        owned_accessories=owned_accessories,
        owned_devices=owned_devices,
        favorites=_prefs('is_favorite'),
        hidden=_prefs('is_hidden'),
    )

@app.route('/library/refresh', methods=['POST'])
def refresh_library():
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    
    try:
        refreshed = client.refresh_library()
        flash(f"Updated {len(refreshed)} exercises.", "success")
    except Exception:
        flash("Could not refresh the library. Your previous copy is still available.", "error")
    return redirect(url_for('library'))

@app.route('/exercise/<int:ex_id>')
def exercise_detail(ex_id):
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    
    # 1. Load details
    detail = client.get_exercise_detail(ex_id)
    if not detail:
        flash("This exercise is no longer available in your Speediance library.", "error")
        return redirect(url_for("library"))
    
    # 2. Resolve accessories (IDs -> Objects with Image/Name)
    all_accessories = client.get_accessories()
    required_ids = str(detail.get('accessories') or '').split(',')
    
    mapped_accessories = []
    for acc in all_accessories:
        # Check if the ID is in the required list
        if str(acc['id']) in required_ids:
            mapped_accessories.append(acc)
            
    # 3. "showDetails" is a JSON string in the API response, we need to parse it
    # Format: [{"context": "Text...", "img": "url..."}, ...]
    try:
        if detail.get('showDetails'):
            detail['steps'] = json.loads(detail['showDetails'])
        else:
            detail['steps'] = []
    except Exception as e:
        print(f"JSON Parse Error: {e}")
        detail['steps'] = []

    return render_template('exercise_detail.html', ex=detail, accessories=mapped_accessories)

@app.route('/api/exercise/<int:ex_id>')
def api_exercise_detail(ex_id):
    """Returns details as JSON for the frontend (dropdowns)"""
    if not client.credentials.get("token"): 
        return jsonify({"error": "Unauthorized"}), 401
    
    try:
        # Uses the existing cache/request
        detail = client.get_exercise_detail(ex_id)
        return jsonify(detail) if detail else (jsonify({"error": "This exercise is no longer available."}), 404)
    except Exception as e:
        if _is_auth_error(e):
            return jsonify({"error": str(e)}), 401
        return jsonify({"error": str(e)}), 500

@app.route('/api/workout/<code>')
def api_workout_detail(code):
    """Returns workout detail as JSON (used for bulk export)."""
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401
    try:
        detail = client.get_workout_detail(code)
        return jsonify(detail)
    except Exception as e:
        if _is_auth_error(e):
            return jsonify({"error": str(e)}), 401
        return jsonify({"error": str(e)}), 500

@app.route('/api/calendar')
def api_calendar():
    """Returns calendar data for a specific month."""
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401
    
    date_str = request.args.get('date')
    if not date_str:
        return jsonify({"error": "Missing date parameter"}), 400
        
    try:
        data = client.get_calendar_month(date_str)
        return jsonify(data)
    except Exception as e:
        if _is_auth_error(e):
            return jsonify({"error": str(e)}), 401
        return jsonify({"error": str(e)}), 500

@app.route('/api/schedule', methods=['POST'])
def api_schedule():
    """Schedules or unschedules a workout."""
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401

    data = request.json
    date_str = data.get('date')
    template_code = data.get('templateCode')
    status = data.get('status')

    if not date_str or not template_code or status is None:
        return jsonify({"error": "Missing parameters"}), 400

    try:
        if str(status) not in {"0", "1"}:
            raise ValueError("Choose schedule or remove.")
        result = services.schedule(client, date_str, template_code, str(status) == "1")
        return jsonify({"success": result["saved"]})
    except ValueError as exc:
        return jsonify({"success": False, "error": str(exc)}), 400
    except Exception as e:
        if _is_auth_error(e):
            return jsonify({"error": str(e)}), 401
        return jsonify({"error": str(e)}), 500

@app.route('/api/schedule_course', methods=['POST'])
def api_schedule_course():
    """Change a single official workout after checking this account and booking."""
    from datetime import date
    if not client.credentials.get("token"):
        return _browse_sign_in()
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return jsonify(error="Choose a workout and a date."), 400
    number = _browse_id(data.get("courseId"))
    status = data.get("status")
    if not number or str(status) not in ("1", "0"):
        return jsonify(error="Choose a workout and an explicit calendar action."), 400
    try:
        day = services.as_day(data.get("date"))
    except ValueError:
        return jsonify(error="Choose a valid calendar date."), 400
    if day != data.get("date") or day < date.today().isoformat():
        return jsonify(error="Choose today or a future date."), 400

    revision = request.headers.get("X-OpenGM-Session")
    adding = str(status) == "1"
    sent = False
    try:
        # Serialize a double click with its calendar check. A sign-in, sign-out
        # or unit change must not switch the target account during this action.
        with client._settings_lock:
            if revision != client.session_revision:
                return _browse_changed()
            detail = client.get_course_detail(number) if adding else {}
            if adding:
                blocked = _browse_blocked(detail)
                if blocked:
                    return blocked
                if not detail.get("courseTitle") or data.get("title", detail["courseTitle"]) != detail["courseTitle"]:
                    return jsonify(error="The workout changed. Reopen it before scheduling."), 409
            month = client.get_calendar_month(day[:7])
            if revision != client.session_revision:
                return _browse_changed()
            plans = [p for d in month if str(d.get("date"))[:10] == day for p in d.get("trainingPlanList") or []]
            # An unrelated custom template, a program or completed training
            # must never be used as authority to remove an official workout.
            booked = any((_browse_id(p.get("courseId")) == number or
                          (adding and detail.get("code") and p.get("code") == detail["code"]))
                         and services._flag(p.get("isReservation")) and not p.get("exclusivePlanId")
                         and not services._finished(p, day, date.today().isoformat()) for p in plans)
            if booked and adding:
                return jsonify(success=True, already=True)
            if not booked and not adding:
                return jsonify(error="This booking could not be verified. Check the Speediance calendar."), 409
            sent = True
            saved = client.schedule_course(day, int(number), int(adding))
            if saved is True or type(saved) is int and saved == 1:
                return jsonify(success=True)
    except Exception as exc:
        if not sent or _is_auth_error(exc):
            return _browse_error(exc)
    # No replay after ambiguous write failures, including a dropped response.
    return jsonify(error="Speediance did not confirm the change. Check the calendar before trying again."), 502


@app.route('/history')
def history_page():
    if not client.credentials.get("token"):
        return redirect(url_for('settings'))
    unit = client.credentials.get('unit', 0)
    return render_template('history.html', unit=unit)

@app.route('/api/history')
def api_history():
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401
    start = request.args.get('start')
    end = request.args.get('end')
    if not start or not end:
        return jsonify({"error": "Missing start/end parameters"}), 400
    try:
        start, end = services.as_day(start), services.as_day(end)
        if start > end:
            raise ValueError("Choose a start date on or before the end date.")
        records = [r for r in client.get_training_records(start, end) if r.get("trainingId")]
        # The report endpoint also returns non-workout health events without
        # a training ID. Totals here must agree with the visible session list.
        stats = {field: sum(float(r.get(field) or 0) for r in records)
                 for field in ("trainingTime", "calorie", "totalCapacity")}
        return jsonify({"records": records, "stats": stats})
    except ValueError as exc:
        return jsonify({"error": str(exc)}), 400
    except Exception as e:
        if _is_auth_error(e):
            return jsonify({"error": str(e)}), 401
        return jsonify({"error": str(e)}), 500

@app.route('/api/history/detail/<int:training_id>')
def api_history_detail(training_id):
    """Returns detailed info for a completed training session."""
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401
    training_type = request.args.get('type', 'custom')  # 'course' or 'custom'
    try:
        detail = client.get_training_detail(training_id, training_type)
        session_info = client.get_training_session_info(training_id)
        return jsonify({"detail": detail, "session": session_info})
    except Exception as e:
        if _is_auth_error(e):
            return jsonify({"error": str(e)}), 401
        return jsonify({"error": str(e)}), 500

@app.route('/debug/last_response')
def debug_last_response():
    """Returns the last API request/response info for debugging."""
    return jsonify(client.last_debug_info)

@app.route('/browse')
def browse_page():
    if not client.credentials.get("token"):
        return redirect(url_for('settings'))
    unit = client.credentials.get('unit', 0)
    owned_accessories = client.credentials.get('owned_accessories', [])
    owned_devices = client.credentials.get('owned_devices', [])
    return render_template('browse.html', unit=unit, owned_accessories=owned_accessories, owned_devices=owned_devices)

def _browse_sign_in():
    return jsonify(error="Sign in to Speediance in Settings."), 401


def _browse_changed():
    return jsonify(error="The account or weight unit changed. Reload the page."), 409


def _browse_error(exc):
    # Upstream exceptions can include URLs or account details. Only return
    # local messages, and distinguish a removed resource from a bad connection.
    if _is_auth_error(exc):
        return _browse_sign_in()
    if (str(getattr(exc, "api_code", "")) == "100026" or getattr(exc, "http_status", None) in (404, 410)
            or str(exc) == "Resource has been removed."):
        return jsonify(error="Speediance has removed this item. Choose another one."), 410
    if getattr(exc, "http_status", None) == 403:
        return jsonify(error="Check your access to this item in the Speediance app."), 403
    return jsonify(error="Speediance could not load this information. Try again."), 502


def _browse_blocked(detail):
    if any(services._flag(detail.get(k)) for k in ("isDeprecated", "delFlag")):
        return jsonify(error="This item is no longer available on Speediance."), 410
    # The program index reports false even for accessible plans. Check only
    # the selected item's authoritative detail before exposing its contents.
    if not services._flag(detail.get("isPermission")):
        return jsonify(error="Open the Speediance app to check access to this item."), 403
    return None


def _browse_id(value):
    text = str(value)
    return text if (text.isascii() and text.isdigit() and len(text) <= 19 and not text.startswith("0")
                    and int(text) < 2**63) else None


def _browse_image(value):
    if not isinstance(value, str) or len(value) > 2048 or "\\" in value:
        return ""
    try:
        parts = urlparse(value)
        host = parts.hostname or ""
        if (parts.scheme == "https" and host.endswith(".speediance.com") and host.isascii()
                and parts.netloc.lower() == host and not parts.query and not parts.fragment):
            return value
    except ValueError:
        pass
    return ""


def _browse_fields(row, keys):
    return {key: row[key] for key in keys.split() if isinstance(row.get(key), (str, int, float))}


def _browse_rows(row, key):
    values = row.get(key) or []
    return [v for v in values if isinstance(v, dict)] if isinstance(values, list) else []


def _browse_card(row):
    # IDs are strings on the wire so JavaScript cannot round large IDs.
    card = _browse_fields(row, "courseTitle name description durationMinute difficultyId deviceType accessories "
                               "isUseDevice isMyFavorites isNew isHot weekCount weekTrainingFrequency categoryName")
    card["id"] = _browse_id(row.get("id"))
    card["inactive"] = any(services._flag(row.get(k)) for k in ("isDeprecated", "delFlag", "status"))
    for key in ("categoryList", "tagList"):
        card[key] = [_browse_fields(tag, "categoryName name") for tag in _browse_rows(row, key)]
    for key in ("coverImg", "courseImg", "appShortBackgroundImage"):
        image = _browse_image(row.get(key))
        if image:
            card[key] = image
    return card


def _browse_detail(detail, program):
    blocked = _browse_blocked(detail)
    if blocked:
        return blocked
    card = _browse_card(detail)
    if not card["id"] or not card.get("name" if program else "courseTitle"):
        return jsonify(error="Speediance returned incomplete details. Try again."), 502
    if program:
        weeks = []
        for week in _browse_rows(detail, "exclusivePlanWeekList"):
            days = []
            for day in _browse_rows(week, "exclusivePlanDayList"):
                courses = [_browse_card(c) for c in _browse_rows(day, "courseList")]
                days.append({**_browse_fields(day, "day"), "courseList": courses})
            weeks.append({**_browse_fields(week, "week"), "exclusivePlanDayList": days})
        return jsonify(**card, exclusivePlanWeekList=weeks)
    exercises = []
    for row in _browse_rows(detail, "actionLibraryList"):
        if "isPermission" in row and not services._flag(row["isPermission"]):
            exercises.append({"restricted": True})
            continue
        item = _browse_fields(row, "title setsAndReps completionMethod selectCompletionMethod recommendedWeight "
                                   "burningTimes isLeftRight dataStatType mainMuscleGroupName")
        item["img"] = _browse_image(row.get("img"))
        item["mainMuscleGroupList"] = [_browse_fields(m, "categoryName") for m in _browse_rows(row, "mainMuscleGroupList")]
        exercises.append(item)
    return jsonify(**card, **_browse_fields(detail, "estimatedCalorie estimatedCapacity courseContext"), actionLibraryList=exercises)


def _browse_catalog(program, number=None):
    if not client.credentials.get("token"):
        return _browse_sign_in()
    revision = client.session_revision
    if request.headers.get("X-OpenGM-Session", revision) != revision:
        return _browse_changed()
    try:
        if number is not None:
            if not _browse_id(number):
                return jsonify(error="Choose a valid item."), 400
            detail = client.get_program_detail(number) if program else client.get_course_detail(number)
            if revision != client.session_revision:
                return _browse_changed()
            return _browse_detail(detail, program)
        page = request.args.get("page", "1")
        if not _browse_id(page) or int(page) > 100:
            return jsonify(error="Choose a valid page."), 400
        page = int(page)
        # Keep the original all-workouts endpoint. The web view requests one
        # page at a time so a later outage never erases the first page.
        aggregate = not program and "page" not in request.args
        cards = {}
        while True:
            before = len(cards)
            rows = client.get_programs_page(page, 200) if program else client.get_courses_page(page, 200)
            if revision != client.session_revision:
                return _browse_changed()
            for row in rows:
                card = _browse_card(row)
                if card["id"] and card.get("name" if program else "courseTitle"):
                    cards.setdefault(card["id"], card)
            if rows and not cards:
                return jsonify(error="Speediance returned incomplete catalog data. Try again."), 502
            more = len(rows) == 200 and len(cards) > before and page < 100
            if not aggregate or not more or page >= 19:
                break
            page += 1
        return jsonify({"programs" if program else "courses": list(cards.values()), "page": page, "hasMore": more})
    except Exception as exc:
        return _browse_error(exc)


@app.route('/api/browse/courses')
def api_browse_courses():
    return _browse_catalog(False)


@app.route('/api/browse/course/<int:course_id>')
def api_browse_course_detail(course_id):
    return _browse_catalog(False, course_id)


@app.route('/api/browse/programs')
def api_browse_programs():
    return _browse_catalog(True)


@app.route('/api/browse/program/<int:plan_id>')
def api_browse_program_detail(plan_id):
    return _browse_catalog(True, plan_id)


@app.route('/edit/<string:code>')  # HERE: string instead of int
def edit(code):
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    
    try:
        # Load workout details via code
        workout = client.get_workout_detail(code)
        library = client.get_library()
        categories = client.get_categories()
    except Exception as e:
        if _is_auth_error(e):
            client.logout()
            flash("Session expired. Please login again.", "error")
            return redirect(url_for('settings'))
        flash(f"Error loading data: {e}", "error")
        return redirect(url_for('index'))
    
    if not workout:
        flash("Could not load workout details.", "error")
        return redirect(url_for('index'))

    unit = client.credentials.get("unit", 0)
    custom_instruction = client.credentials.get("custom_instruction", "")
    return render_template(
        'create.html',
        library=library,
        existing_workout={"id": workout.get("id"), "name": workout.get("name"), **services.portable(workout, "lbs" if unit == 1 else "kg")},
        unit=unit,
        custom_instruction=custom_instruction,
        categories=categories,
        device_type=client.device_type,
        allow_monster_moves=client.allow_monster_moves,
        favorites=_prefs('is_favorite'),
        hidden=_prefs('is_hidden'),
        my_exercises=services.my_exercises(gm_store),
    )


@app.route('/create', methods=['GET', 'POST'])
def create():
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    
    if request.method == 'POST':
        data = request.get_json(silent=True)
        if not isinstance(data, dict) or not isinstance(data.get("exercises"), list) or not all(isinstance(x, dict) for x in data["exercises"]):
            return jsonify({"status": "error", "message": "Check the exercises in the workout."}), 400
        try:
            exercises = [{**x, "both_sides_listed": True} for x in data["exercises"]]
            template_id = int(data["id"]) if data.get("id") is not None else None
            result = services.create_workout(client, data.get("name"), exercises, template_id)
            return jsonify({"status": "success", **result})
        except (TypeError, ValueError) as e:
            return jsonify({"status": "error", "message": str(e)}), 400
        except Exception as e:
            if _is_auth_error(e):
                return jsonify({"status": "error", "message": "Session expired. Please login again."}), 401
            return jsonify({"status": "error", "message": str(e)}), 502

    try:
        library = client.get_library()
        categories = client.get_categories()
    except Exception as e:
        if _is_auth_error(e):
            client.logout()
            flash("Session expired. Please login again.", "error")
            return redirect(url_for('settings'))
        flash(f"Error loading workout builder data: {e}", "error")
        library = []
        categories = []

    unit = client.credentials.get("unit", 0)
    custom_instruction = client.credentials.get("custom_instruction", "")
    
    # HERE: We pass 'None' so the template knows: "No data to preload"
    # This has NO influence on the edit route, which sends its own data.
    return render_template(
        'create.html',
        library=library,
        existing_workout=None,
        unit=unit,
        custom_instruction=custom_instruction,
        categories=categories,
        device_type=client.device_type,
        allow_monster_moves=client.allow_monster_moves,
        favorites=_prefs('is_favorite'),
        hidden=_prefs('is_hidden'),
        my_exercises=services.my_exercises(gm_store),
    )

@app.route('/delete/<int:id>', methods=['POST'])
def delete(id):
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    try:
        if id not in {w.get("id") for w in client.get_user_workouts()}:
            flash("That workout is no longer in this account.", "error")
        else:
            client.delete_workout(id)
            if id in {w.get("id") for w in client.get_user_workouts()}:
                flash("Speediance still lists this workout. Refresh before trying again.", "error")
            else:
                flash("Workout deleted.", "info")
    except Exception:
        flash("Could not verify deletion. Check My Workouts before trying again.", "error")
    return redirect(url_for('index'))

@app.route('/gm-hub')
@app.route('/hub')
def gm_hub():
    return render_template('gm_hub.html')

@app.route('/progress')
def progress_page():
    return render_template('progress.html')

@app.route('/workout_history')
def workout_history():
    if not client.credentials.get("token"): return redirect(url_for('settings'))
    return render_template('workout_history.html')

@app.route('/api/workout_history', methods=['GET'])
def api_workout_history():
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401
    start = request.args.get('start')
    end = request.args.get('end')
    if not start or not end:
        return jsonify({"error": "Missing dates"}), 400

    try:
        data = client.get_training_history(start, end)
        return jsonify(data)
    except Exception as e:
        return jsonify({"error": str(e)}), 500

@app.route('/api/workout_history/detail/<int:record_id>')
def api_workout_history_detail(record_id):
    if not client.credentials.get("token"):
        return jsonify({"error": "Unauthorized"}), 401
    training_type = request.args.get('type', default=2, type=int)

    if training_type == 5:
        target_url = f"{client.base_url}/api/app/trainingInfo/cttTrainingInfoDetail/{record_id}"
    else:
        target_url = f"{client.base_url}/api/app/trainingInfo/courseTrainingInfoDetail/{record_id}"

    try:
        headers = client._get_headers()
        response = requests.get(target_url, headers=headers, timeout=10)

        if response.status_code == 200:
            return jsonify(response.json())
        else:
            return jsonify({
                "error": f"Speediance API Error: {response.status_code}",
                "url": target_url,
                "type_requested": training_type
            }), response.status_code
    except Exception as e:
        return jsonify({"error": str(e)}), 500

class TextRedirector(object):
    def __init__(self, widget, tag="stdout"):
        self.widget = widget
        self.tag = tag

    def write(self, str):
        try:
            self.widget.configure(state="normal")
            self.widget.insert("end", str, (self.tag,))
            self.widget.see("end")
            self.widget.configure(state="disabled")
        except:
            pass
    
    def flush(self):
        pass

def open_browser():
    webbrowser.open_new("http://127.0.0.1:5001")

def run_flask_server():
    try:
        app.run(debug=False, port=5001, host='0.0.0.0', use_reloader=False)
    except Exception as e:
        print(f"Error starting server: {e}")

def start_gui():
    if tk is None:
        print("Tkinter is not available; starting Flask server without GUI.")
        run_flask_server()
        return
    root = tk.Tk()
    root.title("Unofficial Speediance Workout Manager Server")
    root.geometry("700x500")
    
    lbl = tk.Label(root, text="Unofficial Speediance Workout Manager is running.\nDo not close this window while using the app.", font=("Arial", 10), pady=10)
    lbl.pack()

    btn_frame = tk.Frame(root)
    btn_frame.pack(pady=5)

    btn_open = tk.Button(btn_frame, text="Open in Browser", command=open_browser, bg="#4CAF50", fg="white", font=("Arial", 10, "bold"), padx=10, pady=5)
    btn_open.pack(side=tk.LEFT, padx=10)

    def on_close():
        root.destroy()
        sys.exit(0)

    btn_close = tk.Button(btn_frame, text="Stop Server & Exit", command=on_close, bg="#f44336", fg="white", font=("Arial", 10, "bold"), padx=10, pady=5)
    btn_close.pack(side=tk.LEFT, padx=10)

    log_frame = tk.Frame(root)
    log_frame.pack(fill=tk.BOTH, expand=True, padx=10, pady=10)
    
    tk.Label(log_frame, text="Server Logs:", anchor="w").pack(fill=tk.X)
    
    text_area = scrolledtext.ScrolledText(log_frame, state='disabled', font=("Consolas", 9))
    text_area.pack(fill=tk.BOTH, expand=True)
    
    sys.stdout = TextRedirector(text_area, "stdout")
    sys.stderr = TextRedirector(text_area, "stderr")

    root.protocol("WM_DELETE_WINDOW", on_close)

    t = Thread(target=run_flask_server, daemon=True)
    t.start()

    Timer(2.0, open_browser).start()

    root.mainloop()

if __name__ == '__main__':
    if getattr(sys, 'frozen', False):
        start_gui()
    else:
        app.run(debug=accounts.env_flag("OPENGM_DEBUG"), port=int(os.environ.get("PORT") or 5001), host=os.environ.get("OPENGM_BIND") or '0.0.0.0', threaded=True)
