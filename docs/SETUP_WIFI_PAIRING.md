# Pair Open GM with a Gym Monster

For Gym Monster 1, 2 and 2S. Menu names and supported controls can change with Speediance and Android versions. Open GM is independent of Speediance. Use only equipment you own or have permission to administer.

**To explore without a machine**, open the phone app and select **Try Demo Mode**. Tap **Type** on the remote and enter “set weight to 35 pounds.” You can also view the sample Dashboard, calendar, Coach and Health screens. Nothing in these examples changes real resistance.

**For a real connection**, keep resistance off, clear the handles and keep the machine's physical off control within reach. You need the Open GM app on a Mac, a Windows PC, an Android phone or an iPhone or iPad to install the helper, and a private home network. No extra dongle is required. Never forward debugging, helper or Manager ports to the internet.

**Have an M5Stack StickS3?** [Start on the Mac, test the Stick microphone and link USB voice](OPTIONAL_DONGLE_NOTES.md). Keep Open GM running on the paired Mac for speech recognition. No phone is required. The configured Stick can also send Windows + N at sign-in when you hold its blue front bar for 1.5 seconds while idle.

## Which code goes where?

| Information | Where to find it | Where to enter it |
|---|---|---|
| Six-digit Android pairing code and pairing port | The **Pair device with pairing code** window on the machine | The pairing step on the Mac, PC or phone |
| Android connection port | The Wireless debugging page behind that window | Computer connection step |
| Helper address, port and pairing code | **Open GM Helper** on the machine | The phone's Gym Monster fields. The helper port is normally 8765. |
| Manager address and API token | Open Manager on your computer or trusted server | Optional Open Manager fields on the phone |
| Nearby verification code | The phone during a supported nearby Manager pairing | The pairing approval prompt on your Mac |

Keep codes and tokens private. Do not post them, include them in screenshots or paste them into a public issue.

## 1. Open Android settings on the machine

**Gym Monster 1 before Speediance 3.17.** From the sign-in screen, tap the Speediance logo five times, then **APP Version** six times. Choose **Setting**. Avoid Factory Reset. If reaching this screen requires signing out, make sure you can sign back in before proceeding.

**Gym Monster 2, 2S or Gym Monster 1 on Speediance 3.17 and later.** Connect a USB keyboard or one with a USB receiver. From the sign-in screen, press **Windows + N**, expand Quick Settings and choose the settings gear. If your version differs, stop and check the supported setup path before changing system settings.

For either route, open **About tablet** or **About phone**. Tap **Build number** seven times to enable Developer options. Go to **System → Developer options**. On some versions Developer options is in the main list. Enable USB debugging before Wireless debugging. Allow only your own trusted network.

Open the **Wireless debugging** page. Note the address and connection port. Choose **Pair device with pairing code** and leave the dialog open. The pairing port is temporary and differs from the connection port.

## 2. Install Open GM Helper on the machine

Use one installation method. If updating, keep the existing app and its data. A signature conflict means you need an update signed by the same publisher.

### Open GM on a Mac

1. Open **Wi-Fi Pairing**. Choose the correct machine if several appear. Check its address and enter the six-digit Android pairing code. Choose **Pair**.
2. If discovery fails, enter the machine's address, pairing port and connection port manually. Refresh the details after reopening the pairing dialog.
3. Choose **Install helper on the Gym Monster**. Verify the target before continuing. The Mac can enable screen control during setup. Review the result on the machine.

### Open GM on a phone

1. On the welcome page choose **Set up a Gym Monster**. If the phone is already connected, find it under the connection settings as **Machine setup and care**.
2. Follow the steps on the phone. It finds the machine while the code box is open. Check that the address matches the box, enter the six digits and choose **Pair**.
3. Choose **Install the helper**, then finish the list on the machine. The phone is paired with the helper at the same time.

The versions from Google Play and the App Store do not carry the helper, so they cannot do this. On Android, use the app that comes with the Mac or Windows download. On an iPhone or iPad, build the app with Xcode: run `helper-android/build_apk.sh` first, and the app takes the helper from there. Allow Local Network access when the iPhone asks.

### Open GM on a Windows PC

1. Open **Gym Monster → Set up a Gym Monster** and follow the steps. Allow adb on private networks if Windows asks.
2. Enter the six-digit code, choose **Pair**, then **Install the helper**.

If you do not see the button, that download came without the setup tools. Use the next section. Setting up a real Gym Monster from Windows has not been tried yet.

### Android Platform Tools on a computer

