# Can each app go in a store?

Checked on 25 December 2026 against [Apple's review guidelines](https://developer.apple.com/app-store/review/guidelines/),
[Apple's upload requirements](https://developer.apple.com/support/upcoming-requirements/) and
[Google Play's target rules](https://support.google.com/googleplay/android-developer/answer/11926878). Only Apple and Google can approve an app.

| App | Store | Answer |
| --- | --- | --- |
| iPhone and iPad | App Store | Technically ready to package. Approval is uncertain, see "The big question" |
| Android phone | Google Play | Nearly. Needs a release package (`.aab`) and a release key. Same big question |
| Mac | Mac App Store | No, not in its present form. Offer it as a notarized download |
| Gym Monster helper | None | Stays a download. It presses buttons in another app, which stores restrict, and is installed over Wi-Fi |

## The big question: Speediance's permission

Apple's rule 5.2.2 says an app that uses another company's service must be allowed to by that service's terms, and must prove it if asked.
Rule 5.2.1 covers using its names. Open GM is unofficial and has no such permission. No code change fixes this. Ask Speediance for
written permission before submitting, or accept that the app may be refused.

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
| Signed for the store | Needs the paid Apple account |
| Encryption question | Asked at upload. The app uses only Apple's built-in encryption; the account holder answers |

## Android phone

| Check | Result |
| --- | --- |
| Target Android 16 (36) | Fixed, was 34. Checked on Android 14 with the new full-screen layout; still to check on Android 16 |
| App icon | Fixed. There was none |
| Health Connect "why" page and privacy policy in the app | Fixed |
| Microphone service type | Pass. "Voice commands" is an allowed use. Play asks for a short video |
| No location use | Pass. Asked only on Android 11 and older, where Bluetooth needs it |
| Release package and key | To do. The script makes a debug `.apk` |
| New personal accounts | Play asks for 12 testers for 14 days before release, if the account was made after 13 November 2023 |

## Mac

Rule 2.4.5 needs a sandboxed app that contains everything it uses. OpenGM runs outside programs (`adb`, Python and Xcode's tools) and reads the
project folder beside it. A sandbox blocks that. The same thing means it can't yet be given to other people as a download either. For that it needs:

1. `adb`, Open Manager and the helper packed inside the app
2. The buttons that build apps from source removed
3. A Developer ID signature and Apple's notarization, which need the paid account

A small Mac App Store version that only mirrors the phone remote would be possible, but it could not set up the machine.

## If Open Manager is hosted for other people

The answers "no data collected" are true only while people run their own copy. If you host it, you hold their health data and Speediance sign-ins, so
the privacy answers and policy for both stores must say so.
