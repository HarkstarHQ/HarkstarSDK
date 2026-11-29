#!/bin/bash
# Every check the React Native library has, on this Mac.
#
#   scripts/check-react-native.sh                 all of it: JavaScript tests, then the sample on the
#                                                 iOS Simulator and an Android emulator
#   scripts/check-react-native.sh --quick         the JavaScript tests only
#   scripts/check-react-native.sh --ios|--android one platform
#
# The sample runs against the conformance fake server, built in Release so its JavaScript is inside
# the app. It needs React Native Firebase's two files in samples/react-native (ignored by git), for
# the bundle id in harkstar.local.json there (com.harkstar.sample without one): React Native Firebase
# will not start without them. On iOS the UI tests (samples/react-native/e2e) tap banners while this
# script sends Firebase-shaped notifications with `xcrun simctl push`. On Android, where nothing but
# Firebase can deliver a message, the sample hands the library a message as React Native Firebase
# would while the app is open, and this script taps it in the shade (adb, uiautomator). Then the fake
# server is asked what it heard.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd)
sample="$root/samples/react-native"
derived=${DERIVED_DATA:-/tmp/harkstar-check-react-native}
port=4747
only=${1:-}

step() { printf '\n── %s\n' "$1"; }

step "The JavaScript layer (node --test)"
(cd react-native && node --test test/*.test.ts 2>&1 | grep -E "^ℹ (tests|pass|fail)|✖" )

[ "$only" = "--quick" ] && exit 0

for file in GoogleService-Info.plist google-services.json; do
  [ -f "$sample/$file" ] || { echo "samples/react-native/$file is missing: React Native Firebase needs it (see the sample's README)"; exit 1; }
done
bundle=$(node -e 'try { console.log(require(process.argv[1]).bundleId || "com.harkstar.sample") } catch { console.log("com.harkstar.sample") }' "$sample/harkstar.local.json")

step "The native libraries, for the sample"
scripts/sync-react-native.sh
(cd kotlin && ./gradlew :harkstar:publishToMavenLocal -q)
(cd "$sample" && npm install --silent)

step "TypeScript: the package's sources, through the sample (tsc)"
(cd "$sample" && npx tsc --noEmit -p . && echo "no type errors")

node conformance/server/server.mjs --port $port --host 0.0.0.0 >/dev/null 2>&1 &
server=$!
work=$(mktemp -d)
cleanup() {
  touch "$work/stop"
  kill "$server" 2>/dev/null || true
  wait "$server" 2>/dev/null || true
  sleep 5
  rm -rf "$work"
}
trap cleanup EXIT
sleep 1

# What the fake server heard since the last reset: every event from this library, an identify at
# each launch, the push token from React Native Firebase, and exactly `$1` opens.
heard() {
  curl -s "localhost:$port/_control/requests" | node -e '
    const expected = Number(process.argv[1])
    const requests = JSON.parse(require("fs").readFileSync(0, "utf8"))
    const events = requests.flatMap(r => r.events)
    const opens = events.filter(e => e.event === "$notification_opened")
    const starts = events.filter(e => e.type === "identify")
    const tokens = events.filter(e => e.context?.push_token)
    const libraries = [...new Set(events.map(e => e.context?.library?.name))]
    console.log(`${requests.length} requests, ${starts.length} identifies, ${opens.length} opens, library ${libraries.join(", ")}`)
    let bad = false
    if (libraries.length !== 1 || libraries[0] !== "harkstar-react-native") { console.error("every event should say harkstar-react-native"); bad = true }
    if (starts.length < 2) { console.error("expected an identify at each launch"); bad = true }
    if (tokens.length === 0) { console.error("no push token reached the server"); bad = true }
    if (opens.length !== expected) { console.error(`expected ${expected} opens, one per tap`); bad = true }
    if (opens.some(o => o.context?.campaign_id !== "cmp_sample")) { console.error("an open without its campaign"); bad = true }
    process.exit(bad ? 1 : 0)
  ' "$1"
  local violations
  violations=$(curl -s "localhost:$port/_control/violations")
  if [ "$violations" != "[]" ]; then echo "contract violations: $violations"; exit 1; fi
  echo "no contract violations"
}

if [ "$only" != "--android" ]; then
  step "iOS: the sample on the Simulator — shown, tapped, routed"
  device=${SIMULATOR:-$(xcrun simctl list devices available | grep -m1 -E "iPhone 1[5-9]" | grep -oE '[0-9A-F-]{36}')}
  # Started afresh: a Simulator left booted across a network change stops reaching APNs, and then no
  # push token comes — seen more than once.
  xcrun simctl shutdown "$device" 2>/dev/null || true
  xcrun simctl boot "$device"
  xcrun simctl bootstatus "$device" -b >/dev/null
  (cd "$sample" && HARKSTAR_FAKE_SERVER=1 npx expo prebuild --platform ios --clean >/dev/null)
  if ! xcodebuild -workspace "$sample/ios/HarkstarRN.xcworkspace" -scheme HarkstarRN -configuration Release \
    -destination "id=$device" -derivedDataPath "$derived/ios" build -quiet > "$work/build.log" 2>&1; then
    grep -E "error:" "$work/build.log" | sort -u
    exit 1
  fi
  app=$(ls -d "$derived"/ios/Build/Products/Release-iphonesimulator/HarkstarRN.app)
  xcrun simctl uninstall "$device" "$bundle" 2>/dev/null || true
  xcrun simctl install "$device" "$app"
  curl -s -X POST "localhost:$port/_control/reset" >/dev/null

  rm -f "$work/stop"
  (
    n=0
    while [ ! -f "$work/stop" ]; do
      n=$((n + 1))
      printf '{"Simulator Target Bundle":"%s","aps":{"alert":{"title":"Harkstar test","body":"Push %s"},"sound":"default","mutable-content":1},"gcm.message_id":"%s%s","harkstar":"1","campaign_id":"cmp_sample","deeplink":"harkstarrn://promo?campaign_id=cmp_sample"}' \
        "$bundle" "$n" "$(date +%s)" "$n" > "$work/push.apns"
      xcrun simctl push "$device" "$bundle" "$work/push.apns" >/dev/null 2>&1 || true
      sleep 4
    done
  ) &
  TEST_RUNNER_HARKSTAR_APP="$bundle" xcodebuild test -project "$sample/e2e/HarkstarRNUITests.xcodeproj" \
    -scheme HarkstarRNUITests -destination "id=$device" -derivedDataPath "$derived/e2e" 2>&1 \
    | grep -E "Test Case .*(passed|failed)|error:|\*\* TEST"
  touch "$work/stop"
  sleep 5
  # Three taps: from the foreground, from the background, and one that launched the app.
  heard 3
  # A React Native build is gigabytes, and the next run regenerates the project anyway.
  rm -rf "$derived/ios" "$derived/e2e"
fi

if [ "$only" != "--ios" ]; then
  step "Android: the sample on an emulator — taps counted, routed"
  adb="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
  if ! "$adb" get-state >/dev/null 2>&1; then
    avd=${AVD:-$("${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/emulator" -list-avds | head -1)}
    "${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/emulator" -avd "$avd" -no-window -no-audio -no-boot-anim >/dev/null 2>&1 &
  fi
  "$adb" wait-for-device
  until [ "$("$adb" shell getprop sys.boot_completed | tr -d '\r')" = 1 ]; do sleep 2; done
  # Firebase needs the internet for a token; an emulator left running across a network change loses
  # it until a cold boot (emulator -avd … -no-snapshot-load).
  if ! "$adb" shell ping -c1 -W5 firebaseinstallations.googleapis.com >/dev/null 2>&1; then
    echo "the emulator cannot reach Firebase: cold-boot it (emulator -avd <name> -no-snapshot-load)"
    exit 1
  fi
  (cd "$sample" && HARKSTAR_FAKE_SERVER=1 npx expo prebuild --platform android --clean >/dev/null)
  (cd "$sample/android" && ./gradlew :app:assembleRelease -q)
  "$adb" uninstall "$bundle" >/dev/null 2>&1 || true
  "$adb" install -r "$sample/android/app/build/outputs/apk/release/app-release.apk" >/dev/null
  "$adb" shell pm grant "$bundle" android.permission.POST_NOTIFICATIONS
  # uiautomator reads the screen only once it is still: with animations or the shade's blur on, it
  # often never is.
  for scale in window_animation_scale transition_animation_scale animator_duration_scale; do
    "$adb" shell settings put global "$scale" 0
  done
  "$adb" shell settings put global disable_window_blurs 1
  curl -s -X POST "localhost:$port/_control/reset" >/dev/null

  # The screen, as Android's accessibility tree: a React Native testID is a view's resource-id. Read
  # whole into a variable before it is searched: `grep -q` or `-m1` stopping early would kill the dump
  # with SIGPIPE, which pipefail counts as a failure even when the text was found.
  screen() { "$adb" exec-out uiautomator dump --compressed /dev/tty 2>/dev/null | tr '>' '\n' || true; }
  wait_for() {
    local deadline=$((SECONDS + ${2:-60})) now
    while [ $SECONDS -lt $deadline ]; do
      now=$(screen)
      [[ "$now" == *"$1"* ]] && return 0
      sleep 1
    done
    echo "never saw $1 on screen"
    exit 1
  }
  tap_on() {
    local bounds
    local now
    now=$(screen)
    bounds=$(printf '%s\n' "$now" | grep -F "$1" | head -1 | grep -oE 'bounds="[^"]*"' | grep -oE '[0-9]+' | tr '\n' ' ' || true)
    [ -n "$bounds" ] || { echo "nothing to tap: $1"; exit 1; }
    set -- $bounds
    "$adb" shell input tap $((($1 + $3) / 2)) $((($2 + $4) / 2))
  }
  # Taps the notification whose text is $1, in the shade — opened afresh on each try, since
  # uiautomator often cannot read a shade that has been open a while ("could not get idle state").
  tap_notification() {
    local try now
    for try in 1 2 3 4 5 6 7 8; do
      "$adb" shell cmd statusbar collapse
      sleep 1
      "$adb" shell cmd statusbar expand-notifications
      sleep 2
      now=$(screen)
      if [[ "$now" == *"text=\"$1\""* ]]; then
        # Tapped where this very reading saw it: reading the shade again can fail ("could not get
        # idle state"), and did, a run in two (2026-11-28).
        local bounds
        bounds=$(printf '%s\n' "$now" | grep -F "text=\"$1\"" | head -1 | grep -oE 'bounds="[^"]*"' | head -1 | grep -oE '[0-9]+' | tr '\n' ' ' || true)
        [ -n "$bounds" ] || continue
        set -- $bounds
        "$adb" shell input tap $((($1 + $3) / 2)) $((($2 + $4) / 2))
        return 0
      fi
    done
    echo "never saw the notification \"$1\" in the shade"
    exit 1
  }
  routed_tap() { wait_for "routed harkstarrn://promo?campaign_id=cmp_sample&amp;tap=$1"; }
  posted() {
    local all
    all=$("$adb" shell dumpsys notification --noredact)
    [[ "$all" == *"android.text=String ($1)"* ]]
  }

  # A notification arriving while the app is open — as React Native Firebase hands one over, in the
  # sample's "Show a test notification" — is shown by the library; its tap goes to the router.
  "$adb" shell cmd statusbar collapse
  "$adb" shell am force-stop "$bundle"
  # `--pct-syskeys 0`: images without physical keys (Android 15 and 16's) otherwise abort monkey
  # before it launches anything ("SYS_KEYS has no physical keys"), exit 251.
  "$adb" shell monkey --pct-syskeys 0 -p "$bundle" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1
  wait_for 'resource-id="showTest"'
  tap_on 'resource-id="showTest"'
  tap_notification "Test 1"
  wait_for "routed harkstarrn://promo?campaign_id=cmp_sample&amp;tap=test1"
  echo "shown while open, tapped: routed"

  # A tap that starts the app from cold: the library starts before JavaScript, and holds the link.
  tap_on 'resource-id="showTest"'
  sleep 2
  "$adb" shell input keyevent KEYCODE_HOME
  sleep 2
  "$adb" shell am kill "$bundle"
  sleep 2
  if "$adb" shell pidof "$bundle" >/dev/null; then echo "the app is still running"; exit 1; fi
  tap_notification "Test 2"
  wait_for "routed harkstarrn://promo?campaign_id=cmp_sample&amp;tap=test2"
  echo "a tap that started the app: routed"

  # Taps that bring the app back, on a notification the app itself posted as Firebase does — the
  # sample's FirebaseShapedNotification, which the check pokes — so sent as the app: counted once and
  # routed, on every Android. (A notification the library shows counts its own tap before the app is
  # brought back, so it proves nothing here; Firebase's real ones are proved by real pushes.)
  direct() {
    "$adb" shell am broadcast -n "$bundle/$bundle.FirebaseShapedNotification" --es tap "$1" --es link "harkstarrn://promo" >/dev/null
    sleep 2
  }
  # The app still running.
  direct warm
  "$adb" shell input keyevent KEYCODE_HOME
  sleep 2
  tap_notification "Direct warm"
  routed_tap warm
  echo "a tap that brought the running app back: routed"
  # Killed by Android, its screen kept in recents.
  direct relaunch
  "$adb" shell input keyevent KEYCODE_HOME
  sleep 2
  "$adb" shell am kill "$bundle"
  sleep 2
  if "$adb" shell pidof "$bundle" >/dev/null; then echo "the app is still running"; exit 1; fi
  tap_notification "Direct relaunch"
  routed_tap relaunch
  echo "a tap that brought back an app Android had killed: routed"

  # Another app bringing this one back with a notification's extras — the shell here, as any app
  # could — on Android 15 and later is refused: neither routed nor counted (spec/decisions.md, who
  # sent a tap). Before 15 nothing says who sent it, and it would count: not tried there.
  if [ "$("$adb" shell getprop ro.build.version.sdk | tr -d '\r')" -ge 35 ]; then
    "$adb" shell input keyevent KEYCODE_HOME
    sleep 2
    "$adb" shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -f 0x14000000 \
      -n "$bundle/.MainActivity" --es google.message_id "forged-$(date +%s)" --es harkstar 1 \
      --es campaign_id cmp_sample --es deeplink "'harkstarrn://promo?campaign_id=cmp_sample&tap=forged'" >/dev/null 2>&1
    sleep 6
    # A reading of the app's screen, not a failed read (which is empty) taken for "not routed".
    wait_for 'resource-id="lastLink"' 30
    if [[ "$(screen)" == *"tap=forged"* ]]; then echo "a tap another app sent was routed"; exit 1; fi
    echo "a tap another app sent: refused"
  fi
  opens=4

  # Afresh, so the test notifications are numbered from 1 again.
  sleep 3
  "$adb" shell am force-stop "$bundle"
  "$adb" shell monkey --pct-syskeys 0 -p "$bundle" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1

  # Switched off, one arriving while the app is open is not shown.
  wait_for 'resource-id="showForeground"'
  tap_on 'resource-id="showForeground"'
  tap_on 'resource-id="showTest"'
  sleep 3
  if posted "Test 1"; then echo "a notification showed while switched off"; exit 1; fi
  tap_on 'resource-id="showForeground"'
  tap_on 'resource-id="showTest"'
  sleep 3
  posted "Test 2" || { echo "switched back on, the notification did not show: the quiet proved nothing"; exit 1; }
  echo "switched off: nothing shown"
  sleep 5
  heard "$opens"
fi
