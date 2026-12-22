#!/bin/bash
# Sets an iPhone up so that Autopilot controls it by itself: makes a pairing file (the phone asks you to trust
# this Mac) and copies it into the installed app.
# Usage: scripts/pair.sh <device udid>     scripts/setup.sh runs this after installing the app.
# The file gives control of the phone. It is kept only inside the app; the copy made here is deleted.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: scripts/pair.sh <device udid>}"
app=build/Build/Products/Debug-iphoneos/Autopilot.app
bundle="${AUTOPILOT_BUNDLE_ID:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist" 2>/dev/null || true)}"
[ -n "$bundle" ] || { echo "Install the app first (scripts/setup.sh), or set AUTOPILOT_BUNDLE_ID to its id." >&2; exit 1; }
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
chmod 700 "$dir"
scripts/build-direct.sh pair
Direct/target/release/skydive-pair "$udid" "$bundle" "$dir/direct-pairing.plist"
xcrun devicectl device copy to --device "$udid" --domain-type appDataContainer --domain-identifier "$bundle" \
  --source "$dir/direct-pairing.plist" --destination Documents/direct-pairing.plist
echo "Done. Open Autopilot: it now controls this iPhone itself."
