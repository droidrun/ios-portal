#!/bin/bash
# Sets an iPhone up so that iOS Portal needs no Mac afterwards: makes a pairing file (the phone asks you to trust
# this Mac) and copies it into the installed app. On iOS 27 or later the app then controls the phone itself;
# below that it starts its control runner itself.
# Usage: scripts/pair.sh <device udid>     Install iOS Portal first (scripts/device.sh).
# The file gives control of the phone. It is kept only inside the app; the copy made here is deleted.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: scripts/pair.sh <device udid>}"
bundle="${PORTAL_BUNDLE_ID:-com.mobilerun.portal}"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
chmod 700 "$dir"
scripts/idevice.sh
(cd Direct && cargo build --release --bin skydive-pair)
Direct/target/release/skydive-pair "$udid" "$dir/direct-pairing.plist"
xcrun devicectl device copy to --device "$udid" --domain-type appDataContainer --domain-identifier "$bundle" \
  --source "$dir/direct-pairing.plist" --destination Documents/direct-pairing.plist
echo "Done. Open iOS Portal: it no longer needs this Mac."
