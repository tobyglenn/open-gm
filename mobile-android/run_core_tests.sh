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
  "$SRC/HelperReading.kt" "$SRC/MachineScene.kt" "$SRC/FieldDebugRecorder.kt" "$SRC/WorkoutDraft.kt" "$SRC/HubData.kt" "$SRC/StickInstaller.kt" "$DIR"/tests/*.kt
# With a Python that can run Open Manager, the Hub's requests are tried on one with sample data. It never reaches Speediance.
PORT=""
if [ -n "${OPENGM_TEST_PYTHON:-}" ]; then
  mkfifo "$WORK/hold"; "$OPENGM_TEST_PYTHON" "$DIR/../mobile-ios/UITests/hub_fixture.py" <"$WORK/hold" >"$WORK/port" 2>"$WORK/hub.log" &
  exec 9>"$WORK/hold"   # the sample Open Manager stops when this closes
  for _ in $(seq 100); do PORT="$(sed -n 's/^PORT //p' "$WORK/port")"; [ -n "$PORT" ] && break; sleep 0.1; done
  [ -n "$PORT" ] || { echo "The sample Open Manager did not start." >&2; tail -5 "$WORK/hub.log" >&2; exit 1; }
fi
# A pretend StickS3 in download mode. The Mac's own installer is known to accept it; see fake_sticks3.py.
mkfifo "$WORK/stick"; python3 -B "$DIR/tests/fake_sticks3.py" "$DIR/../firmware/sticks3/loader/esp32s3.json" "$DIR/../firmware/sticks3/opengm-sticks3.bin" <"$WORK/stick" >"$WORK/stick.log" 2>&1 &
exec 8>"$WORK/stick"
for _ in $(seq 100); do STICK_PORT="$(sed -n 's/^PORT //p' "$WORK/stick.log")"; [ -n "$STICK_PORT" ] && break; sleep 0.1; done
[ -n "$STICK_PORT" ] || { echo "The pretend Stick did not start." >&2; cat "$WORK/stick.log" >&2; exit 1; }
status=0; "$JAVA_HOME/bin/java" -cp "$WORK/t.jar:$JSON" ParserVectorsTestKt "$DIR/.." "$WORK" "${PORT:-0}" "$STICK_PORT" || status=$?
# What really ended up on the pretend Sticks. Refused ones must be untouched.
expect() { grep -q "^STICK $1 | $2\$" "$WORK/stick.log" || { echo "FAIL stick: expected '$1' to be: $2" >&2; grep "^STICK $1" "$WORK/stick.log" >&2; status=1; }; }
sleep 0.5
expect factory "write, restart, installed"; expect factory intact; expect current "restart, intact"
expect "loader running" "write, restart, installed"; expect "unplugged while writing" "write, damaged"
for c in protected encrypted locked "other package" "small flash" "unplugged while reading"; do expect "$c" intact; done
exit $status
