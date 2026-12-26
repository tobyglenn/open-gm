#!/usr/bin/env bash
# Sends the finished app to Apple to be checked, then makes the .zip people download. Publishing the .zip is a separate step.
#
# First, once: create a "Developer ID Application" certificate in Xcode > Settings > Accounts > Manage Certificates,
# then run:  xcrun notarytool store-credentials opengm
# It asks for your Apple ID, team and an app-specific password, and keeps them in your Keychain.
# If pasting the password gives trouble, save_apple_signin.sh takes it from the clipboard.
set -euo pipefail
APP="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/OpenGM.app}"
OUT="${2:-$(dirname "$APP")/OpenGM.zip}"
SIGNED="$(codesign -dvv "$APP" 2>&1)"
[[ "$SIGNED" == *"Authority=Developer ID Application"* ]] || { echo "This app is not signed with a Developer ID certificate yet. Create one, then run build_app.sh again." >&2; exit 1; }
ditto -c -k --keepParent "$APP" "$OUT"
xcrun notarytool submit "$OUT" --keychain-profile "${NOTARY_PROFILE:-opengm}" --wait
xcrun stapler staple "$APP"
rm "$OUT"; ditto -c -k --keepParent "$APP" "$OUT"
spctl -a -vv "$APP"
echo "Ready to share: $OUT"
