#!/bin/bash
# Builds the direct-control library (Direct/) for iPhone. Xcode runs this for device builds.
set -euo pipefail
cd "$(dirname "$0")/../Direct"
PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
../scripts/idevice.sh
if ! command -v cargo >/dev/null; then
  echo "error: device builds need Rust (https://rustup.rs) with: rustup target add aarch64-apple-ios" >&2
  exit 1
fi
# A clean environment: Xcode's iPhone SDK settings break the parts cargo builds for the Mac.
exec env -i HOME="$HOME" PATH="$PATH" IPHONEOS_DEPLOYMENT_TARGET=17.0 \
  cargo build --release --lib --target aarch64-apple-ios
