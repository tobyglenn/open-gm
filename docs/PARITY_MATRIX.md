# Features and how far each has been checked

- **Tested**: automated tests, or run end to end against stand-ins (a pretend Speediance app in an Android emulator, a pretend
  Speediance server, made-up history).
- **Built, partly tested**: the parts that could be run here work; the note says what is left.

**Version 1.0.0 is the first release.** Earlier downloads numbered 1.2.0 to 1.4.23 were tests of the same apps and are obsolete.

**On the machine, during those tests.** On a real Gym Monster 2S: the weight turned on and straight back off at 8 lbs, the weight was set by voice from an iPhone, and after a real restart the Mac app brought touch control back in about 8 seconds without a keyboard. Helper updates from the Mac app were also done on that machine. Speech was otherwise tested with computer voices, with and without gym noise.

**Earlier.** The Manager read an existing account's library, saved templates, calendar and set history. Account writes were exercised with simulated data. The encrypted transport was timed on a sleeping Android 13 Gym Monster using a temporary isolated responder and the new helper's server code. No physical control was exercised in that test. Physical controls mentioned below are earlier observations on a Gym Monster 2S running Speediance 3.17. Bluetooth, health permissions and voice control during live training are still to be checked.

## Phone apps and Gym Monster helper

| Feature | iPhone | Android | Still unproven |
| --- | --- | --- | --- |
| All commands per mode, chaining, "Fred", own phrases | Tested | Tested | 324 shared sentences, including ordinary talk that must do nothing, give the same result in Python, Swift and Kotlin. The full list is in [VOICE_COMMANDS.md](VOICE_COMMANDS.md) |
| Pressing the controls | Tested | Tested | On a real Gym Monster 2S (Speediance 3.17, weight off): weight, extra weight, mode and accessory, and turning the weight on and off once at 8 lbs a side. Speediance locks the weight, mode and accessory while the weight is on. Also Pilates bands, rowing levels, flip, and assistance (Speediance's Spotter: off, I, II). From a real iPhone: weight up and down, Chain, Eccentric. Turned on and off from a real iPhone. Not yet: guided workouts |
| Auto Skip Rest | Built, partly tested | Built, partly tested | The helper ends every rest by itself, with all apps closed; the Mac, Windows and web hub have the switch too. It skipped rests in a real Free Lift workout on a Gym Monster 2S. Not yet: a guided workout. OpenGM looks for "End Rest" or "Skip Rest"; other wording and languages have to be taught once from Mirror |
| Learning Speediance's screens by itself | On the machine | On the machine | One button in the Mac app; run it again after a Speediance update. It never turns the weight on |
| Hot Mic, offline recognition | Built, partly tested | Built, partly tested | A real voice on the iPhone, not yet on Android. Android needs its offline English pack on the phone |
| Voice Guard | Built, partly tested | Built, partly tested | See below |
| HUD cards: stats, exercise, progress, note | Tested | Tested | Reading values off the real Speediance screen. Pilates bands cannot be read back |
| Mirror and tap | Tested | Built, partly tested | Speed on real Wi-Fi |
| Sound to headphones alongside music | Built, partly tested | Built, partly tested | Whether Speediance allows its sound to be captured; listening on a phone |
| Siri Shortcuts, Google Assistant | Built, partly tested | Built, partly tested | Asking Siri aloud. Google Assistant needs the app on Google Play |
| Wi-Fi, Bluetooth, hybrid with backup | Built, partly tested | Built, partly tested | The encrypted GATT service requires pairing. Physical Bluetooth remains unverified |
| Demo Mode, Field Debug | Tested | Tested | Nothing is sent by itself; the share sheet opens with the recording |
| Notes passed from Open Manager to the machine | Tested | Tested | |
| Apple Health, Health Connect | Built, partly tested | Built, partly tested | Reading real data on a phone. The server side is tested |

**Voice Guard is a convenience, not a lock.** On synthetic voices it let through 4.9% of other voices and turned away 9.8% of the
owner's sentences. Someone with a similar voice, or a recording, can pass.

The phone apps are in English.

## Setting up and looking after a Gym Monster

| Job | Mac | Android | Windows | iPhone |
| --- | --- | --- | --- | --- |
| Guided steps, pairing with the 6-digit code | Tested | Tested | Built, partly tested | Tested |
| Install and update the helper | Tested | Tested | Built, partly tested | Tested |
| Touch control back after a restart | The helper does it by itself. Tested | same | same | same |
| Start touch control by hand | Tested | Tested | Built, partly tested | Tested |
| Scan Speediance's screens | Tested | Built, partly tested | Built, partly tested | Built, not tested |
| Set up the StickS3 | Tested | A Razr checked a real Stick. A real installation is tested against a pretend Stick only | Not possible, see below | Not available |

The new Android parts were tested between two Android emulators, one as the phone and one as the machine, on Android 14 and 16. The iPhone part was tested in the iOS simulator against the same emulators, reached through this Mac and not over real Wi-Fi. **None of them has run on a real Gym Monster yet**, which uses Android 13. The Windows part compiles, and its logic passes tests against a pretend adb. It has not set up a real Gym Monster.

If a box with a pairing code is open while something else pairs, Android 16 can restart. The helper waits until such a box is closed.

## The Hub's pages on a phone

A phone doesn't need a computer. Paired with a Mac or PC, it shows and changes what that computer holds. Without one, Open Manager runs inside the app. See `phone-hub/README.md`.

- **Simulator**: used in the iOS simulator against a pretend Speediance with made-up history.
- **Real phone**: opened and used on a Motorola Razr, with the same made-up history on a computer.

| Page or job | iPhone | Android | Computer only, and why |
| --- | --- | --- | --- |
| Today: readiness, week, body trends, cardio, log an activity or measurement | Simulator | Real phone | |
| Calendar: plan, move, take off, see what was done | Simulator | Real phone | Dragging a workout onto a day. Phones use buttons |
| Workouts: build, edit, import, export, archive, delete | Simulator | Real phone | |
| Progress: weekly charts, training days, records, sessions set by set | Simulator | Real phone | |
| Plan: coach chat, weekly plan, what the coach remembers | Simulator | Real phone | The Claude key stays on the computer on purpose |
| Community, Notes and my own exercises, Archive, Food | Simulator | Real phone | Sharing with other people needs a computer or a shared Open Manager |
| Files to keep, check a voice command | Simulator | Real phone | |
| Work as its own Hub, with no computer | Simulator, all pages | Real phone: starts, keeps food after closing, reaches Speediance. Not yet with a real account | Build a workout by voice, which uses the computer's own ChatGPT, Claude or Antigravity |
| Find the computer and connect in one tap, with a code | Finding it: simulator | Finding it: real phone | The code is typed on the computer |
| One sign-in for the phone and the computer | Phone to computer: simulator. Computer to phone: request tests | Request tests | A phone cannot switch the computer to another account |
| Access tokens for calendars and assistants | Not available | Not available | On purpose: a lost phone must not be able to hand out access |
| Set up the StickS3 over USB | Not possible: iPhone apps cannot open USB serial devices like the Stick | A Razr read, restarted and checked a real Stick and tried its microphone. Installing is tested against a pretend Stick that the Mac's own installer accepts too | Practising the voice commands, which uses the Mac's speech recognition. The phone only checks that the microphone works |

Notes, food and plans made on the phone's own Hub are not copied to a computer that is paired later. Workouts, the calendar and history come from Speediance, so both show the same ones.

The Windows app lists phones that ask to connect, and announces itself on Wi-Fi so they can find it. Its rules pass tests, and a Mac found its announcement. It has not yet connected to a real phone.

## The Windows app next to the Mac app

An automatic test uses the real window on a Windows PC at GitHub, with a made-up account and a pretend Gym Monster. No Windows PC has controlled a real Gym Monster yet.

| Job | Mac | Windows |
| --- | --- | --- |
| Today, calendar, workouts, progress, coach, community, notes, archive, food, exports, themes | Yes | Yes |
| Sign in to Speediance inside the app | Yes | Yes |
| Buttons and typed commands for the Gym Monster | Yes | Yes |
| Auto Skip Rest, on-screen panels, extra weight for chain and eccentric | Yes | Yes |
| Set up a Gym Monster and keep its helper up to date | Yes | Yes |
| Approve phones that ask to connect | Yes | Yes |
| Listen for voice commands with a microphone | Yes | No. It only shows how a sentence is understood. |
| Set up an M5 Stick and understand what you say to it | Yes | No |
| Field Debug and a pretend machine | Yes | No |

## Open Manager (web)

| Feature | Status | Where |
| --- | --- | --- |
| Workout builder, favorites, hidden exercises | Tested | Create, Library |
| Month calendar, drag and drop, planned next to completed | Tested | Dashboard |
| Set-by-set history, charts, records, trends, heatmap | Tested | Progress, History |
| Vita exercises, and power and resistance for each rep | Tested | History. Against a pretend server only; made from the reports in [CREDITS.md](CREDITS.md) |
| Community library: publish, browse, copy, edit | Tested | GM Hub. Shared only between people on the same server |
| Health, body and cardio, readiness | Tested | GM Hub |
| Exercise notes by web, API, MCP and coach | Tested | GM Hub |
| Coach: weekly plan, saved as workouts, changes in chat, remembers limits | Tested | GM Hub. Rule-based, runs locally |
| Coach reading free-form messages with Claude (optional, your own key) | Built, never run live | Configure the key in Access and consent separately for each shared message |
| API tokens, calendar feeds, MCP: create and revoke | Tested | GM Hub, Access |
| Many people on one server, encrypted sign-ins, under `/opengm` | Tested in code | [HOSTING.md](HOSTING.md). The nginx, gunicorn and Docker setup has not been run |

Speediance has no public API. Everything that touches your account uses the same calls as its app and can stop working at any time.

[StickS3 USB voice](OPTIONAL_DONGLE_NOTES.md) uses a wired microphone and the paired Mac for recognition. The physical Stick delivered 505 consecutive USB audio frames to a Mac with no gaps. Synthetic fixtures exercised the firmware encoder, JVM Helper and Mac speech recognition. Actual workout-distance accuracy and live resistance changes require separate supervised checks.
