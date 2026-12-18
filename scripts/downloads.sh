#!/bin/bash
# Counts Claude Bridge downloads: DMGs (new installs, Homebrew included, since the cask
# downloads the same DMG) and update zips (Sparkle updates of existing installs).
#   scripts/downloads.sh            prints a table and the totals
#   scripts/downloads.sh --total    prints only the DMG total
set -euo pipefail
REPO="${REPO:-lakeba/claude-bridge}"
JSON="$(gh api --paginate "repos/$REPO/releases" --jq '.[] | {tag: .tag_name, dmg: ([.assets[] | select(.name|endswith(".dmg")) | .download_count] | add // 0), zip: ([.assets[] | select(.name|endswith(".zip")) | .download_count] | add // 0)}')"
DMG="$(printf '%s\n' "$JSON" | jq -s 'map(.dmg) | add // 0')"
if [ "${1:-}" = "--total" ]; then echo "$DMG"; exit 0; fi
printf '%s\n' "$JSON" | jq -r '"\(.tag)\t\(.dmg)\t\(.zip)"' | (echo -e "release\tDMG\tupdates"; cat) | column -t
echo
echo "DMG downloads (installs): $DMG"
echo "Update downloads:         $(printf '%s\n' "$JSON" | jq -s 'map(.zip) | add // 0')"
