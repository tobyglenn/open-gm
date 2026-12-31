#!/usr/bin/env bash
# Puts the phone's own Hub into the iPhone app. Xcode runs it as a build step, before it signs the app.
# Needs OPENGM_PYTHON_IOS: a folder holding BeeWare's Python.xcframework for Python 3.14. Without it the app is built without its own Hub.
# OPENGM_PHONE_PACKAGES and OPENGM_PHONE_PYTHON are as in build_android.sh.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(dirname "$HERE")"
APP="$CODESIGNING_FOLDER_PATH"
[ ! -f "$ROOT/local.env" ] || . "$ROOT/local.env"
rm -rf "$APP/python" "$APP/hub" "$APP/Frameworks"
if [ -z "${OPENGM_PYTHON_IOS:-}" ]; then echo "note: Leaving out the phone's own Hub. Set OPENGM_PYTHON_IOS in local.env to include it."; exit 0; fi

FROM="$OPENGM_PYTHON_IOS/Python.xcframework"
if [ "$EFFECTIVE_PLATFORM_NAME" = -iphonesimulator ]; then
  CPU="$(uname -m)"; SLICE="$FROM/ios-arm64_x86_64-simulator"; SDK=iphonesimulator; TARGET="$CPU-apple-ios17.0-simulator"
else
  CPU=arm64; SLICE="$FROM/ios-arm64"; SDK=iphoneos; TARGET=arm64-apple-ios17.0
fi
PACKAGES="${OPENGM_PHONE_PACKAGES:-$ROOT/.venv/lib/python3.14/site-packages}"
PY="${OPENGM_PHONE_PYTHON:-$ROOT/.venv/bin/python}"
export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}" EXPANDED_CODE_SIGN_IDENTITY_NAME="${EXPANDED_CODE_SIGN_IDENTITY_NAME:-}"

WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/lib" "$APP/Frameworks"
rsync -a "$FROM/lib/python3.14/" "$WORK/lib/python3.14/"
rsync -a "$SLICE/lib-$CPU/python3.14/" "$WORK/lib/python3.14/"
env -i HOME="$HOME" PATH=/usr/bin:/bin "$PY" -I "$HERE/pack.py" "$WORK/lib/python3.14" "$PACKAGES" "$WORK/pack"
mv "$WORK/pack/python" "$WORK/pack/hub" "$APP/"
# OpenSSL is inside these two. Apple refuses an app unless each one carries OpenSSL's own privacy file, which process_dylibs moves into place.
for m in _hashlib _ssl; do cp "$HERE/OpenSSL.xcprivacy" "$APP/python/lib/python3.14/lib-dynload/$m.xcprivacy"; done

rsync -a --exclude Headers --exclude Modules "$SLICE/Python.framework" "$APP/Frameworks/"
OURS="$APP/Frameworks/opengmhub.framework"; mkdir "$OURS"
env -u SDKROOT xcrun --sdk "$SDK" clang -target "$TARGET" -dynamiclib -Os -Wall -Werror -fvisibility=hidden -DOPENGM_EXPORT='__attribute__((visibility("default")))' \
  -F "$SLICE" "$HERE/hub_python.c" -framework Python -install_name @rpath/opengmhub.framework/opengmhub -Wl,-rpath,@loader_path/.. -o "$OURS/opengmhub"
cp "$FROM/build/iOS-dylib-Info-template.plist" "$OURS/Info.plist"
plutil -replace CFBundleExecutable -string opengmhub "$OURS/Info.plist"
plutil -replace CFBundleIdentifier -string "$PRODUCT_BUNDLE_IDENTIFIER.hub" "$OURS/Info.plist"
plutil -replace CFBundlePackageType -string FMWK "$OURS/Info.plist"
plutil -replace MinimumOSVersion -string 17.0 "$OURS/Info.plist"  # as in TARGET; Apple refuses an upload where they differ
for f in Python opengmhub; do
  codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$APP/Frameworks/$f.framework" 2>/dev/null || { echo "error: Could not sign $f." >&2; exit 1; }
done
# iOS loads native code only from frameworks, so each of Python's native modules becomes one.
. "$FROM/build/utils.sh"
PROJECT_DIR=""; PLATFORM_FAMILY_NAME=iOS
process_dylibs "$FROM" python/lib/python3.14/lib-dynload >"$WORK/log" 2>&1 || { tail -5 "$WORK/log" >&2; echo "error: Could not add Python's modules." >&2; exit 1; }
[ -z "$(find "$APP/python" "$APP/hub" -name '*.so' -o -name '*.dylib')" ] || { echo "error: Native files were left outside Frameworks." >&2; exit 1; }
