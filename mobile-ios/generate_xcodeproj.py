#!/usr/bin/env python3
"""Generates a clean minimal Xcode project (OpenGMVoice.xcodeproj) for iOS device builds."""

import hashlib
import json
import os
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


def main() -> None:
    for name in ("voice-commands.json", "voiceprint-model.json"):
        shutil.copy2(REPO / "contracts" / name, ROOT / "App" / name)
    generate_icon()

    swift_files = [(str(f.relative_to(ROOT)), f.name) for d in ("App", "Sources/OpenGMVoiceCore") for f in sorted((ROOT / d).glob("*.swift"))]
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
    p_cfg_list_proj = uid("cfglist.proj")
    p_cfg_list_tgt = uid("cfglist.tgt")
    p_dbg_proj = uid("cfg.dbg.proj")
    p_rel_proj = uid("cfg.rel.proj")
    p_dbg_tgt = uid("cfg.dbg.tgt")
    p_rel_tgt = uid("cfg.rel.tgt")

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
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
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
\t\t\t\t{p_prod_grp} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{p_prod_grp} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{p_product} /* OpenGMVoice.app */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{p_target} /* OpenGMVoice */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {p_cfg_list_tgt};
\t\t\tbuildPhases = (
\t\t\t\t{p_src_phase} /* Sources */,
\t\t\t\t{p_fw_phase} /* Frameworks */,
\t\t\t\t{p_res_phase} /* Resources */,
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
\t\t\tattributes = {{ BuildIndependentTargetsInParallel = 1; LastSwiftUpdateCheck = 1600; LastUpgradeCheck = 1600; }};
\t\t\tbuildConfigurationList = {p_cfg_list_proj};
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (en, cs, fr, es, it, de, pt, Base);
\t\t\tmainGroup = {p_main_grp};
\t\t\tproductRefGroup = {p_prod_grp} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = ( {p_target} /* OpenGMVoice */, );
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

/* Begin PBXSourcesBuildPhase section */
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
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = "1,2";
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{p_cfg_list_proj} = {{ isa = XCConfigurationList; buildConfigurations = ({p_dbg_proj}, {p_rel_proj}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};
\t\t{p_cfg_list_tgt} = {{ isa = XCConfigurationList; buildConfigurations = ({p_dbg_tgt}, {p_rel_tgt}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};
/* End XCConfigurationList section */
\t}};
\trootObject = {p_proj};
}}
"""
    PROJ_DIR.mkdir(parents=True, exist_ok=True)
    (PROJ_DIR / "project.pbxproj").write_text(pbx)
    print(f"Generated {PROJ_DIR}")


if __name__ == "__main__":
    main()
