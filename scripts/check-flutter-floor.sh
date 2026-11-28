#!/bin/bash
# The oldest supported Flutter: a bare app made from that Flutter's own template, with FlutterFire 16
# and harkstar_flutter from this repository, set up by hand as the guide says, built for Android and
# — through CocoaPods, that Flutter's default — for iOS, launched on a Simulator and asked what it
# sent.
#
#   scripts/check-flutter-floor.sh            with the `flutter` on PATH: CI installs the floor's
#                                             (.github/workflows/flutter.yml)
#   FIREBASE_MESSAGING=16.0.0 FIREBASE_CORE=4.0.0 scripts/check-flutter-floor.sh
#
# KEEP_TEMPLATE_KOTLIN=1 leaves the template's Kotlin as it is, rather than raising it to 2 as the
# guide says — to see whether the guide needs to say so.
#
# No Firebase files: Firebase is not set up, so the library warns that no push can reach the app, and
# events still flow — which is what this proves. Notifications are proved by scripts/check-flutter.sh,
# on the newest versions.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd)
messaging=${FIREBASE_MESSAGING:-16.0.0}
core=${FIREBASE_CORE:-4.0.0}
port=4747
work=$(mktemp -d)
app="$work/hk_floor"
bundle=com.harkstar.floorflutter

step() { printf '\n── %s\n' "$1"; }

