#!/usr/bin/env bash
# Builds the package Google Play wants (.aab). Uploading it is a separate step, done by hand in the Play Console.
#
# Needs Google's bundletool: put the .jar from https://github.com/google/bundletool/releases in BUNDLETOOL.
# To sign it, set OPENGM_UPLOAD_KEYSTORE to your upload key. jarsigner then asks for its password; it is never saved.
# All three settings can go in local.env beside the README, which git ignores.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$DIR/build_apk.sh" >/dev/null
. "$DIR/../tools/build-env.sh"
BT="$SDK/build-tools/34.0.0"
OUT="$DIR/build"
[ -f "${BUNDLETOOL:-}" ] || { echo "Set BUNDLETOOL to the bundletool .jar, for example in local.env." >&2; exit 1; }

"$BT/aapt2" link --proto-format \
  -I "$SDK/platforms/android-34/android.jar" \
  --manifest "$DIR/AndroidManifest.xml" \
  -A "$DIR/assets" \
  -o "$OUT/proto.apk" \
  "$OUT/compiled_res/res.zip"

# A bundle keeps the same files as an .apk, in different folders.
BASE="$OUT/base"
mkdir -p "$BASE/manifest" "$BASE/dex"
unzip -q "$OUT/proto.apk" -d "$BASE"
mv "$BASE/AndroidManifest.xml" "$BASE/manifest/"
cp "$OUT"/dex/classes*.dex "$BASE/dex/"
(cd "$BASE" && zip -qr "$OUT/base.zip" .)

AAB="$OUT/open-gm-voice-release.aab"
java -jar "$BUNDLETOOL" build-bundle --modules="$OUT/base.zip" --output="$AAB" --overwrite
java -jar "$BUNDLETOOL" validate --bundle="$AAB" >/dev/null

if [ -f "${OPENGM_UPLOAD_KEYSTORE:-}" ]; then
  jarsigner -keystore "$OPENGM_UPLOAD_KEYSTORE" "$AAB" "${OPENGM_UPLOAD_ALIAS:-upload}"
  CHECK="$(jarsigner -verify "$AAB" 2>&1 || true)"
  [[ "$CHECK" == *"jar verified"* ]] || { echo "The signature did not check out." >&2; exit 1; }
  echo "Signed and ready to upload:"
else
  echo "Not signed yet. Set OPENGM_UPLOAD_KEYSTORE to your upload key and run this again:"
fi
ls -lh "$AAB"
