#!/bin/bash
# Builds iOS Autopilot for a connected iPhone or iPad and installs it. scripts/setup.sh runs this, then pairs the phone.
# Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>
# Set AUTOPILOT_BUNDLE_ID too if com.mobilerun.autopilot is taken for your team.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>}"
team="${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple team id}"
xcodebuild build -project Autopilot.xcodeproj -scheme Autopilot -destination "id=$udid" \
  -derivedDataPath build -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team" ${AUTOPILOT_BUNDLE_ID:+AUTOPILOT_BUNDLE_ID="$AUTOPILOT_BUNDLE_ID"}
xcrun devicectl device install app --device "$udid" build/Build/Products/Debug-iphoneos/Autopilot.app
echo "Installed."
