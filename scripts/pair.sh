#!/bin/bash
# Sets an iPhone up so that iOS Autopilot controls it by itself: makes a pairing file (the phone asks you to trust
# this Mac) and copies it into the installed app.
# Usage: scripts/pair.sh <device udid>     scripts/setup.sh runs this after installing the app.
# The file gives control of the phone. It is kept only inside the app; the copy made here is deleted.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: scripts/pair.sh <device udid>}"
bundle="${AUTOPILOT_BUNDLE_ID:-com.mobilerun.autopilot}"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
chmod 700 "$dir"
scripts/build-direct.sh pair
Direct/target/release/skydive-pair "$udid" "$dir/direct-pairing.plist"
xcrun devicectl device copy to --device "$udid" --domain-type appDataContainer --domain-identifier "$bundle" \
  --source "$dir/direct-pairing.plist" --destination Documents/direct-pairing.plist
echo "Done. Open iOS Autopilot: it now controls this iPhone itself."
