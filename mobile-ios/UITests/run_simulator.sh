#!/usr/bin/env bash
# Creates one disposable simulator. No attached phone, Simulator UI or Device Hub is launched.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$1"
model="$2"
runtime="$3"
shift 3
mkdir -p "$out"
out="$(cd "$out" && pwd)"
uuid=""
hubs() { ps -ax -o pid=,comm= | grep -Ei '/(DeviceHub|Device Hub)(\.app/Contents/MacOS/[^/]+)?$' || true; }
hubs > "$out/hubs-before.txt"
cleanup() {
    local rc=$?
    trap - EXIT INT TERM
    set +e
    if [ -n "$uuid" ]; then
        xcrun simctl shutdown "$uuid" >/dev/null 2>&1
        xcrun simctl delete "$uuid"
        if xcrun simctl list devices | grep -q "$uuid"; then
            echo "Test simulator still present, $uuid" >&2
            rc=1
        else
            echo "Deleted test simulator $uuid" > "$out/cleanup.txt"
        fi
    fi
    hubs > "$out/hubs-after.txt"
    # These CLI tests never request Device Hub. Do not touch a hub another session opened.
    if ! cmp -s "$out/hubs-before.txt" "$out/hubs-after.txt"; then
        echo "Device Hub inventory changed during this run. Check ownership." >> "$out/cleanup.txt"
    else
        echo "Device Hub inventory unchanged." >> "$out/cleanup.txt"
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
uuid="$(xcrun simctl create "Open GM QA $$" "$model" "$runtime")"
printf '%s\n' "$uuid" > "$out/device.txt"
xcrun simctl boot "$uuid"
xcrun simctl bootstatus "$uuid" -b > "$out/boot.txt"
xcrun simctl status_bar "$uuid" override --time "9:41" --batteryState charged --batteryLevel 100 --wifiBars 3 --cellularBars 4
rc=0
xcodebuild -jobs 4 -project OpenGMVoice.xcodeproj -scheme OpenGMVoice -configuration Debug ONLY_ACTIVE_ARCH=YES \
    -destination "platform=iOS Simulator,id=$uuid" -parallel-testing-enabled NO \
    -derivedDataPath "$out/DerivedData" -resultBundlePath "$out/result.xcresult" \
    -testLanguage en -testRegion US "$@" test > "$out/build.log" 2>&1 || rc=$?
if [ -d "$out/result.xcresult" ]; then
    xcrun xcresulttool get test-results summary --path "$out/result.xcresult" > "$out/results.json" || true
    xcrun xcresulttool export attachments --path "$out/result.xcresult" --output-path "$out/attachments" > "$out/export.txt" || true
fi
grep -E 'error:|warning:|Test Case .* (passed|failed)|Executed .* tests' "$out/build.log" | tail -25 || true
exit "$rc"
