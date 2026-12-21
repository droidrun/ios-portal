#!/bin/bash
# Makes the direct-control library (Direct/) for iPhone, or with "pair" the Mac tool scripts/pair.sh uses.
# With Rust installed they are built from source. Without it, the copies this repository's CI built from
# the same source are downloaded. Xcode runs this for device builds; CI runs it with "package".
set -euo pipefail
cd "$(dirname "$0")/../Direct"
# Rust from rustup.rs or from Homebrew's rustup, which Xcode's own PATH has neither of.
PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
what="${1:-lib}"

# A clean environment: Xcode's iPhone SDK settings break the parts cargo builds for the Mac.
run_cargo() {
  rm -f target/downloaded-* # A source build replaces what a download left.
  env -i HOME="$HOME" PATH="$PATH" IPHONEOS_DEPLOYMENT_TARGET=18.0 cargo "$@"
}
build_lib() { run_cargo build --release --lib --target aarch64-apple-ios; }
build_pair() { run_cargo build --release --bin skydive-pair; }

# Names the source, so that a downloaded copy is never one built from other source.
version() {
  find Cargo.toml Cargo.lock src include ../scripts/build-direct.sh -type f ! -name '.*' | LC_ALL=C sort |
    xargs shasum -a 256 | shasum -a 256 | cut -c1-16
}

can_build() {
  command -v cargo >/dev/null || return 1
  [ "$what" = pair ] || rustup target list --installed 2>/dev/null | grep -qx aarch64-apple-ios
}

download() {
  local v
  v="$(version)"
  [ -f "target/downloaded-$v" ] && return 0
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  if ! curl -fsSL --retry 2 -o "$tmp/direct.tar.gz" \
    "https://github.com/droidrun/ios-autopilot/releases/download/direct-prebuilt/skydive-direct-$v.tar.gz"; then
    echo "error: no built copy of the control library matches this source ($v). Install Rust (https://rustup.rs), run: rustup target add aarch64-apple-ios, and build again." >&2
    exit 1
  fi
  tar -xzf "$tmp/direct.tar.gz" -C "$tmp" libskydive_direct.a skydive-pair
  mkdir -p target/aarch64-apple-ios/release target/release
  mv "$tmp/libskydive_direct.a" target/aarch64-apple-ios/release/
  mv "$tmp/skydive-pair" target/release/
  rm -f target/downloaded-*
  touch "target/downloaded-$v"
}

case "$what" in
  lib) if can_build; then build_lib; else download; fi ;;
  pair) if can_build; then build_pair; else download; fi ;;
  package)
    build_lib
    # One pairing tool for Apple silicon and Intel Macs.
    run_cargo build --release --bin skydive-pair --target aarch64-apple-darwin --target x86_64-apple-darwin
    mkdir -p target/release
    lipo -create -output target/release/skydive-pair \
      target/aarch64-apple-darwin/release/skydive-pair target/x86_64-apple-darwin/release/skydive-pair
    tar -czf "target/skydive-direct-$(version).tar.gz" \
      -C target/aarch64-apple-ios/release libskydive_direct.a -C ../../release skydive-pair
    ;;
  *) echo "Usage: scripts/build-direct.sh [lib|pair|package]" >&2; exit 1 ;;
esac
