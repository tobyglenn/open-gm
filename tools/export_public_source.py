#!/usr/bin/env python3
"""Export an inspected working tree with no Git history, local settings or build output.

Run from a Git checkout with Python 3.9+. No third-party Python packages are needed.

    python3 tools/export_public_source.py --dry-run
    python3 tools/export_public_source.py --output ../OpenGM --zip ../OpenGM-source.zip

Both targets must be new paths outside the checkout. The ZIP contains an OpenGM/
folder. Review the selected files before publication. This tool does not publish.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import tempfile
import unicodedata
import zipfile

ROOT = Path(__file__).resolve().parents[1]

# Exact paths reviewed for this release. Never glob an untracked tools, docs,
# tests or app folder. Once a path is tracked, Git also supplies its file mode.
ADDITIONS = set("""
.dockerignore Dockerfile workout_builder.py tests/test_workout_builder.py
mobile-android/src/main/kotlin/com/opengm/voice/WorkoutBuilder.kt
mobile-android/src/main/kotlin/com/opengm/voice/WorkoutDraft.kt
mobile-android/tests/TransportTest.kt mobile-android/tests/HelperReadingTest.kt
shared-android/AdbConnection.kt shared-android/AdbPairing.kt shared-android/AdbTls.kt shared-android/DebugDoor.kt
shared-android/HelperShell.kt shared-android/run_tests.sh shared-android/tests/AdbCryptoTest.kt shared-android/tests/AdbLiveTest.kt
mobile-ios/App/WorkoutBuilderView.swift mobile-ios/App/WorkoutDictation.swift
mobile-ios/Sources/OpenGMVoiceCore/WorkoutBuilder.swift
mobile-ios/Tests/OpenGMVoiceCoreTests/WiFiModeTests.swift
mobile-ios/Tests/OpenGMVoiceCoreTests/WorkoutBuilderTests.swift
helper-android/src/main/kotlin/com/opengm/helper/HelperTls.kt
macos-app/Sources/OpenGMApp/Nearby.swift macos-app/Tests/OpenGMAppTests/SecureDesktopTests.swift
mobile-ios/Sources/OpenGMVoiceCore/PinnedHTTPS.swift mobile-ios/Tests/OpenGMVoiceCoreTests/PinnedHTTPSTests.swift
tools/export_public_source.py tools/build_web_css.sh tools/desktop_manager.py tools/verify_manager_ui.py
tests/browser/manager.cjs tests/test_release_contracts.py tests/test_public_export.py tests/test_browse.py
static/TAILWIND-LICENSE.txt static/browse.css static/browse.js static/manager.css static/utilities.css static/workouts.js
macos-app/README.md
mobile-android/tests/PolicyTest.kt mobile-android/tests/device/test_release.py
mobile-ios/OpenGMVoice.xcodeproj/xcshareddata/xcschemes/OpenGMVoice.xcscheme
mobile-ios/Tests/OpenGMVoiceCoreTests/SafetyTests.swift
mobile-ios/UITests/AppUITests.swift mobile-ios/UITests/run_simulator.sh
mobile-ios/export_store.sh mobile-ios/verify_release.py
contracts/machine-scenes.json mobile-android/tests/HubDataTest.kt mobile-android/tests/MachineSceneTest.kt mobile-ios/UITests/hub_fixture.py
""".split())
for _folder, _names in {
    "macos-app/Sources/OpenGMApp": """
        CalendarSection.swift Components.swift HubModel.swift HubView.swift MachineCommands.swift
        ManagerProcess.swift ProgressSection.swift WorkoutsSection.swift""",
    "macos-app/Tests/OpenGMAppTests": "DesktopTests.swift ManagerIntegrationTests.swift",
    "mobile-android/src/main/kotlin/com/opengm/voice": "HubActivity.kt HubCharts.kt HubData.kt HubTraining.kt HubWorkouts.kt MachineScene.kt PhoneHub.kt AppPolicy.kt DemoData.kt HelperReading.kt MachineInstaller.kt MachineSetupActivity.kt StickInstaller.kt StickSetup.kt StickSetupActivity.kt SecureTransport.kt TrainingCalendar.kt TrainingPages.kt",
    "mobile-ios/App": "HubPhone.swift PhoneHub.swift MachineSetup.swift MachineSetupView.swift RemoteTab.swift TrainingCalendar.swift TrainingTabs.swift",
    "mobile-ios/Tests/OpenGMVoiceCoreTests": "MachineSceneTests.swift MachineSetupTests.swift",
    "mobile-ios/Sources/OpenGMVoiceCore": "MachineScene.swift AdbConnection.swift AdbPairing.swift Connection.swift SampleTraining.swift TrainingMonth.swift WorkoutCommands.swift",
    "helper-android": """
        src/main/kotlin/com/opengm/helper/CarePlan.kt src/main/kotlin/com/opengm/helper/SelfCare.kt tests/CareTest.kt""",
    "windows-app": """
        PhoneCare.cs PhonePairing.cs
        MachineCare.cs MachineSetup.cs MachineSetupView.cs Tests/MachineChecks.cs AndroidSetup.txt CalendarPage.cs Charts.cs CoachPages.cs DailyPages.cs Hub.cs ManagerClient.cs
        OpenGM.csproj OpenGM.ico Program.cs ProgressPage.cs README.md SelfTest.cs Server.cs Shell.cs
        Tests/Checks.csproj Tests/Program.cs Tests/fixture.py Theme.cs Theme.xaml Ui.cs WorkoutFiles.cs
        WorkoutPages.cs Workouts.cs app.manifest build.ps1""",
    "mobile-android/tests": "StickTest.kt fake_sticks3.py",
    "firmware/sticks3/loader": "LICENSE-MIT.txt README.md esp32s3.json",
    "phone-hub": "README.md OpenSSL.xcprivacy build_android.sh hub_jni.c hub_python.c hub_python.h install_ios.sh pack.py phone_hub.py",
}.items():
    ADDITIONS.update(f"{_folder}/{name}" for name in _names.split())

REQUIRED = ADDITIONS | set("""
LICENSE README.md PUBLICATION_SAFETY.md docs/CREDITS.md docs/PRIVACY.md docs/store/README.md
app.py accounts.py api_client.py api_v1.py services.py gm_store.py requirements.txt
docker-compose.yml .github/workflows/build.yml .github/workflows/windows-hub.yml tools/build-env.sh
contracts/voice-commands.json contracts/voiceprint-model.json shared-android/LinkProtocol.kt
helper-android/AndroidManifest.xml mobile-android/AndroidManifest.xml
mobile-ios/Signing.xcconfig mobile-ios/OpenGMVoice.xcodeproj/project.pbxproj
mobile-ios/Package.swift macos-app/Package.swift macos-app/pack_standalone.sh
""".split())
ADDITIONS.update({"docs/store/RELEASE.md", "tests/test_health_imports.py", "lan_transport.py", "tests/test_transport.py", "mobile-android/tests/TransportTest.kt"})

BINARY_ASSETS = {
    "windows-app/OpenGM.ico",
    "docs/store/play-icon-512.png",
    "mobile-ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png",
    "mobile-android/res/drawable-nodpi/ic_launcher_foreground.png",
    *("docs/store/google-play/" + name + ".jpg" for name in (
        "1-set", "2-voice", "3-rest", "4-pilates", "5-dashboard", "6-session", "7-coach", "8-health", "feature-graphic")),
}
TEXT_EXTENSIONS = set("""
.cjs .cs .csproj .css .entitlements .html .js .json .kt .manifest .md .mjs .pbxproj .plist
.ps1 .py .sh .strings .swift .txt .xaml .xcprivacy .xcscheme .xml .yml .yaml
""".split())
# The M5 Stick's own source. Exact paths, so these file types stay blocked elsewhere.
STICK = "firmware/sticks3/"
STICK_IMAGE = STICK + "opengm-sticks3.bin"
SPECIAL_FILES = {*(STICK + name for name in (
                     "OpenGMStickS3/GMUSB.h", "OpenGMStickS3/OpenGMStickS3.ino", "OpenGMStickS3/Phrases.inc",
                     "OpenGMStickS3/Speech.h", "OpenGMStickS3/partitions.csv", "tests/voice.cpp")),
                 "phone-hub/hub_python.c", "phone-hub/hub_python.h", "phone-hub/hub_jni.c",
                 ".gitignore", ".dockerignore", ".env.example", "LICENSE", "Dockerfile",
                 "mobile-ios/Signing.xcconfig", "static/.gitkeep"}
PRIVATE_DIRS = set("""
.git .aws .ssh .claude .codex .idea .vscode .build .gradle .swiftpm .venv .pytest_cache
__pycache__ accounts backups bin build cache caches data deriveddata dist exports field_debug
logs media_cache node_modules obj out private screenshots secrets test-results tmp xcuserdata
""".split())
PRIVATE_NAME = re.compile(
    r"(?:^|[._-])(?:accounts?|authkey|backup|credentials?|cookies?|field[_-]?debug|"
    r"health[_-]?export|library[_-]?cache|local|passwords?|private|secrets?|sessions?|"
    r"tokens?|workout[_-]?export)(?:[._-]|$)", re.I)
SENSITIVE = [
    (re.compile(r"-----BEGIN [ A-Z0-9]*PRIVATE KEY-----"), "private key"),
    (re.compile(r"\b(?:gh[pousr]_[a-zA-Z0-9]{35,}|github_pat_[A-Za-z0-9_]{45,}|"
                r"sk-[A-Za-z0-9_-]{32,}|(?:AKIA|ASIA)[A-Z0-9]{16}|gm_(?:[0-9a-f]{24}\.)?[A-Za-z0-9_-]{43})\b"),
     "credential"),
    (re.compile(r"""(?i)\b(?:password|secret|api[_-]?key|[a-z_]+_token|token|authorization|client_secret)"""
                r"""["']?\s*[:=]\s*["'][A-Za-z0-9_.+/=-]{24,}["']"""), "embedded credential"),
    (re.compile(r"(?im)^\s*(?:SPEEDIANCE_(?:TOKEN|USER_ID|PASSWORD)|OPENGM_SECRET_KEY|GM_HELPER_TOKEN)"
                r"""[ \t]*=[ \t]*[^#\s'"$\x5c]"""), "configured account"),
    (re.compile(r"""(?i)\b(?:DEVELOPMENT_TEAM|DevelopmentTeam|PROVISIONING_PROFILE_SPECIFIER)\s*=\s*["']?[A-Z0-9]{10}\b"""),
     "machine signing configuration"),
    (re.compile(r"""(?:^|[\s"'(=\x60])(?:/(?:Users|Volumes)/[A-Za-z0-9]|[A-Za-z]:\\+Users\\+[A-Za-z0-9])"""),
     "machine-specific path"),
    (re.compile(r"(?i)\b[a-z0-9_.%+-]+@(?:gmail|icloud|outlook|yahoo)\.com\b"), "personal email address"),
]


