#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../tools/build-env.sh"
BT="$SDK/build-tools/34.0.0"
ANDROID_JAR="$SDK/platforms/android-34/android.jar"

OUT="$DIR/build"
rm -rf "$OUT"
mkdir -p "$OUT/compiled_res" "$OUT/gen" "$OUT/classes" "$OUT/dex" "$DIR/assets"
cp "$DIR/../contracts/voice-commands.json" "$DIR/../contracts/voiceprint-model.json" "$DIR/assets/"
# The M5 Stick's software and what is needed to install it. Only the image that the Mac installer accepts.
STICK="$DIR/../firmware/sticks3"
grep -q "$(shasum -a 256 "$STICK/opengm-sticks3.bin" | cut -d' ' -f1)" "$DIR/../macos-app/sticks3_setup.py" || { echo "The Stick software is not the reviewed build." >&2; exit 1; }
cp "$STICK/opengm-sticks3.bin" "$DIR/assets/"
cp "$STICK/loader/esp32s3.json" "$DIR/assets/stick-loader.json"
cat "$STICK/THIRD_PARTY_NOTICES.txt" "$STICK/loader/LICENSE-MIT.txt" > "$DIR/assets/stick-notices.txt"
# The Gym Monster helper, so the phone can set a machine up without a computer. It has to be signed with the same key as the
# helper people already have. OPENGM_PACK_HELPER=0 leaves it out; build_bundle.sh does that for Google Play unless told otherwise.
rm -f "$DIR/assets/open-gm-helper.apk"
if [ "${OPENGM_PACK_HELPER:-1}" != 0 ]; then
  HELPER="${OPENGM_HELPER_APK:-$DIR/../helper-android/build/open-gm-helper-debug.apk}"
  [ -f "$HELPER" ] || { echo "Build the helper first, set OPENGM_HELPER_APK, or set OPENGM_PACK_HELPER=0." >&2; exit 1; }
  "$BT/apksigner" verify "$HELPER"
  [ "$("$BT/aapt2" dump packagename "$HELPER")" = com.opengm.helper ] || { echo "Expected the Open GM Helper app." >&2; exit 1; }
  cp "$HELPER" "$DIR/assets/open-gm-helper.apk"
fi

# The phone's own Hub, for when no computer is around. Needs Python for Android and the NDK; see phone-hub/build_android.sh.
rm -f "$DIR/assets/hub.zip"
if [ "${OPENGM_PACK_HUB:-1}" != 0 ] && [ -n "${OPENGM_PYTHON_ANDROID:-}" ]; then
  bash "$DIR/../phone-hub/build_android.sh" "$DIR/assets/hub.zip"
else
  echo "Leaving out the phone's own Hub. Set OPENGM_PYTHON_ANDROID and ANDROID_NDK_HOME to include it."
fi

"$BT/aapt2" compile --dir "$DIR/res" -o "$OUT/compiled_res/res.zip"
"$BT/aapt2" link \
  -I "$ANDROID_JAR" \
  --manifest "$DIR/AndroidManifest.xml" \
  -A "$DIR/assets" \
  --java "$OUT/gen" \
  -o "$OUT/unsigned.apk" \
  "$OUT/compiled_res/res.zip"

"$KOTLINC" \
  -cp "$ANDROID_JAR" \
  -jvm-target 17 \
  -d "$OUT/classes" \
  "$DIR"/src/main/kotlin/com/opengm/voice/*.kt "$DIR"/../shared-android/*.kt \
  "$OUT"/gen/com/opengm/voice/R.java

"$BT/d8" \
  --lib "$ANDROID_JAR" \
  --min-api 26 \
  --output "$OUT/dex" \
  $(find "$OUT/classes" -name "*.class") \
  "$KOTLIN_STDLIB" >"$OUT/d8.log" 2>&1 || { grep -v "^\sat " "$OUT/d8.log" | tail -30; exit 1; }  # d8 logs thousands of harmless Kotlin metadata notes

(cd "$OUT/dex" && zip -q "$OUT/unsigned.apk" classes*.dex)
"$BT/zipalign" -f -p 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"

KS="$DIR/.debug.keystore"
if [ ! -f "$KS" ]; then
  keytool -genkeypair -v -keystore "$KS" -storepass android -alias androiddebugkey -keypass android \
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=OpenGMDebug,O=OpenGM,C=US" >/dev/null 2>&1
fi

"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
  --out "$OUT/open-gm-voice-debug.apk" "$OUT/aligned.apk"

"$BT/apksigner" verify "$OUT/open-gm-voice-debug.apk"
ls -lh "$OUT/open-gm-voice-debug.apk"
