#!/usr/bin/env bash
# Builds the stand-in Speediance app into build/fake-gym-monster.apk. For emulators only.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../build-env.sh"; BT="$SDK/build-tools/34.0.0"; JAR="$SDK/platforms/android-34/android.jar"
OUT="$DIR/build"; rm -rf "$OUT"; mkdir -p "$OUT/classes" "$OUT/dex"
"$BT/aapt2" link -I "$JAR" --manifest "$DIR/AndroidManifest.xml" -o "$OUT/a.apk"
"$AS/plugins/Kotlin/kotlinc/bin/kotlinc" -nowarn -cp "$JAR" -jvm-target 17 -d "$OUT/classes" "$DIR"/src/*.kt
"$BT/d8" --lib "$JAR" --min-api 26 --output "$OUT/dex" $(find "$OUT/classes" -name '*.class') "$AS/plugins/Kotlin/kotlinc/lib/kotlin-stdlib.jar" >"$OUT/d8.log" 2>&1
(cd "$OUT/dex" && zip -q ../a.apk classes*.dex)
"$BT/zipalign" -f -p 4 "$OUT/a.apk" "$OUT/b.apk"
KS="$DIR/../../helper-android/.debug.keystore"
"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android --out "$OUT/fake-gym-monster.apk" "$OUT/b.apk"
echo "$OUT/fake-gym-monster.apk"
