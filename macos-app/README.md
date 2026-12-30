# Open GM for macOS

The SwiftUI app requires macOS 14 or later. Run the commands below from the
repository root on a Mac with Xcode, [uv](https://docs.astral.sh/uv/),
Android Studio, Android SDK Platform-Tools and Build-Tools 34.0.0. See
`tools/build-env.sh` for custom Android SDK locations.

## Connect the Gym Monster and phone

Use **Wi-Fi Pairing** to choose a helper connection. Original Wi-Fi is
the default and works with Helper 1.3.9. It sends the pairing code,
commands and workout data unencrypted. Use it only on a private network
you trust. For a current helper, switch on **Use encrypted Wi-Fi** and
keep the same address and port. Verification failure stops the connection.
Phone access to Open Manager always uses verified HTTPS.

Under **GM Hub → Coach**, choose **Connect AI for voice workouts**.
The local browser page lets you select a provider on this Mac. The desktop
launcher passes the user's home directory to Open Manager and removes
provider API keys from its launch environment.

## Auto Skip Rest

Turn on **Auto Skip Rest** on the Overview or Voice Remote page. When Speediance's rest screen comes up, the helper presses
**End rest** about a second later. The Gym Monster does this itself, so the Mac can be off, and the mode stays on until you
turn it off. Be ready: the next set comes sooner. It never turns the weight on or off, and presses at most twice per rest.

If your rest screen uses other words, the card says which buttons it saw. During a rest, open **Mirror** in the phone app,
choose **Teach a control** and **End rest**, and tap the button once.

## StickS3 voice

Open **Wi-Fi Pairing** and use the **M5 Stick** card for the [installer and practice test](../docs/OPTIONAL_DONGLE_NOTES.md).
During workouts keep this Mac awake with Open GM running. The Stick connects to the Gym Monster by USB. Helper 1.4.8 pauses the Stick when the Gym Monster enters Android standby and resumes on wake. It sends audio to the paired Mac over encrypted local Wi-Fi for offline speech recognition.
The packed app contains the firmware, Python and esptool. A plain Swift build
only includes the guide. Rebuilding [the firmware](../firmware/sticks3/README.md)
requires updating the expected digest in `sticks3_setup.py` after verification.
Bundled [esptool 5.7.0](https://github.com/espressif/esptool/tree/v5.7.0)
is a separate GPL-2.0-or-later tool. Keep its source and license available
for redistribution alongside the firmware's third-party notices.

## Build a standalone copy

Set `OPENGM_APP_DIR` to a fresh staging folder. **Leaving it unset replaces
OpenGM.app beside the checkout** and enables that copy's source development
features. A staged app runs the bundled manager and Python independently.

Set `OPENGM_HELPER_APK` and `OPENGM_VOICE_APK` to absolute paths to the
approved, signed Gym Monster helper and Android phone APKs for a release.
Omitting either path selects a local debug APK for that app. The packer
checks APK signatures and package names. Compare their signing certificates
with the intended update keys separately.

```sh
stage="$(mktemp -d)"
export OPENGM_APP_DIR="$stage/Mac"
export OPENGM_SWIFT_BUILD_DIR="$stage/swift"
CODESIGN_IDENTITY=- bash macos-app/build_app.sh
app="$OPENGM_APP_DIR/OpenGM.app"
codesign --verify --deep --strict "$app"
```

The example uses ad hoc signing for local checks. For direct distribution,
use the full Developer ID Application identity in place of `-`. Check the
signature, request notarization and staple the approved ticket before
publishing. A local signature check does not establish Gatekeeper acceptance.

## Exercise the packaged manager

```sh
OPENGM_TEST_RESOURCES="$app/Contents/Resources" \
OPENGM_TEST_SCREENSHOTS="$stage/screenshots" \
  swift test --package-path macos-app --scratch-path "$OPENGM_SWIFT_BUILD_DIR"
codesign --verify --deep --strict "$app"
```

This uses test accounts, loopback services and separate temporary data. It
checks the manager lifecycle, session changes, calendar, workouts, history,
command sequencing and installer responses. The optional screenshots render
SwiftUI offscreen. Check that the integration test ran and did not skip.
Without `OPENGM_TEST_RESOURCES` it uses the checkout and its `.venv`.
Microphone recognition, Android installation and physical controls still
need supervised device checks with the machine unloaded.
