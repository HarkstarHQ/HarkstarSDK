#!/bin/bash
# The libraries' version: one number for all four, released together (roadmap 17g).
#
#   scripts/version.sh               every place it is written, and whether they agree (exit 1 if not)
#   scripts/version.sh set 0.2.0     writes it everywhere but the two changelogs, whose entries are
#                                    written by hand — and which the check then expects at its top
#
# Each place is the one its users see: the Android library's Maven version and its constant, the iOS
# library's constant, the npm package's, the pub.dev package's, and the version Flutter's events
# report (Dart and Swift), and the Flutter package's Android library's Gradle version. React Native's
# native code reads package.json; Flutter's Android code, pubspec.yaml, for the version it reports.
set -euo pipefail
cd "$(dirname "$0")/.."

# file|pattern whose first group is the version|replacement for a new version (sed, @V@ the version)
PLACES=(
  'kotlin/harkstar/build.gradle.kts|^version = "([^"]+)"|version = "@V@"'
  'kotlin/harkstar/src/androidMain/kotlin/com/harkstar/sdk/Harkstar.kt|public const val VERSION: String = "([^"]+)"|public const val VERSION: String = "@V@"'
  'ios/Sources/Harkstar/Harkstar.swift|public static let version = "([^"]+)"|public static let version = "@V@"'
  'react-native/package.json|^  "version": "([^"]+)"|  "version": "@V@"'
  'flutter/pubspec.yaml|^version: (.+)$|version: @V@'
  'flutter/lib/harkstar_flutter.dart|static const String version = '"'"'([^'"'"']+)'"'"'|static const String version = '"'"'@V@'"'"''
  'flutter/ios/harkstar_flutter/Sources/harkstar_flutter/HarkstarFlutterPlugin.swift|^let harkstarFlutterVersion = "([^"]+)"|let harkstarFlutterVersion = "@V@"'
  'flutter/android/build.gradle|^version = '"'"'([^'"'"']+)'"'"'|version = '"'"'@V@'"'"''
  'kotlin/README.md|implementation\("com\.harkstar:harkstar:([^"]+)"\)|implementation("com.harkstar:harkstar:@V@")'
)

read_version() { # file pattern
  python3 - "$1" "$2" <<'PY'
import re, sys
m = re.search(sys.argv[2], open(sys.argv[1]).read(), re.M)
print(m.group(1).strip() if m else "MISSING")
PY
}

if [ "${1:-}" = "set" ]; then
  new=${2:?a version, like 0.2.0}
  [[ "$new" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "not a version: $new"; exit 1; }
  for place in "${PLACES[@]}"; do
    IFS='|' read -r file pattern replacement <<<"$place"
    python3 - "$file" "$pattern" "${replacement//@V@/$new}" <<'PY'
import re, sys
path, pattern, replacement = sys.argv[1:4]
text = open(path).read()
done, n = re.subn(pattern, lambda m: replacement, text, count=1, flags=re.M)
if n != 1: sys.exit(f"{path}: the version is not where it was")
open(path, "w").write(done)
PY
  done
  echo "set to $new everywhere but the two changelogs (CHANGELOG.md, flutter/CHANGELOG.md): add their entries, '## $new', at the top"
fi

versions=()
for place in "${PLACES[@]}"; do
  IFS='|' read -r file pattern _ <<<"$place"
  v=$(read_version "$file" "$pattern")
  printf '%-14s %s\n' "$v" "$file"
  versions+=("$v")
done
for log in CHANGELOG.md flutter/CHANGELOG.md; do
  changelog=$(sed -n 's/^## //p' "$log" | head -1)
  printf '%-14s %s\n' "$changelog" "$log (its latest entry)"
  versions+=("$changelog")
done

unique=$(printf '%s\n' "${versions[@]}" | sort -u)
if [ "$(printf '%s\n' "$unique" | wc -l | tr -d ' ')" != 1 ]; then
  echo "the versions disagree"
  exit 1
fi
echo "all at $unique"
