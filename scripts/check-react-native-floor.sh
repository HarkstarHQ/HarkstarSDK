#!/bin/bash
# The oldest supported React Native, on iOS: a bare app made from React Native's own template, with
# React Native Firebase and @harkstar/react-native installed from `npm pack` — exactly what npm would
# publish — set up by hand as the guide says, built, launched on a Simulator, and asked what it sent.
#
#   scripts/check-react-native-floor.sh [react-native version] [react-native-firebase version]
#
# Defaults to the floor the guide states (0.83.10, 26.4.2). Needs an Xcode that version builds with;
# CI runs this on Xcode 26 (.github/workflows/react-native.yml); locally, DEVELOPER_DIR picks one.
#
# Why 0.83: React Native 0.82 cannot be built for iOS beside React Native Firebase at all — as the
# dynamic frameworks React Native Firebase needs, its own NativePerformance cannot find its own
# ReactMarker::StartupLogger. Shown by CI on 2026-11-27 with the same app without this package.
#
# No Firebase files: the iOS library in this package has no Firebase in it, and its JavaScript only
# warns when React Native Firebase is not set up, so events still flow — which is what this proves.
# Notifications are proved by scripts/check-react-native.sh, on the newest versions.
#
# WITHOUT_HARKSTAR=1 builds the same app without the package — React Native and React Native Firebase
# alone — to tell a failure of theirs from one of ours.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd)
rn=${1:-0.83.10}
rnfb=${2:-26.4.2}
port=4747
work=$(mktemp -d)
app="$work/HkFloor"
bundle=com.harkstar.floor

step() { printf '\n── %s\n' "$1"; }

cleanup() {
  if [ -n "${server:-}" ]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

step "Xcode: $(xcodebuild -version | head -1); React Native $rn, React Native Firebase $rnfb"

step "The package, as npm would publish it"
scripts/sync-react-native.sh
(cd react-native && npm pack --silent --pack-destination "$work" >/dev/null)
tarball=$(ls "$work"/harkstar-react-native-*.tgz)

step "A bare app from React Native's template"
(cd "$work" && npx --yes @react-native-community/cli@latest init HkFloor --version "$rn" \
  --skip-git-init --install-pods false --skip-install >/dev/null)
harkstar=$([ "${WITHOUT_HARKSTAR:-}" = 1 ] && echo "" || echo "$tarball")
(cd "$app" && npm install --silent >/dev/null && npm install --silent \
  "@react-native-firebase/app@$rnfb" "@react-native-firebase/messaging@$rnfb" $harkstar >/dev/null)

# As the guide says for an app without Expo: the settings in Info.plist, and React Native Firebase's
# dynamic frameworks. The app sends to the fake server on this machine, and records one event.
[ "${WITHOUT_HARKSTAR:-}" = 1 ] || python3 - "$app" "$port" "$bundle" <<'EOF'
import pathlib, plistlib, sys
app, port, bundle = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
info = app / 'ios/HkFloor/Info.plist'
d = plistlib.load(open(info, 'rb'))
d['Harkstar'] = {'APIKey': 'pk_live_floor', 'Endpoint': f'http://localhost:{port}', 'Debug': True, 'FlushInterval': 2}
plistlib.dump(d, open(info, 'wb'))
project = app / 'ios/HkFloor.xcodeproj/project.pbxproj'
s = project.read_text()
s = s.replace('PRODUCT_BUNDLE_IDENTIFIER = "org.reactjs.native.example.$(PRODUCT_NAME:rfc1034identifier)";',
              f'PRODUCT_BUNDLE_IDENTIFIER = {bundle};')
project.write_text(s)
(app / 'App.tsx').write_text("""import Harkstar from '@harkstar/react-native';
import { useEffect } from 'react';
import { Text, View } from 'react-native';

export default function App() {
  useEffect(() => {
    Harkstar.track('floor_check', { amount: 12, ratio: 0.5, note: null });
  }, []);
  return (
    <View style={{ flex: 1, alignItems: 'center', justifyContent: 'center' }}>
      <Text>Harkstar {Harkstar.version}</Text>
    </View>
  );
}
""")
EOF

step "Pods, and a Release build for the Simulator"
(cd "$app/ios" && USE_FRAMEWORKS=dynamic pod install >"$work/pods.log" 2>&1) || { tail -30 "$work/pods.log"; exit 1; }
# React Native's bundled fmt fails the clang of Xcode 26.4 and later (fmtlib/fmt#4740) in some
# versions; an app on such an Xcode turns its consteval off, and the header sets the switch itself, so
# it is patched there.
if [ "${FMT_WORKAROUND:-}" = 1 ] && [ -f "$app/ios/Pods/fmt/include/fmt/base.h" ]; then
  sed -i '' 's/^#  define FMT_USE_CONSTEVAL 1$/#  define FMT_USE_CONSTEVAL 0/' "$app/ios/Pods/fmt/include/fmt/base.h"
  echo "fmt's consteval turned off, as for Xcode 26.4 and later"
fi
device=${SIMULATOR:-$(xcrun simctl list devices available | grep -m1 -E "iPhone" | grep -oE '[0-9A-F-]{36}')}
if ! xcodebuild -workspace "$app/ios/HkFloor.xcworkspace" -scheme HkFloor -configuration Release \
  -destination "id=$device" -derivedDataPath "$work/build" ONLY_ACTIVE_ARCH=YES build -quiet >"$work/build.log" 2>&1; then
  # What failed, where, and the symbols a link could not find.
  grep -E "error:|\(in target '[^']*' from project" "$work/build.log" | grep -E "error|failed" | sort -u | head -20
  grep -A 25 "Undefined symbols" "$work/build.log" | head -60
  exit 1
fi
echo "built"
if [ "${WITHOUT_HARKSTAR:-}" = 1 ]; then echo "without Harkstar: built, nothing more to check"; exit 0; fi

step "Launched on the Simulator, against the fake server"
node conformance/server/server.mjs --port $port --host 127.0.0.1 >/dev/null 2>&1 &
server=$!
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null
xcrun simctl install "$device" "$(ls -d "$work"/build/Build/Products/Release-iphonesimulator/HkFloor.app)"
sleep 1
curl -s -X POST "localhost:$port/_control/reset" >/dev/null
xcrun simctl launch "$device" "$bundle" >/dev/null
sleep 25
curl -s "localhost:$port/_control/requests" | node -e '
  const events = JSON.parse(require("fs").readFileSync(0, "utf8")).flatMap(r => r.events)
  const libraries = [...new Set(events.map(e => e.context?.library?.name))]
  const track = events.find(e => e.event === "floor_check")
  console.log(`${events.length} events, library ${libraries.join(", ")}, properties ${JSON.stringify(track?.properties)}`)
  let bad = false
  if (!events.some(e => e.type === "identify")) { console.error("no identify at launch"); bad = true }
  if (libraries.length !== 1 || libraries[0] !== "harkstar-react-native") { console.error("every event should say harkstar-react-native"); bad = true }
  if (!track) { console.error("the app'"'"'s event never arrived"); bad = true }
  else {
    // In any order: the native side does not keep the order JavaScript wrote them in.
    try { require("assert").deepStrictEqual(track.properties, { amount: 12, ratio: 0.5, note: null }) }
    catch { console.error("properties should arrive as written: an integer, a decimal, a null"); bad = true }
  }
  process.exit(bad ? 1 : 0)
'
violations=$(curl -s "localhost:$port/_control/violations")
[ "$violations" = "[]" ] || { echo "contract violations: $violations"; exit 1; }
echo "no contract violations"
