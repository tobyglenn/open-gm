#!/usr/bin/env bash
# Checks the Wireless debugging client on a plain JVM. With LIVE_JAR=<file> it also keeps the program that tests a real Android.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../tools/build-env.sh"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
"$KOTLINC" -nowarn -include-runtime -d "$WORK/t.jar" "$DIR"/Adb*.kt "$DIR"/tests/*.kt
"$JAVA_HOME/bin/java" -cp "$WORK/t.jar" com.opengm.adb.AdbCryptoTestKt
if [ -n "${LIVE_JAR:-}" ]; then cp "$WORK/t.jar" "$LIVE_JAR"; fi
