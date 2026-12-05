#!/bin/bash
# Every check that needs a real screen, one after another; logs in build/verify, each e2e run's notes, log and panel
# pictures in build/evidence.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
logs="$root/build/verify"
mkdir -p "$logs"
"$root/scripts/bundle.sh" >"$logs/bundle.txt" 2>&1 || { echo "bundle failed, see $logs/bundle.txt"; exit 1; }

failed=0
run() {
  local name="$1"
  shift
  if "$@" >"$logs/$name.txt" 2>&1; then
    echo "PASS $name"
  else
    echo "FAIL $name (see $logs/$name.txt)"
    failed=1
  fi
}

# First, whether this Mac can run on-screen steps at all, and whether this build holds its own Accessibility grant.
# Without either, every on-screen step below would fail.
"$root/scripts/doctor.sh" > "$logs/doctor.txt" 2>&1 || { echo "FAIL doctor (see $logs/doctor.txt)"; cat "$logs/doctor.txt"; exit 1; }
echo "PASS doctor"
run launcher "$root/scripts/check-launcher.sh"
run own-trust "$root/scripts/check-trust.sh"
run signing-survives-rebuild "$root/scripts/check-signing.sh"
run memo-check swift run --package-path "$root" memo-check
run app-selfcheck "$root/build/MEMO.app/Contents/MacOS/MEMO" --selfcheck
for i in 1 2 3; do run "e2e-capture-$i" "$root/tests/e2e/e2e-capture.sh"; done
for i in 1 2 3; do run "e2e-panel-$i" "$root/tests/e2e/e2e-panel.sh"; done
run e2e-panel-quit env E2E_ONLY=quit "$root/tests/e2e/e2e-panel.sh"
run e2e-panel-attach env E2E_ONLY=attach "$root/tests/e2e/e2e-panel.sh"
run e2e-panel-draw env E2E_ONLY=draw "$root/tests/e2e/e2e-panel.sh"
run record-demo "$root/scripts/record-demo.sh" "$root/build/demo"
exit "$failed"
