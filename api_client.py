import time
import json
import requests
import os


class SpeedianceAPIError(Exception):
    """Base exception for Speediance API failures."""


class SpeedianceAuthError(SpeedianceAPIError):
    """Raised when Speediance credentials are missing or expired."""


class SpeedianceVersionError(SpeedianceAPIError):
    """Speediance refused the request because it thinks this client is an old app version."""


class SpeedianceProtocolError(SpeedianceAPIError):
    """Raised when the request shape no longer matches Speediance expectations."""

# The Speediance app version this client says it is. Speediance hides anything newer than it: at 40304 every workout
# with a Vita exercise fails with code 98, and the exercise library leaves Vita out without saying so. 40400 (app 4.4.0)
# is the lowest version that gets Vita. Found by labatt, issue 3 of the project this grew from (see README, Credit).
APP_VERSION_CODE = os.environ.get("SPEEDIANCE_VERSION_CODE", "").strip() or "40400"


class SpeedianceClient:
    PREFERRED_COACH_ID = 31  # Liz, matching Toby's Warrior 1 instructor preference.

    config_file = None
    vault = None

    def __init__(self, vault=None, base_dir=os.path.dirname(os.path.abspath(__file__))):
        """base_dir holds config.json and the library cache. None keeps everything in memory."""
        self.vault = vault
        self.base_dir = base_dir
        self.config_file = os.path.join(base_dir, "config.json") if base_dir else None
        self.credentials = self.load_config()
        self.device_type = int(self.credentials.get("device_type", 1))
        self.allow_monster_moves = bool(self.credentials.get("allow_monster_moves", False))
        self.set_region(self.credentials.get("region", "Global"))
        self.library_cache_file = self._get_library_cache_file()
        self.library_cache = self._load_library_cache()
        self.last_debug_info = {}
        self.session = requests.Session()

    def set_region(self, region):
        self.region = "EU" if region == "EU" else "Global"
        # SPEEDIANCE_BASE_URL points the app at tools/mock_speediance.py for testing without an account.
        self.base_url = os.environ.get("SPEEDIANCE_BASE_URL", "").rstrip("/") or (
            "https://euapi.speediance.com" if self.region == "EU" else "https://api2.speediance.com")
        self.host = self.base_url.split("://", 1)[1]

    def _get_tz_headers(self):
        """Best-effort Timezone / UTC offset headers similar to the mobile app."""
        # Prefer Docker/OS TZ if set (e.g. 'America/Edmonton')
        tz_name = os.environ.get("TZ") or (time.tzname[0] if time.tzname else "GMT")

        # Compute local UTC offset in ±HHMM
        # time.timezone / time.altzone are seconds WEST of UTC (positive in North America)
        if time.localtime().tm_isdst and time.daylight:
            offset_seconds = -time.altzone
        else:
            offset_seconds = -time.timezone

        sign = "+" if offset_seconds >= 0 else "-"
        offset_seconds = abs(offset_seconds)
        hh = offset_seconds // 3600
        mm = (offset_seconds % 3600) // 60
        utc_offset = f"{sign}{hh:02d}{mm:02d}"

        return {
            "Timezone": tz_name,
            "Utc_offset": utc_offset
        }

    def _get_library_cache_file(self):
        allow_flag = 1 if self.allow_monster_moves else 0
        if not self.base_dir:
            return None
        # v3: lists saved as v2 were fetched without the Vita exercises
        return os.path.join(self.base_dir, f"library_cache_v3_device{self.device_type}_allow{allow_flag}.json")

    def _build_headers(self, include_auth=False):
        headers = {
            "Host": self.host,
            "Timestamp": str(int(time.time() * 1000)),
            "Versioncode": APP_VERSION_CODE,
            "Mobiledevices": '{"brand":"google","device":"emulator64_x86_64_arm64","deviceType":"sdk_gphone64_x86_64","os":"","os_version":"31","manufacturer":"Google"}',
            "Content-Type": "application/json",
            "User-Agent": "Dart/3.9 (dart:io)",
            "App_type": "SOFTWARE",
            **self._get_tz_headers(),
            "Accept-Language": "en",
        }
        if include_auth:
            headers["App_user_id"] = self.credentials.get("user_id", "")
            headers["Token"] = self.credentials.get("token", "")
        return headers

    def _should_reraise(self, error):
        return isinstance(error, SpeedianceAPIError) or str(error) == "Unauthorized"

    def _refresh_auth_headers(self, headers):
        refreshed = dict(headers or {})
        refreshed.update(self._get_headers())
        return refreshed

    def _relogin_from_environment(self):
        email = os.environ.get("SPEEDIANCE_EMAIL")
        password = os.environ.get("SPEEDIANCE_PASSWORD")
        if not email or not password:
            return False

        success, message, debug_info = self.login(email, password)
        if success:
            return True

        details = f": {debug_info}" if debug_info else ""
        raise SpeedianceAuthError(f"Login expired and automatic re-login failed: {message}{details}")

    def _load_library_cache(self):
        """Loads library from disk if available."""
        if self.library_cache_file and os.path.exists(self.library_cache_file):
            try:
                with open(self.library_cache_file, 'r', encoding='utf-8') as f:
                    return json.load(f)
            except Exception as e:
                print(f"Error loading library cache: {e}")
        return None

    def _save_library_cache(self, data):
        """Saves library to disk."""
        if not self.library_cache_file:
            return
        try:
            with open(self.library_cache_file, 'w', encoding='utf-8') as f:
                json.dump(data, f, ensure_ascii=False)
        except Exception as e:
            print(f"Error saving library cache: {e}")

    @staticmethod
    def _without_password(body):
        return {**body, "password": "(hidden)"} if isinstance(body, dict) and "password" in body else body

    def _request(self, method, url, retry_on_auth=True, **kwargs):
        """Wrapper for requests to capture debug info and raise on API-level failures."""
        kwargs.setdefault("timeout", 30)
        try:
            resp = self.session.request(method, url, **kwargs)

            try:
                body_preview = resp.json()
            except Exception:
                body_preview = resp.text[:500] + "..." if len(resp.text) > 500 else resp.text

            self.last_debug_info = {
                "timestamp": time.strftime("%Y-%m-%d %H:%M:%S"),
                "method": method,
                "url": url,
                "status": resp.status_code,
                "request_headers": {k: "(hidden)" if k.lower() == "token" else v for k, v in dict(resp.request.headers).items()},
                "request_body": self._without_password(kwargs.get('json') or kwargs.get('data')),
                "response_body": "(hidden)" if "/login/" in url else body_preview,
            }

            if isinstance(body_preview, dict):
                self.last_debug_info["api_code"] = body_preview.get("code")
                self.last_debug_info["api_message"] = body_preview.get("message")

                code = body_preview.get("code")
                message = body_preview.get("message") or f"Speediance API error (code {code})"

                if code == 91 or resp.status_code == 401:
                    if retry_on_auth and self._relogin_from_environment():
                        retry_kwargs = dict(kwargs)
                        retry_kwargs["headers"] = self._refresh_auth_headers(kwargs.get("headers"))
                        return self._request(method, url, retry_on_auth=False, **retry_kwargs)
                    raise SpeedianceAuthError(message)

                if code == 98:
                    raise SpeedianceVersionError(f"Speediance wants a newer app version than {APP_VERSION_CODE}. Update Open Manager, or set "
                                                 "SPEEDIANCE_VERSION_CODE to the current Speediance app version (4.4.0 is 40400) and restart it.")

                if code == 1002:
                    raise SpeedianceProtocolError(message)

                if code not in (None, 0):
                    raise SpeedianceAPIError(message)

            if resp.status_code == 401:
                if retry_on_auth and self._relogin_from_environment():
                    retry_kwargs = dict(kwargs)
                    retry_kwargs["headers"] = self._refresh_auth_headers(kwargs.get("headers"))
                    return self._request(method, url, retry_on_auth=False, **retry_kwargs)
                raise SpeedianceAuthError("Unauthorized")

            return resp
        except Exception as e:
            self.last_debug_info = {
                **self.last_debug_info,
                "timestamp": time.strftime("%Y-%m-%d %H:%M:%S"),
                "method": method,
                "url": url,
                "error": str(e),
            }
            raise

    def load_config(self):
        empty = {
            "user_id": "",
            "token": "",
            "region": "Global",
            "unit": 0,
            "custom_instruction": "",
            "device_type": 1,
            "allow_monster_moves": False,
            "owned_accessories": [],
            "owned_devices": [],
        }
        if not self.config_file or not os.path.exists(self.config_file):
            return empty
        with open(self.config_file, 'r') as f:
            creds = {**empty, **json.load(f)}
        sealed = creds.pop("token_encrypted", None)
        if sealed and self.vault:
            creds["token"] = self.vault.decrypt(sealed) or ""
        elif creds["token"] and self.vault:
            self._write_config(creds)  # an older version stored the token as plain text
        return creds

    def _write_config(self, creds):
        if not self.config_file:
            return
        stored = dict(creds)
        if self.vault and stored.get("token"):
            stored["token_encrypted"] = self.vault.encrypt(stored["token"])
            stored["token"] = ""
        # Written to the side first, so a crash cannot leave half a file, and readable by this user only.
        temp = self.config_file + ".new"
        with os.fdopen(os.open(temp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), 'w') as f:
            json.dump(stored, f)
        os.replace(temp, self.config_file)

    def update_settings(self, **changes):
        """Changes some settings and keeps the rest, including the sign-in."""
        self.save_config(**{**{k: self.credentials.get(k) for k in (
            "user_id", "token", "region", "unit", "custom_instruction", "device_type", "allow_monster_moves",
            "owned_accessories", "owned_devices")}, **changes})

    def adopt_login(self, other):
        """Takes over a sign-in made by another client and keeps this account's own settings."""
        self.update_settings(user_id=other.credentials["user_id"], token=other.credentials["token"], region=other.region)

    def save_config(self, user_id, token, region="Global", unit=0, custom_instruction="", device_type=1, allow_monster_moves=False, owned_accessories=None, owned_devices=None):
        self.credentials = {
            "user_id": user_id,
            "token": token,
            "region": region,
            "unit": int(unit or 0),
            "custom_instruction": custom_instruction or "",
            "device_type": int(device_type or 1),
            "allow_monster_moves": bool(allow_monster_moves),
            "owned_accessories": owned_accessories or [],
            "owned_devices": owned_devices or [],
        }
        self.set_region(region)
        self.device_type = self.credentials["device_type"]
        self.allow_monster_moves = self.credentials["allow_monster_moves"]
        self.library_cache_file = self._get_library_cache_file()
        self.library_cache = self._load_library_cache()
        self._write_config(self.credentials)

    def update_unit(self, unit):
        """Updates the unit setting on the server (0=Metric, 1=Imperial)"""
        url = f"{self.base_url}/api/app/userinfo"
        payload = {"unit": int(unit)}
        try:
            resp = self._request('PUT', url, headers=self._get_headers(), json=payload)
            if resp.status_code == 200:
                # Update local config
                self.update_settings(unit=unit)
                return True, "Unit updated successfully"
            else:
                return False, f"Failed to update unit: {resp.text}"
        except Exception as e:
            return False, str(e)

    def login(self, email, password):
        headers = self._build_headers(include_auth=False)

        # Step 1: Verify Identity
        verify_url = f"{self.base_url}/api/app/v2/login/verifyIdentity"
        verify_payload = {"type": 2, "userIdentity": email}
        
        try:
            resp = self._request('POST', verify_url, json=verify_payload, headers=headers, retry_on_auth=False)
            if resp.status_code != 200:
                return False, "Verify failed", f"Status: {resp.status_code}\nResponse: {resp.text}"
            
            verify_data = resp.json().get('data', {})
            if verify_data.get('isExist') is False:
                return False, "Account does not exist. Please register using the official Speediance mobile app first.", None
            
            if verify_data.get('hasPwd') is False:
                return False, "Account exists but has no password set. Please set a password in the Speediance mobile app.", None

            # Step 2: ByPass (Login with password)
            bypass_url = f"{self.base_url}/api/app/v2/login/byPass"
            bypass_payload = {"userIdentity": email, "password": password, "type": 2}
            
            resp = self._request('POST', bypass_url, json=bypass_payload, headers=headers, retry_on_auth=False)
            if resp.status_code == 200:
                data = resp.json().get('data', {})
                token = data.get('token')
                user_id = data.get('appUserId')
                
                if token and user_id:
                    self.update_settings(user_id=str(user_id), token=token, region=self.region)
                    return True, "Login successful", None
                return False, "Token or appUserId not found in response", f"Response: {resp.text}"
            else:
                return False, "Login failed", f"Status: {resp.status_code}\nResponse: {resp.text}"
                
        except SpeedianceAPIError as e:
            return False, str(e), json.dumps(self.last_debug_info, ensure_ascii=False)
        except Exception as e:
            return False, "Connection Error", str(e)

    def logout(self):
        url = f"{self.base_url}/api/app/login/logout"
        headers = self._get_headers()

        try:
            self._request('POST', url, headers=headers, retry_on_auth=False)
        except Exception as e:
            print(f"Logout error: {e}")
        
        # Clear credentials but keep region/unit/instructions
        self.update_settings(user_id="", token="")
        return True

    def _get_headers(self):
        return self._build_headers(include_auth=True)

    def get_categories(self):
        """Fetches the list of exercise categories (tabs)."""
        def fetch_categories(device_type):
            url = f"{self.base_url}/api/app/actionLibraryTab/list?deviceType={device_type}"
            resp = self._request('GET', url, headers=self._get_headers())
            return resp.json().get('data', [])

        try:
            if self.device_type == 2 and self.allow_monster_moves:
                cat_pal = fetch_categories(2)
                cat_monster = fetch_categories(1)
                merged = {}
                for cat in cat_pal + cat_monster:
                    name_key = (cat.get('name') or '').strip().lower()
                    if not name_key:
                        continue
                    entry = merged.setdefault(name_key, {"name": cat.get("name"), "ids": []})
                    entry["ids"].append(cat.get("id"))

                merged_list = []
                for entry in merged.values():
                    ids = [cid for cid in entry["ids"] if cid is not None]
                    if not ids:
                        continue
                    merged_list.append({
                        "id": ids[0],
                        "name": entry["name"],
                        "filter_ids": ",".join(str(cid) for cid in ids),
                    })
                return merged_list

            categories = fetch_categories(self.device_type)
            for cat in categories:
                cat["filter_ids"] = str(cat.get("id"))
            return categories
        except Exception as e:
            print(f"Error fetching categories: {e}")
            return []

    def get_library(self):
        if self.library_cache:
            return self.library_cache
            
        def fetch_categories(device_type):
            url = f"{self.base_url}/api/app/actionLibraryTab/list?deviceType={device_type}"
            resp = self._request('GET', url, headers=self._get_headers())
            return resp.json().get('data', [])

        try:
            # 1. Fetch all categories
            if self.device_type == 2 and self.allow_monster_moves:
                categories_by_device = {
                    2: fetch_categories(2),
                    1: fetch_categories(1),
                }
            else:
                categories_by_device = {self.device_type: self.get_categories()}

            all_basic_exercises = []

            # 2. Fetch exercises for each category
            for device_type, categories in categories_by_device.items():
                for category in categories:
                    tab_id = category['id']
                    url = f"{self.base_url}/api/app/actionLibraryGroup/trainingPartGroup?tabId={tab_id}&deviceTypeList={device_type}"
                    try:
                        resp = self._request('GET', url, headers=self._get_headers())
                        if resp.status_code == 200:
                            data = resp.json().get('data', [])
                            for muscle_group in data:
                                for action in muscle_group.get('actionLibraryGroupList', []):
                                    # Tag with category info and device source
                                    action['category_id'] = tab_id
                                    action['category_name'] = category['name']
                                    action['device_type'] = device_type
                                    all_basic_exercises.append(action)
                    except Exception as e:
                        print(f"Error fetching category {tab_id}: {e}")

            # 3. Deduplicate by ID (keep first occurrence)
            unique_exercises = {}
            for ex in all_basic_exercises:
                if ex['id'] not in unique_exercises:
                    ex['device_type_list'] = [ex.get('device_type')]
                    unique_exercises[ex['id']] = ex
                else:
                    existing = unique_exercises[ex['id']]
                    current = set(existing.get('device_type_list', [existing.get('device_type')]))
                    current.add(ex.get('device_type'))
                    existing['device_type_list'] = sorted(t for t in current if t)
            
            all_ids = list(unique_exercises.keys())
            detailed_library = []
            chunk_size = 50
            
            # 4. Fetch details in batches
            for i in range(0, len(all_ids), chunk_size):
                chunk_ids = all_ids[i:i + chunk_size]
                details = self.get_batch_details(chunk_ids)
                
                # Re-attach category info
                for d in details:
                    if d['id'] in unique_exercises:
                        original = unique_exercises[d['id']]
                        d['category_id'] = original.get('category_id')
                        d['category_name'] = original.get('category_name')
                        device_types = original.get('device_type_list', [original.get('device_type')])
                        d['device_type_list'] = device_types
                        d['device_type_tag'] = ",".join(str(t) for t in device_types if t)
                
                detailed_library.extend(details)
            
            self.library_cache = detailed_library
            self._save_library_cache(detailed_library)
            return detailed_library

        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching library: {e}")
        return []
    
    def get_accessories(self):
        url = f"{self.base_url}/api/app/accessories/list"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            return resp.json().get('data', [])
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching accessories: {e}")
            return []
        
    def get_workout_detail(self, code):
        url = f"{self.base_url}/api/app/v3/customTrainingTemplate/detailByCode?code={code}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', None)
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching template detail: {e}")
            return None

    def get_user_workouts(self):
        url = f"{self.base_url}/api/app/v4/customTrainingTemplate/appPage?pageNo=1&pageSize=-1&deviceTypes={self.device_type}"
        resp = self._request('GET', url, headers=self._get_headers())
        if resp.status_code == 401:
            raise Exception("Unauthorized")
        return resp.json().get('data', [])

    def delete_workout(self, template_id):
        url = f"{self.base_url}/api/app/customTrainingTemplate?ids={template_id}"
        self._request('DELETE', url, headers=self._get_headers())

    def get_exercise_detail(self, exercise_id):
        url = f"{self.base_url}/api/app/actionLibraryGroup/{exercise_id}?isDisplay=1"
        resp = self._request('GET', url, headers=self._get_headers())
        return resp.json().get('data', {})

    def is_exercise_unilateral(self, group_id):
        detail = self.get_exercise_detail(group_id)
        return detail.get('isLeftRight') == 1

    def get_batch_details(self, group_ids):
        if not group_ids:
            return []
        query_parts = [f"ids={gid}" for gid in group_ids]
        query_str = "&".join(query_parts)
        url = f"{self.base_url}/api/app/actionLibraryGroup/list?{query_str}"
        
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            return resp.json().get('data', [])
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching batch details: {e}")
            return []

    def get_calendar_month(self, date_str):
        """
        Fetches calendar data for a specific month.
        date_str: 'YYYY-MM'
        """
        url = f"{self.base_url}/api/app/v5/trainingCalendar/monthNew?date={date_str}&selectedDeviceType={self.device_type}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', [])
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching calendar: {e}")
            return []

    def schedule_workout(self, date_str, template_code, status):
        """
        Schedules or unschedules a workout.
        status: 1 to add, 0 to remove
        """
        url = f"{self.base_url}/api/app/templateReservation"
        payload = {
            "status": status,
            "deviceType": self.device_type,
            "thatDay": date_str,
            "templateCode": template_code
        }
        try:
            resp = self._request('POST', url, headers=self._get_headers(), json=payload)
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', False)
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error scheduling workout: {e}")
            return False

    def get_training_history(self, start_date, end_date):
        """
        Fetches the list of training records between two dates.
        Dates should be in 'YYYY-MM-DD' format.
        """
        url = f"{self.base_url}/api/mobile/v2/report/userTrainingDataRecord?startDate={start_date}&endDate={end_date}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            return resp.json().get('data', [])
        except Exception as e:
            print(f"Error fetching history: {e}")
            return []

    def _select_action_library_variant(self, detail):
        variants = detail.get('actionLibraryList') or []
        if not variants:
            return None

        for variant in variants:
            coach = variant.get('coach') or {}
            if variant.get('coachId') == self.PREFERRED_COACH_ID or coach.get('id') == self.PREFERRED_COACH_ID:
                return variant.get('id')

        return variants[0].get('id')

    def schedule_course(self, date_str, course_id, status):
        """
        Schedules or unschedules an official course.
        status: 1 to add, 0 to remove
        """
        url = f"{self.base_url}/api/app/courseReservation"
        payload = {
            "status": status,
            "deviceType": self.device_type,
            "thatDay": date_str,
            "courseId": course_id
        }
        try:
            resp = self._request('POST', url, headers=self._get_headers(), json=payload)
            self.last_debug_info = {
                "url": url, "method": "POST",
                "request_body": payload,
                "response_body": resp.json() if resp.content else None,
                "status": resp.status_code,
            }
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', False)
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error scheduling course: {e}")
            return False

    def save_workout(self, name, exercises, template_id=None):
        """
        Speichert (ohne ID) oder Aktualisiert (mit ID).
        Behebt den 'Parameter Error' durch saubere Trennung von weights und counterweight2.
        """
        
        group_ids = list(set([ex['groupId'] for ex in exercises]))
        details = self.get_batch_details(group_ids)
        
        id_map = {}
        for d in details:
            selected_variant = self._select_action_library_variant(d)
            if selected_variant:
                id_map[str(d['id'])] = selected_variant
        
        action_library_list = []
        total_capacity = 0

        unilateral_check = {}
        for group_id in group_ids:
            unilateral_check[group_id] = self.is_exercise_unilateral(group_id)

        for ex in exercises:
            group_id = int(ex['groupId'])
            sets = ex['sets']
            raw_preset_id = ex.get('preset_id')
            preset_id = int(raw_preset_id) if raw_preset_id is not None else -1
            data_stat_type = int(ex.get('data_stat_type') or 0)
            
            is_unilateral = unilateral_check.get(group_id, False)

            user_variant_id = ex.get('variant_id')
            real_variant_id = int(user_variant_id) if user_variant_id and str(user_variant_id).isdigit() else id_map.get(str(ex['groupId']))
            
            if not real_variant_id:
                continue

            # Arrays für CSV (IMPORTANT: must be same length)
            reps_list = []
            weights_list = []  # only for custom
            counter_list = []  # only for preset
            break_list = []
            mode_list = []
            left_right_list = []
            level_list = []
            completion_list = []
            completion_method_list = []
            count_type_list = []
            
            set_capacity = 0

            for i, s in enumerate(sets):
                reps = int(s.get('reps') or 0)
                weight_val = float(s.get('weight') or 0)
                mode = int(s.get('mode') or 1)
                rest = int(s.get('rest') or 60)
                unit = str(s.get('unit', 'reps')).lower()

                # Unilateral Logic
                if is_unilateral:
                    left_right_list.append("1" if i % 2 == 0 else "2")
                else:
                    left_right_list.append("0")

                reps_list.append(str(reps))
                break_list.append(str(rest))
                mode_list.append(str(mode))

                # Vita exercises (dataStatType==6): weight input = difficulty level (1-10)
                if data_stat_type == 6:
                    level_list.append(str(max(1, min(10, int(weight_val) or 1))))
                else:
                    level_list.append("0")

                # Completion fields: required by API (observed in app payloads)
                # - unit=='sec' => time-based completion
                # - unit=='reps' => rep-based completion
                if unit == 'sec':
                    completion_method_list.append("2")
                    count_type_list.append("2")
                else:
                    completion_method_list.append("1")
                    count_type_list.append("1")
                completion_list.append("1")

                # Weights vs counters
                if data_stat_type == 6:
                    # Vita: no cable weight, level already captured above
                    weights_list.append("0")
                elif preset_id == -1:
                    api_weight = weight_val  # JS already converted LBS→KG before sending
                    weights_list.append(f"{api_weight:.1f}")
                    set_capacity += (reps * api_weight)
                else:
                    # For presets, we MUST populate weights_list with dummy values (e.g. 3.5)
                    # AND populate counter_list with the RM value.
                    weights_list.append("3.5")
                    counter_list.append(str(int(weight_val)))
                    set_capacity += (reps * weight_val * 2.2)

            total_capacity += set_capacity

            final_weights = ",".join(weights_list)
            final_counter = ",".join(counter_list) if preset_id != -1 else ""

            action_obj = {
                # Required identifiers
                "groupId": group_id,
                "actionLibraryId": int(real_variant_id),

                "templatePresetId": preset_id,

                # Per-set CSV
                "setsAndReps": ",".join(reps_list),

                # Some backends expect both fields present
                "breakTime": ",".join(break_list),
                "breakTime2": ",".join(break_list),

                "sportMode": ",".join(mode_list),
                "leftRight": ",".join(left_right_list),

                # Completion-related
                "selectCompletionMethod": ",".join(completion_list),
                "completionMethod": ",".join(completion_method_list),
                "countType": ",".join(count_type_list),

                # Weights
                "weights": final_weights,
                "counterweight2": final_counter,
                "counterweight": final_counter, # Try sending both counterweight and counterweight2

                "level": ",".join(level_list),
                "capacity": set_capacity,
            }
            action_library_list.append(action_obj)

        payload = {
            "name": name,
            "actionLibraryList": action_library_list,
            "totalCapacity": total_capacity,
            "deviceType": self.device_type,
            "bgColor": 0
        }

        if template_id:
            payload['id'] = int(template_id)

        url = f"{self.base_url}/api/app/v2/customTrainingTemplate"
        resp = self._request('POST', url, headers=self._get_headers(), json=payload)
        if resp.status_code == 401:
            raise Exception("Unauthorized")
        return resp.json()

    def get_training_records(self, start_date, end_date):
        """Fetches training session records for a date range.
        GET /api/mobile/v2/report/userTrainingDataRecord?startDate=YYYY-MM-DD&endDate=YYYY-MM-DD
        """
        url = f"{self.base_url}/api/mobile/v2/report/userTrainingDataRecord?startDate={start_date}&endDate={end_date}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', [])
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching training records: {e}")
            return []

    def get_training_stats(self, start_date, end_date):
        """Fetches aggregated training stats for a date range.
        GET /api/mobile/v2/report/userTrainingDataStat?startDate=YYYY-MM-DD&endDate=YYYY-MM-DD
        """
        url = f"{self.base_url}/api/mobile/v2/report/userTrainingDataStat?startDate={start_date}&endDate={end_date}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', {})
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching training stats: {e}")
            return {}

    def get_training_detail(self, training_id, training_type):
        """Fetches detailed info for a completed training session.
        training_type determines the endpoint:
          - Official Courses → /api/app/trainingInfo/courseTrainingInfoDetail/{id}
          - Custom Templates → /api/app/trainingInfo/cttTrainingInfoDetail/{id}
        """
        if training_type == 'course':
            url = f"{self.base_url}/api/app/trainingInfo/courseTrainingInfoDetail/{training_id}"
        else:
            url = f"{self.base_url}/api/app/trainingInfo/cttTrainingInfoDetail/{training_id}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', {})
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching training detail: {e}")
            return {}

    def get_training_session_info(self, training_id):
        """Fetches overall session info (name, duration, calories, capacity).
        GET /api/app/trainingInfo/courseTrainingInfo/{id}
        """
        url = f"{self.base_url}/api/app/trainingInfo/courseTrainingInfo/{training_id}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', {})
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching training session info: {e}")
            return {}

    def get_user_action_stats(self, group_id, page=1, size=12):
        """Fetches historical statistics for a specific exercise group."""
        url = f"{self.base_url}/api/app/actionLibraryGroup/userActionStatPage?id={group_id}&pageNo={page}&pageSize={size}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            return resp.json()
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching stats: {e}")
            return None

    # ── Browse: Courses & Programs ──────────────────────────────

    def get_courses_page(self, page=1, page_size=200):
        """Fetches a page of courses (max 200 per page).
        GET /api/app/v2/course/page?pageNo={page}&pageSize={page_size}
        """
        url = f"{self.base_url}/api/app/v2/course/page?pageNo={page}&pageSize={page_size}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            data = resp.json().get('data', [])
            return data if isinstance(data, list) else []
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching courses page: {e}")
            return []

    def get_course_detail(self, course_id):
        """Fetches full course detail including exercise list.
        GET /api/app/v2/course/info/{id}?weightConfig=1
        """
        url = f"{self.base_url}/api/app/v2/course/info/{course_id}?weightConfig=1"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', {})
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching course detail: {e}")
            return {}

    def get_programs_page(self, page=1, page_size=200):
        """Fetches a page of programs.
        GET /api/mobile/exclusivePlan/page?pageNo={page}&pageSize={page_size}
        """
        url = f"{self.base_url}/api/mobile/exclusivePlan/page?pageNo={page}&pageSize={page_size}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            data = resp.json().get('data', [])
            return data if isinstance(data, list) else []
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching programs page: {e}")
            return []

    def get_program_detail(self, plan_id):
        """Fetches full program detail including week/day structure.
        GET /api/app/exclusivePlan/{id}
        """
        url = f"{self.base_url}/api/app/exclusivePlan/{plan_id}"
        try:
            resp = self._request('GET', url, headers=self._get_headers())
            if resp.status_code == 401:
                raise Exception("Unauthorized")
            return resp.json().get('data', {})
        except Exception as e:
            if self._should_reraise(e): raise
            print(f"Error fetching program detail: {e}")
            return {}
