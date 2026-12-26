#!/usr/bin/env bash
# Builds the speech test package. Run ../../build_apk.sh first; both must be signed with the same key.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; APP="$(cd "$HERE/../.." && pwd)"
. "$APP/../tools/build-env.sh"; BT="$SDK/build-tools/34.0.0"; JAR="$SDK/platforms/android-34/android.jar"
OUT="$APP/build/device-test"; mkdir -p "$OUT/classes" "$OUT/dex"
"$BT/aapt2" link -I "$JAR" --manifest "$HERE/AndroidManifest.xml" -o "$OUT/u.apk"
"$AS/plugins/Kotlin/kotlinc/bin/kotlinc" -cp "$JAR:$APP/build/classes" -jvm-target 17 -d "$OUT/classes" "$HERE/SpeechProbe.kt"
"$BT/d8" --lib "$JAR" --classpath "$APP/build/classes" --min-api 26 --output "$OUT/dex" $(find "$OUT/classes" -name '*.class') >"$OUT/d8.log" 2>&1
(cd "$OUT/dex" && zip -q "$OUT/u.apk" classes.dex)
"$BT/zipalign" -f 4 "$OUT/u.apk" "$OUT/a.apk"
"$BT/apksigner" sign --ks "$APP/.debug.keystore" --ks-pass pass:android --key-pass pass:android --out "$OUT/speech-probe.apk" "$OUT/a.apk"
ls "$OUT/speech-probe.apk"
