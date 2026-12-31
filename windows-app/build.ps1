# Builds Open GM for Windows and packs Open Manager (the server) and Python in with it, so the folder works on any PC.
# Run on Windows with the .NET 10 SDK:  powershell -ExecutionPolicy Bypass -File windows-app\build.ps1
#
# -Out       where the finished folder goes
# -Python    a folder with python.org's "embeddable" Python (on Windows)
# -PythonZip a local copy of python.org's official Windows x64 embeddable archive
# -Packages  a folder with the Python packages, to use in place of downloading them
# -Artifacts optional folder for .NET build products
# -HelperApk and -VoiceApk include both Android apps and verify them with -AndroidBuildTools
# -PlatformTools the unpacked Windows platform-tools folder from Google. With both Android apps it lets this PC set up a Gym Monster.
#            https://developer.android.com/tools/releases/platform-tools
# -Small     leaves .NET out. The PC then needs the .NET 10 Desktop Runtime.
# -SelfTest  adds the automated test (OpenGM.exe --selftest <folder>). Never give that version to anyone.
param([string]$Out = "$PSScriptRoot\build\Open GM", [string]$Python = '', [string]$PythonZip = '',
      [string]$Packages = '', [string]$Artifacts = '', [string]$HelperApk = '', [string]$VoiceApk = '',
      [string]$AndroidBuildTools = '', [string]$PlatformTools = '', [switch]$Small, [switch]$SelfTest)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$pyVersion = '3.14.11'
$windowsHost = [Environment]::OSVersion.Platform -eq 'Win32NT'
if ($Python -and ($PythonZip -or -not $windowsHost)) { throw 'Use -PythonZip to supply a verified embeddable archive.' }
if (-not $windowsHost -and -not $Packages) { throw 'Cross-building requires -Packages with the Windows x64 Python 3.14 dependencies.' }
$adbFiles = 'adb.exe', 'AdbWinApi.dll', 'AdbWinUsbApi.dll', 'NOTICE.txt'
if ($PlatformTools) {
    if (-not $HelperApk) { throw '-PlatformTools needs -HelperApk and -VoiceApk, because it installs the helper.' }
    foreach ($f in $adbFiles) { if (-not (Test-Path -LiteralPath (Join-Path $PlatformTools $f))) { throw "The Windows platform-tools folder has no $f." } }
    if ($windowsHost -and (Get-AuthenticodeSignature (Join-Path $PlatformTools 'adb.exe')).Status -ne 'Valid') { throw 'adb.exe does not carry a valid signature.' }
}
if ($HelperApk -or $VoiceApk) {
    if (-not ($HelperApk -and $VoiceApk)) { throw 'Supply both -HelperApk and -VoiceApk.' }
    if (-not $AndroidBuildTools) { $AndroidBuildTools = Join-Path $env:ANDROID_HOME 'build-tools\34.0.0' }
    $signer = Join-Path $AndroidBuildTools $(if ($windowsHost) { 'apksigner.bat' } else { 'apksigner' })
    $aapt = Join-Path $AndroidBuildTools $(if ($windowsHost) { 'aapt2.exe' } else { 'aapt2' })
    foreach ($pair in @(@($HelperApk, 'com.opengm.helper'), @($VoiceApk, 'com.opengm.voice'))) {
        & $signer verify $pair[0]
        if ($LASTEXITCODE -ne 0) { throw 'Android signature verification failed.' }
        $badging = & $aapt dump badging $pair[0]
        if ($LASTEXITCODE -ne 0 -or -not $badging[0].StartsWith("package: name='$($pair[1])'")) {
            throw "Expected an APK for $($pair[1])."
        }
        if ($pair[1] -eq 'com.opengm.helper') {
            if ($badging[0] -notmatch "versionName='([0-9.]+)'") { throw 'The helper APK has no version.' }
            $helperVersion = $Matches[1]
            if ($badging[0] -notmatch "versionCode='([0-9]+)'") { throw 'The helper APK has no build number.' }
            $helperVersion += " $($Matches[1])"
        }
    }
}

if ((Test-Path -LiteralPath $Out) -and (Get-ChildItem -Force -LiteralPath $Out)) { throw 'Choose an empty output folder.' }
New-Item -ItemType Directory -Force "$Out\OpenManager\bridge", "$Out\OpenManager\static", "$Out\OpenManager\tools", "$Out\OpenManager\templates", "$Out\OpenManager\contracts", "$Out\python" | Out-Null

Write-Host 'Building the app...'
$self = if ($Small) { 'false' } else { 'true' }
$test = if ($SelfTest) { 'true' } else { 'false' }
$buildArgs = @('-p:EnableWindowsTargeting=true', "-p:SelfTest=$test")
if ($Artifacts) { $buildArgs += @('--artifacts-path', $Artifacts) }
dotnet publish (Join-Path $PSScriptRoot 'OpenGM.csproj') -c Release -r win-x64 --self-contained $self -v q -nologo @buildArgs -o $Out
if ($LASTEXITCODE -ne 0) { throw 'The app did not build.' }

