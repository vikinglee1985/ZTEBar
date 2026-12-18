#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ZTEBar"
BUNDLE_ID="com.vikinglee.ZTEBar"
BUILD_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
STAGE_BUNDLE="/tmp/${APP_NAME}-stage/$APP_NAME.app"
INSTALL_DIR="$HOME/Applications"

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/clang-module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/swiftpm-module-cache}"
export TMPDIR="${TMPDIR:-/tmp}"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFTPM_MODULECACHE_OVERRIDE"

SCRATCH_PATH="/tmp/ztebar-build"

echo "==> Building $APP_NAME (release)..."
cd "$PROJECT_DIR"
swift build -c release --disable-sandbox --scratch-path "$SCRATCH_PATH"

BIN_PATH="$(swift build -c release --disable-sandbox --scratch-path "$SCRATCH_PATH" --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: Built binary not found at $BIN_PATH"
    exit 1
fi

echo "==> Creating app bundle in staging dir..."
rm -rf "$STAGE_BUNDLE"
mkdir -p "$STAGE_BUNDLE/Contents/MacOS"
mkdir -p "$STAGE_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$STAGE_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$STAGE_BUNDLE/Contents/MacOS/$APP_NAME"

# Generate crisp native AppIcon.icns headlessly via CoreGraphics + sips + iconutil
ICONSET_DIR="/tmp/ZTEBar.iconset"
BASE_PNG="/tmp/ZTEBar_1024.png"
rm -rf "$ICONSET_DIR" "$BASE_PNG"
mkdir -p "$ICONSET_DIR"

swift - "$BASE_PNG" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments[1]
let px = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: px,
    height: px,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }

let rect = CGRect(x: 0, y: 0, width: px, height: px)
let inset = CGFloat(px) * 0.08
let bgRect = rect.insetBy(dx: inset, dy: inset)
let radius = bgRect.width * 0.23
let path = CGPath(roundedRect: bgRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

ctx.saveGState()
ctx.addPath(path)
ctx.clip()
let colors = [
    CGColor(red: 0.04, green: 0.26, blue: 0.72, alpha: 1.0),
    CGColor(red: 0.08, green: 0.56, blue: 0.96, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: 0, y: bgRect.minY),
        end: CGPoint(x: 0, y: bgRect.maxY),
        options: []
    )
}
ctx.restoreGState()

// Draw crisp white 5G signal arcs + router base directly with CoreGraphics
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
ctx.setLineCap(.round)

let center = CGPoint(x: 512, y: 420)
for (r, lw) in [(135.0, 44.0), (245.0, 44.0), (355.0, 44.0)] {
    ctx.setLineWidth(lw)
    ctx.addArc(center: center, radius: r, startAngle: .pi * 0.22, endAngle: .pi * 0.78, clockwise: false)
    ctx.strokePath()
}
ctx.fillEllipse(in: CGRect(x: 512 - 52, y: 368 - 52, width: 104, height: 104))

// Sleek router bar at bottom
let barRect = CGRect(x: 272, y: 215, width: 480, height: 84)
let barPath = CGPath(roundedRect: barRect, cornerWidth: 42, cornerHeight: 42, transform: nil)
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
ctx.addPath(barPath)
ctx.fillPath()

ctx.setFillColor(CGColor(red: 0.06, green: 0.42, blue: 0.85, alpha: 1.0))
for dx in [-110.0, 0.0, 110.0] {
    ctx.fillEllipse(in: CGRect(x: 512 + dx - 16, y: 257 - 16, width: 32, height: 32))
}

guard let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    exit(1)
}
CGImageDestinationAddImage(dest, image, nil)
if !CGImageDestinationFinalize(dest) { exit(1) }
SWIFT

sips -z 16 16     "$BASE_PNG" --out "$ICONSET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32     "$BASE_PNG" --out "$ICONSET_DIR/icon_16x16@2x.png" >/dev/null
sips -z 32 32     "$BASE_PNG" --out "$ICONSET_DIR/icon_32x32.png" >/dev/null
sips -z 64 64     "$BASE_PNG" --out "$ICONSET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128   "$BASE_PNG" --out "$ICONSET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256   "$BASE_PNG" --out "$ICONSET_DIR/icon_128x128@2x.png" >/dev/null
sips -z 256 256   "$BASE_PNG" --out "$ICONSET_DIR/icon_256x256.png" >/dev/null
sips -z 512 512   "$BASE_PNG" --out "$ICONSET_DIR/icon_256x256@2x.png" >/dev/null
sips -z 512 512   "$BASE_PNG" --out "$ICONSET_DIR/icon_512x512.png" >/dev/null
cp "$BASE_PNG"    "$ICONSET_DIR/icon_512x512@2x.png"

python3 - "$ICONSET_DIR" "$STAGE_BUNDLE/Contents/Resources/AppIcon.icns" <<'PY'
import os, struct, sys

iconset_dir, out_icns = sys.argv[1], sys.argv[2]
mapping = [
    ("icp4", "icon_16x16.png"),
    ("icp5", "icon_32x32.png"),
    ("ic11", "icon_16x16@2x.png"),
    ("ic12", "icon_32x32@2x.png"),
    ("ic07", "icon_128x128.png"),
    ("ic13", "icon_128x128@2x.png"),
    ("ic08", "icon_256x256.png"),
    ("ic14", "icon_256x256@2x.png"),
    ("ic09", "icon_512x512.png"),
    ("ic10", "icon_512x512@2x.png"),
]
chunks = bytearray()
for ostype, fname in mapping:
    data = open(os.path.join(iconset_dir, fname), "rb").read()
    chunks += ostype.encode("ascii") + struct.pack(">I", len(data) + 8) + data

with open(out_icns, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)
PY
rm -rf "$ICONSET_DIR" "$BASE_PNG"

cat > "$STAGE_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Signing bundle (ad-hoc with stable identifier)..."
xattr -cr "$STAGE_BUNDLE"
codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$STAGE_BUNDLE"

echo "==> Copying signed bundle to $APP_BUNDLE..."
mkdir -p "$BUILD_DIR"
rm -rf "$APP_BUNDLE"
cp -R "$STAGE_BUNDLE" "$APP_BUNDLE"

echo "==> Installing to $INSTALL_DIR/$APP_NAME.app..."
mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALL_DIR/$APP_NAME.app"
cp -R "$STAGE_BUNDLE" "$INSTALL_DIR/$APP_NAME.app"
rm -rf "/tmp/${APP_NAME}-stage"

echo "==> Done! Installed at: $INSTALL_DIR/$APP_NAME.app"
