#!/usr/bin/env bash
# Packs Open Manager, Python, adb and the Android apps into the Mac app, so it works without this project folder.
# Usage: pack_standalone.sh <the app's Resources folder>. Needs uv (https://docs.astral.sh/uv/), which supplies Python.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RES="$1"
if ! command -v uv >/dev/null; then
  echo "uv is not installed, so this app will need the project folder beside it."; exit 0
fi
. "$ROOT/tools/build-env.sh"

echo "Packing Open Manager..."
mkdir -p "$RES/OpenManager/"{bridge,tools,templates,contracts} "$RES/android"
for f in accounts adaptive_training api_client api_v1 app coach coach_claude community debug_routes gm_features gm_store history lan_transport mcp_server muscles nearby_pairing services workout_builder; do
  cp "$ROOT/$f.py" "$RES/OpenManager/"
done
cp "$ROOT/bridge/gm_wifi_bridge.py" "$RES/OpenManager/bridge/"
cp "$ROOT/tools/desktop_manager.py" "$RES/OpenManager/tools/"
cp "$ROOT"/templates/*.html "$RES/OpenManager/templates/"
cp "$ROOT/contracts/voice-commands.json" "$RES/OpenManager/contracts/"
mkdir "$RES/OpenManager/static"; cp "$ROOT"/static/*.js "$ROOT"/static/*.css "$RES/OpenManager/static/"  # not media_cache
cp "$ROOT/LICENSE" "$ROOT/docs/CREDITS.md" "$RES/OpenManager/"

echo "Packing StickS3 setup..."
mkdir -p "$RES/StickS3"
cp "$ROOT/macos-app/sticks3_setup.py" "$ROOT/firmware/sticks3/"{opengm-sticks3.bin,phrases.json,THIRD_PARTY_NOTICES.txt,README.md} "$RES/StickS3/"

echo "Packing Python..."
if ! uv python find --managed-python --no-project --resolve-links 3.14 >/dev/null 2>&1; then
  uv python install 3.14
fi
PY="$(uv python find --managed-python --no-project --resolve-links 3.14)"
PYROOT="$(cd "$(dirname "$PY")/.." && pwd)"
mkdir -p "$RES/python/bin" "$RES/python/lib"
cp "$PYROOT/bin/python3.14" "$RES/python/bin/python3"
rsync -a --exclude __pycache__ --exclude site-packages --exclude tkinter --exclude idlelib --exclude ensurepip --exclude turtledemo \
  --exclude test --exclude "_tkinter*" --exclude "config-3.14*" --exclude EXTERNALLY-MANAGED --exclude "_sysconfig_vars*" --exclude build-details.json "$PYROOT/lib/python3.14" "$RES/python/lib/"
uv pip install --quiet --python "$PY" --target "$RES/python/lib/python3.14/site-packages" --link-mode copy -r "$ROOT/requirements.txt" esptool==5.7.0
rm -rf "$RES/python/lib/python3.14/site-packages/bin"
rm -f "$RES/python/lib/python3.14/site-packages/.lock"
sed -i "" "s|$PYROOT|/python|g" "$RES/python/lib/python3.14/_sysconfigdata__darwin_darwin.py"
# Compiled ahead of time, because nothing may be written inside a signed app.
"$PY" -m compileall -q -f -s "$RES" --invalidation-mode unchecked-hash "$RES/python/lib/python3.14" "$RES/OpenManager" >/dev/null  # -s keeps this Mac's folder names out

echo "Packing adb and the Android apps..."
cp "$SDK/platform-tools/adb" "$RES/adb"
cp "$SDK/platform-tools/NOTICE.txt" "$RES/adb-NOTICE.txt"
for a in helper-android:open-gm-helper mobile-android:open-gm-voice; do
  if [ "$a" = "helper-android:open-gm-helper" ]; then
    apk="${OPENGM_HELPER_APK:-}"
    package=com.opengm.helper
  else
    apk="${OPENGM_VOICE_APK:-}"
    package=com.opengm.voice
  fi
  if [ -z "$apk" ]; then
    apk="$ROOT/${a%%:*}/build/${a##*:}-debug.apk"
    [ -f "$apk" ] || bash "$ROOT/${a%%:*}/build_apk.sh" >/dev/null
  fi
  [ -f "$apk" ] || { echo "Missing APK for $package." >&2; exit 1; }
  "$SDK/build-tools/34.0.0/apksigner" verify "$apk"
  actual="$("$SDK/build-tools/34.0.0/aapt2" dump badging "$apk" | sed -n "s/^package: name='\\([^']*\\)'.*/\\1/p")"
  [ "$actual" = "$package" ] || { echo "Expected an APK for $package." >&2; exit 1; }
  if [ "$package" = com.opengm.helper ] && [ -f "$RES/../Info.plist" ]; then
    version="$("$SDK/build-tools/34.0.0/aapt2" dump badging "$apk" | sed -n "s/^package: .*versionName='\\([^']*\\)'.*/\\1/p")"
    [ -n "$version" ] || { echo "Missing helper version." >&2; exit 1; }
    build="$("$SDK/build-tools/34.0.0/aapt2" dump badging "$apk" | sed -n "s/^package: .*versionCode='\\([0-9]*\\)'.*/\\1/p")"
    [ -n "$build" ] || { echo "Missing helper build number." >&2; exit 1; }
    plutil -insert OpenGMHelperVersion -string "$version" "$RES/../Info.plist"
    plutil -insert OpenGMHelperBuild -string "$build" "$RES/../Info.plist"
  fi
  cp "$apk" "$RES/android/${a##*:}.apk"
done
