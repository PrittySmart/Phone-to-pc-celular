#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
# May override prior to building, if signer requires a specific bundle ID.
BUNDLE_ID="${BUNDLE_ID:-com.usbgaming.bridge}"
export BUNDLE_ID
[[ "$(uname -s)" == "Darwin" ]] || { echo "Requires macOS/Xcode 26 (use GitHub Actions)."; exit 1; }
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
[[ "${VERSION%%.*}" -ge 26 ]] || { echo "Requires iOS 26 SDK"; exit 1; }
rm -rf build output
APP="$PWD/build/Payload/USBGamingBridge.app"
mkdir -p "$APP" output
CLANG="$(xcrun --sdk iphoneos --find clang)"
COMMON=(-target arm64-apple-ios26.0 -isysroot "$SDK" -O2 -Wall -Wextra)
"$CLANG" "${COMMON[@]}" -std=c11 -c App/relay.c -o build/relay.o
"$CLANG" "${COMMON[@]}" -fobjc-arc -fblocks -c App/main.m -o build/main.o
"$CLANG" "${COMMON[@]}" build/main.o build/relay.o \
  -framework Foundation -framework UIKit -framework BackgroundTasks -o "$APP/USBGamingBridge"
python3 - "$APP/Info.plist" "$VERSION" <<'PY'
import os, plistlib, sys, re
bid=os.environ["BUNDLE_ID"]
if not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+",bid):
    raise SystemExit("Invalid BUNDLE_ID")
p={
 "CFBundleDevelopmentRegion":"en","CFBundleDisplayName":"USB Gaming Bridge",
 "CFBundleExecutable":"USBGamingBridge","CFBundleIdentifier":bid,
 "CFBundleInfoDictionaryVersion":"6.0","CFBundleName":"USBGamingBridge",
 "CFBundlePackageType":"APPL","CFBundleShortVersionString":"0.2.0","CFBundleVersion":"2",
 "CFBundleSupportedPlatforms":["iPhoneOS"],"MinimumOSVersion":"26.0",
 "DTPlatformName":"iphoneos","DTSDKName":"iphoneos"+sys.argv[2],
 "UIDeviceFamily":[1],"LSRequiresIPhoneOS":True,
 "UISupportedInterfaceOrientations":["UIInterfaceOrientationPortrait"],
 "UILaunchScreen":{},
 "NSLocalNetworkUsageDescription":"Accept connections to the local USB bridge.",
 "UIBackgroundModes":["processing"],
 "BGTaskSchedulerPermittedIdentifiers":[bid+".session.*"],
 "UIApplicationSceneManifest":{
   "UIApplicationSupportsMultipleScenes":False,
   "UISceneConfigurations":{"UIWindowSceneSessionRoleApplication":[
      {"UISceneConfigurationName":"Default Configuration","UISceneDelegateClassName":"SceneDelegate"}
   ]}
 }
}
with open(sys.argv[1],"wb") as f: plistlib.dump(p,f)
PY
plutil -lint "$APP/Info.plist"
# Apple arm64 binaries produced by the linker may already have an ad-hoc signature.
# Remove it; Signulous will sign the entire app, including its executable.
codesign --remove-signature "$APP/USBGamingBridge" 2>/dev/null || true
file "$APP/USBGamingBridge"
lipo "$APP/USBGamingBridge" -verify_arch arm64
(cd build && /usr/bin/zip -qry ../output/USBGamingBridge-v0.2-unsigned.ipa Payload)
unzip -t output/USBGamingBridge-v0.2-unsigned.ipa
shasum -a 256 output/USBGamingBridge-v0.2-unsigned.ipa > output/SHA256.txt
echo "Built output/USBGamingBridge-v0.2-unsigned.ipa — sign with Signulous."
