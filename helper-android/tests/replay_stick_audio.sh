#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$DIR/../tools/build-env.sh"
JSON="$AS/plugins/grazie/lib/org.json-json.jar"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
SRC="$DIR/src/main/kotlin/com/opengm/helper"
OUT="${1:?Pass output folder and input .cdc files}"
shift
mkdir -p "$OUT"
"$KOTLINC" -nowarn -cp "$JSON" -include-runtime -d "$WORK/replay.jar" \
  "$SRC/StickAudio.kt" "$SRC/StickProtocol.kt" "$DIR/tests/StickAudioReplay.kt"
for f in "$@"; do
  "$JAVA_HOME/bin/java" -cp "$WORK/replay.jar:$JSON" StickAudioReplay "$f" > "$WORK/reply.ndjson"
  mv "$WORK/reply.ndjson" "$OUT/$(basename "$f" .cdc).ndjson"
done
