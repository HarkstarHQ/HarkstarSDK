#!/usr/bin/env bash
# Copies the iOS library's sources into the Flutter package, whose Swift package and pod compile them
# into one module: neither takes files from outside the package, and pub publishes none from outside
# it. The copies are not committed (flutter/.gitignore) but are published (flutter/.pubignore); run
# before building the package's iOS side, and before `flutter pub publish`.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
target="$root/flutter/ios/harkstar_flutter/Sources/harkstar_flutter/native"
rm -rf "$target"
mkdir -p "$target"
cp -R "$root/ios/Sources/HarkstarCore" "$root/ios/Sources/Harkstar" "$target/"
echo "synced the iOS sources into flutter/ios/harkstar_flutter/Sources/harkstar_flutter/native"
