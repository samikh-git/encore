#!/bin/bash
# Needs Xcode, no phone. Side by side: the logic and safety checks, the control-file checks (no network),
# and compile checks of the app, the Dynamic Island and the VPN.
set -uo pipefail
ios="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ios"
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
sdk="$(xcrun --sdk macosx --show-sdk-path)"
level="$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1).0"   # 27.0 with Xcode 27
catalyst=(-typecheck -swift-version 5 -target "arm64-apple-ios$level-macabi" -sdk "$sdk"
    -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/lib/swift")
# OpenedApp sits next to code that needs the native library.
{ echo "import Foundation"; sed -n '/^struct OpenedApp/,/^}/p' PhoneControl/FlightDriver.swift; } >"$out/OpenedApp.swift"
( swiftc -swift-version 5 -o "$out/checks" Tests/main.swift "$out/OpenedApp.swift" Route/RecoveryRoute.swift \
    PhoneControl/{FlightFault,FlightSupport,FlightOpening,FlightPort,TapReceipt,ScreenPose,PairStore,LiveParts}.swift \
    Brain/{Command,Safety,Words,Mind,Notes,Record,Heard,Wish,Names,TalkBack}.swift && "$out/checks" ) & logic=$!
# Xcode's own control files, under the names the mirror gives them, when this Mac has that version.
( python3 -I - "$out/assets" <<'PY' && export FLIGHT_TEST_ASSETS="$out/assets" || echo "Xcode's matching control files aren't here, so only made-up ones are checked"
import pathlib, plistlib, shutil, sys
src = pathlib.Path("/Library/Developer/DeveloperDiskImages/iOS_DDI/Restore")
index = src / "BuildManifest.plist"
if not index.is_file(): sys.exit(3)
value = plistlib.loads(index.read_bytes())
if value["ProductBuildVersion"] != "27C47": sys.exit(3)
out = pathlib.Path(sys.argv[1]); out.mkdir()
parts = next(v["Manifest"] for v in value["BuildIdentities"] if v["Info"]["Variant"].endswith("Developer Disk Image Cryptex"))
for tag, end in [("GenericDmg", ""), ("GenericTrustCache", ".trustcache"), ("CryptexInfoPlist", ".cryptex_info"), ("GenericVolume", ".root_hash")]:
    info = parts["Cryptex1," + tag]["Info"]
    shutil.copyfile(src / info["Path"], out / ("Image.dmg" + end))
    info["Path"] = "Image.dmg" + end
(out / index.name).write_bytes(plistlib.dumps(value))
PY
  swiftc -swift-version 5 -parse-as-library -o "$out/files" Tests/Assets.swift \
    PhoneControl/{FlightAssets,FlightFault,FlightOpening}.swift && "$out/files" ) & files=$!
( swiftc "${catalyst[@]}" -parse-as-library -application-extension Route/*.swift ) & route=$!
bad=0
python3 Tools/words.py --check || bad=1
python3 Tests/runs.py || bad=1
# The app needs iPhone-only parts (Dynamic Island, background tasks), so this check uses Xcode's iPhone files.
iphone=(-typecheck -swift-version 5 -parse-as-library -target arm64-apple-ios27.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)")
( swiftc "${iphone[@]}" -application-extension Island/*.swift App/Swiss.swift ) & island=$!
swiftc "${iphone[@]}" -D DEBUG -import-objc-header PhoneControl/Bridge.h App/*.swift Brain/*.swift PhoneControl/*.swift Island/Shared.swift \
    ../app/Sources/MiniSkydiveKit/Core/KeyTransfer.swift \
    && echo "App compiles" || bad=1
wait $island && echo "Island compiles" || bad=1
wait $logic || bad=1
wait $files || { echo "Control-file checks failed"; bad=1; }
wait $route && echo "Route compiles" || bad=1
exit $bad
