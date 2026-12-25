#!/bin/bash
# Rebuilds assets/AppIcon.icns and assets/logo.png from assets/logo.svg.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/draw.swift" <<'S'
import AppKit
let source = NSImage(contentsOfFile: CommandLine.arguments[1])!, folder = CommandLine.arguments[2]
for (points, scale) in [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)] {
  let pixels = points * scale
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  NSGraphicsContext.current!.imageInterpolation = .high
  source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
  try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
S
mkdir "$WORK/AppIcon.iconset"
swift "$WORK/draw.swift" assets/logo.svg "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o assets/AppIcon.icns
cp "$WORK/AppIcon.iconset/icon_256x256@2x.png" assets/logo.png
