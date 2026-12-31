# Open GM Voice for Google Play

Listing for Android phones. Submitted to Google for closed testing on December 31, 2026, with version 1.0.0 (code 16).

| Field | Suggested value |
|---|---|
| App name | Open GM Voice |
| Short description | Control your Speediance Gym Monster by voice and see all your training. |
| Category | Health & Fitness |
| Language | English (U.S.) |
| Website | https://tobyonfitnesstech.com/projects/open-gm/ |
| Contact email | admin@tobyonfitnesstech.com |
| Privacy policy | https://tobyonfitnesstech.com/projects/open-gm/privacy/ |

## Full description

```text
Use your phone as a hands-free remote for a compatible Speediance Gym Monster, and keep your training in one place. Tap Try Demo Mode to explore the controls, training history and a sample workout without an account, equipment or health permissions.

VOICE CONTROL
During a set, say “add five pounds” or “turn off.” Browse example commands, choose a wake word, or type what you want to do. There are controls for Free Lift, guided workouts, Pilates and rowing. Commands depend on the screen and equipment you’re using.

• Hands-free listening recognizes English on your phone, on Android 12 or later. Install the offline English speech pack if prompted.
• Listening starts only when you start it, and carries on while another app is open. Stop it in the app or from the notification.
• Optional Voice Guard on Android 13 or later learns your voice for the microphone you use.
• Auto Skip Rest can end each rest and move on for you.
• See and tap the machine’s screen from your phone over Wi-Fi, with permission on the machine.

YOUR TRAINING
Sign in with the Speediance account you already have, on this phone or through Open GM on your computer.

• See today’s plan, your calendar, records and every set of a completed workout.
• Build and edit workouts, and keep extra copies in an archive with no limit.
• Ask Coach to adjust your plan, and keep notes for each exercise.
• Log food against daily targets.

With Open GM on your computer and your own ChatGPT, Claude or Google Antigravity subscription, you can also dictate a workout. Review the request before it goes to your provider. Check the weights and confirm before the workout is saved to Speediance. If you choose Claude for Coach, the app asks before each message is shared with Anthropic.

HEALTH CONNECT
On Android 14 or later, you can choose to sync records from the last 30 days: workouts, steps, distance, active calories, sleep, resting heart rate, heart rate variability, weight, body fat and VO₂ max. They add to your training history, trends and a readiness estimate. Open GM reads only when you tap Sync, and never writes to Health Connect.

PRIVACY
No ads and no tracking. The people who make Open GM receive none of your data. Wi-Fi to your Gym Monster is encrypted. You can turn that off for machine controls on a network you trust. Notes and workout details stay encrypted.

WHAT YOU NEED
Controlling a real machine needs the free Open GM Helper on a compatible Gym Monster. This app doesn’t install it. Install it with Open GM for Mac or Windows, from tobyonfitnesstech.com. Features can change when the machine’s software updates.

SAFETY
Check the weight at the machine and keep its own off control within reach. Never rely on voice or a network connection alone to release the weight. Voice Guard cannot guarantee who gave a command.

Open GM is not a medical device and does not diagnose, treat, cure or prevent any medical condition. Ask a healthcare professional for medical advice.

Open GM is an independent open-source project. It is not affiliated with Speediance.
```

## App access and foreground service review

No account is needed to review the sample screens. Choose **Try Demo Mode**, try a typed command on **Remote**, then open the training calendar from **Dashboard** and select today's completed workout. Choose a sample Coach question and inspect **Health**. This path leaves Health Connect and live machine access off. Live operation needs a compatible machine and helper, or the user's own Manager. Arrange any additional access the reviewer requires.

For `FOREGROUND_SERVICE_MICROPHONE`, describe **user-initiated voice commands during a workout**. Users start listening while the app is visible and approve microphone and notification access. The service keeps listening when the screen turns off or another app is visible. Interrupting it would prevent hands-free commands during a set. The ongoing notification includes **Stop**. The app can also stop listening. Field Debug recording is a separate opt-in.

Provide Google a working link to the current microphone demonstration through the approved review channel. It shows permission, background listening and notification Stop, with a computer voice in Demo Mode.

## Health apps declaration

Select **Activity and Fitness**. Describe this as fitness tracking and coaching. Review any additional categories against the final build. The sleep input supports a readiness estimate and the body measurements support trends. The app offers no medical treatment or sleep therapy. The Health Connect permission rationale and the listing must use the same published privacy policy.

| Read permissions | User-facing reason |
|---|---|
| `READ_EXERCISE` | Show workouts, duration, recent training load and history. Match repeat imports by record ID. |
| `READ_DISTANCE`, `READ_ACTIVE_CALORIES_BURNED` | Add distance and energy totals from the corresponding exercise intervals to workouts. |
| `READ_STEPS` | Show daily step totals and activity trends. |
| `READ_SLEEP` | Summarize sleep duration and help estimate readiness. |
| `READ_RESTING_HEART_RATE`, `READ_HEART_RATE_VARIABILITY` | Compare recent readings with the user's usual range for readiness and trends. |
| `READ_WEIGHT`, `READ_BODY_FAT`, `READ_VO2_MAX` | Show changes in body composition and aerobic fitness over time. |

The user starts each sync and can grant a subset. The app requests no Health Connect write, background-read, extended-history or route permissions. Use store evidence that demonstrates the feature for each requested category. Remove any unnecessary permission before release.

## Owner checklist

- Confirm the Play account, app ID `com.opengm.voice`, unused version code, public support email, audience, ads, age rating and testing requirements. Sign and verify the current Android App Bundle with the account's registered upload key.
- The [pictures](google-play) come from 1.0.0 build 16 in Demo Mode on a Motorola Razr, with the phone's status icons covered. Take new ones when a screen changes. The [icon](play-icon-512.png) is current.
- Resolve the [compliance checklist](COMPLIANCE.md) before answering Data safety. Do not declare zero collection just because a user controls the receiving Manager.
