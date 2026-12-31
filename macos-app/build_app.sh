#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="OpenGM"
INSTALL_APP="${OPENGM_APP_DIR:-$(cd "$DIR/../.." && pwd)}/${APP_NAME}.app"  # beside the project folder: there the app uses the folder, anywhere else its own copies
BUILD_DIR="${OPENGM_SWIFT_BUILD_DIR:-$DIR/.build}"
ICONSET="$BUILD_DIR/AppIcon.iconset"
# Staged downloads use only embedded code. The default local install also
# knows about this one checkout, for building and installing from source.
# To prepare that same install elsewhere, name the checkout's folder in OPENGM_DEVELOPMENT_PROJECT.
DEVELOPMENT_PROJECT="${OPENGM_DEVELOPMENT_PROJECT:-}"
if [ -z "${OPENGM_APP_DIR:-}" ]; then DEVELOPMENT_PROJECT="$(basename "$(cd "$DIR/.." && pwd)")"; fi

cd "$DIR"
echo "Building ${APP_NAME} (release)..."
swift build --scratch-path "$BUILD_DIR" -c release

BIN_PATH="$(swift build --scratch-path "$BUILD_DIR" -c release --show-bin-path)/OpenGMApp"
if [ ! -f "$BIN_PATH" ]; then
  echo "ERROR: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "Generating app bundle at ${INSTALL_APP}..."
rm -rf "$INSTALL_APP" "$ICONSET"
mkdir -p "$INSTALL_APP/Contents/MacOS" "$INSTALL_APP/Contents/Resources" "$ICONSET"

cp "$BIN_PATH" "$INSTALL_APP/Contents/MacOS/${APP_NAME}"
strip -S -x "$INSTALL_APP/Contents/MacOS/${APP_NAME}"  # leaves out debug notes, which name folders on this Mac
chmod +x "$INSTALL_APP/Contents/MacOS/${APP_NAME}"
if [ -f "$DIR/../contracts/voice-commands.json" ]; then
  cp "$DIR/../contracts/voice-commands.json" "$INSTALL_APP/Contents/Resources/voice-commands.json"
fi

# Generate clean dark-green/slate AppIcon PNGs using CoreGraphics via Swift
swift - "$ICONSET" <<'SWIFT'
import AppKit
import Foundation

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

for (name, px) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let path = NSBezierPath(roundedRect: rect.insetBy(dx: CGFloat(px)*0.06, dy: CGFloat(px)*0.06),
                            xRadius: CGFloat(px)*0.22, yRadius: CGFloat(px)*0.22)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.14, alpha: 1),
        NSColor(calibratedRed: 0.09, green: 0.17, blue: 0.22, alpha: 1)
    ])!
    grad.draw(in: path, angle: -45)
    NSColor(calibratedRed: 0.18, green: 0.80, blue: 0.44, alpha: 0.95).setStroke()
    path.lineWidth = max(1, CGFloat(px) * 0.03)
    path.stroke()

    let text = "GM" as NSString
    let fontSize = CGFloat(px) * 0.40
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
        .foregroundColor: NSColor(calibratedRed: 0.30, green: 0.90, blue: 0.55, alpha: 1)
    ]
    let sz = text.size(withAttributes: attrs)
    text.draw(at: NSPoint(x: (CGFloat(px) - sz.width) / 2, y: (CGFloat(px) - sz.height) / 2), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: outDir.appendingPathComponent(name))
}
SWIFT

iconutil -c icns "$ICONSET" -o "$INSTALL_APP/Contents/Resources/AppIcon.icns"

cat > "$INSTALL_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>OpenGM</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.opengm.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>OpenGM</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.4.22</string>
  <key>CFBundleVersion</key>
  <string>20</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>OpenGM uses your Mac microphone for offline voice control of your Gym Monster.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>OpenGM processes spoken commands locally to control your Gym Monster over Wi-Fi.</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>OpenGM connects to your Speediance Gym Monster over your local Wi-Fi network.</string>
  <key>NSBonjourServices</key>
  <array>
    <string>_adb-tls-pairing._tcp</string>
    <string>_adb-tls-connect._tcp</string>
    <string>_opengm._tcp</string>
  </array>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
PLIST

if [ -n "$DEVELOPMENT_PROJECT" ]; then
  plutil -insert OpenGMDevelopmentProject -string "$DEVELOPMENT_PROJECT" "$INSTALL_APP/Contents/Info.plist"
fi
bash "$DIR/pack_standalone.sh" "$INSTALL_APP/Contents/Resources"
if [ -z "$DEVELOPMENT_PROJECT" ] && [ ! -f "$INSTALL_APP/Contents/Resources/OpenManager/tools/desktop_manager.py" ]; then
  echo "Refusing to package an incomplete standalone app. Install uv and rebuild." >&2
  exit 1
fi

# Developer ID is what Apple notarizes for people who download the app. Apple Development is fine for your own Mac.
SIGN_ID="${CODESIGN_IDENTITY:-}"
for kind in "Developer ID Application" "Apple Development"; do
  [ -n "$SIGN_ID" ] || SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n "s/.*\"\($kind:[^\"]*\)\".*/\1/p" | head -n 1 || true)"
done
STAMP=--timestamp=none
case "$SIGN_ID" in "Developer ID"*) STAMP=--timestamp;; esac
if [ -n "$SIGN_ID" ] && [ "$SIGN_ID" != "-" ]; then
  echo "Signing with: ${SIGN_ID%%:*}"
  SIGN=(codesign --force --options runtime "$STAMP" --sign "$SIGN_ID")
else
  echo "Using an ad-hoc signature for local testing."
  SIGN=(codesign --force --sign -)
fi
# Everything that runs has to be signed, from the inside out.
find "$INSTALL_APP/Contents/Resources" -type f \( -name "*.so" -o -name "*.dylib" -o -perm -u+x \) -print0 | while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q Mach-O; then "${SIGN[@]}" "$f" 2>/dev/null || { echo "Could not sign $f" >&2; exit 1; }; fi
done
"${SIGN[@]}" --entitlements "$DIR/OpenGM.entitlements" "$INSTALL_APP"
codesign --verify --deep --strict "$INSTALL_APP"
if [ -x "$INSTALL_APP/Contents/Resources/python/bin/python3" ]; then
  # A signature can verify even when Python cannot load its signed native
  # dependencies. Check the actual credential and HTTP libraries after signing.
  "$INSTALL_APP/Contents/Resources/python/bin/python3" -B -I -c \
    'from cryptography.fernet import Fernet; import charset_normalizer, requests, flask, esptool, serial.tools.list_ports'
  "$INSTALL_APP/Contents/Resources/python/bin/python3" -B -I \
    "$INSTALL_APP/Contents/Resources/StickS3/sticks3_setup.py" validate
fi
echo "Built and signed: $INSTALL_APP"
du -sh "$INSTALL_APP"
