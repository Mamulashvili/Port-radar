#!/bin/bash
# Builds dist/Port Radar.app. Usage: scripts/bundle.sh [debug|release]
# Settings: OUT (folder), VERSION, UNIVERSAL=1 (Apple silicon and Intel), IDENTITY (signing certificate).
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
OUT="${OUT:-dist}"
VERSION="${VERSION:-0.1.0}"
BUILD=(-c "$CONFIG")
[ -n "${UNIVERSAL:-}" ] && BUILD+=(--arch arm64 --arch x86_64)
swift build "${BUILD[@]}" --product PortRadar
APP="$OUT/Port Radar.app"
[ "$CONFIG" = debug ] && APP="$OUT/Port Radar Debug.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$(swift build "${BUILD[@]}" --show-bin-path)/PortRadar" "$APP/Contents/MacOS/PortRadar"
ID=dev.portradar.PortRadar
[ "$CONFIG" = debug ] && ID=dev.portradar.PortRadar.debug
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Port Radar</string>
<key>CFBundleExecutable</key><string>PortRadar</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
if [ -n "${IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
else
  # Signed for this Mac only. scripts/release.sh makes one to share.
  codesign --force --sign - "$APP"
fi
echo "Built $APP"
