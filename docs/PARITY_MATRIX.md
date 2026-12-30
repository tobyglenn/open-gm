# Features and how far each has been checked

- **Tested**: automated tests, or run end to end against stand-ins (a pretend Speediance app in an Android emulator, a pretend
  Speediance server, made-up history).
- **Built, partly tested**: the parts that could be run here work; the note says what is left.

**1.4.3.** On a real Gym Monster 2S: the weight turned on and straight back off at 8 lbs, the weight was set by voice from an iPhone, and after a real restart the Mac app brought touch control back in about 8 seconds without a keyboard. Helper updates from the Mac app were also done on that machine. Speech was otherwise tested with computer voices, with and without gym noise.

**Earlier, for 1.4.1.** The Manager read an existing account's library, saved templates, calendar and set history. Account writes were exercised with simulated data. The encrypted transport was timed on a sleeping Android 13 Gym Monster using a temporary isolated responder and the new helper's server code. No physical control was exercised in that test. Physical controls mentioned below are earlier observations on a Gym Monster 2S running Speediance 3.17. Bluetooth, health permissions and voice control during live training are still to be checked.

## Phone apps and Gym Monster helper

| Feature | iPhone | Android | Still unproven |
| --- | --- | --- | --- |
| All commands per mode, chaining, "Fred", own phrases | Tested | Tested | 324 shared sentences, including ordinary talk that must do nothing, give the same result in Python, Swift and Kotlin. The full list is in [VOICE_COMMANDS.md](VOICE_COMMANDS.md) |
| Pressing the controls | Tested | Tested | On a real Gym Monster 2S (Speediance 3.17, weight off): weight, extra weight, mode and accessory, and turning the weight on and off once at 8 lbs a side. Speediance locks the weight, mode and accessory while the weight is on. Also Pilates bands, rowing levels, flip, and assistance (Speediance's Spotter: off, I, II). From a real iPhone: weight up and down, Chain, Eccentric. Turned on and off from a real iPhone with 1.4.3. Not yet: guided workouts |
| Auto Skip Rest | Built, partly tested | Built, partly tested | From helper 1.4.14. The helper ends every rest by itself, with all apps closed; the Mac, Windows and web hub have the switch too. It skipped rests in a real Free Lift workout on a Gym Monster 2S. Not yet: a guided workout. OpenGM looks for "End Rest" or "Skip Rest"; other wording and languages have to be taught once from Mirror |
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
| Touch control back after a restart | The helper does it by itself from 1.4.9. Tested | same | same | same |
| Start touch control by hand | Tested | Tested | Built, partly tested | Tested |
| Scan Speediance's screens | Tested | Built, partly tested | Built, partly tested | Built, not tested |
| Set up the StickS3 | Tested | Not available | Not available | Not available |

The new Android parts were tested between two Android emulators, one as the phone and one as the machine, on Android 14 and 16. The iPhone part was tested in the iOS simulator against the same emulators, reached through this Mac and not over real Wi-Fi. **None of them has run on a real Gym Monster yet**, which uses Android 13. The Windows part compiles, and its logic passes tests against a pretend adb. It has not run on Windows.

If a box with a pairing code is open while something else pairs, Android 16 can restart. The helper waits until such a box is closed.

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
