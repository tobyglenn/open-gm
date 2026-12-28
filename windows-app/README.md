# Open GM for Windows

Run these commands from the repository root in PowerShell on Windows x64.
Install the .NET 10 SDK and Python from python.org with the `py` launcher
and pip available. Each build requires a fresh or empty output folder.

## Connect the Gym Monster and phone

Open **Gym Monster → Change the connection** to choose the helper mode.
Original Wi-Fi works with Helper 1.3.9 and is selected by default. The
pairing code, commands and workout data travel unencrypted, so use only
a private network you trust. **Use encrypted Wi-Fi** verifies a current
helper using the same address and port. Select **Connect** to save.
If verification fails, the app stops. Enter the pairing code again when
you change the address or port.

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
Check the update certificates separately. Windows offers a voice command
preview. It does not send voice commands to the machine.

For a cross-build, supply `-Packages` with the Windows x64 CPython 3.14
wheels from `requirements.txt` installed into one directory. `-PythonZip`
accepts the official 3.14.11 x64 embeddable archive and checks its digest.
A cross-build still needs native Windows testing. Verify the bundled
Python signature, sign and verify OpenGM.exe, then archive the entire
release folder. Test the extracted app on a clean Windows PC before publishing.
