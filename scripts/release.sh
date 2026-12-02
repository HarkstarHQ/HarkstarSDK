#!/bin/bash
# Releases the four libraries at one version (roadmap 17g): Android to Maven Central, React Native to
# npm, Flutter to pub.dev, and iOS — a Swift package — by the repository's tag, which is also what
# Maven Central, npm and pub.dev point back to.
#
#   scripts/release.sh                     a dry run: every check, and every registry's own dry run —
#                                          what would be uploaded, nothing uploaded
#   scripts/release.sh --allow-dirty       the same from a working tree with changes (a dry run only)
#   RELEASE_CONFIRM=0.2.0 scripts/release.sh --tag
#                                          the dry run, then the tag, pushed: the release. Nothing
#                                          published to Maven Central or pub.dev can be taken back, so
#                                          the version must be typed out.
#   scripts/release.sh --verify            CI, on the tag: the dry run again, before any upload
#   scripts/release.sh --publish maven|npm|pub
#                                          CI, on the tag: one registry's upload — skipped when it has
#                                          this version already, so re-running a release finishes one
#                                          that stopped part-way (.github/workflows/release.yml)
#
# npm and pub.dev publish from GitHub Actions with no token, trusting this repository's workflow, and
# only for a package that exists: the tag comes first, then — once Maven Central serves the Android
# library — the two first versions by hand, from the tag, before their jobs are approved (which then
# find the version there, and skip):
#   scripts/sync-react-native.sh && (cd react-native && npm login && npm publish --access public)
#   scripts/sync-flutter.sh && (cd flutter && dart pub login && flutter pub publish)
#
# The tag is public as soon as it is pushed — the Swift package is released by it — so `--tag` runs
# every check CI will run before pushing it; CI's own run guards the registries.
#
# Before a release: `scripts/version.sh set X.Y.Z`, the changelog's entry, a commit, pushed. After it:
# the version the site's guides name, in the server's repository. The whole procedure: RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."

mode=dry
target=
allow_dirty=false
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) mode=tag ;;
    --verify) mode=verify ;;
    --publish) mode=publish; target=${2:-}; shift ;;
    --allow-dirty) allow_dirty=true ;;
    *) echo "unknown option: $1"; exit 2 ;;
  esac
  shift
done
[ "$mode" != dry ] && [ "$allow_dirty" = true ] && { echo "--allow-dirty is for a dry run only"; exit 2; }
[ "$mode" = publish ] && case "$target" in maven|npm|pub) ;; *) echo "--publish maven|npm|pub"; exit 2 ;; esac

step() { printf '\n── %s\n' "$1"; }

step "One version everywhere"
scripts/version.sh | tail -1
version=$(scripts/version.sh | tail -1 | sed 's/^all at //')
tag="v$version"

step "The repository: $tag"
if [ "$allow_dirty" = false ]; then
  [ -z "$(git status --porcelain)" ] || { echo "the working tree has changes: commit them first"; git status --short | head; exit 1; }
fi
case "$mode" in
  verify|publish)
    # On the tag the release pushed, and only one on main: a tag anywhere else publishes nothing. In CI,
    # the very commit the run started on — a tag moved since verifying publishes nothing either.
    git tag --points-at HEAD | grep -Fxq "$tag" || { echo "this runs on the tag $tag"; exit 1; }
    if [ -n "${GITHUB_SHA:-}" ] && [ "$(git rev-parse HEAD)" != "$GITHUB_SHA" ]; then
      echo "HEAD is not the commit this run started on"
      exit 1
    fi
    git fetch -q origin main
    git merge-base --is-ancestor HEAD origin/main || { echo "$tag is not on main"; exit 1; }
    ;;
  *)
    if [ "$allow_dirty" = false ]; then
      [ "$(git rev-parse --abbrev-ref HEAD)" = main ] || { echo "release from main"; exit 1; }
      git fetch -q origin main
      [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || { echo "main is not origin/main: push or pull first"; exit 1; }
    fi
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null || git ls-remote --exit-code --tags origin "$tag" >/dev/null 2>&1; then
      echo "$tag exists already: a version is released once"
      exit 1
    fi
    echo "$tag is free"
    ;;
esac
if [ "$mode" = tag ] && [ "${RELEASE_CONFIRM:-}" != "$version" ]; then
  echo "releasing $version for real needs RELEASE_CONFIRM=$version"
  exit 1
fi

# A pre-release (1.0.0-rc.1) is never npm's `latest`.
npm_tag=latest
[[ "$version" == *-* ]] && npm_tag=next

if [ "$mode" = publish ]; then
  case "$target" in
    maven)
      step "Android → Maven Central (com.harkstar:harkstar:$version)"
      # Asked of the Central Portal, which knows at once: the public repository lags it by tens of
      # minutes, and a re-run that asked there would upload again, and be refused, for good.
      portal=$(printf '%s:%s' "${ORG_GRADLE_PROJECT_mavenCentralUsername:?}" "${ORG_GRADLE_PROJECT_mavenCentralPassword:?}" | base64 | tr -d '\n')
      published=$(curl -sf -H "Authorization: Bearer $portal" \
        "https://central.sonatype.com/api/v1/publisher/published?namespace=com.harkstar&name=harkstar&version=$version" || echo '{}')
      if [[ "$published" == *'"published":true'* ]]; then
        echo "on Maven Central already: not uploaded again"
      else
        (cd kotlin && ./gradlew :harkstar:publishAndReleaseToMavenCentral -Pharkstar.release --no-configuration-cache)
      fi
      # The bridges depend on it at this version: npm and pub.dev wait until apps can download it.
      pom="https://repo1.maven.org/maven2/com/harkstar/harkstar/$version/harkstar-$version.pom"
      for minute in $(seq 1 90); do
        curl -sfI "$pom" >/dev/null && { echo "downloadable from Maven Central"; break; }
        [ "$minute" = 90 ] && { echo "not downloadable after 90 minutes: npm and pub.dev wait"; exit 1; }
        sleep 60
      done
      ;;
    npm)
      step "React Native → npm (@harkstar/react-native@$version, $npm_tag)"
      if [ "$(npm view "@harkstar/react-native@$version" version 2>/dev/null)" = "$version" ]; then
        echo "on npm already: skipped"
      else
        scripts/sync-react-native.sh
        (cd react-native && npm publish --access public --tag "$npm_tag")
      fi
      ;;
    pub)
      step "Flutter → pub.dev (harkstar_flutter $version)"
      if curl -sf "https://pub.dev/api/packages/harkstar_flutter/versions/$version" >/dev/null; then
        echo "on pub.dev already: skipped"
      else
        scripts/sync-flutter.sh
        (cd flutter && flutter pub get >/dev/null && flutter pub publish --force)
      fi
      ;;
  esac
  exit 0
