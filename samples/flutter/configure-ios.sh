#!/usr/bin/env bash
# Writes ios/Flutter/Harkstar.local.xcconfig from harkstar.local.json (both ignored by git): the bundle
# id always — Firebase's GoogleService-Info.plist is for one bundle id — and the Apple team, API key and
# endpoint unless HARKSTAR_FAKE_SERVER=1, which keeps to the fake server. Without the JSON file,
# removes it: the fake server and com.harkstar.sample.
set -euo pipefail
cd "$(dirname "$0")"
out=ios/Flutter/Harkstar.local.xcconfig
if [ ! -f harkstar.local.json ]; then rm -f "$out"; exit 0; fi
python3 - "$out" <<'PY'
import json, os, sys
local = json.load(open("harkstar.local.json"))
fake = os.environ.get("HARKSTAR_FAKE_SERVER") == "1" or not local.get("endpoint")
lines = ["// Written by configure-ios.sh from harkstar.local.json; not committed."]
if local.get("bundleId"): lines.append(f"HARKSTAR_BUNDLE_ID = {local['bundleId']}")
# The team signs for real pushes; the fake server's Simulator pushes (xcrun simctl push) need none, and
# with one Xcode would want a provisioning profile even for the Simulator.
if local.get("appleTeamId") and not fake: lines.append(f"HARKSTAR_TEAM = {local['appleTeamId']}")
if not fake:
    lines.append(f"HARKSTAR_API_KEY = {local['apiKey']}")
    lines.append("HARKSTAR_ENDPOINT = " + local["endpoint"].replace("//", "/$()/", 1))
open(sys.argv[1], "w").write("\n".join(lines) + "\n")
PY
