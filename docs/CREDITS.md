# Where the code comes from

Open Manager grew out of an older project, and its code is still here. It is copied in and changed, not used as a dependency.

| Project | What it gave |
| --- | --- |
| [hbui3/UnofficialSpeedianceWorkoutManager](https://github.com/hbui3/UnofficialSpeedianceWorkoutManager) (MIT) | The original: the web app, the Speediance client, sign-in, settings, library, workout builder and first tests |
| [ANPC86/SmartGymWorkoutManager](https://github.com/ANPC86/SmartGymWorkoutManager) | A fork of it: builder improvements, history and export, calendar fixes, debug console, Docker, more tests |
| [clawdassistant85-netizen/speediance-smartgym-workout-manager](https://github.com/clawdassistant85-netizen/speediance-smartgym-workout-manager) | A fork of that: the adaptive planner, safer sign-in and clearer errors. Open GM started from its commit `734a4ad` |

## Files that came from there

Changed since:

- `api_client.py`, `app.py`, `adaptive_training.py`, `debug_routes.py`
- every page in `templates/` except `gm_hub.html`, `progress.html` and `unlock.html`
- `.gitignore`, `docker-compose.yml`, `requirements.txt`, `.github/workflows/build.yml`, `PUBLICATION_SAFETY.md`, `README.md`

Unchanged:

- `static/workout-logic.js`, `debug_calendar.py`, `llm_prompt.txt`, `config.example.json`, `.env.example`, `LICENSE`
- `test_e2e_workouts.py`, `tests/test_unit.py`, `tests/test_adaptive_training.py`, `tests/workout-logic.test.mjs`

Everything else was written for Open GM: the phone apps, the Mac app, the Gym Monster helper, `bridge/`, `contracts/`, `tools/`, and the
hub, coach, history, community, accounts and assistant parts of Open Manager.

## Fixes for problems reported there

All three were found and explained in detail by [labatt](https://github.com/labatt).

| Report | Fixed here in |
| --- | --- |
| [1: Vita sets shown as unfinished rep sets](https://github.com/clawdassistant85-netizen/speediance-smartgym-workout-manager/issues/1) | `static/history-sets.js`, `templates/history.html`, `templates/browse.html`, `history.py`, `coach.py` |
| [2: show power, resistance and form scores for each set](https://github.com/clawdassistant85-netizen/speediance-smartgym-workout-manager/issues/2) | `static/history-sets.js`, `templates/history.html` |
| [3: Vita missing because of an old app version number](https://github.com/clawdassistant85-netizen/speediance-smartgym-workout-manager/issues/3) | `api_client.py` |

These were tested against a pretend Speediance server that behaves as the reports describe, not yet against a real account.

Exercise pages without a coach or video follow [pull request 1](https://github.com/ANPC86/SmartGymWorkoutManager/pull/1) by nikolaifischer on the ANPC86 project.

## Other sources

- `nearby_pairing.py` and the Android files `HostDiscovery.kt` and `PairingStore.kt` are adapted from AniimoControl, an earlier app by
  the author of Open GM.
- `Fechinator/gym-monster-voice-control` (MIT) and `mattack65/hey-monster` (MIT) were read for ideas about USB and voice control.
- The feature list was inspired by `gmvoice.tech` and `gm-manager.com`. None of their code is used.

The phone apps carry Python 3.14 (PSF License 2), from python.org for Android and from BeeWare's Python-Apple-support for iPhone. It includes
OpenSSL (Apache License 2.0), SQLite (public domain), libffi (MIT), mpdecimal (BSD), bzip2, XZ and Zstandard (BSD). With it come Flask, Werkzeug,
Jinja, MarkupSafe, Click, ItsDangerous, Blinker, Requests, urllib3, idna, charset-normalizer and certifi. Their licenses are inside each app.

The Android app also carries the Open GM software for the M5 StickS3 with [its notices](../firmware/sticks3/THIRD_PARTY_NOTICES.txt), and
Espressif's [esp-flasher-stub](../firmware/sticks3/loader/README.md) (MIT), which writes it to the Stick.

Speediance and Gym Monster are names of their owner. This project is not made, approved or supported by Speediance.