fi

step "The packages' copied sources"
scripts/sync-react-native.sh
scripts/sync-flutter.sh

step "Tests"
node conformance/runner/run.mjs | tail -1
# Node 22 reports as TAP ("# pass 28") when not in a terminal, as on CI; later Node as "ℹ pass 28".
(cd react-native && npm test 2>&1 | grep -E "^(ℹ|#) (pass|fail)")
(cd flutter && flutter pub get >/dev/null && flutter test 2>&1 | tail -1)

step "Android: what Maven Central would get"
# As the release builds it: without the `jvm` target, so no harkstar-jvm (see build.gradle.kts).
rm -rf ~/.m2/repository/com/harkstar/harkstar-jvm
(cd kotlin && ./gradlew -q :harkstar:publishToMavenLocal -Pharkstar.release)
[ -d ~/.m2/repository/com/harkstar/harkstar-jvm ] && { echo "harkstar-jvm would be published"; exit 1; }
echo "built and checked locally, unsigned: $(ls ~/.m2/repository/com/harkstar/harkstar/"$version"/ | tr '\n' ' ')"

step "React Native: what npm would get ($npm_tag)"
(cd react-native && npm publish --dry-run --tag "$npm_tag" 2>&1 | grep -E "total files|package size|unpacked size|ios/native/Harkstar/Harkstar.swift|name:|version:" | sed 's/^npm notice //')

step "Flutter: what pub.dev would get"
set +e
(cd flutter && flutter pub publish --dry-run >/tmp/harkstar-pub-dry-run.log 2>&1)
status=$?
set -e
grep -q "HarkstarCore" /tmp/harkstar-pub-dry-run.log || { echo "the archive has no iOS sources: run scripts/sync-flutter.sh"; exit 1; }
grep -E "Total compressed archive size|Package has" /tmp/harkstar-pub-dry-run.log
# 65 is pub's warnings: with --allow-dirty, the changes it was allowed; otherwise a failure.
if [ "$status" != 0 ] && { [ "$allow_dirty" = false ] || ! grep -q "modified in git" /tmp/harkstar-pub-dry-run.log; }; then
  tail -20 /tmp/harkstar-pub-dry-run.log
  # What changed, so a tool that rewrote a file says which, and how.
  git status --short
  git diff | head -60
  exit 1
fi

step "iOS: the Swift package, by its tag"
case "$mode" in
  tag)
    # Signed, with the key git signs commits with (user.signingkey): GitHub shows an unsigned tag as
    # Unverified (2026-12-02).
    git tag -s "$tag" -m "Harkstar $version: Android, iOS, React Native and Flutter"
    git push origin "$tag"
    echo "tagged and pushed $tag: the release workflow publishes the rest"
    ;;
  verify) echo "on $tag: ready to publish" ;;
  dry) echo "would tag and push $tag" ;;
esac

step "Then"
echo "approve the release on GitHub, check each registry, then update the version the site's guides name: RELEASING.md, steps 5–7"
[ "$mode" = dry ] && echo "a dry run: nothing was published"
exit 0
