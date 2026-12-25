#!/bin/bash
# Works with Apple's Command Line Tools alone. Two parts side by side:
# the logic checks, and a compile check of the app against the Mac's iOS frameworks.
set -uo pipefail
ios="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ios"
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
sdk="$(xcrun --sdk macosx --show-sdk-path)"
catalyst=(-typecheck -swift-version 5 -target arm64-apple-ios26.0-macabi -sdk "$sdk"
    -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/lib/swift")
# OpenedApp sits next to code that needs the native library.
{ echo "import Foundation"; sed -n '/^struct OpenedApp/,/^}/p' PhoneControl/FlightDriver.swift; } >"$out/OpenedApp.swift"
( swiftc -swift-version 5 -o "$out/checks" Tests/main.swift "$out/OpenedApp.swift" Route/RecoveryRoute.swift \
    PhoneControl/{FlightFault,FlightSupport,FlightOpening,FlightPort,TapReceipt,ScreenPose}.swift && "$out/checks" ) & logic=$!
( swiftc "${catalyst[@]}" -parse-as-library -application-extension Route/*.swift ) & route=$!
swiftc "${catalyst[@]}" -import-objc-header PhoneControl/Bridge.h App/*.swift PhoneControl/*.swift >"$out/app.log" 2>&1
# Macs have no visible background tasks, which pairing uses on iPhone.
left="$(grep -E '^[^ ].*error:' "$out/app.log" | grep -vE "SelfPair.swift.*(BGContinuedProcessingTask|extra trailing closure)")"
bad=0
if [[ -n "$left" ]]; then echo "$left"; bad=1; else echo "App compiles, except pairing's background task, which only Xcode can check"; fi
wait $logic || bad=1
wait $route && echo "Route compiles" || bad=1
exit $bad
