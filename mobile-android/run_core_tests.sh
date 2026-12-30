#!/usr/bin/env bash
# Runs the platform-free Android code (grammar, Voice Guard, link fallback) on a plain JVM. macOS only: uses `say` voices.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../tools/build-env.sh"
JSON="$AS/plugins/grazie/lib/org.json-json.jar"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
i=0
for t in "My voice controls this machine. Add ten pounds, then turn on the weight." \
         "Change forty to forty five pounds, set barbell, and set eccentric mode." \
         "Remove five pounds and pause the workout before the next exercise." "Add five pounds"; do
  for v in Samantha Daniel Moira Rishi; do say -v "$v" -o "$WORK/$v-$i.wav" --data-format=LEI16@16000 "$t"; done
  i=$((i + 1))
done
SRC="$DIR/src/main/kotlin/com/opengm/voice"
"$AS/plugins/Kotlin/kotlinc/bin/kotlinc" -nowarn -cp "$JSON" -include-runtime -d "$WORK/t.jar" \
  "$SRC/CommandParser.kt" "$SRC/VoiceGuard.kt" "$SRC/Link.kt" "$SRC/SecureTransport.kt" "$SRC/AppPolicy.kt" "$SRC/DemoData.kt" \
  "$SRC/HelperReading.kt" "$SRC/FieldDebugRecorder.kt" "$SRC/WorkoutDraft.kt" "$DIR"/tests/*.kt
"$JAVA_HOME/bin/java" -cp "$WORK/t.jar:$JSON" ParserVectorsTestKt "$DIR/.." "$WORK"
