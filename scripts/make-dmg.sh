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

# 2. The DMG: the app and a link to /Applications.
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Claude Bridge" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
if [[ "$AUTH" == "Developer ID Application"* ]]; then
  codesign --force --timestamp --sign "${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | awk '{print $2}')}" "$DMG"
  notarize "$DMG" && xcrun stapler staple "$DMG" || true
fi
echo "Made $DMG"
