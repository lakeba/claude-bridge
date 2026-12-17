#!/bin/bash
# Builds "Claude Bridge.app" into ./build.noindex (a folder Spotlight skips), ad-hoc signed.
#   scripts/build-app.sh            build only
#   scripts/build-app.sh --install  build, quit the running copy, install to ~/Applications and open it
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build.noindex/Claude Bridge.app"

# Universal binary (Apple silicon and Intel): one build per architecture, joined with lipo.
# (A single multi-arch `swift build` fails on Xcode 16 with "duplicate output file".)
BINS=()
for ARCH in arm64 x86_64; do
  # A separate build folder per architecture: some toolchains put every --arch build in one place.
  swift build -c release --product ClaudeBridge --arch "$ARCH" --scratch-path ".build/arch-$ARCH"
  BINS+=("$(swift build -c release --product ClaudeBridge --arch "$ARCH" --scratch-path ".build/arch-$ARCH" --show-bin-path)/ClaudeBridge")
done
BIN="build.noindex/ClaudeBridge-universal"
mkdir -p build.noindex
lipo -create "${BINS[@]}" -output "$BIN"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeBridge"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp LICENSE THIRD-PARTY-NOTICES.md "$APP/Contents/Resources/"
# Sparkle (public updates): the framework goes into Contents/Frameworks, signed below.
FW="$(find .build -type d -name Sparkle.framework -path '*elease*' -not -path '*/checkouts/*' | head -1)"
[ -n "$FW" ] || FW="$(find .build -type d -name Sparkle.framework -not -path '*/checkouts/*' | head -1)"
mkdir -p "$APP/Contents/Frameworks"
ditto "$FW" "$APP/Contents/Frameworks/Sparkle.framework"
if [ -n "${PUBLIC_FEED_URL:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :SUFeedURL $PUBLIC_FEED_URL" "$APP/Contents/Info.plist"
fi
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
  # Inside out: Sparkle's helpers, the framework, then the app.
  S="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  codesign --force --options runtime $TS --sign "$IDENTITY" "$S/XPCServices/Installer.xpc"
  codesign --force --options runtime $TS --sign "$IDENTITY" --preserve-metadata=entitlements "$S/XPCServices/Downloader.xpc"
  codesign --force --options runtime $TS --sign "$IDENTITY" "$S/Autoupdate" "$S/Updater.app"
  codesign --force --options runtime $TS --sign "$IDENTITY" "$APP/Contents/Frameworks/Sparkle.framework"
  codesign --force --options runtime $TS --sign "$IDENTITY" --entitlements Resources/ClaudeBridge.entitlements "$APP"
  echo "Signed with ${NAME:-$IDENTITY}"
else
  codesign --force --deep --sign - --timestamp=none --entitlements Resources/ClaudeBridge.entitlements "$APP"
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
  # Never hand this shell's Claude settings (e.g. when run from a Claude Code session) to the app.
  env -i HOME="$HOME" USER="$USER" PATH="$PATH" LANG="${LANG:-en_US.UTF-8}" open "$DEST"
  echo "Installed and opened $DEST"
fi
