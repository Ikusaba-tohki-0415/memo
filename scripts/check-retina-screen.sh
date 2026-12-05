#!/bin/bash
# On a GitHub runner, whose own screen is 1024 by 768 at 1x, makes a 1470 by 956 point screen at 2x (a virtual
# display made the main one, like the owner's MacBook) and runs, under it, MEMO --selfcheck (its click checks failed
# only on the owner's Mac on 2026-11-23) and E2E_ONLY=cardlab (its drop point is set for that screen). Needs
# scripts/ci-runner-setup.sh build and grant first.
#
#   scripts/check-retina-screen.sh OUT_DIR
set -uo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$1"
bin="$root/build/runner-bin"
mkdir -p "$out"
rm -f "$out/ready"
"$bin/virtual-display" 1470 956 main "$out/ready" > "$out/virtual-display.txt" 2>&1 &
display=$!
trap 'kill "$display" 2> /dev/null; wait "$display" 2> /dev/null' EXIT
for _ in $(seq 1 40); do [[ -e "$out/ready" ]] && break; sleep 0.5; done
sleep 3
"$bin/probe" screen | tee "$out/screen.txt"
if ! grep -q 'NSScreen.main frame (0.0, 0.0, 1470.0, 956.0) backingScaleFactor 2.0' "$out/screen.txt"; then
  echo "FAIL: no 1470 by 956 point main screen at 2x"
  exit 1
fi
failed=0
if "$root/build/MEMO.app/Contents/MacOS/MEMO" --selfcheck > "$out/selfcheck.txt" 2>&1; then echo "PASS selfcheck"; else echo "FAIL selfcheck"; failed=1; fi
grep -E '^FAIL|passed|failed' "$out/selfcheck.txt" | tail -5
if E2E_ONLY=cardlab E2E_LAB_LOG="$out/cardlab.jsonl" "$root/tests/e2e/e2e-panel.sh" > "$out/cardlab.txt" 2>&1; then echo "PASS cardlab"; else echo "FAIL cardlab"; failed=1; fi
grep -E '^FAIL|passed|failed' "$out/cardlab.txt" | tail -5
exit "$failed"
