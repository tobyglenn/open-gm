# Open GM Voice for the App Store

Draft for iPhone and iPad. No submission has been made.

| Field | Suggested value |
|---|---|
| Name | Open GM Voice |
| Subtitle | Voice control for cable gyms |
| Category | Health & Fitness |
| Language | English (U.S.) |
| Promotional text | Try hands-free training in Demo Mode. Practice commands, explore a sample week, and see how a completed workout breaks down into sets and reps. |
| Keywords | workout,strength,training,resistance,remote,sets,reps,calendar,pilates,rowing,fitness |
| Support URL | https://github.com/tobyglenn/open-gm/issues |
| Privacy policy URL | https://github.com/tobyglenn/open-gm/blob/main/docs/PRIVACY.md |

## Description

```text
Control a compatible Speediance Gym Monster from your iPhone or iPad. Try the controls first with an example workout. Demo Mode works without a machine, account or health permissions.

During a set, say “add five pounds” or “turn off.” Use a wake word, type a command, or use the buttons. See example phrases for Free Lift, guided workouts, Pilates and rowing. Commands depend on the screen and equipment you’re using.

• Choose hands-free listening with on-device English speech recognition on supported devices.
• Use Siri Shortcuts for common actions. Siri follows your Apple settings.
• Set up optional Voice Guard for a microphone you use when training.
• Connect over Wi-Fi or compatible Bluetooth. Screen mirroring and machine audio need Wi-Fi and permission on the machine.

Original Wi-Fi sends the helper code and machine traffic unencrypted. Use only a trusted network. Encrypted Wi-Fi requires a compatible helper.

With a connected desktop subscription to ChatGPT, Claude or Google Antigravity, you can dictate a workout based on completed sets. Review the request before sharing its text with your provider. Check the weights and confirm before saving a new workout to Speediance.

Connect your own Open Manager over HTTPS to see recent training, browse the calendar and inspect completed sets. Coach can help adjust a plan and save exercise notes. It saves your conversation on your Manager. If you choose Claude, the app asks each time before sharing your message, recent conversation, Coach settings and plan details with Anthropic.

You can choose to send permitted records from the past 30 days of Apple Health to your Manager. See workouts, sleep and fitness trends alongside a readiness estimate. Open GM never writes to Apple Health.

Real control requires Open GM Helper 1.4 or later installed separately on a compatible Gym Monster using a computer. Some software versions need the computer again after a restart. Features can change with machine software updates.

Check the load on the machine and keep its own off control within reach. Never rely on voice or a network connection alone to release resistance. Voice Guard cannot guarantee who issued a command.

Open GM is for general fitness. Consult a healthcare professional about medical concerns. Open GM is an independent open-source project, unaffiliated with Speediance.
```

## App Review notes

Open the app labeled **Open GM** and tap **Try Demo Mode**. Reviewing the sample screens requires no account, pairing, microphone access or personal health records.

1. On **Remote**, inspect **Commands**. Tap **Type**, enter “set weight to 35 pounds” and run it. Try the simulated on and off controls, then choose Pilates and add two bands.
2. On **Dashboard**, open **Training calendar** and select today's completed workout. Inspect exercises and sets.
3. On **Coach**, pick a sample question. On **Health**, review the sample readiness score and trend lines. These examples stay in the demo.
4. Tap **Leave demo**. If reviewing the live functions, use the approved test equipment and Manager access arranged for review. The helper runs on the separate gym screen. It is not installed by the iOS app.

Live controls, real media streams, Bluetooth, real Coach changes and Apple Health import need compatible equipment or a Manager. The demo simulates the remote and screen, uses sample training records, and disables live Health import and machine audio. Do not use production credentials or a customer's gym for review.

The audio background mode supports hands-free listening during user-started sets and machine audio playback. The Bluetooth central mode supports the paired helper. Users can stop listening in the app. On-device English speech recognition is required for in-app voice commands. Siri and Shortcuts use Apple's own services. The local network permission supports discovery, pairing and communication with devices on the user's network.

## Owner checklist

- Bundle `com.imobuild.opengmvoice`, minimum iOS or iPadOS 17. Verify the next build number in App Store Connect. Export and validate the current distribution IPA with an authorized account. The older 1.1.0 export does not contain these changes.
- Use the current nine 6.9-inch iPhone captures at 1320 × 2868 and nine 13-inch iPad captures at 2752 × 2064 from the release evidence. They contain sample data. Refresh any changed screens before upload.
- Publish the matching privacy policy and setup guide before submission. Check the support contact and confirm what additional review access or hardware Apple needs. Resolve the [compliance checklist](COMPLIANCE.md), including data disclosures, Speediance authorization and safety testing. Do not paste test instructions that rely on unarranged equipment.
