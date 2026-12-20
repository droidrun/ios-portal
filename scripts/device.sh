#!/bin/bash
# Builds iOS Portal for a connected iPhone or iPad and installs it. Pair the phone once afterwards: scripts/pair.sh
# Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>
# Set PORTAL_BUNDLE_ID too if com.mobilerun.portal is taken for your team.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>}"
team="${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple team id}"
xcodebuild build -project Portal.xcodeproj -scheme Portal -destination "id=$udid" \
  -derivedDataPath build -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team" ${PORTAL_BUNDLE_ID:+PORTAL_BUNDLE_ID="$PORTAL_BUNDLE_ID"}
xcrun devicectl device install app --device "$udid" build/Build/Products/Debug-iphoneos/Portal.app
echo "Installed. If this phone isn't paired yet: scripts/pair.sh $udid"
