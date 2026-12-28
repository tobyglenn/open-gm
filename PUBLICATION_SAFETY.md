# Publication Safety Notes

Open GM is meant to be public. These rules keep private things out of it.

Before publishing:

- Build a clean source snapshot with `python3 tools/export_public_source.py --output ../OpenGM --zip ../OpenGM-source.zip`. Review its manifest and the explicitly listed additions before publishing. Never upload the working folder, which also holds keys, databases and caches that Git ignores.
- Do not include `.git` history from any private repo.
- Keep credentials in environment variables or local ignored config files only.
- Keep `config.json`, `.env`, workout exports, cached library files, logs, databases, screenshots, and personal fitness data out of git.
- Treat the Speediance integration as unofficial and unstable because vendor auth/API behavior can change.
- Keep this computer's own paths and signing team in `local.env` and `mobile-ios/Local.xcconfig`, which git ignores.
- Preserve upstream attribution to `hbui3/UnofficialSpeedianceWorkoutManager` and the forks in `docs/CREDITS.md`.
