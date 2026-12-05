#!/bin/bash
# Runner experiment (e). Records the runner's screen, tries to get a 1470-point screen at 2x in three ways (a mode of
# the runner's own display, displayplacer, a CGVirtualDisplay made the main display), and when one works runs
# MEMO --selfcheck and E2E_ONLY=cardlab under it. Needs MEMO's grant already written (scripts/ci-runner-setup.sh).
#
#   tests/probes/runner/display.sh OUT_DIR BIN_DIR [selfcheck-and-cardlab]
set -uo pipefail
root="$(cd "$(dirname "$0")/../../.." && pwd)"
out="$1"
bin="$2"
run_checks="${3:-}"
mkdir -p "$out"
shot() {
  screencapture -x "$out/e-$1.png" && echo "screencapture $1: $(sips -g pixelWidth -g pixelHeight "$out/e-$1.png" | tail -2 | tr -s ' \n' ' ')"
}
is_target() { "$bin/probe" screen | grep -q 'NSScreen.main frame (0.0, 0.0, 1470.0, 956.0) backingScaleFactor 2.0'; }

echo "=== before"
"$bin/probe" screen
"$bin/probe" modes
shot before
read -r original _ _ _ _ original_scale _ <<< "$("$bin/probe" screen | grep -A1 'main true' | sed -n 's/^  current mode //p')"

if [[ "$run_checks" == selfcheck-and-cardlab ]]; then
  echo "=== E2E_ONLY=cardlab on the runner's own 1024 by 768 screen"
  E2E_ONLY=cardlab E2E_LAB_LOG="$out/e-cardlab-1024.jsonl" "$root/tests/e2e/e2e-panel.sh" > "$out/e-cardlab-1024.txt" 2>&1
  echo "cardlab at 1024 exit $?"
  grep -E 'PASS|FAIL|passed' "$out/e-cardlab-1024.txt" | tail -8
fi

echo "=== 1. a 2x or 1470-point mode of the runner's own display"
"$bin/probe" modes | grep -E 'scale 2\.0|^  1470x' | head -5 | while read -r size _ _ _ _ scale _; do
  w="${size%x*}"
  h="${size#*x}"
  "$bin/probe" switch "$w" "$h" "${scale%,}"
  "$bin/probe" screen | grep -E 'NSScreen.main'
  shot "mode-$w-$h-${scale%,}"
done
"$bin/probe" modes | grep -qE 'scale 2\.0|^  1470x' || echo "no 2x mode and no 1470-point mode on the runner's display"
"$bin/probe" switch "${original%x*}" "${original#*x}" "${original_scale%,}" > /dev/null || true
"$bin/probe" screen | grep -E 'current mode|NSScreen.main'

echo "=== 2. displayplacer"
if HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install jakehilborn/jakehilborn/displayplacer > "$out/e-brew.txt" 2>&1; then
  displayplacer list | tee "$out/e-displayplacer.txt" | grep -E 'Persistent screen id|Resolution|Hertz|Scaling|mode [0-9]+:.*scaling:on' | head -40
  displayplacer list | grep -E 'mode [0-9]+: res:(1470x956|2940x1912).*' | head -3
else
  echo "displayplacer did not install:"
  tail -5 "$out/e-brew.txt"
fi

hold=""
for place in main mirror; do
  echo "=== 3. a CGVirtualDisplay at 1470 by 956 points, 2x, made the main display ($place)"
  rm -f "$out/e-ready"
  "$bin/virtual-display" 1470 956 "$place" "$out/e-ready" > "$out/e-virtual-$place.txt" 2>&1 &
  hold=$!
  for _ in $(seq 1 40); do [[ -e "$out/e-ready" ]] && break; kill -0 "$hold" 2> /dev/null || break; sleep 0.5; done
  cat "$out/e-virtual-$place.txt"
  sleep 3
  "$bin/probe" screen
  shot "virtual-$place"
  if is_target; then
    echo "TARGET: NSScreen.main is 1470 by 956 points at 2x ($place)"
    "$bin/probe" offscreen
    break
  fi
  echo "not the target ($place)"
  kill "$hold" 2> /dev/null
  wait "$hold" 2> /dev/null
  hold=""
  sleep 3
done

status=0
if [[ -n "$hold" && "$run_checks" == selfcheck-and-cardlab ]]; then
  echo "=== selfcheck under the 1470-point 2x screen"
  "$root/build/MEMO.app/Contents/MacOS/MEMO" --selfcheck > "$out/e-selfcheck.txt" 2>&1
  code=$?
  grep -E 'FAIL|passed|failed' "$out/e-selfcheck.txt" | tail -20
  echo "selfcheck exit $code"
  [[ $code == 0 ]] || status=1
  echo "=== E2E_ONLY=cardlab under the 1470-point 2x screen"
  # What Accessibility and the window list say is at the lab's zone and at the panel's cards, every second.
  (while true; do "$bin/probe" hit 825 195; "$bin/probe" hit 1260 175; sleep 1; done) > "$out/e-hits.txt" 2>&1 &
  hits=$!
  E2E_ONLY=cardlab E2E_LAB_LOG="$out/e-cardlab.jsonl" "$root/tests/e2e/e2e-panel.sh" > "$out/e-cardlab.txt" 2>&1
  code=$?
  kill "$hits" 2> /dev/null
  grep -v 'AX result 0 pid 0' "$out/e-hits.txt" | sort | uniq -c | sort -rn | head -12
  cat "$out/e-cardlab.txt" | tail -30
  echo "cardlab exit $code"
  [[ $code == 0 ]] || status=1
  shot after-checks
elif [[ -z "$hold" ]]; then
  echo "no way gave a 1470-point 2x main screen; selfcheck and cardlab not run under it"
  status=2
fi
[[ -n "$hold" ]] && kill "$hold" 2> /dev/null
sleep 3
echo "=== after"
"$bin/probe" screen
shot after
exit $status
