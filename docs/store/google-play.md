# Open GM Voice for Google Play

Draft for Android phones. No submission has been made.

| Field | Suggested value |
|---|---|
| App name | Open GM Voice |
| Short description | Control your cable gym by voice and review your training with Open Manager. |
| Category | Health & Fitness |
| Language | English (U.S.) |
| Support website | https://github.com/tobyglenn/open-gm/issues |
| Privacy policy | https://github.com/tobyglenn/open-gm/blob/main/docs/PRIVACY.md |

## Full description

```text
Use your phone as a remote for a compatible Speediance Gym Monster. Tap Try Demo Mode to explore controls, training history and a sample workout without an account, equipment or health permissions.

During a set, say “add five pounds” or “turn off.” Browse example commands, choose a wake word, or type what you want to do. See controls for Free Lift, guided workouts, Pilates and rowing. Commands depend on the screen and equipment you’re using.

• Hands-free listening uses an on-device English recognizer on Android 12 or later. Install the offline English speech pack if prompted.
• Start listening in the app. You can stop it in the app or from the Android notification while training.
• Optional Voice Guard on Android 13 or later learns a voice profile for the microphone you use.
• Use Wi-Fi or compatible Bluetooth for commands. Screen mirroring and machine audio require Wi-Fi and permission on the machine.

Wi-Fi to your Gym Monster is encrypted and needs an up-to-date Open GM Helper. You can turn encryption off for machine controls on a network you trust. Notes and workout details stay encrypted.

With a connected desktop subscription to ChatGPT, Claude or Google Antigravity, you can dictate a workout based on completed sets. Review the request before sharing its text with your provider. Check the weights and confirm before saving a new workout to Speediance.

Connect your own Open Manager over HTTPS to see progress, review the training calendar and inspect the sets in a completed workout. Coach saves your conversation on your Manager and can update your plan and exercise notes. If you choose Claude, the app asks each time before sharing your message, recent conversation, Coach settings and plan details with Anthropic.

On Android 14 or later, choose whether to share records from Health Connect with your Manager. Sync reads the categories you allow from the last 30 days. Workouts, steps, distance and active calories show your activity. Sleep duration, resting heart rate and heart rate variability help estimate readiness. Weight, body fat and VO₂ max show fitness trends. Open GM never writes to Health Connect.

Real control requires Open GM Helper 1.4 or later installed separately on a compatible Gym Monster using a computer. Some software versions need the computer again after a restart. Features can change with machine software updates.

Check resistance at the machine and keep its own off control within reach. Never rely on voice or a network connection alone to release the weight. Voice Guard cannot guarantee who issued a command.

Open GM is not a medical device and does not diagnose, treat, cure, or prevent any medical condition. Consult a healthcare professional for medical advice, diagnosis or treatment.

Open GM is an independent open-source project, unaffiliated with Speediance.
```

## App access and foreground service review

No account is needed to review the sample screens. Choose **Try Demo Mode**, try a typed command on **Remote**, then open the training calendar from **Dashboard** and select today's completed workout. Choose a sample Coach question and inspect **Health**. This path leaves Health Connect and live machine access off. Live operation needs a compatible machine and helper, or the user's own Manager. Arrange any additional access the reviewer requires.

For `FOREGROUND_SERVICE_MICROPHONE`, describe **user-initiated voice commands during a workout**. Users start listening while the app is visible and approve microphone and notification access. The service keeps listening when the screen turns off or another app is visible. Interrupting it would prevent hands-free commands during a set. The ongoing notification includes **Stop**. The app can also stop listening. Field Debug recording is a separate opt-in.

Provide Google a working link to the current microphone demonstration through the approved review channel. The local 39-second video shows consent, permissions, background listening and notification Stop. A file on the build computer cannot serve as the review link.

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
- Use the current eight 1080 × 1920 Demo Mode screenshots from release evidence. The six [older screenshots](google-play) predate the current screens. Check the [icon](play-icon-512.png) and [feature graphic](google-play/feature-graphic.jpg) against the shipping app.
- Resolve the [compliance checklist](COMPLIANCE.md) before answering Data safety. Do not declare zero collection just because a user controls the receiving Manager.
