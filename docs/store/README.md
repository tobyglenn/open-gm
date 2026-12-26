# Store listings: drafts, not submitted

Nothing here has been sent to Apple or Google. Only the phone apps go to the stores: [App Store](app-store.md), [Google Play](google-play.md),
[privacy policy](privacy-policy.md).

## Before either app can be submitted

| | iPhone | Android |
| --- | --- | --- |
| Account | Paid Apple developer account | Google Play developer account |
| Package | Build signed for the store | App bundle (`.aab`) with a release key. Today's script makes a debug `.apk` |
| Technical | Add a privacy manifest (`PrivacyInfo.xcprivacy`). Explain or narrow "allow all web addresses" (`NSAllowsArbitraryLoads`) | Raise the target from Android 14 (34) to what Play asks for at the time |
| Forms | App Privacy answers, age rating, HealthKit use | Data safety, content rating, Health Connect declaration, microphone foreground service declaration with a video |
| Both | Screenshots, a public web address for the privacy policy, a support address | The same |

## Things to prove first

- Spoken commands on a real phone beside a real Gym Monster, including "stop" while the weight is on.
- Bluetooth with a real phone.
- Health data from a real phone.
- The Android app on a real phone.

## Risks to know about

- Reviewers have no Gym Monster. Both forms point them to Demo Mode.
- The apps need a helper installed on the Gym Monster from outside any store. A reviewer may object.
- The listings use the names Speediance and Gym Monster only to say what the app works with, and say it is unofficial.
