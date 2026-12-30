# Open GM for iPhone and iPad

Open `OpenGMVoice.xcodeproj` and select the shared **OpenGMVoice** scheme. The app supports iOS and iPadOS 17 or later. The current interface and offline speech recognition are English. The shared command contract contains other languages, but the app does not provide translated versions of the interface.

## Explore without a machine

Tap **Try Demo Mode** on the welcome screen. No Speediance credentials, pairing, Health permissions or microphone are needed to try these steps.

1. On **Remote**, change resistance, switch modes or tap **Type** and enter “set weight to 35 pounds.” Practice turning the weight on and off.
2. On **Dashboard**, open the calendar, choose a completed workout and inspect its exercises and sets.
3. On **Coach**, try a suggested prompt. The replies are local examples.
4. On **Health**, inspect sample readiness and trends. Demo Mode never imports Apple Health data.

Entering or leaving Demo Mode stops listening, audio and unsaved debug recording, discards pending commands and clears the previous session's data. Leaving it restores any saved real connections. Check which mode is active before sending commands.

## Connect your own equipment

- **Set up a Gym Monster** on the welcome screen puts Open GM Helper on a machine without a computer, and **Machine setup and care** under **Connect** updates it and starts touch control. The app carries the helper only when `../helper-android/build_apk.sh` ran before you build it in Xcode. Archives for the App Store never carry it, and these buttons are then hidden.
- **Remote** needs Open GM Helper on a supported Gym Monster. Tap **Connect**, choose **Original** or **Encrypted** for machine Wi-Fi, then enter the local address, helper port (normally 8765) and pairing code. Save the connection. Screen and audio require Wi-Fi. Bluetooth uses the separate paired service on Helper 1.4 or later.
- **Original** is the default for new or previously unset pairings and works with Helper 1.3.9. It sends the helper code, commands, machine status, overlay data, screen and audio using unencrypted HTTP. Only use this on trusted home Wi-Fi. Anyone able to read the traffic could see the code or machine data. Choose **Encrypted** before connecting if your network is shared.
- **Encrypted** checks an anonymous signed certificate description on the entered port and uses pinned HTTPS on the next port for the paired helper. It needs Helper 1.4 or later. It never falls back to Original. Use **Connect** to change the mode deliberately. A saved connection change stops listening, ends media streams and discards pending app work. Always check the machine and release the weight before switching. Changing the Wi-Fi mode does not change Open Manager, Apple Health or Bluetooth security.
- **Dashboard**, **Coach** and **Health** need Open Manager. To approve a nearby pairing, type the two groups of four characters shown on your phone into your Mac. For manual setup, use the full HTTPS address and complete token from **Access**. A Manager-only connection works without a machine. Calendar entries and completed sessions are read-only in the app.
- Pairing codes, tokens and any pinned Manager certificate fingerprint are stored in Keychain. If a server certificate or destination changes, get fresh pairing details. Update older components together. See the [pairing guide](../docs/SETUP_WIFI_PAIRING.md).
- **Apple Health** sharing is optional. After confirming the destination, the app requests read access and sends permitted information from the last 30 days to that Manager. It does not write to Health.
- **Coach** saves messages to your Manager. Send uses its built-in rules. If Claude is enabled, **Send with Claude** asks separately each time before sharing a message, recent conversation, settings and plan details with Anthropic. Older Managers must be updated before sending.
- **Build by voice** in Coach needs an available ChatGPT, Claude or Google Antigravity subscription on the computer running Open Manager. It is separate from Coach chat. Open the builder with the weight off. Hands-free control stops and stays off. Select **Dictate request** to use on-device English dictation, or type. For example, try “Use my last workout, custom weights at 50%.” Edit the text and approve sending it to the named provider. Your desktop sends the text and generic instructions using that subscription. Anything personal in the request is shared. Audio, workout history and Health records are not attached. Open Manager calculates the weights locally. Review every set, rest period and warning. **Save to Speediance** asks again before adding the workout to the account connected to your Manager. An uncertain save is never retried automatically. Check Speediance before submitting another draft.
- **Hands-free listening** requires microphone permission and on-device English speech recognition. Voice Guard enrollment is microphone-specific. An optional Field Debug recording can include audio, transcripts and command results. Review before sharing the archive.
- Check resistance and body position at the machine. Keep its own off control within reach. Issuing **Turn off** cancels pending app commands, but cannot recall a command the machine already received. Use the machine's controls immediately if a connection or response is uncertain.

## Build and test

The project already includes the app, entitlements, usage descriptions, resources, App Intents and UI tests. The Swift package exports `OpenGMVoiceCore` for the sibling macOS app. Keep the shared command contract and bundled copy in sync.

Run these commands from `mobile-ios` with full Xcode selected. Set `WORK` to a fresh writable build directory outside the source tree. Choose installed simulator model and runtime identifiers from `xcrun simctl list devicetypes` and `xcrun simctl list runtimes`.

```sh
: "${WORK:?Set WORK to a fresh build directory}"
mkdir -p "$WORK"
cmp ../contracts/voice-commands.json App/voice-commands.json
swift test --scratch-path "$WORK/swift"
bash UITests/run_simulator.sh "$WORK/phone" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max com.apple.CoreSimulator.SimRuntime.iOS-27-3
bash UITests/run_simulator.sh "$WORK/tablet" \
  com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-12GB com.apple.CoreSimulator.SimRuntime.iOS-27-3
```

The runner creates and deletes one isolated simulator per invocation. It saves logs, screenshots, test summaries and cleanup evidence in the specified directory. Its paired tests use a local loopback fixture with invented records and a delayed response. Test pairing is compiled only for Debug simulator builds. UI tests skip physical devices. Set `OPENGM_TEST_PYTHON` to a Manager Python interpreter with `cryptography` before running Swift tests to exercise both Wi-Fi modes against temporary loopback helpers. Real microphone, Siri, Bluetooth, HealthKit transfer, mirror and machine behavior require supervised device checks before release.

## Archive and export

Use the correct Apple developer team and an unused build number for the target app. For an independent fork, update the bundle identifier, capabilities and verification script for your own app. The internal package verifier expects the official bundle identifier.

```sh
xcodebuild -project OpenGMVoice.xcodeproj -scheme OpenGMVoice -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$WORK/archive-build" \
  -archivePath "$WORK/OpenGMVoice.xcarchive" archive
python3 verify_release.py "$WORK/OpenGMVoice.xcarchive"
bash export_store.sh "$WORK/OpenGMVoice.xcarchive" "$WORK/store-export"
```

The archive can carry a development signature. The export uses Xcode automatic distribution signing, can contact Apple for provisioning, and requires an authorized Apple account or suitable signing material. Use a new output directory for each attempt. A successful export verifies the resulting IPA locally and leaves upload and App Store Connect review separate. Keep signing files, archives, logs and real device captures private.
