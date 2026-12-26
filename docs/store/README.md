# Store listings: drafts, not submitted

Nothing here has been sent to Apple or Google. Only the phone apps go to the stores: [App Store](app-store.md), [Google Play](google-play.md),
[privacy policy](../PRIVACY.md).

**Would they be accepted? [COMPLIANCE.md](COMPLIANCE.md) checks each app against the rules.**

## Before either app can be submitted

| | iPhone | Android |
| --- | --- | --- |
| Account | Paid Apple developer account | Google Play developer account |
| Package | Build signed for the store | App bundle (`.aab`) from `mobile-android/build_bundle.sh`, signed with a release key |
| Forms | App Privacy answers, age rating, HealthKit use | Data safety, content rating, health apps declaration, microphone service declaration with a video |
| Both | Screenshots. Speediance's permission in writing, see [COMPLIANCE.md](COMPLIANCE.md) | The same |

- Privacy policy address: <https://github.com/tobyglenn/open-gm/blob/main/docs/PRIVACY.md>
- Support address: <https://github.com/tobyglenn/open-gm/issues>

## Things to prove first

- Spoken commands on a real phone beside a real Gym Monster, including "stop" while the weight is on.
- Bluetooth with a real phone.
- Health data from a real phone.
- The Android app on a real phone.

## Risks to know about

- Reviewers have no Gym Monster. Both forms point them to Demo Mode.
- The apps need a helper installed on the Gym Monster from outside any store. A reviewer may object.
- The listings use the names Speediance and Gym Monster only to say what the app works with, and say it is unofficial.
