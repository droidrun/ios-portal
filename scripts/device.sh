#!/bin/bash
# Builds iOS Portal and its control runner for a connected iPhone or iPad, launches the app and keeps the runner serving.
# Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>   (Ctrl-C stops the runner)
# Set PORTAL_BUNDLE_ID too if com.mobilerun.portal is taken for your team.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>}"
team="${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple team id}"
export TEST_RUNNER_SKYDIVE_RUNNER_PORT="${SKYDIVE_RUNNER_PORT:-6643}"
exec xcodebuild test -project Portal.xcodeproj -scheme PortalRunner -destination "id=$udid" \
  -derivedDataPath build -parallel-testing-enabled NO -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team" ${PORTAL_BUNDLE_ID:+PORTAL_BUNDLE_ID="$PORTAL_BUNDLE_ID"}
