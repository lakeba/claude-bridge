#!/bin/bash
# Packs build.noindex/Claude Bridge.app into a drag-to-Applications DMG.
#   scripts/make-dmg.sh 0.3.0
# With a Developer ID Application certificate and NOTARY_PROFILE set (a notarytool keychain
# profile, created once with: xcrun notarytool store-credentials claude-bridge --apple-id … --team-id …),
# the app and the DMG are notarized by Apple and stapled, so they open on any Mac without warnings.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/make-dmg.sh <version>}"
APP="build.noindex/Claude Bridge.app"
DMG="build.noindex/Claude-Bridge-$VERSION.dmg"
[ -d "$APP" ] || { echo "Build the app first (scripts/build-app.sh)"; exit 1; }

SIGNATURE="$(codesign -dvv "$APP" 2>&1 || true)"
AUTH="$(printf '%s\n' "$SIGNATURE" | sed -n 's/^Authority=//p' | head -1)"
notarize() {
  if [[ "$AUTH" == "Developer ID Application"* && -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
    return 0
  fi
  return 1
}

# 1. Notarize the app itself and staple the ticket into it (also used by the update zip).
if [[ "$AUTH" == "Developer ID Application"* && -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$APP" build.noindex/notarize.zip
  notarize build.noindex/notarize.zip && xcrun stapler staple "$APP"
  rm -f build.noindex/notarize.zip
else
  echo "Not notarizing: needs a Developer ID Application signature (now: ${AUTH:-ad hoc}) and NOTARY_PROFILE."
fi

# 2. The DMG: the app and a link to /Applications, in a laid-out window with a background
#    that shows the drag and, for builds that are not notarized, how to get past the first-open block.
NOTARIZED=""
[[ "$AUTH" == "Developer ID Application"* && -n "${NOTARY_PROFILE:-}" ]] && NOTARIZED=notarized
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
swift scripts/make-dmg-background.swift "$STAGE/.background/background.png" $NOTARIZED >/dev/null
HEIGHT=$([ -n "$NOTARIZED" ] && echo 360 || echo 460)

RW="build.noindex/rw.dmg"
rm -f "$RW" "$DMG"
hdiutil detach "/Volumes/Claude Bridge" -force >/dev/null 2>&1 || true
hdiutil create -volname "Claude Bridge" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
rm -rf "$STAGE"
hdiutil attach -readwrite -noverify -noautoopen "$RW" >/dev/null
osascript <<OSA || echo "Window layout skipped (Finder automation not allowed); the DMG still works."
tell application "Finder"
  tell disk "Claude Bridge"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 840, $((120 + HEIGHT + 28))}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 96
    set text size of opts to 13
    set background picture of opts to file ".background:background.png"
    set position of item "Claude Bridge.app" of container window to {160, 150}
    set position of item "Applications" of container window to {480, 150}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
sync
hdiutil detach "/Volumes/Claude Bridge" >/dev/null 2>&1 || hdiutil detach "/Volumes/Claude Bridge" -force >/dev/null
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -f "$RW"
if [[ "$AUTH" == "Developer ID Application"* ]]; then
  codesign --force --timestamp --sign "${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | awk '{print $2}')}" "$DMG"
  notarize "$DMG" && xcrun stapler staple "$DMG" || true
fi
echo "Made $DMG"
