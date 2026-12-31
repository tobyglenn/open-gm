#!/usr/bin/env python3
"""Verify an Open GM iOS archive or store export. Outputs no user, device, or signing identifiers."""
import argparse
import hashlib
import json
import plistlib
import subprocess
import tempfile
from datetime import datetime, timezone
from pathlib import Path


def run(*args):
    result = subprocess.run(args, capture_output=True)
    if result.returncode:
        raise SystemExit(f"{args[0]} did not validate this package")
    return result.stdout


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def read_plist(path):
    return plistlib.loads(path.read_bytes())


def inspect(app, store):
    run("codesign", "--verify", "--strict", "--deep", str(app))
    info = read_plist(app / "Info.plist")
    manifest = read_plist(app / "PrivacyInfo.xcprivacy")
    entitlements = plistlib.loads(run("codesign", "-d", "--entitlements", ":-", str(app)))
    profile = plistlib.loads(run("security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")))
    bundle = info.get("CFBundleIdentifier")
    require(bundle == "com.imobuild.opengmvoice", "Unexpected bundle identifier")
    require(set(info.get("UIDeviceFamily", [])) == {1, 2}, "Expected iPhone and iPad")
    require(info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"], "Expected a device build")
    require(not manifest["NSPrivacyTracking"], "Review tracking declaration")
    require("CA92.1" in {reason for row in manifest["NSPrivacyAccessedAPITypes"]
                         if row["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults"
                         for reason in row["NSPrivacyAccessedAPITypeReasons"]}, "Missing UserDefaults reason")
    require(not info.get("NSAppTransportSecurity", {}).get("NSAllowsArbitraryLoads"), "ATS blanket exemption")
    require(all(info.get(key) for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription",
            "NSHealthShareUsageDescription", "NSLocalNetworkUsageDescription", "NSBluetoothAlwaysUsageDescription")),
            "Missing permission descriptions")
    require(entitlements["application-identifier"].endswith("." + bundle), "Incorrect app identifier entitlement")
    require(profile["Entitlements"]["application-identifier"] == entitlements["application-identifier"], "Wrong app profile")
    require(entitlements.get("com.apple.developer.healthkit") is True and
            profile["Entitlements"].get("com.apple.developer.healthkit") is True, "Missing HealthKit")
    require(profile["ExpirationDate"].replace(tzinfo=timezone.utc) > datetime.now(timezone.utc), "Profile expired")
    if store:
        require(not entitlements.get("get-task-allow"), "Store build is debuggable")
        require(not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices"), "Not a store profile")
        require(entitlements.get("beta-reports-active") is True, "Missing App Store entitlement")
    names = {p.name for p in app.rglob("*")}
    require({"voiceprint-model.json", "voice-commands.json", "Metadata.appintents", "Assets.car"} <= names, "Missing app resources")
    require(not store or not any(name.endswith(".apk") for name in names), "Leave the Gym Monster helper out of a store build")
    for framework in sorted((app / "Frameworks").glob("*.framework")):
        facts = read_plist(framework / "Info.plist")
        built = run("xcrun", "vtool", "-show-build", str(framework / facts["CFBundleExecutable"])).decode()
        minimum = {line.split()[1] for line in built.splitlines() if line.split()[:1] == ["minos"]}
        require(minimum == {facts["MinimumOSVersion"]}, f"{framework.name} names a different iOS version than it was built for")
        # Apple refuses OpenSSL without its privacy file (ITMS-91061).
        if b"openssl" in (framework / facts["CFBundleExecutable"]).read_bytes().lower():
            privacy = framework / "PrivacyInfo.xcprivacy"
            require(privacy.exists() and read_plist(privacy).get("NSPrivacyTracking") is False, f"{framework.name} needs OpenSSL's privacy file")
    # The phone's own Hub needs certifi's public certificate list for HTTPS. No other .pem belongs here.
    roots = app / "hub/certifi/cacert.pem"
    require(not roots.exists() or b"PRIVATE KEY" not in roots.read_bytes(), "Private key in the certificate list")
    names = {p.name for p in app.rglob("*") if p != roots}
    require(not any(name.endswith((".env", ".db", ".sqlite", ".xcconfig", ".xctest", ".p8", ".pem", ".p12", ".key")) or
                    name in {".git", "config.json", "secret.key", "UITests"} for name in names), "Unexpected private or test file")
    executable = (app / info["CFBundleExecutable"]).read_bytes()
    require(not any(key in executable for key in (b"OPENGM_UI_FIXTURE_PORT", b"OPENGM_PROBE_OUT", b"OpenGMUITesting")),
            "Debug instrumentation in release executable")
    for name in ("voice-commands.json", "voiceprint-model.json"):
        require(bool(json.loads((app / name).read_bytes())), "Invalid bundled resource")
    return {
        "version": info["CFBundleShortVersionString"],
        "build": info["CFBundleVersion"],
        "platform": info["DTPlatformName"],
        "sdk": info["DTSDKName"],
        "minimum_os": info["MinimumOSVersion"],
        "device_families": ["iPhone", "iPad"],
        "signing": "App Store" if store else ("development archive" if entitlements.get("get-task-allow") else "distribution archive"),
        "profile_expires": str(profile["ExpirationDate"].date()),
        "checks": ["codesign --verify --strict --deep", "matching profile", "entitlements", "HealthKit", "purpose strings",
                   "privacy manifest", "ATS", "voice resources", "no test fixtures or private file types"],
        "executable_sha256": hashlib.sha256(executable).hexdigest(),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("artifact", type=Path)
    args = parser.parse_args()
    path = args.artifact.resolve()
    if path.suffix == ".xcarchive":
        result = inspect(path / "Products/Applications/OpenGMVoice.app", False)
    elif path.suffix == ".ipa":
        with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
            run("ditto", "-x", "-k", str(path), tmp)
            result = inspect(Path(tmp) / "Payload/OpenGMVoice.app", True)
            result["ipa_sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
    else:
        raise SystemExit("Provide an OpenGMVoice .xcarchive or .ipa")
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
