#!/usr/bin/env python3
"""Generates a clean minimal Xcode project (OpenGMVoice.xcodeproj) for iOS device builds."""

import hashlib
import json
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent
PROJ_DIR = ROOT / "OpenGMVoice.xcodeproj"
APP_RES = ROOT / "App" / "Resources"
ASSETS_DIR = ROOT / "App" / "Assets.xcassets"


def uid(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def generate_icon() -> None:
    appicon = ASSETS_DIR / "AppIcon.appiconset"
    appicon.mkdir(parents=True, exist_ok=True)
    (ASSETS_DIR / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2))
    (appicon / "Contents.json").write_text(
        json.dumps(
            {
                "images": [{"filename": "AppIcon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
                "info": {"author": "xcode", "version": 1},
            },
            indent=2,
        )
    )
    png_path = appicon / "AppIcon-1024.png"
    swift_code = f'''
import AppKit
import Foundation
let px = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let rect = NSRect(x: 0, y: 0, width: px, height: px)
NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.12, alpha: 1).setFill()
rect.fill()
let text = "GM" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 420, weight: .heavy),
    .foregroundColor: NSColor(calibratedRed: 0.22, green: 0.88, blue: 0.50, alpha: 1)
]
let sz = text.size(withAttributes: attrs)
text.draw(at: NSPoint(x: (CGFloat(px) - sz.width)/2, y: (CGFloat(px) - sz.height)/2), withAttributes: attrs)
NSGraphicsContext.restoreGraphicsState()
// The App Store refuses icons with a transparency layer, so copy it into a picture without one.
let flat = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
flat.draw(rep.cgImage!, in: CGRect(x: 0, y: 0, width: px, height: px))
try NSBitmapImageRep(cgImage: flat.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "{png_path}"))
'''
    subprocess.run(["swift", "-"], input=swift_code, text=True, check=True)


# Packs the Gym Monster helper, so this phone can set up a machine. Never in an archive: the App Store restricts apps
# that carry other software.
PACK_HELPER = r"""out="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"; from="$SRCROOT/../helper-android/build"
rm -f "$out/open-gm-helper.apk" "$out/open-gm-helper.version"
if [ "$ACTION" != install ] && [ -f "$from/open-gm-helper-debug.apk" ] && [ -f "$from/open-gm-helper.version" ]; then
  cp "$from/open-gm-helper-debug.apk" "$out/open-gm-helper.apk"; cp "$from/open-gm-helper.version" "$out/"
fi
"""


def main() -> None:
    for name in ("voice-commands.json", "voiceprint-model.json"):
        shutil.copy2(REPO / "contracts" / name, ROOT / "App" / name)
    generate_icon()

    swift_files = [(str(f.relative_to(ROOT)), f.name) for d in ("App", "Sources/OpenGMVoiceCore") for f in sorted((ROOT / d).glob("*.swift"))]
    # The Hub's pages are the Mac app's own, so both stay the same.
    swift_files += [(f"../macos-app/Sources/OpenGMApp/{n}.swift", f"{n}.swift") for n in (
        "BackgroundTheme", "CalendarSection", "Components", "HubModel", "HubView", "ProgressSection", "WorkoutsSection")]
    resources = [
        ("App/voice-commands.json", "voice-commands.json"),
        ("App/voiceprint-model.json", "voiceprint-model.json"),
        ("App/Assets.xcassets", "Assets.xcassets"),
        ("App/PrivacyInfo.xcprivacy", "PrivacyInfo.xcprivacy"),
    ]

    # Identifiers
    p_proj = uid("project")
    p_target = uid("target")
    p_product = uid("product.app")
    p_main_grp = uid("group.main")
    p_prod_grp = uid("group.products")
    p_src_phase = uid("phase.sources")
    p_res_phase = uid("phase.resources")
    p_fw_phase = uid("phase.frameworks")
    p_pack_phase = uid("phase.pack-helper")
    pack_helper = json.dumps(PACK_HELPER)
    p_hub_phase = uid("phase.phone-hub")
    p_cfg_list_proj = uid("cfglist.proj")
    p_cfg_list_tgt = uid("cfglist.tgt")
    p_dbg_proj = uid("cfg.dbg.proj")
    p_rel_proj = uid("cfg.rel.proj")
    p_dbg_tgt = uid("cfg.dbg.tgt")
    p_rel_tgt = uid("cfg.rel.tgt")
    p_ui = uid("ui.target")
    p_ui_product = uid("ui.product")
    p_ui_src = uid("ui.src")
    p_ui_build = uid("ui.build")
    p_ui_phase = uid("ui.phase")
    p_ui_configs = uid("ui.cfgs")
    p_ui_debug = uid("ui.debug")
    p_ui_release = uid("ui.release")
    p_ui_dependency = uid("ui.dependency")
    p_ui_proxy = uid("ui.proxy")

    file_refs = []
    build_files = []
    src_build_ids = []
    res_build_ids = []
    group_children = []

    for rel, name in swift_files:
        f_id = uid(f"fileref:{rel}")
        b_id = uid(f"build:{rel}")
        file_refs.append(f'\t\t{f_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "{rel}"; sourceTree = "<group>"; }};')
        build_files.append(f'\t\t{b_id} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {f_id} /* {name} */; }};')
        src_build_ids.append(f'\t\t\t\t{b_id} /* {name} in Sources */,')
        group_children.append(f'\t\t\t\t{f_id} /* {name} */,')

    for rel, name in resources:
        f_id = uid(f"fileref:{rel}")
        b_id = uid(f"build:{rel}")
        ftype = {".xcassets": "folder.assetcatalog", ".xcprivacy": "text.xml"}.get(Path(name).suffix, "text.json")
        file_refs.append(f'\t\t{f_id} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; path = "{rel}"; sourceTree = "<group>"; }};')
        build_files.append(f'\t\t{b_id} /* {name} in Resources */ = {{isa = PBXBuildFile; fileRef = {f_id} /* {name} */; }};')
        res_build_ids.append(f'\t\t\t\t{b_id} /* {name} in Resources */,')
        group_children.append(f'\t\t\t\t{f_id} /* {name} */,')

    plist_id = uid("fileref:App/Info.plist")
    file_refs.append(f'\t\t{plist_id} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "App/Info.plist"; sourceTree = "<group>"; }};')
    group_children.append(f'\t\t\t\t{plist_id} /* Info.plist */,')
    sign_id = uid("fileref:Signing.xcconfig")  # the developer team, from Local.xcconfig
    file_refs.append(f'\t\t{sign_id} /* Signing.xcconfig */ = {{isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = "Signing.xcconfig"; sourceTree = "<group>"; }};')
    group_children.append(f'\t\t\t\t{sign_id} /* Signing.xcconfig */,')
    file_refs.append(f'\t\t{p_product} /* OpenGMVoice.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = OpenGMVoice.app; sourceTree = BUILT_PRODUCTS_DIR; }};')

    pbx = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{}};
\tobjectVersion = 56;
\tobjects = {{
/* Begin PBXBuildFile section */
{chr(10).join(build_files)}
\t\t{p_ui_build} /* AppUITests.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {p_ui_src}; }};
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
\t\t{p_ui_src} /* AppUITests.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = "UITests/AppUITests.swift"; sourceTree = "<group>"; }};
\t\t{p_ui_product} /* OpenGMVoiceUITests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = OpenGMVoiceUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{p_fw_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = ();
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{p_main_grp} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
{chr(10).join(group_children)}
\t\t\t\t{p_ui_src} /* AppUITests.swift */,
\t\t\t\t{p_prod_grp} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{p_prod_grp} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{p_product} /* OpenGMVoice.app */,
\t\t\t\t{p_ui_product} /* OpenGMVoiceUITests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXContainerItemProxy section */
\t\t{p_ui_proxy} = {{isa = PBXContainerItemProxy; containerPortal = {p_proj}; proxyType = 1; remoteGlobalIDString = {p_target}; remoteInfo = OpenGMVoice; }};
/* End PBXContainerItemProxy section */

/* Begin PBXTargetDependency section */
\t\t{p_ui_dependency} = {{isa = PBXTargetDependency; target = {p_target}; targetProxy = {p_ui_proxy}; }};
/* End PBXTargetDependency section */

/* Begin PBXNativeTarget section */
\t\t{p_ui} /* OpenGMVoiceUITests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {p_ui_configs};
\t\t\tbuildPhases = ( {p_ui_phase}, );
\t\t\tbuildRules = ();
\t\t\tdependencies = ( {p_ui_dependency}, );
\t\t\tname = OpenGMVoiceUITests;
\t\t\tproductName = OpenGMVoiceUITests;
\t\t\tproductReference = {p_ui_product};
\t\t\tproductType = "com.apple.product-type.bundle.ui-testing";
\t\t}};
\t\t{p_target} /* OpenGMVoice */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {p_cfg_list_tgt};
\t\t\tbuildPhases = (
\t\t\t\t{p_src_phase} /* Sources */,
\t\t\t\t{p_fw_phase} /* Frameworks */,
\t\t\t\t{p_res_phase} /* Resources */,
\t\t\t\t{p_pack_phase} /* Pack the helper */,
\t\t\t\t{p_hub_phase} /* Add the phone's own Hub */,
\t\t\t);
\t\t\tbuildRules = ();
\t\t\tdependencies = ();
\t\t\tname = OpenGMVoice;
\t\t\tproductName = OpenGMVoice;
\t\t\tproductReference = {p_product} /* OpenGMVoice.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{p_proj} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{ BuildIndependentTargetsInParallel = 1; LastSwiftUpdateCheck = 1600; LastUpgradeCheck = 1600; TargetAttributes = {{ {p_ui} = {{ TestTargetID = {p_target}; }}; }}; }};
\t\t\tbuildConfigurationList = {p_cfg_list_proj};
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (en, cs, fr, es, it, de, pt, Base);
\t\t\tmainGroup = {p_main_grp};
\t\t\tproductRefGroup = {p_prod_grp} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = ( {p_target} /* OpenGMVoice */, {p_ui} /* OpenGMVoiceUITests */, );
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{p_res_phase} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(res_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXShellScriptBuildPhase section */
\t\t{p_pack_phase} /* Pack the helper */ = {{
\t\t\tisa = PBXShellScriptBuildPhase;
\t\t\talwaysOutOfDate = 1;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = ();
\t\t\tname = "Pack the helper";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t\tshellPath = /bin/sh;
\t\t\tshellScript = {pack_helper};
\t\t}};
\t\t{p_hub_phase} /* Add the phone's own Hub */ = {{
\t\t\tisa = PBXShellScriptBuildPhase;
\t\t\talwaysOutOfDate = 1;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = ();
\t\t\tname = "Add the phone's own Hub";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t\tshellPath = /bin/sh;
\t\t\tshellScript = "exec /bin/bash \\"$SRCROOT/../phone-hub/install_ios.sh\\"\\n";
\t\t}};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{p_ui_phase} /* Sources */ = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ( {p_ui_build}, ); runOnlyForDeploymentPostprocessing = 0; }};
\t\t{p_src_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(src_build_ids)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
\t\t{p_ui_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{ GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = com.imobuild.opengmvoice.uitests; PRODUCT_NAME = "$(TARGET_NAME)"; TARGETED_DEVICE_FAMILY = "1,2"; TEST_TARGET_NAME = OpenGMVoice; }};
\t\t\tname = Debug;
\t\t}};
\t\t{p_ui_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{ GENERATE_INFOPLIST_FILE = YES; PRODUCT_BUNDLE_IDENTIFIER = com.imobuild.opengmvoice.uitests; PRODUCT_NAME = "$(TARGET_NAME)"; TARGETED_DEVICE_FAMILY = "1,2"; TEST_TARGET_NAME = OpenGMVoice; }};
\t\t\tname = Release;
\t\t}};
\t\t{p_dbg_proj} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{p_rel_proj} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tSDKROOT = iphoneos;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{p_dbg_tgt} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {sign_id} /* Signing.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = App/OpenGMVoice.entitlements;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = App/Info.plist;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.imobuild.opengmvoice;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = "@executable_path/Frameworks";
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-O";
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{p_rel_tgt} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbaseConfigurationReference = {sign_id} /* Signing.xcconfig */;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
\t\t\t\tCODE_SIGN_ENTITLEMENTS = App/OpenGMVoice.entitlements;
\t\t\t\tCODE_SIGN_STYLE = Automatic;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = App/Info.plist;
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.imobuild.opengmvoice;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = "@executable_path/Frameworks";
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{p_ui_configs} = {{ isa = XCConfigurationList; buildConfigurations = ({p_ui_debug}, {p_ui_release}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};
\t\t{p_cfg_list_proj} = {{ isa = XCConfigurationList; buildConfigurations = ({p_dbg_proj}, {p_rel_proj}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};
\t\t{p_cfg_list_tgt} = {{ isa = XCConfigurationList; buildConfigurations = ({p_dbg_tgt}, {p_rel_tgt}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};
/* End XCConfigurationList section */
\t}};
\trootObject = {p_proj};
}}
"""
    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    (PROJ_DIR / "project.pbxproj").write_text(pbx)
    scheme = PROJ_DIR / "xcshareddata" / "xcschemes" / "OpenGMVoice.xcscheme"
    scheme.parent.mkdir(parents=True, exist_ok=True)
    app = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{p_target}" BuildableName="OpenGMVoice.app" BlueprintName="OpenGMVoice" ReferencedContainer="container:OpenGMVoice.xcodeproj"/>'
    tests = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{p_ui}" BuildableName="OpenGMVoiceUITests.xctest" BlueprintName="OpenGMVoiceUITests" ReferencedContainer="container:OpenGMVoice.xcodeproj"/>'
    scheme.write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries>
      <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{app}</BuildActionEntry>
      <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">{tests}</BuildActionEntry>
    </BuildActionEntries>
  </BuildAction>
  <TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES">
    <Testables><TestableReference skipped="NO" parallelizable="NO">{tests}</TestableReference></Testables>
  </TestAction>
  <LaunchAction buildConfiguration="Debug" useCustomWorkingDirectory="NO" launchStyle="0" allowLocationSimulation="YES">
    <BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable>
  </LaunchAction>
  <ProfileAction buildConfiguration="Release"><BuildableProductRunnable runnableDebuggingMode="0">{app}</BuildableProductRunnable></ProfileAction>
  <AnalyzeAction buildConfiguration="Debug"/>
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
''')
    print(f"Generated {PROJ_DIR}")


if __name__ == "__main__":
    main()