cleanup() {
  if [ -n "${server:-}" ]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

# Read whole, then cut: `| head -1` closes the pipe early, and xcodebuild dies of it (Broken pipe).
flutter_version=$(flutter --version 2>/dev/null); xcode_version=$(xcodebuild -version 2>/dev/null)
step "${flutter_version%%$'\n'*}; ${xcode_version%%$'\n'*}; FlutterFire $messaging (core $core)"

step "The package, with the iOS sources it publishes, and the Android library it depends on"
scripts/sync-flutter.sh
(cd kotlin && ./gradlew :harkstar:publishToMavenLocal -q)

step "A bare app from Flutter's template"
(cd "$work" && flutter create --org com.harkstar --project-name hk_floor --platforms android,ios hk_floor >/dev/null)
python3 - "$app" "$root/flutter" "$messaging" "$core" "$port" "$bundle" "${KEEP_TEMPLATE_KOTLIN:-}" <<'EOF'
import pathlib, plistlib, re, sys
app, package, messaging, core, port, bundle, keep_kotlin = sys.argv[1:8]
app = pathlib.Path(app)

pubspec = app / 'pubspec.yaml'
s = pubspec.read_text()
s = s.replace('dependencies:\n  flutter:\n    sdk: flutter\n',
              f'dependencies:\n  flutter:\n    sdk: flutter\n  firebase_core: {core}\n  firebase_messaging: {messaging}\n'
              f'  harkstar_flutter:\n    path: {package}\n', 1)
pubspec.write_text(s)

(app / 'lib/main.dart').write_text("""import 'package:flutter/material.dart';
import 'package:harkstar_flutter/harkstar_flutter.dart';

void main() {
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Harkstar floor')))));
  Harkstar.track('floor_check', {'amount': 12, 'ratio': 0.5, 'note': null});
  Harkstar.flush();
}
""")
for test in (app / 'test').glob('*.dart'):
    test.unlink()

# Android, as the guide says: the key in the manifest, Android 7 (API 24), Kotlin 2.
android = app / 'android'
manifest = android / 'app/src/main/AndroidManifest.xml'
m = manifest.read_text()
m = m.replace('</application>', '    <meta-data android:name="com.harkstar.sdk.API_KEY" android:value="pk_live_floor" />\n    </application>', 1)
manifest.write_text(m)
for name in ('app/build.gradle', 'app/build.gradle.kts'):
    f = android / name
    if f.exists():
        t = f.read_text()
        t = re.sub(r'minSdk(Version)?\s*=?\s*flutter\.minSdkVersion', r'minSdk = 24', t)
        f.write_text(t)
        print(f'{name}: minSdk 24')
for name in ('settings.gradle', 'settings.gradle.kts', 'build.gradle'):
    f = android / name
    if not f.exists():
        continue
    t = f.read_text()
    found = re.search(r'org\.jetbrains\.kotlin\.android"?\)?\s*version\s*"([0-9.]+)"', t) or re.search(r"ext\.kotlin_version\s*=\s*'([0-9.]+)'", t)
    if found:
        print(f'{name}: the template has Kotlin {found.group(1)}')
        if not keep_kotlin and int(found.group(1).split('.')[0]) < 2:
            t = t.replace(found.group(1), '2.1.21')
            print(f'{name}: raised to 2.1.21, as the guide says')
    f.write_text(t)
# The Android library, until its first release.
build = android / ('build.gradle' if (android / 'build.gradle').exists() else 'build.gradle.kts')
b = build.read_text()
if 'mavenLocal()' not in b:
    b = b.replace('allprojects {\n    repositories {\n', 'allprojects {\n    repositories {\n        mavenLocal()\n', 1)
    build.write_text(b)

# iOS, as the guide says: the settings in Info.plist. The app sends to the fake server here.
info = app / 'ios/Runner/Info.plist'
d = plistlib.load(open(info, 'rb'))
d['Harkstar'] = {'APIKey': 'pk_live_floor', 'Endpoint': f'http://localhost:{port}', 'Debug': True, 'FlushInterval': 2}
d['NSAppTransportSecurity'] = {'NSAllowsLocalNetworking': True}
plistlib.dump(d, open(info, 'wb'))
project = app / 'ios/Runner.xcodeproj/project.pbxproj'
p = project.read_text()
p = re.sub(r'PRODUCT_BUNDLE_IDENTIFIER = com\.harkstar\.hkFloor;', f'PRODUCT_BUNDLE_IDENTIFIER = {bundle};', p)
p = re.sub(r'IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+;', 'IPHONEOS_DEPLOYMENT_TARGET = 15.0;', p)
project.write_text(p)
EOF
(cd "$app" && flutter pub get >/dev/null)

step "Android: a build with the template's Gradle"
grep -hE "com.android.application\"? version|distributionUrl" "$app"/android/settings.gradle* "$app"/android/gradle/wrapper/gradle-wrapper.properties 2>/dev/null | sed 's/^ *//' || true
if ! (cd "$app" && flutter build apk --debug >"$work/android.log" 2>&1); then
  grep -E "^e:|error:|What went wrong|Incompatible|incompatible|metadata" -A3 "$work/android.log" | head -30
  exit 1
fi
echo "built"

step "iOS: CocoaPods, and a build for the Simulator"
(cd "$app/ios" && flutter precache --ios >/dev/null 2>&1 || true)
(cd "$app" && flutter build ios --simulator --debug --config-only >"$work/ios-config.log" 2>&1) || { tail -30 "$work/ios-config.log"; exit 1; }
# As the guide says: with Xcode 27, Firebase's own pods need iOS 15 or later set.
podfile="$app/ios/Podfile"
sed -i '' "s/^# platform :ios.*/platform :ios, '15.0'/" "$podfile"
python3 - "$podfile" <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
s = s.replace("    flutter_additional_ios_build_settings(target)\n",
              "    flutter_additional_ios_build_settings(target)\n"
              "    target.build_configurations.each { |c| c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0' }\n", 1)
open(p, 'w').write(s)
EOF
(cd "$app/ios" && pod install >"$work/pods.log" 2>&1) || { tail -30 "$work/pods.log"; exit 1; }
grep -E "^  - (harkstar_flutter|FirebaseMessaging|firebase_messaging) " "$app/ios/Podfile.lock" || true
# An iPhone of the newest iOS runtime: the first one listed can be of an old runtime that a CI machine
# never finishes booting (seen 2026-11-28, the run hung until cancelled).
device=${SIMULATOR:-$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
ios = sorted((k for k in devices if "iOS" in k), key=lambda k: [int(n) for n in re.findall(r"\d+", k.split("iOS")[-1])])
for runtime in reversed(ios):
    phones = [d for d in devices[runtime] if d["name"].startswith("iPhone")]
    if phones:
        print(phones[0]["udid"]); break
')}
echo "Simulator: $(xcrun simctl list devices | grep "$device" | sed 's/^ *//')"
if ! xcodebuild -workspace "$app/ios/Runner.xcworkspace" -scheme Runner -configuration Debug \
  -destination "id=$device" -derivedDataPath "$work/build" ONLY_ACTIVE_ARCH=YES build -quiet >"$work/ios.log" 2>&1; then
  grep -E "error:" "$work/ios.log" | sort -u | head -20
  exit 1
fi
echo "built"

step "Launched on the Simulator, against the fake server"
node conformance/server/server.mjs --port $port --host 127.0.0.1 >/dev/null 2>&1 &
server=$!
# Bounded: a Simulator that never boots fails here, saying so, rather than hanging the run.
within() {
  local seconds=$1; shift
  "$@" & local pid=$!
  ( sleep "$seconds"; kill "$pid" 2>/dev/null ) & local timer=$!
  if wait "$pid"; then kill "$timer" 2>/dev/null; return 0; fi
  kill "$timer" 2>/dev/null; return 1
}
xcrun simctl boot "$device" 2>/dev/null || true
within 300 xcrun simctl bootstatus "$device" -b >/dev/null || { echo "the Simulator did not boot in 5 minutes"; exit 1; }
within 180 xcrun simctl install "$device" "$(ls -d "$work"/build/Build/Products/Debug-iphonesimulator/Runner.app)" \
  || { echo "the app could not be installed in 3 minutes"; exit 1; }
sleep 1
curl -s -X POST "localhost:$port/_control/reset" >/dev/null
within 120 xcrun simctl launch "$device" "$bundle" >/dev/null || { echo "the app did not launch in 2 minutes"; exit 1; }
sleep 25
curl -s "localhost:$port/_control/requests" | node -e '
  const events = JSON.parse(require("fs").readFileSync(0, "utf8")).flatMap(r => r.events)
  const libraries = [...new Set(events.map(e => e.context?.library?.name))]
  const track = events.find(e => e.event === "floor_check")
  console.log(`${events.length} events, library ${libraries.join(", ")}, properties ${JSON.stringify(track?.properties)}`)
  let bad = false
  if (!events.some(e => e.type === "identify")) { console.error("no identify at launch"); bad = true }
  if (libraries.length !== 1 || libraries[0] !== "harkstar-flutter") { console.error("every event should say harkstar-flutter"); bad = true }
  if (!track) { console.error("the app'"'"'s event never arrived"); bad = true }
  else {
    try { require("assert").deepStrictEqual(track.properties, { amount: 12, ratio: 0.5, note: null }) }
    catch { console.error("properties should arrive as written: an integer, a decimal, a null"); bad = true }
  }
  process.exit(bad ? 1 : 0)
'
violations=$(curl -s "localhost:$port/_control/violations")
[ "$violations" = "[]" ] || { echo "contract violations: $violations"; exit 1; }
echo "no contract violations"