Write-Host 'Packing Open Manager...'
foreach ($f in 'accounts adaptive_training api_client api_v1 app coach coach_claude community debug_routes gm_features gm_store history lan_transport mcp_server muscles nearby_pairing services workout_builder'.Split()) { Copy-Item "$root\$f.py" "$Out\OpenManager" }
Copy-Item "$root\bridge\gm_wifi_bridge.py" "$Out\OpenManager\bridge"
Copy-Item "$root\tools\desktop_manager.py" "$Out\OpenManager\tools"
if ($SelfTest) {
    Copy-Item "$root\tools\mock_speediance.py", "$PSScriptRoot\Tests\fixture.py" "$Out\OpenManager\tools"
}
Copy-Item "$root\templates\*.html" "$Out\OpenManager\templates"
Copy-Item "$root\contracts\voice-commands.json" "$Out\OpenManager\contracts"
Copy-Item "$root\static\*.js", "$root\static\*.css" "$Out\OpenManager\static"
Copy-Item "$root\LICENSE", "$root\docs\CREDITS.md" $Out
if ($HelperApk) {
    New-Item -ItemType Directory -Force "$Out\Android" | Out-Null
    Copy-Item -LiteralPath $HelperApk -Destination "$Out\Android\open-gm-helper.apk"
    Copy-Item -LiteralPath $VoiceApk -Destination "$Out\Android\open-gm-voice.apk"
    Copy-Item "$PSScriptRoot\AndroidSetup.txt" "$Out\Android\Setup.txt"
    Set-Content "$Out\Android\helper-version.txt" -Encoding ascii -Value $helperVersion
}
if ($PlatformTools) {
    New-Item -ItemType Directory -Force "$Out\adb" | Out-Null
    foreach ($f in $adbFiles) { Copy-Item -LiteralPath (Join-Path $PlatformTools $f) -Destination "$Out\adb" }
}

Write-Host 'Packing Python...'
if ($Python) { Copy-Item "$Python\*" "$Out\python" -Include *.exe, *.dll, *.pyd, *.zip, *.txt, *.cat }
else {
    $zip = $PythonZip
    try {
        if (-not $PythonZip) {
            $zip = Join-Path ([IO.Path]::GetTempPath()) ("python-" + [Guid]::NewGuid().ToString('N') + ".zip")
            Invoke-WebRequest "https://www.python.org/ftp/python/$pyVersion/python-$pyVersion-embed-amd64.zip" -OutFile $zip -UseBasicParsing
        }
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $zip).Hash -ne '52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964') { throw 'The Python download did not match the published checksum.' }
        Expand-Archive -LiteralPath $zip -DestinationPath "$Out\python"
    } finally {
        if (-not $PythonZip -and $zip -and (Test-Path -LiteralPath $zip)) { Remove-Item -LiteralPath $zip }
    }
}
if (-not (Test-Path "$Out\python\python314.zip")) { throw 'Use the Windows x64 Python 3.14 embeddable package.' }
if ($windowsHost -and (Get-AuthenticodeSignature "$Out\python\python.exe").Status -ne 'Valid') { throw 'python.exe does not carry a valid signature.' }
$library = (Get-ChildItem "$Out\python\python3*.zip")[0]
Set-Content "$Out\python\$($library.BaseName)._pth" -Encoding ascii -Value $library.Name, '.', '..\OpenManager', '..\packages'

if ($Packages) { Copy-Item -Recurse $Packages "$Out\packages" }
else {
    # Any Python can fetch these. They are the ready-made Windows versions, whichever Python that is.
    py -m pip install --disable-pip-version-check --quiet --only-binary=:all: --platform win_amd64 --python-version 3.14 --implementation cp --target "$Out\packages" -r "$root\requirements.txt"
    if ($LASTEXITCODE -ne 0) { throw 'The Python packages did not download. Install Python from python.org first.' }
}
foreach ($extra in 'bin', 'Scripts', '.lock') {
    $path = Join-Path "$Out\packages" $extra
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
}
Get-ChildItem -Recurse -Directory $Out -Filter __pycache__ | Remove-Item -Recurse -Force
foreach ($file in 'OpenGM.exe', 'OpenGM.dll', 'python\python.exe', 'python\python314.dll', 'OpenManager\tools\desktop_manager.py',
                  'packages\flask\__init__.py', 'packages\cryptography\__init__.py') {
    if (-not (Test-Path -LiteralPath (Join-Path $Out $file))) { throw "Missing release file $file." }
}

# A launch creates private data files. Smoke-test in an isolated empty folder,
# never in the download or a real installation.
if ($windowsHost) {
    $oldData = $env:OPENGM_DATA_DIR
    $oldDb = $env:GM_MANAGER_DB_PATH
    $check = Join-Path ([IO.Path]::GetTempPath()) ("OpenGM-check-" + [Guid]::NewGuid().ToString('N'))
    try {
        $env:OPENGM_DATA_DIR = $check
        $env:GM_MANAGER_DB_PATH = $null
        & "$Out\python\python.exe" -B -c "import app, tools.desktop_manager; from cryptography.fernet import Fernet"
        if ($LASTEXITCODE -ne 0) { throw 'Open Manager does not start with the packed Python.' }
    } finally {
        $env:OPENGM_DATA_DIR = $oldData
        $env:GM_MANAGER_DB_PATH = $oldDb
        if (Test-Path -LiteralPath $check) { Remove-Item -LiteralPath $check -Recurse -Force }
    }
} else {
    Write-Warning 'Cross-build complete. Run the packed app and check Authenticode on Windows before distribution.'
}
Write-Host ("Done: {0} ({1:N0} MB)" -f $Out, ((Get-ChildItem -Recurse -File $Out | Measure-Object Length -Sum).Sum / 1MB))
