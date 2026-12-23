#!/bin/zsh
# Runs ON THE MAC (copied there by tools/deploy.sh ios). Builds the release app and
# installs it on a connected iPad/iPhone. Everything happens in this one SSH session,
# because a keychain unlocked in another session can't be used by codesign here.
#
#   ios-remote-install.sh <team-id> <device-udid> [bundle-id]
set -euo pipefail
TEAM=${1:?Apple team ID}
DEVICE=${2:?device UDID (tools/deploy.sh devices lists them)}
BUNDLE=${3:-dev.monterrey.monterrey}
APP_DIR="${0:A:h}/../app"
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH LANG=en_US.UTF-8

say() { print -P "%F{cyan}==>%f $*"; }

# Flutter's native-asset hooks ignore DEVELOPER_DIR, so Xcode must be the selected toolchain.
if [[ $(xcode-select -p) != *Xcode*.app* ]]; then
  print -u2 "Xcode is not the active developer directory ($(xcode-select -p)). Run once on the Mac:"
  print -u2 "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  exit 1
fi

# "available (paired)" is fine too: an idle device shows that, and devicectl connects on demand.
if ! xcrun devicectl list devices 2>/dev/null | grep -Eq "$DEVICE.*(connected|available)"; then
  print -u2 "Device $DEVICE is not connected. Plug it in (or put it on the same Wi-Fi with"
  print -u2 "'Connect via network' enabled in Xcode), unlock it, and try again."
  exit 1
fi

# Over SSH the login keychain is locked; codesign then fails with errSecInternalComponent.
if [[ -n ${SSH_CONNECTION:-} ]]; then
  say "Unlocking the login keychain (your Mac password)"
  security unlock-keychain ~/Library/Keychains/login.keychain-db
fi

cd "$APP_DIR"
# Sign the app and its widget with your team, under your bundle ID, and in an app group of
# that name. This only edits the Mac's copy; the repo stays team-neutral.
PBX=ios/Runner.xcodeproj/project.pbxproj
sed -i '' "s/dev\.monterrey\.monterrey/$BUNDLE/g" "$PBX" ios/Runner/Runner.entitlements ios/Runner/SceneDelegate.swift \
  ios/ContinueWidget/ContinueWidget.entitlements ios/ContinueWidget/ContinueWidget.swift
sed -i '' '/DEVELOPMENT_TEAM = /d' "$PBX"
sed -i '' "s/\(PRODUCT_BUNDLE_IDENTIFIER = .*;\)/\1\\
				DEVELOPMENT_TEAM = $TEAM;/" "$PBX"

say "Building $BUNDLE (release)"
flutter pub get >/dev/null
flutter build ios --release --config-only # Generated.xcconfig + CocoaPods
# xcodebuild (not `flutter build ios`) so a device new to the team is registered and the
# provisioning profile regenerated to include it.
xcodebuild -quiet -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release \
  -destination "id=$DEVICE" -derivedDataPath build/ios/dd \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build

say "Installing on $DEVICE"
xcrun devicectl device install app --device "$DEVICE" build/ios/dd/Build/Products/Release-iphoneos/Runner.app

say "Launching"
if ! xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE" >/dev/null 2>&1; then
  print "Installed, but iOS would not launch it yet. If this is the first install, open"
  print "Settings > General > VPN & Device Management on the device and trust your developer"
  print "profile, then tap the Cafe icon."
fi
say "Done"
