#!/bin/bash
# Publishes a release that installed copies of Claude Bridge pick up as an update.
#   scripts/release.sh 0.2.0 ["What changed"]
# Steps: checks the tree is clean on main, runs the tests, sets the version, builds, signs and
# notarizes the app and DMG, zips the app, signs the zip with the release key (Keychain), writes
# the Sparkle appcast, commits the version, tags, pushes and creates the GitHub release with the
# zip, its .sig, the DMG and appcast.xml.
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck disable=SC1091
source scripts/release.env
export NOTARY_PROFILE
if [ -n "$NOTARY_PROFILE" ] && ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "Notary profile '$NOTARY_PROFILE' doesn't work (xcrun notarytool history failed). Fix it, or set"
  echo "NOTARY_PROFILE= in scripts/release.env to release without notarization."
  exit 1
fi
[ -n "$PUBLIC_BASE_URL" ] && export PUBLIC_FEED_URL="$PUBLIC_BASE_URL/appcast.xml"

VERSION="${1:?usage: scripts/release.sh <version> [notes]}"
NOTES="${2:-Claude Bridge $VERSION}"
TAG="v$VERSION"

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3"; exit 1; }
[ "$(git branch --show-current)" = "main" ] || { echo "Release from main"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit or stash your changes first"; exit 1; }
git rev-parse "$TAG" >/dev/null 2>&1 && { echo "$TAG already exists"; exit 1; }

PUBKEY="$(swift scripts/release-key.swift ensure)"
KEYFILE=Sources/BridgeCore/ReleaseKey.swift
grep -q "$PUBKEY" "$KEYFILE" || { echo "The release key in the Keychain does not match $KEYFILE"; exit 1; }

swift test
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" Resources/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(( $(git rev-list --count HEAD) + 1 ))" Resources/Info.plist
scripts/build-app.sh

# DMG for downloads (notarized when a Developer ID and NOTARY_PROFILE are available; this
# also staples the app, so the update zip below carries the ticket).
scripts/make-dmg.sh "$VERSION"
DMG="build.noindex/Claude-Bridge-$VERSION.dmg"

ZIP="build.noindex/Claude-Bridge-$VERSION.zip"
rm -f "$ZIP" "$ZIP.sig"
ditto -c -k --keepParent "build.noindex/Claude Bridge.app" "$ZIP"
swift scripts/release-key.swift sign "$ZIP" > "$ZIP.sig"

# Sparkle feed. Installed copies read it from the latest GitHub release
# (Info.plist SUFeedURL: …/releases/latest/download/appcast.xml), so it is uploaded with the
# release and points at this release's zip. Sparkle checks the zip's EdDSA signature against
# SUPublicEDKey, the release key above.
DOWNLOAD_BASE="${PUBLIC_BASE_URL:-https://github.com/lakeba/claude-bridge/releases/download/$TAG}"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)"
APPCAST=build.noindex/appcast.xml
cat > "$APPCAST" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Claude Bridge</title>
    <item>
      <title>Claude Bridge $VERSION</title>
      <pubDate>$(LC_ALL=C date -R)</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <description><![CDATA[<p>$NOTES</p>]]></description>
      <enclosure url="$DOWNLOAD_BASE/$(basename "$ZIP")" length="$(stat -f%z "$ZIP")" type="application/octet-stream"
                 sparkle:edSignature="$(cat "$ZIP.sig")"/>
    </item>
  </channel>
</rss>
XML

# Website folder: everything to upload to $PUBLIC_BASE_URL.
if [ -n "$PUBLIC_BASE_URL" ]; then
  SITE=build.noindex/site
  rm -rf "$SITE" && mkdir -p "$SITE"
  cp "$DMG" "$SITE/" && cp "$DMG" "$SITE/Claude-Bridge.dmg"
  cp "$ZIP" "$SITE/"
  cp "$APPCAST" "$SITE/appcast.xml"
  # First-open steps on the page, only while builds are not notarized.
  STEPS=""
  if ! codesign -dvv "build.noindex/Claude Bridge.app" 2>&1 | grep -q "Authority=Developer ID Application" || [ -z "$NOTARY_PROFILE" ]; then
    STEPS='<h2>Opening it the first time</h2><ol>
<li>Open the DMG and drag <b>Claude Bridge</b> to <b>Applications</b>.</li>
<li>Open Claude Bridge. If macOS says it was &ldquo;Not Opened&rdquo;, click <b>Done</b>.</li>
<li>Open <b>System Settings &rarr; Privacy &amp; Security</b>, scroll to &ldquo;Claude Bridge was blocked&rdquo; and click <b>Open Anyway</b>, then confirm.</li>
<li>Claude Bridge appears in the menu bar at the top right of your screen.</li></ol>'
  fi
  cat > "$SITE/index.html" <<HTML
<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Claude Bridge</title><style>body{font:16px -apple-system,system-ui,sans-serif;max-width:560px;margin:12vh auto;padding:0 24px;color:#222}
a.b{display:inline-block;background:#c8643c;color:#fff;padding:12px 22px;border-radius:10px;text-decoration:none;font-weight:600}
small{color:#777} h2{font-size:18px;margin-top:2.2em} li{margin:.4em 0}</style></head><body><h1>Claude Bridge</h1>
<p>Run several Claude accounts side by side on your Mac, and let their Claude Code sessions talk to each other.</p>
<p><a class="b" href="Claude-Bridge.dmg">Download for macOS</a></p>
<p><small>Version $VERSION · macOS 14 or later · Apple silicon and Intel</small></p>
$STEPS
</body></html>
HTML
  echo "Website files in $SITE: upload them to $PUBLIC_BASE_URL"
fi

git add Resources/Info.plist
git commit -m "Release $VERSION"
git tag "$TAG"
git push origin main "$TAG"
gh release create "$TAG" "$ZIP" "$ZIP.sig" "$DMG" "$APPCAST" --title "Claude Bridge $VERSION" --notes "$NOTES"
echo "Released $TAG"

# Homebrew: point the cask in lakeba/homebrew-tap at the new DMG.
TAP_DIR="$(mktemp -d)"
if gh repo clone lakeba/homebrew-tap "$TAP_DIR" -- -q 2>/dev/null; then
  SUM="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
  sed -i '' -E "s/^  version \".*\"/  version \"$VERSION\"/; s/^  sha256 \".*\"/  sha256 \"$SUM\"/" "$TAP_DIR/Casks/claude-bridge.rb"
  git -C "$TAP_DIR" commit -qam "Claude Bridge $VERSION" && git -C "$TAP_DIR" push -q && echo "Homebrew cask updated to $VERSION"
  rm -rf "$TAP_DIR"
else
  echo "Couldn't reach lakeba/homebrew-tap: update its cask by hand."
fi
