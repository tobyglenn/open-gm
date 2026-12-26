# Direct Wi-Fi Setup & Pairing Guide (Gym Monster 1, and Gym Monster 2 / 2S)

No M5Stack dongle is required for Direct Wi-Fi. Both your phone/Mac and the Gym Monster just need to be on the same local Wi-Fi network.

The Gym Monster 2 and 2S use the same steps, so they are treated as one here.

## Path A — Gym Monster 1 before 3.17 (`31600` / v3.16)

1. Log out of the Speediance app on the Gym Monster.
2. On the login screen, tap the **Speediance logo 5 times**.
3. Tap **APP Version 6 times**.
4. Tap **Setting** *(do NOT tap Factory Reset)*.
5. Open **About phone / tablet** -> tap **Build number 7 times** to unlock Developer options.
6. Open **System -> Developer options**.
7. Turn on **USB debugging** first.
8. Turn on **Wireless debugging** and allow on your home Wi-Fi network.
9. Tap **Pair device with pairing code** and note:
   - IP Address
   - Pairing Port
   - 6-digit Pairing Code
   - Main Wireless Debugging Connection Port (shown on the previous screen)

## Path B — Gym Monster 2 / 2S, and Gym Monster 1 on 3.17 or later

1. Plug any **wired USB keyboard** (or wireless keyboard with a 2.4 GHz USB dongle — Bluetooth-only keyboards won't work before pairing) into the Gym Monster USB port.
2. On the Speediance login screen, press **`WIN + N`** to open the Android quick panel.
3. Swipe down and tap the **Settings gear icon**.
4. Open **About phone / tablet** -> tap **Build number 7 times**.
5. Open **Developer options** -> enable **USB debugging** (on a Gym Monster 1 this has to come first) -> enable **Wireless debugging**.
6. Tap **Pair device with pairing code** and note the IP, pairing port, 6-digit code, and connection port.

## Provision the On-Machine Helper APK from your Mac

```bash
python3 bridge/gm_wifi_bridge.py discover

python3 bridge/gm_wifi_bridge.py pair \
  --host 192.168.1.50 \
  --pair-port 37123 \
  --connect-port 41234 \
  --code 123456 \
  --model gm1 \
  --fw 3.16

python3 bridge/gm_wifi_bridge.py install-helper \
  --host 192.168.1.50 \
  --connect-port 41234 \
  --apk helper-android/build/open-gm-helper-debug.apk
```

On the Gym Monster screen inside **Open GM Helper**:
1. Grant **Display over other apps** (for Smart Overlays & Custom Notes banner).
2. Enable **Open GM Helper** in **Accessibility Settings** (for hands-free UI control).
3. Tap **Start Mirror & Audio** when prompted to grant **Screen Capture / Audio Playback Capture**.
4. Open Speediance. The controls for version 3.17 are built in. After a Speediance update, open **Scan Speediance's screens** in the
   Mac app and press **Scan every language**: it opens Speediance's pages by itself, learns the new words and places, and puts
   everything back. Keep the weight off and hands off the handles while it runs. A control it does not cover can still be taught
   by hand in the phone's Mirror.

**Touch control stops when the Gym Monster restarts.** Speediance's Android does not let an app touch the screen, so OpenGM on the
Mac starts a small part of the helper over Wireless debugging. After a restart, turn Wireless debugging on again and open the
Mac app; it starts by itself.

## Test Without Touching Your Gym Monster First

```bash
python3 bridge/gm_wifi_bridge.py mock-server --port 8765 --token dev-token
```

Then point the Manager (`GM Hub`), Android app, or iOS app to `http://<your-mac-ip>:8765` with token `dev-token`.
