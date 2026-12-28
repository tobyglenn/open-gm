#!/bin/bash
# Export an existing release archive through Xcode's automatic signing. No upload.
set -euo pipefail
umask 077
if [ "$#" -ne 2 ]; then
    echo "Usage: bash export_store.sh <OpenGMVoice.xcarchive> <new-output-directory>" >&2
    exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
archive="$1"
destination="$2"
if [ ! -d "$archive/Products/Applications/OpenGMVoice.app" ]; then
    echo "Expected an OpenGMVoice archive." >&2
    exit 2
fi
if [ -e "$destination" ]; then
    echo "Choose a new output path to preserve earlier exports." >&2
    exit 2
fi
python3 "$here/verify_release.py" "$archive"
mkdir -p "$destination"
options="$destination/ExportOptions.local.plist"
trap 'rm -f "$options"' EXIT
python3 - "$archive" "$options" <<'PY'
import plistlib, sys
from pathlib import Path
app = plistlib.loads((Path(sys.argv[1]) / "Info.plist").read_bytes())["ApplicationProperties"]
settings = dict(method="app-store-connect", destination="export", signingStyle="automatic",
                teamID=app["Team"], manageAppVersionAndBuildNumber=False, uploadSymbols=False,
                generateAppStoreInformation=False, stripSwiftSymbols=True, testFlightInternalTestingOnly=False)
Path(sys.argv[2]).write_bytes(plistlib.dumps(settings))
PY
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$destination/store" \
    -exportOptionsPlist "$options" -allowProvisioningUpdates
python3 "$here/verify_release.py" "$destination/store/OpenGMVoice.ipa" | tee "$destination/verifications.json"
echo "Verified $destination/store/OpenGMVoice.ipa. No upload was performed."
