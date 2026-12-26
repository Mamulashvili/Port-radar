#!/bin/bash
# Builds a download that opens on any Mac: signed, checked by Apple, and zipped into dist/release.
# Usage: scripts/release.sh <version> [notary profile]
#
# Needs a "Developer ID Application" certificate, and once:
#   xcrun notarytool store-credentials port-radar
set -euo pipefail
cd "$(dirname "$0")/.."
export VERSION="${1:?Usage: scripts/release.sh <version> [notary profile]}"
PROFILE="${2:-port-radar}"
export OUT=dist/release UNIVERSAL=1
IDENTITY="$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate found."; exit 1; }
export IDENTITY

# Fail before the slow part if Apple would refuse the sign-in.
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null || { echo "Run once: xcrun notarytool store-credentials $PROFILE"; exit 1; }

scripts/bundle.sh release
APP="$OUT/Port Radar.app"
ZIP="$OUT/Port-Radar-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
# Attach Apple's approval to the app, so it also opens offline, and zip it again.
xcrun stapler staple "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
spctl --assess --type execute --verbose "$APP"
echo "Ready: $ZIP"

# The Homebrew recipe lives in its own repository, expected next to this one.
CASK="../homebrew-tap/Casks/port-radar.rb"
if [ -f "$CASK" ]; then
  SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
  sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$CASK"
  echo "Updated $CASK. Commit and push it after the GitHub release is public."
fi
