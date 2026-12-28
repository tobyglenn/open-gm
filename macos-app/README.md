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
