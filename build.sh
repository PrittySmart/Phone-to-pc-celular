#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == Darwin ]] || { echo "Requires Xcode 26 on macOS"; exit 1; }
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
[[ "${VERSION%%.*}" -ge 26 ]] || { echo "Requires iOS 26 SDK"; exit 1; }
rm -rf build output
APP="$PWD/build/Payload/PKGDrop.app"
mkdir -p "$APP" output
CLANG="$(xcrun --sdk iphoneos --find clang)"
COMMON=(-target arm64-apple-ios26.0 -isysroot "$SDK" -O2 -Wall -Wextra)
"$CLANG" "${COMMON[@]}" -std=c11 -c App/ftp.c -o build/ftp.o
"$CLANG" "${COMMON[@]}" -fobjc-arc -fblocks -c App/main.m -o build/main.o
"$CLANG" "${COMMON[@]}" build/main.o build/ftp.o -framework Foundation -framework UIKit -framework UniformTypeIdentifiers -o "$APP/PKGDrop"
python3 - "$APP/Info.plist" "$VERSION" <<'PY'
import plistlib,sys
p={
 "CFBundleDevelopmentRegion":"en","CFBundleDisplayName":"PKG Drop",
 "CFBundleExecutable":"PKGDrop","CFBundleIdentifier":"com.pkgdrop.ios",
 "CFBundleInfoDictionaryVersion":"6.0","CFBundleName":"PKGDrop",
 "CFBundlePackageType":"APPL","CFBundleShortVersionString":"1.2.0","CFBundleVersion":"3",
 "CFBundleSupportedPlatforms":["iPhoneOS"],"MinimumOSVersion":"26.0",
 "DTPlatformName":"iphoneos","DTSDKName":"iphoneos"+sys.argv[2],
 "UIDeviceFamily":[1],"LSRequiresIPhoneOS":True,
 "UISupportedInterfaceOrientations":["UIInterfaceOrientationPortrait"],
 "UILaunchScreen":{},
 "UIFileSharingEnabled":True,
 "LSSupportsOpeningDocumentsInPlace":True,
 "UTImportedTypeDeclarations":[{"UTTypeIdentifier":"com.pkgdrop.ps4-package",
     "UTTypeDescription":"PlayStation 4 package file","UTTypeConformsTo":["public.data"],
     "UTTypeTagSpecification":{"public.filename-extension":["pkg"]}}],
 "NSLocalNetworkUsageDescription":"Connect to your PlayStation 4 FTP server on your local network.",
 "UIApplicationSceneManifest":{"UIApplicationSupportsMultipleScenes":False,
     "UISceneConfigurations":{"UIWindowSceneSessionRoleApplication":[
         {"UISceneConfigurationName":"Default Configuration","UISceneDelegateClassName":"SceneDelegate"}]}}
}
with open(sys.argv[1],"wb") as f:plistlib.dump(p,f)
PY
plutil -lint "$APP/Info.plist"
codesign --remove-signature "$APP/PKGDrop" 2>/dev/null || true
file "$APP/PKGDrop"
lipo "$APP/PKGDrop" -verify_arch arm64
(cd build && /usr/bin/zip -qry ../output/PKGDrop-v1.2-unsigned.ipa Payload)
unzip -t output/PKGDrop-v1.2-unsigned.ipa
shasum -a 256 output/PKGDrop-v1.2-unsigned.ipa > output/SHA256.txt
