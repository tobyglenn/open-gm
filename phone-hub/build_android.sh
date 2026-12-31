#!/usr/bin/env bash
# Makes the phone's own Hub for the Android app: one zip with Python, its native libraries and the Hub's files.
# Usage: build_android.sh <zip>. Needs, from local.env or the environment:
#   OPENGM_PYTHON_ANDROID  python-3.14.*-aarch64-linux-android.tar.gz from python.org, unpacked
#   ANDROID_NDK_HOME       the Android NDK, 27 or later
# Python 3.14 with requirements.txt installed is taken from .venv, or from OPENGM_PHONE_PACKAGES (a site-packages folder).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$HERE/.."
ZIP="$1"
PREFIX="$OPENGM_PYTHON_ANDROID/prefix"
PACKAGES="${OPENGM_PHONE_PACKAGES:-$ROOT/.venv/lib/python3.14/site-packages}"
PY="${OPENGM_PHONE_PYTHON:-$ROOT/.venv/bin/python}"
TOOLS="$(echo "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
"$PY" -I "$HERE/pack.py" "$PREFIX/lib/python3.14" "$PACKAGES" "$WORK/pack"
LIBS="$WORK/pack/lib"; mkdir "$LIBS"
for lib in python3.14 crypto_python ssl_python sqlite3_python; do
  "$TOOLS/llvm-strip" --strip-unneeded -o "$LIBS/lib$lib.so" "$PREFIX/lib/lib$lib.so"
done
"$TOOLS/aarch64-linux-android26-clang" -shared -fPIC -Os -Wall -Werror -Wno-unused-parameter -fvisibility=hidden -Wl,-z,max-page-size=16384 -Wl,--no-undefined \
  -I"$PREFIX/include/python3.14" "$HERE/hub_python.c" "$HERE/hub_jni.c" -L"$PREFIX/lib" -lpython3.14 -Wl,-soname,libopengmhub.so -s -o "$LIBS/libopengmhub.so"
find "$WORK/pack/python" -name "*.so" -exec "$TOOLS/llvm-strip" --strip-unneeded {} +
find "$WORK/pack" -exec touch -t 202601010000 {} +   # the same files always make the same zip
rm -f "$ZIP"; (cd "$WORK/pack" && find . -type f | LC_ALL=C sort | zip -q -X -9 "$ZIP" -@)
