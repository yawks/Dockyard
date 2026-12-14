#!/usr/bin/env bash
# Builds Dockyard.app and packs it in a disk image you can hand to someone:
# the app and a link to Applications, to drag one onto the other.
#   ./scripts/build-dmg.sh                       -> build/Dockyard-<version>.dmg
#   NOTARY_PROFILE=dockyard ./scripts/build-dmg.sh
#       also notarizes and staples it, so other Macs open it without a warning.
#       Needs a "Developer ID Application" certificate in your keychain and a profile
#       saved once with:
#         xcrun notarytool store-credentials dockyard --apple-id you@example.com --team-id TEAMID
#
# Without a Developer ID (ad-hoc or Apple Development signing), the image works on this
# Mac; on another one macOS blocks the app the first time: right-click it → Open, or
# System Settings → Privacy & Security → Open Anyway.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh
APP="build/Dockyard.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo dev)"
DMG="build/Dockyard-$VERSION.dmg"

DEVID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
if [[ -n "$DEVID" ]]; then
  # Notarization wants the hardened runtime and a secure timestamp. Dockyard asks
  # Spotify and System Events what's playing, which the hardened runtime only
  # allows with the Apple Events entitlement.
  ENT="$(mktemp -t dockyard-entitlements).plist"
  cat > "$ENT" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.automation.apple-events</key><true/>
</dict></plist>
PLIST
  codesign --force --deep --options runtime --timestamp --entitlements "$ENT" --sign "$DEVID" "$APP"
  rm -f "$ENT"
  echo "Signed for distribution with: $DEVID"
else
  echo "No Developer ID Application certificate: the image will only open without a warning on this Mac."
fi

STAGE="$(mktemp -d -t dockyard-dmg)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Dockyard" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
if [[ -n "$DEVID" ]]; then codesign --sign "$DEVID" --timestamp "$DMG"; fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  if [[ -z "$DEVID" ]]; then echo "Notarization needs a Developer ID Application certificate." >&2; exit 1; fi
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  echo "Notarized and stapled."
fi

echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
