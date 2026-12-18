#!/bin/bash
# Builds Skydive and its control runner for a connected iPhone or iPad, launches the app and keeps the runner serving.
# Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>   (Ctrl-C stops the runner)
# Set SKYDIVE_BUNDLE_ID too if com.mobilerun.skydive is taken for your team.
set -euo pipefail
cd "$(dirname "$0")/.."
udid="${1:?Usage: DEVELOPMENT_TEAM=<team id> scripts/device.sh <device udid>}"
team="${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple team id}"
export TEST_RUNNER_SKYDIVE_RUNNER_PORT="${SKYDIVE_RUNNER_PORT:-6643}"
exec xcodebuild test -project Skydive.xcodeproj -scheme SkydiveRunner -destination "id=$udid" \
  -derivedDataPath build -parallel-testing-enabled NO -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team" ${SKYDIVE_BUNDLE_ID:+SKYDIVE_BUNDLE_ID="$SKYDIVE_BUNDLE_ID"}
