#!/bin/bash
# Records the real-screen demo to build/demo/demo.mp4 (or the folder given). Takes over the screen.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"

out="${1:-$root/build/demo}"
mkdir -p "$out"
app="$root/build/MEMO.app/Contents/MacOS/MEMO"
memo_app="$root/build/MEMO.app"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"
[[ -x "$app" ]] || "$root/scripts/bundle.sh"
swiftc -O "$root/scripts/demo-driver.swift" -o "$root/build/demo-driver"
swiftc -O "$root/scripts/export-mp4.swift" -o "$root/build/export-mp4"
swiftc -O "$root/tests/e2e/e2e-panel-helper.swift" -o "$root/build/e2e-panel-helper"
helper="$root/build/e2e-panel-helper"
if ioreg -n Root -d1 -a | grep -A1 CGSSessionScreenIsLocked | grep -q true || pgrep -qx MEMO; then
  echo "Unlock the screen and quit MEMO before recording." >&2
  exit 1
fi
secure_pid="$(ioreg -l -w 0 | grep -o '"kCGSSessionSecureInputPID"=[0-9]*' | head -1 | cut -d= -f2 || true)"
if [[ -n "$secure_pid" ]]; then
  echo "FAIL: secure input is on (held by $(ps -o comm= -p "$secure_pid" | xargs basename), pid $secure_pid), so MEMO refuses to capture. Close that password field, or lock and unlock the screen, then rerun." >&2
  exit 1
fi
work="$(mktemp -d)"
cp "$root/tests/fixtures/demo/seed.md" "$work/notes.md"
cp "$root/tests/fixtures/demo/article.html" "$work/article.html"
memo_settings_save "$work/settings.plist" || exit 1
# The input source first: if it cannot be kept the run stops before a copy of the clipboard exists.
"$helper" snapshot-input-source "$work/input-source.txt"
"$helper" snapshot-clipboard "$work/clipboard.plist"
front_app="$(lsappinfo info -only bundleID "$(lsappinfo front)" | cut -d'"' -f4)"

memo=""
open -na "Google Chrome" --args --user-data-dir="$work/chrome" --force-renderer-accessibility --disable-features=Translate --no-first-run --no-default-browser-check \
  --window-position=36,64 --window-size=1010,792 --app="file://$work/article.html" -AppleLanguages "(en)"
rec=""
cleanup() {
  local code=$?
  [[ -n "$rec" ]] && kill -INT "$rec" 2>/dev/null && wait "$rec" 2>/dev/null || true
  memo_stop
  pkill -f -- "--user-data-dir=$work/chrome" 2>/dev/null || true
  # A failed restore is reported, and the rest of the cleanup still runs.
  "$helper" restore-clipboard "$work/clipboard.plist" || { echo "The clipboard was not put back; its snapshot is $work/clipboard.plist" >&2; code=1; }
  "$helper" restore-input-source "$work/input-source.txt" || code=1
  memo_settings_restore "$work/settings.plist" || code=1
  [[ -n "$front_app" ]] && open -b "$front_app" || true
  exit "$code"
}
trap cleanup EXIT
# MEMO starts through LaunchServices, as it does for the owner, and the run stops unless it holds its own grant.
memo_launch "$work/notes.md" "$work/memo.log" -"NSWindow Frame MemoPanel" "1078 160 362 650 0 0 1470 956"
memo_require_own_trust
sleep 3
rm -f "$out/demo.mov" "$out/demo.mp4"
screencapture -x -v -k -R 0,33,1470,840 "$out/demo.mov" &
rec=$!
sleep 1
status=0
DEMO_RECORDER_PID="$rec" "$root/build/demo-driver" "$work/notes.md" "Local-first notes" "$@" || status=$?
sleep 0.5
kill -INT "$rec" 2>/dev/null || true; wait "$rec" 2>/dev/null || true
rec=""
cp "$work/notes.md" "$out/notes-after-demo.md"
"$root/build/export-mp4" "$out/demo.mov" "$out/demo.mp4"
exit "$status"
