#!/usr/bin/env bash
# Runs the helper's screen reading, command and Bluetooth framing logic on a plain JVM.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../tools/build-env.sh"
JSON="$AS/plugins/grazie/lib/org.json-json.jar"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
SRC="$DIR/src/main/kotlin/com/opengm/helper"
"$AS/plugins/Kotlin/kotlinc/bin/kotlinc" -nowarn -cp "$JSON" -include-runtime -d "$WORK/t.jar" \
  "$SRC/StickAudio.kt" "$SRC/StickProtocol.kt" "$SRC/ScreenReader.kt" "$SRC/AutoSkipRest.kt" "$SRC/CommandExecutor.kt" "$SRC/LiftScreen.kt" "$SRC/LiftControl.kt" "$SRC/Scanner.kt" "$SRC/Configs.kt" "$SRC/CarePlan.kt" "$DIR/../shared-android/LinkProtocol.kt" "$DIR"/tests/*.kt
"$JAVA_HOME/bin/java" -cp "$WORK/t.jar:$JSON" HelperCoreTestKt "$DIR/.."
