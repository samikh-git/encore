#!/bin/bash
# Builds the phone-control library for iPhone and generates Encore.xcodeproj.
# Add "free" to build for a free Apple account: no VPN of our own, so another
# VPN app has to return 10.7.0.1 to this phone.
# The first run needs ENCORE_FETCH=1 to download the pinned Rust packages.
set -euo pipefail
ios="$(cd "$(dirname "$0")/.." && pwd)"
if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo "Encore for iPhone needs Xcode 27 with the iOS platform. It isn't installed or selected on this Mac." >&2
    exit 1
fi
mkdir -p "$ios/build"
cd "$ios/Native/RoamRunDevice"   # rust-toolchain.toml here picks the Rust version
[[ "${ENCORE_FETCH:-0}" == 1 ]] && cargo fetch --locked --target aarch64-apple-ios
IPHONEOS_DEPLOYMENT_TARGET=27.0 CARGO_TARGET_DIR="$ios/build/native" \
    cargo build --locked --offline --release --target aarch64-apple-ios
cp "$ios/build/native/aarch64-apple-ios/release/libroamrun_device.a" "$ios/build/"
spec=with-route.yml; [[ "${1:-}" == free ]] && spec=project.yml
cd "$ios" && xcodegen generate --spec "$spec"
echo "Ready: $ios/Encore.xcodeproj"
