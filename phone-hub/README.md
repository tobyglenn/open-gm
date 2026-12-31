# The phone's own Hub

Runs Open Manager inside the iPhone and Android apps, so a phone works with no computer around. When a phone is paired with a computer it
uses the computer's Hub. When it isn't, or the computer can't be reached, it can use its own.

- **No network port.** The app hands each request to Python in the same process, so no other app can reach it.
- **Private storage.** Everything stays in the app's own folder and out of backups. The Speediance session is locked with a key from the
  iOS Keychain or the Android Keystore. The password is not kept.
- **One sign-in.** A paired phone and computer pass the Speediance session, never the password, to whichever of them is not signed in
  (`/api/v1/account/session`). Signing out on purpose is respected until a person signs in again.
- **Separate records.** Notes, food and plans made on the phone's own Hub are not copied to the computer. Workouts, the calendar and
  history come from Speediance, so both show the same ones.

| File | What it does |
| --- | --- |
| `phone_hub.py` | Starts the Hub and answers one request at a time from the app |
| `hub_python.c`, `hub_jni.c` | Start Python and call it, from Swift and from Kotlin |
| `pack.py` | Collects Python's library, the packages and the Hub's files |
| `OpenSSL.xcprivacy` | OpenSSL's own privacy file, unchanged from its 3.5.10 source. Apple requires it in the iPhone app |
| `build_android.sh`, `install_ios.sh` | Put all of it in each app. `mobile-android/build_apk.sh` and Xcode run them |

## Build it

Both apps build without it, and then ask for a computer as before. To include it, install `requirements.txt` in a Python 3.14 `.venv` in the
project and put these in `local.env`:

- `OPENGM_PYTHON_ANDROID`: the opened `python-3.14.x-aarch64-linux-android.tar.gz` from python.org
- `ANDROID_NDK_HOME`: Android NDK 27 or newer
- `OPENGM_PYTHON_IOS`: the folder with `Python.xcframework` from BeeWare's `Python-3.14-iOS-support`

It adds about 12 MB to the Android app, which needs a 64-bit phone for it.
