#!/bin/sh
# Every check the iOS library has, on this Mac — what CI will run once the repository is public.
#
#   scripts/check-ios.sh           all of it: the core, the builds, and the sample on the Simulator
#   scripts/check-ios.sh --quick   the core and the builds only, no Simulator
#
# Needs Xcode and Node 20+. The Simulator part boots an iPhone simulator, runs the sample's UI tests
# against the conformance fake server, and sends it Firebase-shaped notifications with
# `xcrun simctl push` while they run — a UI test cannot send one itself.
set -eu
cd "$(dirname "$0")/.."
root=$(pwd)
derived=${DERIVED_DATA:-/tmp/harkstar-check-ios}
port=4747

step() { printf '\n── %s\n' "$1"; }

step "The core: conformance scenarios and unit tests (swift test)"
swift test 2>&1 | grep -E "scenarios passed|FAIL|error:|Executed [0-9]+ tests" | sort -u

step "The library and its notification service extension, for the iOS Simulator"
for scheme in Harkstar HarkstarNotificationService; do
  xcodebuild -scheme "$scheme" -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived/package" build -quiet
  echo "built $scheme"
done

[ "${1:-}" = "--quick" ] && exit 0

step "The sample on the Simulator: notifications shown, tapped and opened"
device=${SIMULATOR:-$(xcrun simctl list devices available | grep -m1 -E "iPhone 1[5-9]" | grep -oE '[0-9A-F-]{36}')}
xcrun simctl boot "$device" 2>/dev/null || true
xcrun simctl bootstatus "$device" -b >/dev/null

node conformance/server/server.mjs --port $port --host 127.0.0.1 >/dev/null 2>&1 &
server=$!
work=$(mktemp -d)
cleanup() {
  touch "$work/stop"
  kill "$server" 2>/dev/null || true
  wait "$server" 2>/dev/null || true
  # The push loop sleeps four seconds at a time: let it see the stop before its folder goes.
  sleep 5
  rm -rf "$work"
}
trap cleanup EXIT
sleep 1
curl -s -X POST "localhost:$port/_control/reset" >/dev/null

# A notification every four seconds, each with an id never used before: the library remembers
# recent opens across launches, and would rightly ignore a repeat.
(
  n=0
  while [ ! -f "$work/stop" ]; do
    n=$((n + 1))
    printf '{"Simulator Target Bundle":"com.harkstar.sample","aps":{"alert":{"title":"Harkstar test","body":"Push %s"},"sound":"default","mutable-content":1},"gcm.message_id":"%s%s","campaign_id":"cmp_sample","deeplink":"harkstarsample://promo?campaign_id=cmp_sample"}' \
      "$n" "$(date +%s)" "$n" > "$work/push.apns"
    xcrun simctl push "$device" com.harkstar.sample "$work/push.apns" >/dev/null 2>&1 || true
    sleep 4
  done
) &

xcodebuild -project samples/ios/HarkstarSample.xcodeproj -scheme HarkstarSample -destination "id=$device" \
  -derivedDataPath "$derived/sample" test 2>&1 | grep -E "Test Case .*(passed|failed)|error:|\*\* TEST"

step "What the fake server heard"
curl -s "localhost:$port/_control/requests" | node -e '
  const requests = JSON.parse(require("fs").readFileSync(0, "utf8"))
  const opens = requests.flatMap(r => r.events).filter(e => e.event === "$notification_opened")
  console.log(`${requests.length} requests, ${opens.length} opens`)
  if (opens.length < 4 || opens.some(e => e.context.campaign_id !== "cmp_sample")) { console.error("expected an open per tap, each with its campaign"); process.exit(1) }'
violations=$(curl -s "localhost:$port/_control/violations")
[ "$violations" = "[]" ] || { echo "contract violations: $violations"; exit 1; }
echo "no contract violations"
