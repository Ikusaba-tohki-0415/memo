#!/bin/bash
# Whether an on-screen run can start on this Mac now, and why not. Read only: it starts no MEMO, sends no input and
# changes no setting. One line per check, OK, WARN or FAIL; exits 1 when any check fails.
#
#   scripts/doctor.sh [path/to/MEMO.app]
#
# Run it first, and again whenever an on-screen run fails before its first step.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-$root/build/MEMO.app}"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"
failed=0
say() {
  echo "$1 $2"
  [[ "$1" == FAIL ]] && failed=1
  return 0
}

# The app and how it is signed: a certificate keeps the grant across rebuilds, an ad-hoc signature loses it each time.
if [[ ! -x "$app/Contents/MacOS/MEMO" ]]; then
  say FAIL "a built MEMO is at $app (run scripts/bundle.sh)"
else
  authority="$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
  if [[ -n "$authority" ]]; then
    say OK "MEMO is signed by \"$authority\", so a rebuild keeps its grant"
  else
    say WARN "MEMO is signed ad hoc, so every rebuild loses its Accessibility grant (scripts/make-signing-identity.sh)"
  fi
  # MEMO's own grant shows only when a MEMO with this designated requirement starts. The newest such start in the
  # last day answers for this build too; scripts/check-trust.sh starts one to find out.
  requirement="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
  last="$(/usr/bin/log show --last 1d --style compact \
    --predicate 'subsystem == "io.github.ikusaba-tohki-0415.memo" AND category == "input" AND (eventMessage BEGINSWITH "signature" OR eventMessage BEGINSWITH "tap created" OR eventMessage BEGINSWITH "capture is off")' \
    2> /dev/null | awk -v req="designated=$requirement" '
      match($0, /MEMO\[[0-9]+/) { pid = substr($0, RSTART + 7, RLENGTH - 7) }
      index($0, req) { mine[pid] = 1; when[pid] = $1 " " $2 }
      /tap created enabled=true/ && mine[pid] { verdict = "OK"; at = when[pid] }
      /capture is off/ && mine[pid] { verdict = "FAIL"; at = when[pid] }
      END { if (verdict) print verdict, at }')"
  case "$last" in
    OK*) say OK "a MEMO with this signature last started at ${last#OK } with its own key tap" ;;
    # The unified log drops lines, so a later grant may be missing from it: only check-trust.sh can say for sure.
    FAIL*) say WARN "a MEMO with this signature last logged no grant, at ${last#FAIL } (scripts/check-trust.sh checks it now)" ;;
    *) say WARN "no MEMO with this signature started in the last day, so its grant is unknown (scripts/check-trust.sh starts one)" ;;
  esac
fi

rivals="$(memo_rivals | tr '\n' ' ')"
if [[ -n "${rivals// /}" ]]; then
  for pid in $rivals; do
    say FAIL "no MEMO is running (pid $pid, $(ps -o command= -p "$pid" | sed 's|/Contents/MacOS/MEMO.*||'): quit it first)"
  done
else
  say OK "no MEMO is running"
fi

secure_pid="$(ioreg -l -w 0 | grep -o '"kCGSSessionSecureInputPID"=[0-9]*' | head -1 | cut -d= -f2 || true)"
if [[ -n "$secure_pid" ]]; then
  say FAIL "secure input is off (held by $(ps -o comm= -p "$secure_pid" | xargs basename), pid $secure_pid)"
else
  say OK "secure input is off"
fi

# The session facts need AppKit, so the e2e helper answers them.
helper="$root/build/e2e-panel-helper"
if [[ ! -x "$helper" || "$root/tests/e2e/e2e-panel-helper.swift" -nt "$helper" ]]; then
  mkdir -p "$root/build"
  swiftc -O "$root/tests/e2e/e2e-panel-helper.swift" -o "$helper" 2> /dev/null || say FAIL "the e2e helper builds"
fi
while read -r verdict rest; do say "$verdict" "$rest"; done < <("$helper" doctor)

[[ -d "/Applications/Google Chrome.app" ]] && say OK "Google Chrome is installed (the capture, drag-out and demo steps use a throwaway profile of it)" \
  || say FAIL "Google Chrome is installed"
node_major="$(node --version 2> /dev/null | sed -E 's/^v([0-9]+).*/\1/')"
[[ "${node_major:-0}" -ge 22 ]] && say OK "Node $node_major has the WebSocket that tests/probes/cdp.mjs uses" \
  || say WARN "Node 22 or newer for tests/probes/cdp.mjs (E2E_ONLY=dragout); found ${node_major:-none}"

exit "$failed"
