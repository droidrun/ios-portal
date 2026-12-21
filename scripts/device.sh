#!/bin/bash
# Builds iOS Autopilot for a connected iPhone or iPad and installs it. scripts/setup.sh runs this, then pairs the phone.
# Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>
# The app id is com.mobilerun.autopilot.<team id>. Set AUTOPILOT_BUNDLE_ID to use another.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>}"
team="${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple team id}"
ids=(DEVELOPMENT_TEAM="$team" ${AUTOPILOT_BUNDLE_ID:+AUTOPILOT_BUNDLE_ID="$AUTOPILOT_BUNDLE_ID"})
mkdir -p build
log=build/device-build.log
if ! xcodebuild build -project Autopilot.xcodeproj -scheme Autopilot -destination "id=$udid" \
  -derivedDataPath build -allowProvisioningUpdates -quiet "${ids[@]}" 2>&1 | tee "$log"; then
  if grep -q "No Accounts" "$log"; then
    echo "Sign in under Xcode > Settings > Apple Accounts, then run this again." >&2
  elif grep -q "application-groups" "$log"; then
    app="$(xcodebuild -showBuildSettings -project Autopilot.xcodeproj -target Autopilot "${ids[@]}" 2>/dev/null |
      sed -n 's/^ *PRODUCT_BUNDLE_IDENTIFIER = //p')"
    cat >&2 <<HINT

Your team has no app group group.$app yet, and only Xcode can add one. Once: open Autopilot.xcodeproj in
Xcode and, for the targets Autopilot and AutopilotBroadcast, click + under Signing & Capabilities > App Groups
and enter group.$app. Then run this again. The changes Xcode makes to the project files can be undone after.
HINT
  fi
  exit 1
fi
xcrun devicectl device install app --device "$udid" build/Build/Products/Debug-iphoneos/Autopilot.app
echo "Installed."
