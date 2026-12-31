#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../tools/build-env.sh"
BT="$SDK/build-tools/34.0.0"
ANDROID_JAR="$SDK/platforms/android-34/android.jar"

OUT="$DIR/build"
rm -rf "$OUT"
mkdir -p "$OUT/compiled_res" "$OUT/gen" "$OUT/classes" "$OUT/dex"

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
  "$DIR"/src/main/kotlin/com/opengm/helper/*.kt "$DIR"/../shared-android/*.kt \
  "$OUT"/gen/com/opengm/helper/R.java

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
  --out "$OUT/open-gm-helper-debug.apk" "$OUT/aligned.apk"

"$BT/apksigner" verify "$OUT/open-gm-helper-debug.apk"
# The iPhone app reads the version from here, because it cannot open an APK.
# Version and build number, for the apps that pack this helper.
echo "$(sed -n 's/.*android:versionName="\([^"]*\)".*/\1/p' "$DIR/AndroidManifest.xml" | head -1) $(sed -n 's/.*android:versionCode="\([0-9]*\)".*/\1/p' "$DIR/AndroidManifest.xml" | head -1)" > "$OUT/open-gm-helper.version"
ls -lh "$OUT/open-gm-helper-debug.apk"
