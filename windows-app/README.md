# Open GM for Windows

Run these commands from the repository root in PowerShell on Windows x64.
Install the .NET 10 SDK and Python from python.org with the `py` launcher
and pip available. Each build requires a fresh or empty output folder.

## Set up a Gym Monster from the PC

**Gym Monster → Set up a Gym Monster** guides you through opening the
machine's settings, pairs with the 6-digit Wireless debugging code, installs
or updates the helper and starts touch control. While Open GM is open it also
updates the helper when the weight is known to be off. The button appears
only in a build made with `-PlatformTools` and both APKs. It uses its own adb
server on port 15137 and never touches USB devices.

The logic is tested against a pretend adb and, from a Mac, against an Android
emulator. It has not yet run with a real Gym Monster.

## Connect the Gym Monster and phone

Open **Gym Monster → Change the connection** to choose the helper mode.
Original Wi-Fi works with Helper 1.3.9 and is selected by default. The
pairing code, commands and workout data travel unencrypted, so use only
a private network you trust. **Use encrypted Wi-Fi** verifies a current
helper using the same address and port. Select **Connect** to save.
If verification fails, the app stops. Enter the pairing code again when
you change the address or port.

A phone on the same Wi-Fi finds this PC by itself. When it asks to connect,
a card appears at the top of Open GM. Type the code shown on the phone and
select **Allow**.

Choose **Coach → Connect AI for voice workouts** to select a provider in
the local browser on this PC. The phone connects to Open Manager using
verified HTTPS regardless of the selected helper mode.

## Test locally

```powershell
dotnet run --project windows-app/Tests/Checks.csproj --configuration Release
$stage = Join-Path $env:TEMP ("OpenGM-" + [guid]::NewGuid().ToString("N"))
$testApp = Join-Path $stage "Test"
& .\windows-app\build.ps1 -Out $testApp -SelfTest
foreach ($mode in "signed-out", "signed-in") {
    $report = Join-Path $stage $mode
    $arguments = @("--selftest", ('"' + $report + '"'))
    if ($mode -eq "signed-in") { $arguments += "--signed-in" }
    $process = Start-Process (Join-Path $testApp "OpenGM.exe") -ArgumentList $arguments -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Check the test results in $report" }
    Get-Content (Join-Path $report "results.txt")
}
```

The first command runs model and HTTP tests without WPF. The separate
`-SelfTest` build uses the WPF window, a local test account, a mock Gym
Monster and temporary data. Inspect both reports and screenshots. Keep
that build out of release archives.

## Build a distribution folder

```powershell
$release = Join-Path $stage "Open GM"
& .\windows-app\build.ps1 -Out $release
```

The default bundle includes Python, Open Manager and the .NET desktop
runtime. `-Small` requires the .NET 10 Desktop Runtime on the target PC.
To include the optional Android setup guide and both installers, supply
`-HelperApk` and `-VoiceApk` with the approved signed APKs and
`-AndroidBuildTools` with the SDK folder containing apksigner and aapt2.
Add `-PlatformTools` with Google's unpacked Windows platform-tools folder to
include setup from the PC. Check the update certificates separately. The Gym Monster page sends
buttons and typed commands. It does not listen to a microphone.

For a cross-build, supply `-Packages` with the Windows x64 CPython 3.14
wheels from `requirements.txt` installed into one directory. `-PythonZip`
accepts the official 3.14.11 x64 embeddable archive and checks its digest.
A cross-build still needs native Windows testing. Verify the bundled
Python signature, sign and verify OpenGM.exe, then archive the entire
release folder. Test the extracted app on a clean Windows PC before publishing.

## Release

`.github/workflows/windows-hub.yml` uses every page of the self-test version on
a Windows PC at GitHub. Given a release tag, it also packs the download with
the Android apps from that release's Mac zip and Google's adb, opens the
unpacked copy, and adds the zip to the release. The app is not signed.
