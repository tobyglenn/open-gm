# Optional Hardware Notes (M5Stack AtomS3U / StickS3)

Per project scope, this suite is built around **Direct Wi-Fi** (no dongle required).

## Do you need to order one?

**Probably not** if you are happy keeping your phone and Gym Monster on the same home Wi-Fi:
- One-time Speediance 3.17+ Wireless Debugging setup (`WIN + N`) works with **any cheap wired USB keyboard**.
- Direct Wi-Fi + `helper-android` supports voice control, live state, Smart Overlays, custom exercise notes, Screen Mirror, Audio Passthrough, and Auto Extra Weight without extra hardware.

## When ordering one later makes sense

- **No shared Wi-Fi / offline gym room** where BLE directly from phone -> dongle -> USB HID is simpler.
- **Dongle-only ring actions** (`Skip / Long Press`, `Double Press`) with guaranteed hardware-level USB HID reliability independent of Android Accessibility permissions.
- **Standalone glanceable status / audio cue:** between the two, **M5Stack StickS3** is preferable over AtomS3U if you ever order one, because it includes an LCD display and speaker (AtomS3U only has an RGB LED).

MIT open-source references if you decide to add dongle firmware later:
- `https://github.com/Fechinator/gym-monster-voice-control` (AtomS3U USB HID + `Left Arrow` toggle)
- `https://github.com/mattack65/hey-monster` (ESP32-S3 offline voice + touchscreen)
