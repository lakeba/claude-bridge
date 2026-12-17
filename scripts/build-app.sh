#!/bin/bash
# Builds "Claude Bridge.app" into ./build.noindex (a folder Spotlight skips), ad-hoc signed.
#   scripts/build-app.sh            build only
#   scripts/build-app.sh --install  build, quit the running copy, install to ~/Applications and open it
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build.noindex/Claude Bridge.app"

swift build -c release --product ClaudeBridge
BIN="$(swift build -c release --product ClaudeBridge --show-bin-path)/ClaudeBridge"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeBridge"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
fi
# Signing: SIGN_IDENTITY if set, else a Developer ID Application certificate, else Apple
# Development (stable signature, so Keychain access survives updates), else ad hoc.
# Certificates are picked by fingerprint: two with the same name would be ambiguous.
pick() { security find-identity -v -p codesigning | grep -m1 "$1" | awk '{print $2}' || true; }
IDENTITY="${SIGN_IDENTITY:-$(pick 'Developer ID Application')}"
[ -n "$IDENTITY" ] || IDENTITY="$(pick 'Apple Development')"
if [ -n "$IDENTITY" ]; then
  NAME="$(security find-identity -v -p codesigning | grep -m1 "$IDENTITY" | sed -E 's/.*"(.*)"/\1/' || true)"
  case "$NAME" in "Developer ID"*) TS=--timestamp ;; *) TS=--timestamp=none ;; esac
  codesign --force --options runtime $TS --sign "$IDENTITY" "$APP"
  echo "Signed with ${NAME:-$IDENTITY}"
else
  codesign --force --sign - --timestamp=none "$APP"
  echo "Signed ad hoc (no signing certificate found)"
fi
# Keep the build copy out of Spotlight and the app launcher: only the installed one should show.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP" 2>/dev/null || true
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
  DEST="$HOME/Applications/Claude Bridge.app"
  osascript -e 'tell application id "io.github.lakeba.ClaudeBridge" to quit' 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -xq ClaudeBridge || break; sleep 0.5; done
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  open "$DEST"
  echo "Installed and opened $DEST"
fi
