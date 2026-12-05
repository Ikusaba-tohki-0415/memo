#!/bin/bash
# Starts build/MEMO.app the way Spotlight or the Dock does, with a throwaway notes file, and reports whether macOS
# trusts this exact build: its signature, Accessibility, Input Monitoring, and whether the key tap started. Then quits it.
# Needs no screen. Exit 0 only when both Shifts and the Shift double tap can work.
#
#   scripts/check-trust.sh [path/to/MEMO.app]
#
# If it fails with accessibility=false although MEMO is switched on in System Settings › Privacy & Security ›
# Accessibility, that switch belongs to an earlier build. Select MEMO there, remove it with the minus button, run
# this again, and switch on the MEMO it adds. With a stable signature (scripts/make-signing-identity.sh) that is
# needed once; with an ad-hoc signature, after every rebuild.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
memo_app="$(cd "$(dirname "${1:-$root/build/MEMO.app}")" && pwd)/$(basename "${1:-$root/build/MEMO.app}")"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"

work="$(mktemp -d)"
trap 'memo_stop; rm -rf "$work"' EXIT

echo "app: $memo_app"
codesign -d -r- "$memo_app" 2>&1 | grep designated | sed 's/^/requirement: /'
memo_launch "$work/notes.md" "$work/memo.log"
if memo_require_own_trust; then
  echo "PASS: this build has its own grant and its key tap is running"
else
  /usr/bin/log show --start "$memo_launched_at" --style compact \
    --predicate 'process == "tccd" AND eventMessage CONTAINS "Failed to match existing code requirement"' 2> /dev/null \
    | grep -A2 'io.github.ikusaba-tohki-0415.memo' | sed 's/^/  tccd: /' | head -6 || true
  exit 1
fi
