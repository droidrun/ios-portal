#!/bin/bash
# Sets iOS Autopilot up on a connected iPhone or iPad: builds it, installs it and pairs the phone.
# Usage: scripts/setup.sh [device udid]
# Set DEVELOPMENT_TEAM if this Mac signs for more than one Apple team. The app id is
# com.mobilerun.autopilot.<team id>; set AUTOPILOT_BUNDLE_ID to use another.
set -euo pipefail
cd "$(dirname "$0")/.."

udid="${1:-}"
if [ -z "$udid" ]; then
  list="$(mktemp)"
  trap 'rm -f "$list"' EXIT
  xcrun devicectl list devices --json-output "$list" >/dev/null
  phones="$(jq -r '.result.devices[]
    | select(.hardwareProperties.reality == "physical" and .connectionProperties.tunnelState == "connected")
    | select(.hardwareProperties.deviceType == "iPhone" or .hardwareProperties.deviceType == "iPad")
    | [.hardwareProperties.udid, .deviceProperties.name] | @tsv' "$list")"
  case "$(printf '%s' "$phones" | grep -c .)" in
    0) echo "No iPhone or iPad is connected. Connect one, unlock it and trust this Mac." >&2; exit 1 ;;
    1) udid="${phones%%$'\t'*}" ;;
    *) printf 'More than one is connected:\n%s\nRun again with the one to set up: scripts/setup.sh <device udid>\n' "$phones" >&2; exit 1 ;;
  esac
fi

team="${DEVELOPMENT_TEAM:-}"
if [ -z "$team" ]; then
  # The team of each signing certificate Xcode keeps on this Mac.
  subject="openssl x509 -noout -subject -nameopt RFC2253"
  teams="$(security find-certificate -a -c "Apple Development" -p 2>/dev/null |
    awk -v cmd="$subject" '/BEGIN CERTIFICATE/ { c = "" } { c = c $0 "\n" } /END CERTIFICATE/ { printf "%s", c | cmd; close(cmd) }' |
    sed -n 's/.*OU=\([A-Z0-9]\{10\}\).*/\1/p' | sort -u)"
  case "$(printf '%s' "$teams" | grep -c .)" in
    0) echo "Found no Apple team on this Mac. Sign in under Xcode > Settings > Accounts, then run again with DEVELOPMENT_TEAM=<your team id>." >&2; exit 1 ;;
    1) team="$teams" ;;
    *) printf 'This Mac signs for more than one team:\n%s\nRun again with DEVELOPMENT_TEAM=<team id>.\n' "$teams" >&2; exit 1 ;;
  esac
fi

DEVELOPMENT_TEAM="$team" scripts/device.sh "$udid"

bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' build/Build/Products/Debug-iphoneos/Autopilot.app/Info.plist)"
if xcrun devicectl device info files --device "$udid" --domain-type appDataContainer --domain-identifier "$bundle" \
  --subdirectory Documents 2>/dev/null | grep -q direct-pairing.plist; then
  echo "This phone is already paired. Open iOS Autopilot."
else
  AUTOPILOT_BUNDLE_ID="$bundle" scripts/pair.sh "$udid"
fi
