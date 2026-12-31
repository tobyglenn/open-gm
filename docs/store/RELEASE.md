# Open GM 1.0.0

This is the first release. Earlier downloads numbered 1.2.0 to 1.4.23 were tests and are obsolete. The Mac and Windows apps are on GitHub. The phone apps are in preparation for TestFlight and Google Play testing. A store release needs the remaining signatures, user-facing disclosures, policy checks and supervised device testing.

## How versions work

Every app and the helper say 1.0.0. Android and Apple also keep a build number that only goes up. The apps compare the helper's build number, not its version, so a machine with a test helper numbered 1.4.x still gets 1.0.0. The M5 Stick's software has its own numbers.

| Product | Current package | Before public release |
| --- | --- | --- |
| iPhone and iPad | iOS 17+, version 1.0.0, build 11. | Answer Apple's export questions and pass beta review. Test a physical phone and iPad. |
| Android phone | API 26+, target 36, version 1.0.0, code 14. Development APK and unsigned Play bundle. | Confirm version code and certificate in Play Console. Sign the exact tested AAB with the registered upload key. Complete declarations and provide a reviewable microphone-service video link. |
| Gym Monster helper | Version 1.0.0, build 32. Existing development signing identity for local upgrade continuity. | Separate sideload only. Confirm update compatibility and physical controls in person before replacing a working installation. |
| Mac | Apple silicon, macOS 14+, Developer ID signature and hardened runtime. | Notarized and stapled for the GitHub download. Repeat for each later build. |
| Windows | Self-contained x64 WPF desktop bundle with .NET 10 and Python. | Exercise the extracted executable and real GUI on Windows. Complete Authenticode signing and installer review. |
| Source | Clean source export with a local web manager, tests, build scripts and preserved attribution. | Review the snapshot and public documentation before updating the public repository. Keep local state, private logs, signing files and provisioning profiles out of releases. |

## Compatibility and safety

Encrypted Wi-Fi is the default on Android. Original Wi-Fi is the default for the machine everywhere else. It exposes pairing codes, notes and media on the local network. Only use trusted Wi-Fi. Encrypted Wi-Fi requires an updated helper and refuses a failed verification. Check both modes in person. Review the original mode against store privacy and security requirements before public distribution.

Connect the desktop subscription in GM Hub → Voice builder. Verify provider authorization, real dictation, permission withdrawal, changes of provider, calculation accuracy and new-workout saves with a dedicated account. Confirm subscription terms permit this integration. Google reports OAuth sign-in and quota, so the operator must confirm the subscription tier. Keep current working devices and software unchanged until you can test at the machine. Use the built-in Demo mode for a first look.

- Start with resistance off and the physical stop control within reach. Confirm the right device, settings, units, controller status and accessible screen.
- Confirm Wi-Fi pairing, reconnection after sleep and a known response with a harmless command. Check a deliberate network drop. A timed-out change needs a visual check before you repeat it.
- With a spotter and safe setup, verify voice response, the physical stop, unloading, and stop priority under an actual exercise load. Measure from speaking to visible confirmation, including false triggers, background audio and the first command after idle.
- Test physical Bluetooth bonding, live mirror and audio, and permission grant and withdrawal for HealthKit or Health Connect. Verify the intended Manager account before any health transfer. Check that an older Manager cannot silently pass a private message to a third-party AI.
- Verify new workout creation, round-trip editing, calendar moves and deletion on a dedicated test account. Existing account integration was exercised read-only. If a movement has been retired, keep the original and replace or remove the missing movement explicitly.

## Release preparation

Review the [Apple listing](app-store.md), [Google listing](google-play.md), [compliance checklist](COMPLIANCE.md), [privacy policy](../PRIVACY.md) and [setup guide](../SETUP_WIFI_PAIRING.md). Confirm the support email, compliance answers, integration rights and store review instructions. Publish the reviewed policy and guide to stable public addresses before submitting those links. Do not upload a development archive, sideload APK or the machine helper as a store package.

See the [iOS export steps](../../mobile-ios/README.md), [Android build tool](../../mobile-android/build_bundle.sh), [Mac packaging steps](../../macos-app/README.md), [Windows build steps](../../windows-app/README.md) and [source publication safeguards](../../PUBLICATION_SAFETY.md).
