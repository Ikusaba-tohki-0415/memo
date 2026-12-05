#!/bin/bash
# Runner check (gate postsubmit; experiment h). Turns the runner to dark mode, puts TextEdit in full screen (its own Space), then runs
# E2E_ONLY=draw (Command and both Shifts) with screenshots and the on-screen window list every 2 s.
# Needs MEMO's grant already written (scripts/ci-runner-setup.sh).
#
#   tests/probes/runner/dark-fullscreen.sh OUT_DIR BIN_DIR
set -uo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
out="$1"
bin="$2"
mkdir -p "$out/h-shots"
is_dark() { "$bin/probe" appearance | tee -a "$out/h-appearance.txt" | grep -q 'bestMatch dark NSAppearanceNameDarkAqua'; }

echo "=== dark mode"
"$bin/probe" appearance
screencapture -x "$out/h-light.png"
defaults write -g AppleInterfaceStyle Dark
echo "after defaults write:"
"$bin/probe" appearance
if ! is_dark; then
  echo "osascript System Events:"
  osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' 2>&1
  echo "osascript exit $?"
  sleep 2
  "$bin/probe" appearance
fi
if ! is_dark; then
  echo "SkyLight SLSSetAppearanceThemeLegacy:"
  "$bin/probe" dark
  sleep 2
  "$bin/probe" appearance
fi
echo "defaults read -g AppleInterfaceStyle: $(defaults read -g AppleInterfaceStyle 2>&1)"
screencapture -x "$out/h-dark.png"
if is_dark; then echo "PASS: the system is in dark mode"; else echo "FAIL: the system is not in dark mode"; fi

echo "=== TextEdit in full screen"
doc="$(mktemp -d)/full-screen.txt"
echo "A full-screen TextEdit document under the drawing window." > "$doc"
open -a TextEdit "$doc"
textedit=""
for _ in $(seq 1 50); do textedit="$(pgrep -x TextEdit | head -1)"; [[ -n "$textedit" ]] && break; sleep 0.2; done
sleep 2
"$bin/probe" fullscreen "$textedit"
full=$?
sleep 2
"$bin/probe" windows | tee "$out/h-windows-fullscreen.txt"
screencapture -x "$out/h-fullscreen.png"
osascript -e 'tell application "System Events" to get name of first process whose frontmost is true' 2>&1 | sed 's/^/frontmost: /'
if [[ $full == 0 ]]; then echo "PASS: TextEdit is full screen"; else echo "FAIL: TextEdit did not go full screen"; fi

echo "=== E2E_ONLY=draw over it"
(
  i=0
  while true; do
    i=$((i + 1))
    screencapture -x "$out/h-shots/$(printf %03d $i).png"
    "$bin/probe" windows > "$out/h-shots/$(printf %03d $i).txt" 2>&1
    sleep 2
  done
) &
watcher=$!
E2E_ONLY=draw "$root/tests/e2e/e2e-panel.sh" > "$out/h-draw.txt" 2>&1
code=$?
kill "$watcher" 2> /dev/null
tail -40 "$out/h-draw.txt"
echo "draw exit $code"
"$bin/probe" appearance
grep -l 'MEMO' "$out"/h-shots/*.txt | head -20 | while read -r f; do echo "$(basename "$f" .txt): $(grep MEMO "$f" | tr '\n' ';')"; done
# The draw counts only when it ran over what it was meant to: a dark system and a full-screen app.
is_dark || { echo "FAIL: dark mode was not in effect"; code=1; }
[[ $full == 0 ]] || { echo "FAIL: TextEdit was not full screen"; code=1; }
exit $code
