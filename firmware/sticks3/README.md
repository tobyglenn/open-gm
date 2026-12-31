# Open GM USB microphone for M5Stack StickS3


**The Stick is a wired USB microphone.** During workouts it plugs into the Gym Monster. Open GM Helper 1.4.8 or later forwards the audio over encrypted local Wi-Fi to the paired Mac. Keep Open GM running and the Mac awake on the same network. The Mac recognizes English speech locally and sends the command and display feedback back to the Helper. There is no wake word or confirmation. Nearby speech can change resistance. Keep the machine’s physical stop in reach.

## Install and practice

1. Open **Wi-Fi Pairing** and choose **Set up Stick** on the **M5 Stick** card. After setup, the same card shows its battery, software and connection. Connect the [StickS3](https://docs.m5stack.com/en/core/StickS3) to the Mac with a USB-C data cable. Follow the current prompt. Already running Open GM? Go straight to the voice check.
2. When prompted, hold the [recessed Power button](https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1207/stickS3_button.png) beside the blue S3 label until the green light blinks, then release it. Keep the Stick connected. The screen may go dark. The Mac automatically shows **Download mode detected**.
3. Confirm the label says **STICK S3** and choose **Install Open GM**. Leave the cable connected until the Stick restarts and the Mac offers the voice check. If Open GM is already current, the installer skips rewriting it. When replacing software and settings, it saves a private copy automatically. Find it later under **Help → Show saved copies**.
4. Turn off other voice remotes. Choose **Start voice check** and speak from workout distance. Say **turn the weights off**, then **turn the weights on** when prompted. In practice, USB audio goes straight to the Mac and no action reaches the machine. The app advances after it hears each action. The first use may require downloading the English speech model or granting Speech Recognition access. If recognition is unreliable, stay in practice.

To update a Stick that already runs Open GM, connect it to the Mac with a data cable and choose **Update Stick software** on the voice check screen. The Mac checks the USB device before and after restarting it. Follow the side button instructions only if prompted. When it finishes, the screen shows the version that was on the Stick, the version it installed and the version the Stick reports after restarting. The Stick also shows its version while it waits for the Mac.

### With an Android phone

Open GM 1.4.23 or later on Android can install and update the Stick without a computer. The phone needs USB host support, which most have. Plug the Stick into the phone with a USB-C data cable and open **Connection → M5 Stick**, or **Set up a Gym Monster → M5 Stick**. Follow the prompts, and tap **OK** each time Android asks about USB: the Stick restarts during an update, and Android asks again after every restart. The phone makes the same checks as the Mac, saves a private copy of the old software first, and reads everything back afterwards. It also shows the battery and whether the microphone works. Recognizing speech during workouts still needs the Mac.

An iPhone cannot do this, because iOS does not let apps use USB devices like the Stick.

## Connect the machine

1. Turn resistance off, clear the handles and keep the machine's physical off control in reach. Check **Open GM Helper** on the machine. If already running 1.4.8 or later with screen and touch control, skip to step 3.
2. For an existing automatic update, keep Speediance on the home screen and the paired Mac app open on the same private Wi-Fi. If needed, use [Wi-Fi Pairing steps 1–3](SETUP_WIFI_PAIRING.md) on the Mac. At the sign-in screen, if the instructions call for a keyboard, connect the Stick to a USB data port on the Gym Monster. With the Stick idle, hold the blue bar below the display for 1.5 seconds. Release, expand Quick Settings and select the gear. A conventional keyboard works too.
3. Plug the configured Stick into the Gym Monster with a USB data cable. Open GM Helper connects automatically in the background. If Android asks for USB access, allow the connection for your own Stick and select **Always use** if available. Check for **Linked** on the Stick. If it stays in practice, check the cable and reconnect. To see USB status, use **M5 Stick → Not connecting? → Help connecting to the Gym Monster → Open Helper on Gym Monster** from the paired Mac while Speediance is on its home screen.
4. When the Stick is linked and the Mac receives audio, say **turn the weights on** or **turn the weights off** once. No display interaction is needed. “Stop” and “too heavy” also request release. “Harder” and “easier” change rowing level. “Heavier” and “lighter” adjust weight by five pounds when allowed. Find examples in **M5 Stick → Voice commands**. The screen reports the phrase, a missed match, or the Helper’s result. **Sent** means the request left the Mac. **Done** means the Helper verified it. **Not verified** means check the machine before lifting or retrying.
5. If the Stick says **No USB link**, the Gym Monster has not answered on the cable: reconnect it there. The Stick keeps trying by itself. If it says **Waiting for Mac**, check Open GM is running on the paired Mac, both devices use the same private Wi-Fi, and Helper is updated. Voice Remote shows microphone status. The audio link always uses encrypted Wi-Fi, even if other controls use Original Wi-Fi. Closing Open GM or losing the connection stops recognition. The Stick cannot act independently. Use **Pause Stick mic** to suspend listening. After a machine restart, leave Open GM open to restore touch control.
6. Unplug the device to end the session. Double-click Power to shut the Stick down on battery.

The phone and Mac Voice Remotes remain separate options with their own microphones and a broader vocabulary. Use one listening device at a time. No offline Bluetooth or ring bridge is included. This installer is specific to StickS3 and cannot configure AtomS3U.

## USB protocol

The Stick captures 16 kHz mono signed PCM16LE. It advertises MIC 1 and streams only during a renewable two-second request. Each PCM line includes the session, sequence number and 320 base64-encoded samples. The Helper forwards recent consecutive frames to one authenticated Mac. It checks the attachment, session and age of the command’s source audio before the machine acts. The Stick displays RESULT messages. It never issues resistance commands. No audio is stored by this path.

## Build and verify

Use Arduino CLI (tested with 1.6.1), Python 3 and an isolated build directory. From this folder run the following in Bash.

```bash
export ARDUINO_BOARD_MANAGER_ADDITIONAL_URLS=https://espressif.github.io/arduino-esp32/package_esp32_index.json
arduino-cli core update-index
arduino-cli core install esp32:esp32@4.0.0
arduino-cli lib update-index
arduino-cli lib install M5GFX@0.3.2 M5Unified@0.3.2
./build.sh /absolute/path/to/build
```

The script builds for ESP32-S3 with 8 MiB flash, octal PSRAM and TinyUSB. It checks the bootloader, partition layout and application before writing the combined image. Pin the new verified SHA-256 in the Mac installer and rebuild the app. Run `bash tests/run.sh` for host-only USB simulation. The product advertises as Open GM StickS3, VID 303a and PID 0002. USB IDs alone do not identify the board.

## Dependencies

See [third-party notices](THIRD_PARTY_NOTICES.txt) for M5Unified, M5GFX, Arduino-ESP32 and TinyUSB.


## Battery and turning it off

The battery at the top right of the Stick is green above 40%, yellow from 16% to 40% and red at 15% or less. A bolt means it is charging. The Mac shows the same level. Both are estimates from the battery voltage and read a little high while charging.

Charge it from any USB-C charger, the Mac or a USB port that supplies power. It charges whether it is on or off. Plugging it in turns it on, so to charge it while off, plug it in first and then turn it off.

Tap the blue bar below the display three times to turn it off. Double-clicking Power does the same. While it is off it cannot wake with the Gym Monster. Press Power, or unplug it and plug it in again, to turn it on.

The battery is small (250 mAh). On battery the screen dims after 15 seconds without news. If the Gym Monster sleeps and its port gives no power, the Stick switches itself off after two hours so it is not flat the next day; press Power to turn it on again. The Mac says when the port gives no power.

## Automatic standby

When Android reports that the Gym Monster has gone to sleep, Helper 1.4.8 stops forwarding microphone audio and discards pending Stick commands. With the standby firmware installed, the Stick also stops microphone capture and turns its display off. Wake the Gym Monster normally. With Open GM running on the paired Mac, a fresh connection starts automatically. A manual microphone pause stays in effect while the Stick remains connected. If sleep breaks the USB link, Helper 1.4.10 or later reconnects the Stick by itself after the machine wakes. With an older Helper, unplug the Stick and plug it in again. If the machine drops the USB port itself, current Stick software restarts its own connection within seconds, and restarts the Stick if that fails. Update an older Stick once from the Mac to get this.

**Linked: no reading** (formerly **Linked: unknown**) means USB is connected and Speediance has not supplied a weight state. Open a workout to check resistance. That message alone does not indicate sleep. A screensaver that leaves Android awake may also leave the microphone active. Unplug the Stick to disconnect it.
