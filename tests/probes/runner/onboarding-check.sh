#!/bin/bash
# Runner experiment (g). Starts build/MEMO.app through LaunchServices on a runner where MEMO has NO Accessibility
# grant, then checks that MEMO says so: its log shows accessibility=false and no key tap, and its welcome window says
# both Shifts wait for the grant and does not promise them "even before capture is on". Exit 0 only when all hold.
#
#   tests/probes/runner/onboarding-check.sh OUT_DIR PROBE
set -uo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
out="$1"
probe="$2"
mkdir -p "$out"
memo_app="$root/build/MEMO.app"
# shellcheck source=../../scripts/launch-memo.sh
source "$root/scripts/launch-memo.sh"
work="$(mktemp -d)"
fails=0
result() { if [[ "$1" == 0 ]]; then echo "PASS: $2"; else echo "FAIL: $2"; fails=$((fails + 1)); fi; }

memo_launch "$work/notes.md" "$work/memo.log" || exit 1
parent="$(ps -o ppid= -p "$memo" | tr -d ' ')"
echo "MEMO pid $memo, parent $parent"
sleep 8
/usr/bin/log show --start "$memo_launched_at" --style compact \
  --predicate "processID == $memo AND subsystem == \"io.github.ikusaba-tohki-0415.memo\"" 2> /dev/null | grep -v '^Timestamp' > "$out/g-memo-log.txt"
sed 's/^/  log: /' "$out/g-memo-log.txt"
screencapture -x "$out/g-welcome.png"
"$probe" ocr "$out/g-welcome.png" > "$out/g-ocr.txt" 2>&1
"$probe" axtext "$memo" > "$out/g-ax.txt" 2>&1
"$probe" windows > "$out/g-windows.txt" 2>&1
sed 's/^/  ocr: /' "$out/g-ocr.txt"
sed 's/^/  ax: /' "$out/g-ax.txt"
memo_stop

[[ "$parent" == 1 ]]
result $? "MEMO was started by LaunchServices (parent pid $parent)"
grep -q 'accessibility=false' "$out/g-memo-log.txt"
result $? "MEMO's log shows accessibility=false"
! grep -q 'tap created' "$out/g-memo-log.txt"
result $? "MEMO's log shows no key tap"
grep -q 'capture is off until trusted' "$out/g-memo-log.txt"
result $? "MEMO's log says capture is off until trusted"

# The welcome window's words: through Accessibility when this shell may read them, else what Vision reads on screen.
if grep -q 'Welcome to MEMO' "$out/g-ax.txt"; then
  source_name="accessibility"
  text="$(tr '\n' ' ' < "$out/g-ax.txt")"
else
  source_name="OCR"
  text="$(tr '\n' ' ' < "$out/g-ocr.txt")"
fi
echo "welcome text read through $source_name"
grep -q 'Welcome to MEMO' <<< "$text"
result $? "the welcome window is on screen ($source_name)"
grep -q 'both Shift' <<< "$text"
result $? "the welcome window talks about both Shift keys ($source_name)"
grep -qi 'once this is done' <<< "$text"
result $? "the welcome window says both Shifts work once access is granted ($source_name)"
! grep -qi 'even before' <<< "$text"
result $? "the welcome window does not promise both Shifts 'even before capture is on' ($source_name)"
rm -rf "$work"
echo "onboarding check: $fails failed"
exit $((fails > 0))
