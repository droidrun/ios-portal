#!/bin/bash
# Fetches the idevice library at the commit Skydive builds against into Direct/vendor and applies
# Direct/idevice.patch, which lets a UI-test runner be started over a tunnel that is already open.
# The other scripts run this before they build; it does nothing when the copy is already in place.
set -euo pipefail
cd "$(dirname "$0")/../Direct"
rev=49e95846aede47a819177fcd51fcfbf92f1087a1
want="$rev $(shasum -a 256 idevice.patch | cut -d' ' -f1)"
[ "$(cat vendor/idevice/.skydive 2>/dev/null)" = "$want" ] && exit 0
rm -rf vendor/idevice
mkdir -p vendor/idevice
cd vendor/idevice
git init -q
git remote add origin https://github.com/jkcoxson/idevice
git fetch -q --depth 1 origin "$rev"
git checkout -q FETCH_HEAD
git apply ../../idevice.patch
echo "$want" > .skydive