Use [Android SDK Platform Tools](https://developer.android.com/tools/releases/platform-tools) and the correct Open GM Helper APK from a source you trust. On Windows open PowerShell and use the Platform Tools executable for your system. The following example assumes `adb` is on your path. Replace the example address and both ports with those shown on your machine.

```sh
adb pair 192.168.1.50:37123
adb connect 192.168.1.50:41234
adb -s 192.168.1.50:41234 get-state
```

Enter the six-digit code at the pairing prompt. Only continue if `get-state` reports `device` for your Gym Monster. From the folder containing the helper APK, substitute its actual filename below. The repository's local helper build uses `helper-android/build/open-gm-helper-debug.apk`. A development APK is for supervised testing only.

```sh
adb -s 192.168.1.50:41234 install -r open-gm-helper.apk
```

After the installer reports **Success**, open **Open GM Helper** on the Gym Monster. The phone app and the machine helper are separate apps. Never install the machine helper on your phone.

## 3. Choose what the helper may do

- **Turn on screen control** enables the helper to read the machine interface and activate controls. Review the Accessibility prompt and enable only the intended service. Verify the status on the helper screen.
- **Allow Bluetooth and audio** requests the relevant Android permissions. Review the choices for your setup. The helper requests audio permission for compatible playback capture.
- **Start mirror & audio** is optional. The capture prompt allows the machine's screen and supported playback sound to reach a paired client over Wi-Fi. Keep private information off the screen while sharing.
- Review overlay permissions if you want on-screen cards. When a Manager is also connected, notes and exercise history can be copied to the machine and remain visible to others who use it.

Return to your training screen before testing. Switch off Wireless debugging when setup is done.

**The helper brings touch control back by itself after a restart, with no computer or phone.** It pairs with its own machine once, a few seconds after you set it up from the Mac, Windows or Android app. After a restart it opens Wireless debugging for a moment, starts touch control and closes it again. It needs Wi-Fi, screen control turned on and a network you chose **Always allow** for. If it fails several times it stops trying, and the apps offer **Start touch control now**.

Open GM on the Mac or Windows looks after the helper while it is open. After a restart of the Gym Monster it starts touch control again, and it installs the helper version that came with the app when the weight is known to be off. For this the helper opens Wireless debugging for a moment and closes it again. Android still accepts only computers you paired by hand, and only on a Wi-Fi network you chose **Always allow** for. Android forgets a computer after 7 days without a connection, so Open GM also connects briefly every few days. If the computer was away longer, pair it again. Keep resistance off while troubleshooting.

## 4. Connect a phone or iPad

Leave Demo Mode. Choose **Connect** on Apple devices or **Enter pairing details** on Android.

For a direct connection, enter the helper's bare local address (for example, `192.168.1.50`), port and helper pairing code. Put the port in its own field. Leave out the URL scheme and any path. Android uses **Encrypted Wi-Fi** unless you turn it off, and always encrypts the notes it sends. On Apple devices **Original Wi-Fi** is the default: the pairing code, commands, notes, screen and audio travel unencrypted, so only use trusted Wi-Fi. **Encrypted Wi-Fi** verifies the updated helper on that port and uses the next port for HTTPS. It stops on verification failure. Enable encryption on each client before checking **Require encrypted Wi-Fi** on the helper. Generate a fresh code on the machine if the old one traveled over an untrusted network. If you use a firewall, allow both ports on your trusted home network. Screen mirroring and machine audio require Wi-Fi.

For Bluetooth-only control, enter just the helper pairing code and allow Bluetooth permissions for your own machine. On Android, use **Connection** to open Bluetooth settings, pair the devices there, then return. On Apple devices, confirm system pairing prompts when connecting. Only approve a request you initiated.

For Dashboard, calendar, Coach and Health, connect an optional Open Manager. You can use a Manager without pairing a machine. Use its full HTTPS address, including any port or path prefix, and the token from **Access**. Keep the complete token together when copying a local, certificate-bound token. Choose a read-only token for viewing or a read-and-change token for messages and imports.

For nearby setup, run the compatible Mac app and choose the Mac from the phone's nearby list. Verify the request belongs to your phone and type the two groups of four characters shown on the phone into the Mac before approval. Deny unexpected requests. If the certificate or destination changes, get fresh pairing details from the trusted computer.

Save the connection. Check that the app shows the expected mode and resistance with the weight off. First compare readings with the machine itself. Use the machine's own controls if anything disagrees. Do not test with someone under load.

## 5. Create a workout by voice

1. On the computer running Manager, sign in to Speediance and sync History. Sign in to a supported provider using its current command-line app. Use `codex login` for ChatGPT, `claude auth login` for Claude or `agy login` for Google Antigravity. Use subscription sign-in. Manager does not need an API key for this feature.
2. In **GM Hub → Voice builder**, choose a provider and connect. Google also asks you to confirm the paid plan because its CLI reports sign-in and quota without a billing tier. Use only a trusted computer and paired phones. Write-enabled phones can consume subscription quota. Keep Manager running.
3. End your set and release resistance first. On your phone, pair with the desktop Manager using a read-and-change token. Open **Coach → Build by voice**. Dictate or type “Repeat my last workout at 50% with custom weights.” Review the text and approve sending it to the displayed provider. The provider interprets the words. Manager uses your local history for the calculations.
4. Check the date, exercises, reps, weights and rest. The builder uses the heaviest recorded rep in each completed set, or the set average if individual weights are absent. It rounds to 0.5 kg or one pound, keeps bodyweight movements unloaded and uses Standard mode with 60 seconds of rest unless specified. It supports 1–100% of prior weights, recorded exercises, named workouts and muscle groups. It rejects missing weights, unsupported targets and out-of-range loads.
5. Confirm **Save** only if the preview is right. This creates a new workout in Speediance. The preview expires after 15 minutes. If confirmation is interrupted, check My Workouts before trying again. To disconnect the subscription, choose **Off** in the desktop Voice builder and confirm.

## If the connection fails

- **Machine missing** — check local network access, whether both devices are on the same private network, and whether guest isolation blocks discovery. Enter the helper address manually if necessary.
- **Update or verification warning** — update the helper, Manager and phone together. Test versions from before 1.0.0 may not provide the current secure Wi-Fi connection. Do not disable certificate verification or expose an unencrypted service.
- **Code rejected** — check which code is required. **Make a new pairing code** changes the helper code for all clients. Reconnect other trusted clients using the new code.
- **Controls unavailable after an update** — verify screen control and touch status. If the Mac offers a screen scan, supervise it with resistance off and hands clear. Check the final screen and language afterward.
- **Retiring a device** — forget its pairing in the phone app, revoke its token under Manager **Access**, and remove the computer from Android's paired debugging devices if appropriate. Review the [privacy policy](PRIVACY.md) for stored notes, recordings and health imports.
