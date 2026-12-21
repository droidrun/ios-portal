#!/bin/bash
# Builds iOS Autopilot and its control runner for a Simulator, launches the app and keeps the runner serving.
# A Simulator has none of the services a phone is controlled through, so the runner sees and touches the screen there.
# Usage: scripts/simulator.sh ["iPhone 17 Pro" | <simulator udid>]   (Ctrl-C stops the runner)
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:-iPhone 17 Pro}"
if [[ "$target" =~ ^[0-9A-Fa-f-]{36}$ ]]; then dest="id=$target"; else dest="platform=iOS Simulator,name=$target"; fi
export TEST_RUNNER_SKYDIVE_RUNNER_PORT="${SKYDIVE_RUNNER_PORT:-6643}"
exec xcodebuild test -project Autopilot.xcodeproj -scheme AutopilotRunner -destination "$dest" \
  -derivedDataPath build -parallel-testing-enabled NO
