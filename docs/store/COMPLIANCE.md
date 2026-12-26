# Can each app go in a store?

Checked on 25 December 2026 against [Apple's review guidelines](https://developer.apple.com/app-store/review/guidelines/),
[Apple's upload requirements](https://developer.apple.com/support/upcoming-requirements/) and
[Google Play's target rules](https://support.google.com/googleplay/android-developer/answer/11926878). Only Apple and Google can approve an app.

| App | Store | Answer |
| --- | --- | --- |
| iPhone and iPad | App Store | Packaged and signed, ready to upload |
| Android phone | Google Play | To be signed again, then uploaded |
| Mac | Mac App Store | No. The notarized download is ready and keeps every feature |
| Gym Monster helper | None | Stays a download. It presses buttons in another app, which stores restrict, and is installed over Wi-Fi |

## Speediance's permission

Apple's rule 5.2.2 says an app that uses another company's service must be allowed to, and must show proof if asked. Rule 5.2.1 covers using its
names. Have Speediance's permission in writing, ready to attach to the review notes.

Rule 4.2.3 says an app should work without another app installed. Real use needs the helper on the Gym Monster. Demo Mode helps, but
rule 2.1 wants Apple to agree to a demo mode first, and wants it to show every feature.

## iPhone and iPad

| Check | Result |
| --- | --- |
| Public APIs only | Pass. Only Apple frameworks, no private calls |
| Built with a current Xcode and SDK | Pass. Xcode 27.3; Apple asks for 26 or later |
| Privacy manifest | Fixed. `PrivacyInfo.xcprivacy` added |
| Web address rule | Fixed. "Allow all addresses" removed; only the home network is exempt from HTTPS |
| Icon without transparency | Fixed |
| iPad can turn every way | Fixed |
| Says which health data it reads and where it goes, before asking | Fixed |
| Privacy policy inside the app | Fixed |
| Background microphone | Runs only while Hot Mic is on. Explain it in the review notes |
| Signed for the store | Pass. Version 1.1.0 signed with the App Store certificate, not uploaded |
| Encryption question | Asked at upload. The app uses only Apple's built-in encryption; the account holder answers |

## Android phone

| Check | Result |
| --- | --- |
| Target Android 16 (36) | Fixed, was 34. Checked in Demo Mode on Android 14 and 16 emulators and on a real phone with Android 17. Real speech is still to check |
| App icon | Fixed. There was none |
| Health Connect "why" page and privacy policy in the app | Fixed |
| Microphone service type | Pass. "Voice commands" is an allowed use. Play asks for a short video |
| No location use | Pass. Asked only on Android 11 and older, where Bluetooth needs it |
| Release package | Ready. `mobile-android/build_bundle.sh` makes the `.aab`, checked with Google's bundletool |
| Release key | Signing works with the account holder's upload key. 1.3.0 must be built and signed again after the latest changes |
| Store pictures | Ready, in [google-play](google-play) |
| New personal accounts | Play asks for 12 testers for 14 days before release, if the account was made after 13 November 2023 |

## Mac

Rule 2.4.5 needs a sandboxed app. OpenGM runs `adb`, Python and Xcode's tools, and the sandbox blocks using Xcode to build and install apps even
when the person installed Xcode themselves. Notarized downloads have no such rule, so that is the way to share it with everything kept.

| Check | Result |
| --- | --- |
| Works without the project folder | Fixed. `adb`, Python, Open Manager, the helper and the Android app are packed inside. Apple silicon only |
| Works as before with the project folder beside it | Pass. It then uses the folder, its data, and the buttons that build from source |
| Hardened runtime, every part signed | Fixed |
| No folder names or email address from the build Mac inside | Fixed |
| Developer ID signature and notarization | Pass. Apple accepted version 1.2.0 on 25 December 2026. `macos-app/notarize.sh` does it for later versions |

`adb` is Google's build, with its notices. Its source is Apache 2.0, but the Android SDK terms cover Google's ready-made copy, so read them before
sharing the download.

## If Open Manager is hosted for other people

The answers "no data collected" are true only while people run their own copy. If you host it, you hold their health data and Speediance sign-ins, so
the privacy answers and policy for both stores must say so.
