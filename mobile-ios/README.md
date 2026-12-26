# Open GM Voice iOS Localization & App Notes

Supported UI locales (matching `contracts/voice-commands.json`):
`en`, `cs`, `fr`, `es`, `it`, `de`, `pt`.

- `OpenGMVoiceCore` (SwiftPM package) builds and unit-tests directly with `swift test`.
- `App/OpenGMVoiceApp.swift` holds the SwiftUI iOS 17+ interface, Siri `AppIntents` (`TurnOnIntent`, `LongPressIntent`, `AdjustWeightIntent`), `AudioPassthroughEngine` (with `.duckOthers`), and GM1 v3.16 / v3.17+ / GM2/2S Direct Wi-Fi pairing guidance.
- To run on a physical iPhone, open `mobile-ios/` in Xcode 16+ / 27.x, add an iOS App target referencing `OpenGMVoiceCore` and `App/OpenGMVoiceApp.swift`, add `NSSpeechRecognitionUsageDescription`, `NSMicrophoneUsageDescription`, and `NSLocalNetworkUsageDescription` to `Info.plist`, and sign with your Apple Developer team.
