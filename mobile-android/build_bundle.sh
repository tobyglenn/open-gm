#!/usr/bin/env bash
# Builds the package Google Play wants (.aab). Uploading it is a separate step, done by hand in the Play Console.
#
# Usage: build_bundle.sh [--unsigned]
#        build_bundle.sh --sign-only INPUT.aab [OUTPUT.aab]
# Signing uses an existing upload key. The password is entered at the JDK prompt and is never saved.
# Set BUNDLETOOL, OPENGM_UPLOAD_KEYSTORE and optional OPENGM_UPLOAD_ALIAS in ignored local.env.
set -euo pipefail
umask 077

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$DIR/../tools/build-env.sh"
[ -f "${BUNDLETOOL:-}" ] || { echo "Set BUNDLETOOL to Google's bundletool .jar, for example in local.env." >&2; exit 1; }

validate_bundle() {
  java -jar "$BUNDLETOOL" validate --bundle="$1" >/dev/null
  local package
  package="$(java -jar "$BUNDLETOOL" dump manifest --bundle="$1" --xpath=/manifest/@package)"
  [ "$package" = com.opengm.voice ] || { echo "Expected the Open GM Voice application id." >&2; exit 1; }
}

sign_bundle() {
  local input="$1" output="$2" verification
  [ -f "$input" ] && [[ "$input" == *.aab ]] && [[ "$output" == *.aab ]] || { echo "Specify an existing .aab and an output .aab." >&2; exit 1; }
  [ ! -e "$output" ] && [ ! -L "$output" ] || { echo "Choose a new output path. Nothing was overwritten." >&2; exit 1; }
  [ -f "${OPENGM_UPLOAD_KEYSTORE:-}" ] || { echo "Set OPENGM_UPLOAD_KEYSTORE to the existing Play upload key." >&2; exit 1; }
  validate_bundle "$input"
  if unzip -Z1 "$input" | grep -Ei '^META-INF/[^/]+\.(SF|RSA|DSA|EC)$' >/dev/null; then
    echo "This bundle already contains a signature. Select the unsigned bundle." >&2
    exit 1
  fi
  [ -t 0 ] || { echo "Use an interactive terminal for the upload key password." >&2; exit 1; }
  SIGN_DIR="$(mktemp -d "$(dirname "$output")/.opengm-sign.XXXXXXXX")"
  trap 'rm -rf "$SIGN_DIR"' EXIT
  jarsigner -keystore "$OPENGM_UPLOAD_KEYSTORE" -signedjar "$SIGN_DIR/signed.aab" "$input" "${OPENGM_UPLOAD_ALIAS:-upload}"
  verification="$(jarsigner -J-Duser.language=en -J-Duser.country=US -verify "$SIGN_DIR/signed.aab" 2>&1)"
  if [[ "$verification" != *"jar verified."* || "$verification" == *"unsigned entries"* ]]; then
    echo "Signature verification failed. No signed bundle was kept." >&2
    exit 1
  fi
  validate_bundle "$SIGN_DIR/signed.aab"
  # Output and temporary file are on the same volume. An existing output must never be replaced.
  ln "$SIGN_DIR/signed.aab" "$output"
  echo "Signed and verified locally. No upload was made."
  ls -lh "$output"
}

case "${1:-}" in
  --sign-only)
    [[ $# -eq 2 || $# -eq 3 ]] || { echo "Usage: $0 --sign-only INPUT.aab [OUTPUT.aab]" >&2; exit 2; }
    sign_bundle "$2" "${3:-${2%.aab}-signed.aab}"
    exit 0 ;;
  --unsigned|"") [[ $# -le 1 ]] || { echo "Unexpected arguments." >&2; exit 2; } ;;
  *) echo "Usage: $0 [--unsigned] or $0 --sign-only INPUT.aab [OUTPUT.aab]" >&2; exit 2 ;;
esac

# Google restricts apps that carry other apps, so the Play package comes without the machine helper unless you decide otherwise.
OPENGM_PACK_HELPER="${OPENGM_PACK_HELPER:-0}" bash "$DIR/build_apk.sh" >/dev/null
BT="$SDK/build-tools/34.0.0"
OUT="$DIR/build"
"$BT/aapt2" link --proto-format \
  -I "$SDK/platforms/android-34/android.jar" \
  --manifest "$DIR/AndroidManifest.xml" \
  -A "$DIR/assets" \
  -o "$OUT/proto.apk" \
  "$OUT/compiled_res/res.zip"

BASE="$OUT/base"
mkdir -p "$BASE/manifest" "$BASE/dex"
unzip -q "$OUT/proto.apk" -d "$BASE"
mv "$BASE/AndroidManifest.xml" "$BASE/manifest/"
cp "$OUT"/dex/classes*.dex "$BASE/dex/"
(cd "$BASE" && zip -qr "$OUT/base.zip" .)

AAB="$OUT/open-gm-voice-unsigned.aab"
java -jar "$BUNDLETOOL" build-bundle --modules="$OUT/base.zip" --output="$AAB" --overwrite
if [ "${1:-}" != "--unsigned" ] && [ -f "${OPENGM_UPLOAD_KEYSTORE:-}" ]; then
  sign_bundle "$AAB" "$OUT/open-gm-voice-release.aab"
else
  validate_bundle "$AAB"
  echo "Validated unsigned bundle. Use --sign-only with this file before uploading to Play."
  ls -lh "$AAB"
fi