class Blocked(Exception):
    """A publication issue. Messages contain file names and categories, never file contents."""


@dataclass(frozen=True)
class Source:
    name: str
    body: bytes
    executable: bool

    @property
    def mode(self) -> int:
        return 0o755 if self.executable else 0o644


def git(root: Path, *args: str) -> bytes:
    result = subprocess.run(["git", "-C", str(root), *args], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if result.returncode:
        raise Blocked("Cannot read the source checkout with Git.")
    return result.stdout


def validate_name(name: str) -> None:
    p = PurePosixPath(name)
    if (p.is_absolute() or p.as_posix() != name or ".." in p.parts or re.search(r"[\x00-\x1f\x7f\\:]", name)
            or any(part.endswith((".", " ")) for part in p.parts)):
        raise Blocked("Unsafe source path.")
    if any(part.lower() in PRIVATE_DIRS or part.lower().endswith((".app", ".xcarchive")) for part in p.parts[:-1]):
        raise Blocked(f"{name}: private or generated directory")
    if name in SPECIAL_FILES or name in BINARY_ASSETS or name == STICK_IMAGE:
        return
    if p.suffix.lower() not in TEXT_EXTENSIONS:
        raise Blocked(f"{name}: unreviewed file type")
    if p.name.lower() in {"config.json", "google-services.json", "googleservice-info.plist", "local.env"}:
        raise Blocked(f"{name}: private settings")
    if name not in {"accounts.py", "contracts/field-debug.schema.json", "mobile-ios/Sources/OpenGMVoiceCore/FieldDebug.swift"} and PRIVATE_NAME.search(p.name):
        raise Blocked(f"{name}: possible private data")


def validate_content(name: str, body: bytes) -> None:
    if name in BINARY_ASSETS:
        magic = {".ico": b"\x00\x00\x01\x00", ".png": b"\x89PNG\r\n\x1a\n", ".jpg": b"\xff\xd8\xff"}
        if not body.startswith(magic[PurePosixPath(name).suffix]):
            raise Blocked(f"{name}: unexpected asset type")
        return
    if name == STICK_IMAGE:
        # Only the build that the Mac installer accepts, and nothing personal inside it.
        if body[:1] != b"\xe9" or hashlib.sha256(body).hexdigest() not in (ROOT / "macos-app/sticks3_setup.py").read_text("utf-8"):
            raise Blocked(f"{name}: not the reviewed Stick software")
        if b"/Users/" in body or b"/home/" in body:
            raise Blocked(f"{name}: local path")
        return
    try:
        text = body.decode("utf-8-sig")
    except UnicodeDecodeError:
        raise Blocked(f"{name}: unexpected binary content") from None
    if "\0" in text:
        raise Blocked(f"{name}: embedded binary data")
    if name == "mobile-ios/Signing.xcconfig":
        # The checked-in project needs the public optional include. No actual
        # team, provisioning profile, signing identity or local path may ship.
        directives = [s.strip() for s in text.splitlines() if s.strip() and not s.strip().startswith("//")]
        if directives != ['#include? "Local.xcconfig"']:
            raise Blocked(f"{name}: expected the portable signing template")
        text = re.sub(r"DEVELOPMENT_TEAM\s*=\s*(?:ABCDE12345|A1B2C3D4E5|ABCDEFGHIJ|1234567890|YOURTEAMID|YOURTEAM01)\b", "", text)
    if name == "config.example.json":
        try:
            sample = json.loads(text)
        except ValueError:
            raise Blocked(f"{name}: invalid configuration example") from None
        if not isinstance(sample, dict) or any(sample.get(k) for k in ("user_id", "token", "custom_instruction", "password")):
            raise Blocked(f"{name}: populated example settings")
    if name == ".env.example":
        for line in text.splitlines():
            line = line.strip()
            if line and not line.startswith("#") and not re.fullmatch(
                    r"SPEEDIANCE_(?:(?:USER_ID|TOKEN)=|REGION=(?:Global|China|EU|US)|UNIT=[01])", line):
                raise Blocked(f"{name}: populated or unexpected environment setting")
    for pattern, reason in SENSITIVE:
        if pattern.search(text):
            raise Blocked(f"{name}: {reason}")


def collect(root: Path, required=REQUIRED) -> list[Source]:
    """Read each current file once, then validate and export those same bytes."""
    root = root.resolve()
    if Path(os.fsdecode(git(root, "rev-parse", "--show-toplevel").rstrip(b"\n"))).resolve() != root:
        raise Blocked("A Git checkout root is required.")
    modes = {}
    for entry in git(root, "ls-files", "--stage", "-z").split(b"\0"):
        if not entry:
            continue
        meta, raw = entry.split(b"\t", 1)
        mode, _, stage = meta.split()
        name = raw.decode("utf-8")
        if stage != b"0" or mode not in (b"100644", b"100755"):
            raise Blocked(f"{name!r}: conflict, submodule or symbolic link")
        modes[name] = mode == b"100755"
    for raw in git(root, "ls-files", "-z", "--others", "--exclude-standard").split(b"\0"):
        name = os.fsdecode(raw)
        if name in ADDITIONS:
            modes[name] = None

    files = []
    folded = set()
    for name, executable in sorted(modes.items()):
        validate_name(name)
        path = root
        for part in PurePosixPath(name).parts:
            path /= part
            if path.is_symlink():
                raise Blocked(f"{name}: symbolic link")
        try:
            info = path.stat()
        except FileNotFoundError:
            raise Blocked(f"{name}: missing tracked file, resolve the deletion in Git") from None
        if not stat.S_ISREG(info.st_mode) or info.st_size > 2 * 1024 * 1024:
            raise Blocked(f"{name}: unexpected file type or size")
        key = unicodedata.normalize("NFC", name).casefold()
        if key in folded:
            raise Blocked(f"{name}: ambiguous path on a case-insensitive volume")
        folded.add(key)
        data = path.read_bytes()
        validate_content(name, data)
        if executable is None:
            executable = bool(info.st_mode & 0o111)
        files.append(Source(name, data, executable))
    missing = sorted(required - set(modes))
    if missing:
        raise Blocked("Missing release inputs: " + ", ".join(missing))
    return files


def write_archive(files: list[Source], path: Path) -> None:
    with zipfile.ZipFile(path, "x", compression=zipfile.ZIP_DEFLATED) as archive:
        for file in files:
            entry = zipfile.ZipInfo("OpenGM/" + file.name, (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = (stat.S_IFREG | file.mode) << 16
            archive.writestr(entry, file.body, compress_type=zipfile.ZIP_DEFLATED)
    with zipfile.ZipFile(path) as archive:
        if archive.namelist() != ["OpenGM/" + f.name for f in files] or any(
                archive.read("OpenGM/" + f.name) != f.body for f in files):
            raise Blocked("Source archive verification failed.")


def export(files: list[Source], root: Path, output: Path | None, archive: Path | None) -> None:
    """Preflight both targets, then materialize the exact checked snapshot."""
    if not (output or archive):
        raise Blocked("Specify --output, --zip or --dry-run.")
    for dest in (output, archive):
        if dest is None:
            continue
        if dest.is_symlink() or dest.exists() or dest.resolve().is_relative_to(root.resolve()):
            raise Blocked("Targets must be new paths outside the checkout.")
        if not dest.parent.is_dir():
            raise Blocked("Create the parent directory for each target first.")
    if output and archive and output.resolve() == archive.resolve():
        raise Blocked("Choose separate folder and archive paths.")
    if archive and archive.suffix.lower() != ".zip":
        raise Blocked("Archive paths must end with .zip.")
    with tempfile.TemporaryDirectory(prefix=".opengm-export-", dir=(archive or output).parent) as tmp:
        staged = Path(tmp) / "source.zip"
        if archive:
            write_archive(files, staged)
        if output:
            output.mkdir(mode=0o700)
            for item in files:
                path = output / item.name
                path.parent.mkdir(parents=True, exist_ok=True)
                with path.open("xb") as handle:
                    handle.write(item.body)
                path.chmod(item.mode)
                if path.read_bytes() != item.body:
                    raise Blocked(f"{item.name}: materialized file verification failed")
        if archive:
            # A hard link on the same volume never overwrites an existing file.
            os.link(staged, archive)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, help="New folder outside the checkout")
    parser.add_argument("--zip", type=Path, help="Optional new ZIP outside the checkout")
    parser.add_argument("--dry-run", action="store_true", help="Validate the selection without writing")
    parser.add_argument("--list", action="store_true", help="Show the reviewed relative file names")
    args = parser.parse_args()
    if args.dry_run and (args.output or args.zip):
        parser.error("Choose a dry run or an export.")
    try:
        files = collect(ROOT)
        if args.list:
            for file in files:
                print(file.name)
        if not args.dry_run:
            export(files, ROOT, args.output, args.zip)
        print(f"Verified {len(files)} files, {sum(len(f.body) for f in files):,} bytes.")
        if args.zip:
            print("ZIP SHA-256", hashlib.sha256(args.zip.read_bytes()).hexdigest())
        return 0
    except Blocked as exc:
        print(f"Source export blocked. {exc}", file=sys.stderr)
    except (OSError, UnicodeError, zipfile.BadZipFile) as exc:
        print(f"Source export failed ({type(exc).__name__}). No contents were logged.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
