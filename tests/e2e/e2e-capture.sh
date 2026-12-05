#!/bin/bash
# The capture e2e: a Shift double tap over a page in a throwaway Chrome saves its selection, keeps the clipboard and
# the focus; a Command double tap asks a fake Gemini about it. Needs the screen; run tests/e2e/verify-on-screen.sh first
# or scripts/doctor.sh.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
app="$root/build/MEMO.app/Contents/MacOS/MEMO"
memo_app="$root/build/MEMO.app"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"
sentinel="sentinel-123"
expected="**Bold part.**"

if [[ "${1:-}" == "--build" || ! -x "$app" ]]; then "$root/scripts/bundle.sh"; fi
swiftc -O "$root/tests/e2e/e2e-helper.swift" -o "$root/build/e2e-helper"
swiftc -O "$root/tests/e2e/e2e-panel-helper.swift" -o "$root/build/e2e-panel-helper"

secure_pid="$(ioreg -l -w 0 | grep -o '"kCGSSessionSecureInputPID"=[0-9]*' | head -1 | cut -d= -f2 || true)"
if [[ -n "$secure_pid" ]]; then
  echo "FAIL: secure input is on (held by $(ps -o comm= -p "$secure_pid" | xargs basename), pid $secure_pid), so MEMO refuses to capture. Close that password field, or lock and unlock the screen, then rerun." >&2
  exit 1
fi
work="$(mktemp -d)"
# What the run leaves to look at, pass or fail: the notes file as MEMO left it and MEMO's own log.
evidence="$root/build/evidence/e2e-capture-$(date +%Y%m%d-%H%M%S)-$$"
notes="$work/notes.md"
printf '## Captures\n' > "$notes"
title="memo-e2e-$(basename "$work")"
sed "s|<title>probe</title>|<title>$title</title>|" "$root/tests/probes/fixture.html" > "$work/fixture.html"
front_app="$(lsappinfo info -only bundleID "$(lsappinfo front)" | cut -d'"' -f4)"
cleanup() {
  local code=$?
  memo_stop
  pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
  [[ -n "${gemini:-}" ]] && { kill "$gemini" 2> /dev/null || true; }
  if [[ -n "${settings_saved:-}" ]]; then memo_settings_restore "$work/settings.plist" || code=1; fi
  mkdir -p "$evidence" && cp "$notes" "$work/memo.log" "$work/gemini/requests.jsonl" "$evidence/" 2> /dev/null || true
  echo "evidence: $evidence"
  # The snapshot holds the owner's clipboard: removed once it is back, kept and named when it is not.
  if [[ -f "$work/clipboard.plist" ]]; then
    if "$root/build/e2e-panel-helper" restore-clipboard "$work/clipboard.plist"; then
      rm -f "$work/clipboard.plist"
    else
      echo "The clipboard was not put back; its snapshot is $work/clipboard.plist" >&2
      code=1
    fi
  fi
  [[ -n "$front_app" ]] && open -b "$front_app"
  exit "$code"
}
trap cleanup EXIT
# MEMO keeps the panel's frame in its settings, so they go back exactly as they were after the run.
memo_settings_save "$work/settings.plist" || exit 1
settings_saved=1
# Every item and type on the clipboard is kept, pictures and file URLs too, not only its text.
"$root/build/e2e-panel-helper" snapshot-clipboard "$work/clipboard.plist"
printf '%s' "$sentinel" | pbcopy
# The Command double tap asks a fake Gemini, with a key of the run's own, so the owner's key is never read.
mkdir -p "$work/gemini"
python3 -I "$root/tests/e2e/fake-gemini.py" "$work/gemini" &
gemini=$!
for _ in $(seq 1 50); do
  [[ -s "$work/gemini/port" ]] && break
  sleep 0.1
done
if [[ ! -s "$work/gemini/port" ]]; then
  echo "FAIL: the fake Gemini did not start" >&2
  exit 1
fi
export MEMO_GEMINI_URL="http://127.0.0.1:$(cat "$work/gemini/port")"
export MEMO_GEMINI_KEY=e2e-key
# MEMO starts through LaunchServices, as it does for the owner, and the run stops unless it holds its own grant.
memo_launch "$notes" "$work/memo.log"
memo_require_own_trust
sleep 1

status=0
"$root/build/e2e-helper" "$notes" "$sentinel" "$expected" "file://$work/fixture.html" "$title" "$work/chrome" "$work/gemini" "$memo" || status=$?

echo "--- notes file after capture"
cat "$notes"
exit "$status"
