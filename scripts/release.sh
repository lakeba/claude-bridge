#!/bin/bash
# Publishes a release that installed copies of Claude Bridge pick up as an update.
#   scripts/release.sh 0.2.0 ["What changed"]
# Steps: checks the tree is clean on main, runs the tests, sets the version, builds and
# ad-hoc signs the app, zips it, signs the zip with the release key (Keychain), commits
# the version, tags, pushes and creates the GitHub release with the zip and its .sig.
set -euo pipefail
cd "$(dirname "$0")/.."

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

git add Resources/Info.plist
git commit -m "Release $VERSION"
git tag "$TAG"
git push origin main "$TAG"
gh release create "$TAG" "$ZIP" "$ZIP.sig" "$DMG" --title "Claude Bridge $VERSION" --notes "$NOTES"
echo "Released $TAG"
