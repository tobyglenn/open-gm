# Open GM and Open Manager

Hands-free voice control for the Speediance Gym Monster, and a web manager for workouts, calendar, progress and coaching. MIT licensed.
It needs no USB dongle.

> Unofficial. Not made, approved or supported by Speediance. Speediance has no public API, so anything that uses your account can stop
> working at any time. Voice commands change real resistance: keep the machine's own off control in reach.

**What works and what is still unproven: [docs/PARITY_MATRIX.md](docs/PARITY_MATRIX.md).** The controls have been tried on one real Gym
Monster 2S with Speediance 3.17. With 1.4.3 the weight was turned on and off, and set by voice from an iPhone, on that machine, and touch control came back by itself after a restart. Voice control during an actual exercise set still needs a supervised test. See the [release notes and checklist](docs/store/RELEASE.md).

| Part | Where | Build or run |
| --- | --- | --- |
| Open Manager (web) | `app.py`, pages Dashboard, Create, Library, Progress, GM Hub | `.venv/bin/python app.py` |
| Android phone app | `mobile-android/` | `bash mobile-android/build_apk.sh` |
| iPhone and iPad app | `mobile-ios/` | open `mobile-ios/OpenGMVoice.xcodeproj` |
| Gym Monster helper | `helper-android/` | `bash helper-android/build_apk.sh` |
| Mac app | `macos-app/` | `cd macos-app && swift build` (`build_app.sh` also replaces the installed app, and with [uv](https://docs.astral.sh/uv/) installed packs in everything it needs to run on its own) |
| Windows x64 | `windows-app/` | [Build and test with .NET 10](windows-app/README.md) |
| AI assistants (MCP) | `mcp_server.py` | `python3 mcp_server.py`, or the `/mcp` address shown in GM Hub, Access |
| Pretend Gym Monster | `bridge/gm_wifi_bridge.py` | `python3 bridge/gm_wifi_bridge.py mock-server` |

- [Optional M5Stack StickS3 voice setup](docs/OPTIONAL_DONGLE_NOTES.md) connects to Helper 1.4.8 over USB and uses the paired Mac for offline recognition over encrypted Wi-Fi.
- Setting up the machine from a Mac, a Windows PC or an Android phone: [docs/SETUP_WIFI_PAIRING.md](docs/SETUP_WIFI_PAIRING.md)
- Running it as a website, for example under `/opengm`: [docs/HOSTING.md](docs/HOSTING.md)
- Everything you can say: [docs/VOICE_COMMANDS.md](docs/VOICE_COMMANDS.md)
- How the parts talk: [docs/PROTOCOL.md](docs/PROTOCOL.md) and `contracts/`

Keep the web manager private to your computer. For phone access, run a current desktop app and use nearby pairing on macOS or create a secure phone token under **GM Hub → Access & exports**. Hosted managers require a trusted HTTPS address. Original Wi-Fi is the default for existing helpers. Only use it on trusted Wi-Fi because pairing codes, controls and media travel unencrypted. Enable Encrypted Wi-Fi with a compatible helper for authenticated HTTPS. See the [connection and voice workout guide](docs/SETUP_WIFI_PAIRING.md#5-create-a-workout-by-voice). Keep the previous working setup available until you have tested it in person with the weight off.

The build scripts look for the Android SDK and Android Studio in their usual places. To use others, set `ANDROID_HOME` and `ANDROID_STUDIO`, or
put them in a file called `local.env`. For your own iPhone, put your developer team in `mobile-ios/Local.xcconfig`. Git ignores both.

---

**Mac download:** get the newest version from [Releases](https://github.com/tobyglenn/open-gm/releases/latest). It needs an Apple silicon Mac with macOS 14 or later. It brings the Gym Monster helper and the Android phone app with it.

**Windows download:** the same [Releases](https://github.com/tobyglenn/open-gm/releases/latest) page has a zip for 64-bit Windows 10 and 11. Unpack it and open `OpenGM.exe`. It is not signed yet, so Windows warns you the first time.

**Phones:** ask for the iPhone or Android beta on the [Open GM page](https://tobyonfitnesstech.com/projects/open-gm/).

## Credit and Lineage

Open Manager is built on earlier open-source work, and that code is part of this project. **[docs/CREDITS.md](docs/CREDITS.md) lists which files
came from where**, and the problems reported in the older project that are fixed here.

- **[hbui3/UnofficialSpeedianceWorkoutManager](https://github.com/hbui3/UnofficialSpeedianceWorkoutManager)** made the original. All credit for it goes
  to hbui3 and its contributors.
- **[ANPC86/SmartGymWorkoutManager](https://github.com/ANPC86/SmartGymWorkoutManager)** carried it on.
- **[clawdassistant85-netizen/speediance-smartgym-workout-manager](https://github.com/clawdassistant85-netizen/speediance-smartgym-workout-manager)**
  (OpenClaw / Aria) added the adaptive planner. Open GM started from this one.
- **[labatt](https://github.com/labatt)** worked out how Speediance reports Vita exercises and per-rep data.

hbui3 has since ended the original project:

> This project is being discontinued as Speediance is implementing security upgrades to their API infrastructure. Official alternatives for custom template management and desktop workflows are currently under development by the vendor's team.
> Thank you to everyone who contributed feedback, ideas, and support.

Why this exists: [Why Official APIs Are Not Enough for Your Fitness Data Ecosystem](https://tobyonfitnesstech.com/blog/apis-are-not-enough-speediance-whoop-garmin-and-your-data/).

---

## Features carried over from the earlier projects

### From OpenClaw / Aria

- **Adaptive Speediance planner** — `adaptive_training.py` builds readiness-aware Speediance plans from normalized training signals.
- **Readiness buckets** — classifies days into build, maintain, recover, protect, or post-BJJ-brutal modes.
- **Single-implement Speediance workouts** — selects one implement per on-device workout, usually handles, barbell, or rope.
- **On-device plus off-device split** — keeps 10 on-device Speediance exercises and optionally adds 0-2 off-Speediance accessories outside the device payload.
- **Plan uniqueness window** — compares recent training-plan signatures so generated workouts do not repeat too quickly.
- **Speediance payload conversion** — converts the planner output into the `SpeedianceClient.save_workout` exercise contract.
- **Run and step guidance** — emits a run prescription and step target alongside the strength plan.
- **Preferred coach variant selection** — defaults unspecified exercise variants to Liz / coach id `31` when available, while preserving explicit manual variant choices.
- **Auth and protocol hardening** — adds structured API/auth/protocol exceptions, reusable request sessions, better Speediance API-code handling, and optional environment-backed re-login.
- **Public safety scaffolding** — includes `.env.example`, `PUBLICATION_SAFETY.md`, and ignore rules for config files, library caches, exports, logs, databases, and virtualenvs.
- **Self-contained tests** — adaptive planner tests use fake movement pools and temp directories instead of requiring local OpenClaw data.

### From ANPC86

#### Workout Builder Enhancements
- **Live stats bar** — shows total exercises, estimated volume, total time, and rest time as you build
- **Move to top / bottom buttons** — quickly reorder exercises without repeated dragging
- **Redesigned header** — two-row layout with stats aligned to the right for a cleaner look
- **Est. Burn chip** — displays estimated calorie burn alongside other stats
- **Target Muscles radar chart** — visual breakdown of which muscle groups your workout covers
- **Vita exercise support** — correctly handles Vita exercises (level 1–10) in the builder and when saving
- **Cardio/timed exercises** — time input and dynamic preset dropdown work correctly for row, ski, and kcal modes
- **Condensed workout cards** — all key stats shown in a single line per exercise

#### Workout History
- **Full history page** — view all past workouts with date, duration, calories, and exercise details
- **Export options** — download your workout history as a file
- **Accurate timestamps** — dates display in your local timezone rather than a fixed region

#### My Workouts (Home Page)
- **Workout count** — heading shows how many custom workouts you have at a glance
- **Improved layout** — reorganized and sorted for easier navigation

#### Calendar
- **Day offset correction** — calendar highlights the correct day regardless of your timezone
- **Drag/drop scheduling support** — schedule, move, and remove custom workouts on the calendar UI

#### API Debug Console
- **Debug panel** — floating button reveals the last raw API response, useful for troubleshooting connection or data issues

#### Weight Unit Handling (Imperial / Metric)
- **Accurate LBS storage** — weights entered in Imperial are stored and retrieved correctly without incorrect unit conversion being applied
- **Preset ID preservation** — preset IDs, including `0`, are preserved when saving workouts instead of being coerced to custom mode

---

## What Is Intentionally Not Published

This repo should not contain:

- real `config.json` credentials
- `.env` files with secrets
- Speediance tokens or user IDs
- cached library payloads such as `library_cache*.json`
- workout exports, CSV files, logs, screenshots, databases, or personal fitness data
- private OpenClaw report outputs

Use `.env.example` and `config.example.json` as templates only.

---

## Running Tests

```bash
.venv/bin/python -m unittest discover -s tests
```

```bash
node --test tests/*.test.mjs
```

```bash
bash mobile-android/run_core_tests.sh && bash helper-android/run_core_tests.sh
```

```bash
cd mobile-ios && swift test
```

`tools/test_helper_emulator.py --serial <emulator>` drives the Gym Monster helper against a pretend Speediance app
(`tools/fake-gym-monster`) in an Android emulator. `tools/mock_speediance.py` is a pretend Speediance server.

The top-level `test_e2e_workouts.py` file is intentionally credential-gated and skips when no Speediance credentials are configured.

---

## Windows app

`windows-app` is GM Hub as a native Windows app: today, calendar, workout builder, progress, coach, community, notes, archive, food and exports. It brings its own Open Manager and Python. It controls the Gym Monster with buttons and typed commands, and sets up and updates its helper. It does not listen to a microphone and cannot set up the M5 Stick; the Mac app and the phones do that. Every page has been used by an automatic test on a real Windows PC with a pretend Gym Monster, never yet with a real one.

To build it on Windows, with the .NET 10 SDK and Python installed:

```powershell
powershell -ExecutionPolicy Bypass -File windows-app\build.ps1
```

## Running with Docker

Docker Compose builds the web manager, binds it to `127.0.0.1:5001` and stores private data in the `opengm-data` volume. Run the commands from the project root in a private terminal.

```sh
docker compose up -d --build
docker compose exec smart-gym-app python -c 'from app import all_accounts; print(all_accounts.get(None).store.create_api_token("Docker browser")["token"])'
```

Paste the new token into [the local browser unlock page](http://localhost:5001/unlock). Keep it private. You can revoke it from **GM Hub → Access & exports**. Back up the named data volume securely. Running `docker compose down -v` deletes it. See [hosting instructions](docs/HOSTING.md) for a shared HTTPS deployment.
