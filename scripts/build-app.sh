#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Shot"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "==> Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release --product "$APP_NAME"

BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"

# Generate a clean native app icon (.icns) using Swift + CoreGraphics + iconutil.
TMP_ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT
ICONSET="$TMP_ICON_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"

swift - "$ICONSET" <<'SWIFT'
import AppKit
import CoreGraphics

let iconsetPath = CommandLine.arguments[1]
let sizes = [16, 32, 64, 128, 256, 512, 1024]

func renderIcon(px: Int) -> Data? {
    let size = CGSize(width: px, height: px)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: px,
        height: px,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else { return nil }

    let rect = CGRect(origin: .zero, size: size)
    let inset = CGFloat(px) * 0.08
    let card = rect.insetBy(dx: inset, dy: inset)
    let radius = card.width * 0.22

    // Dark slate-to-cyan gradient rounded square
    let bgPath = CGPath(roundedRect: card, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let colors = [
        CGColor(red: 0.08, green: 0.12, blue: 0.20, alpha: 1.0),
        CGColor(red: 0.05, green: 0.36, blue: 0.56, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size.width, y: size.height), options: [])
    }
    ctx.restoreGState()

    // Viewfinder frame brackets
    let frame = card.insetBy(dx: card.width * 0.20, dy: card.height * 0.20)
    let cornerLen = frame.width * 0.24
    ctx.setStrokeColor(CGColor(red: 0.94, green: 0.98, blue: 1.0, alpha: 0.96))
    ctx.setLineWidth(max(1.5, CGFloat(px) * 0.045))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let corners: [(CGPoint, CGPoint, CGPoint)] = [
        (CGPoint(x: frame.minX, y: frame.maxY - cornerLen), CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: frame.minX + cornerLen, y: frame.maxY)),
        (CGPoint(x: frame.maxX - cornerLen, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.maxX, y: frame.maxY - cornerLen)),
        (CGPoint(x: frame.minX, y: frame.minY + cornerLen), CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.minX + cornerLen, y: frame.minY)),
        (CGPoint(x: frame.maxX - cornerLen, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY + cornerLen))
    ]
    for (a, b, c) in corners {
        ctx.beginPath()
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.addLine(to: c)
        ctx.strokePath()
    }

    // Center scroll arrow (downward)
    let cx = rect.midX
    let arrowTop = rect.midY + frame.height * 0.20
    let arrowBot = rect.midY - frame.height * 0.20
    let head = frame.width * 0.14
    ctx.setStrokeColor(CGColor(red: 0.38, green: 0.88, blue: 1.0, alpha: 1.0))
    ctx.beginPath()
    ctx.move(to: CGPoint(x: cx, y: arrowTop))
    ctx.addLine(to: CGPoint(x: cx, y: arrowBot))
    ctx.move(to: CGPoint(x: cx - head, y: arrowBot + head))
    ctx.addLine(to: CGPoint(x: cx, y: arrowBot))
    ctx.addLine(to: CGPoint(x: cx + head, y: arrowBot + head))
    ctx.strokePath()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

let mappings: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in mappings {
    if let data = renderIcon(px: px) {
        try? data.write(to: URL(fileURLWithPath: "\(iconsetPath)/\(name)"))
    }
}
SWIFT

iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns"

echo "==> Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - --identifier "com.local.shot.menubar" "$APP_BUNDLE"

echo "==> Built successfully: $APP_BUNDLE"
echo "    Launch with: open \"$APP_BUNDLE\""
echo "    Or install:  cp -R \"$APP_BUNDLE\" /Applications/"
