#!/bin/bash
# Whether a rebuild keeps MEMO's Accessibility grant. tccd keeps the requirement of the build that was granted and
# checks each later build against it ("Failed to match existing code requirement" in its log when that fails). This
# signs two copies of build/MEMO.app that differ the way two builds do, the way bundle.sh signs, and checks the
# second against the first's requirement. Needs no screen and no grant.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
for build in 1 2; do
  cp -R "$root/build/MEMO.app" "$work/$build.app"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$work/$build.app/Contents/Info.plist"
  "$root/scripts/sign-memo.sh" "$work/$build.app" > /dev/null 2> "$work/$build.err" || { cat "$work/$build.err"; exit 1; }
done
cat "$work/1.err" >&2
requirement="$(codesign -d -r- "$work/1.app" 2>&1 | sed -n 's/^#* *designated => //p')"
first="$(codesign -dvvv "$work/1.app" 2>&1 | sed -n 's/^CDHash=//p')"
second="$(codesign -dvvv "$work/2.app" 2>&1 | sed -n 's/^CDHash=//p')"
echo "build 1: cdhash $first"
echo "build 2: cdhash $second"
echo "requirement macOS would keep from build 1: $requirement"
if codesign --verify -R="$requirement" "$work/2.app" 2> /dev/null; then
  echo "PASS: build 2 meets it, so a grant given to build 1 holds for build 2"
else
  echo "FAIL: build 2 does not meet it, so a rebuild loses the Accessibility grant"
  exit 1
fi
