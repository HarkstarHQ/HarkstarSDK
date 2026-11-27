#!/usr/bin/env bash
# Copies the iOS library's sources into the React Native package, whose pods compile them: CocoaPods
# takes no files from outside a pod's folder, and npm publishes none from outside the package. The
# copies are not committed (react-native/.gitignore); run before `pod install`, and by `npm pack`.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
target="$root/react-native/ios/native"
rm -rf "$target"
mkdir -p "$target"
cp -R "$root/ios/Sources/HarkstarCore" "$root/ios/Sources/Harkstar" "$root/ios/Sources/HarkstarNotificationService" "$target/"
echo "synced the iOS sources into react-native/ios/native"
