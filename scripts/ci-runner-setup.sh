#!/bin/bash
# Prepares a GitHub-hosted macOS runner for the on-screen checks. It refuses to run anywhere else: on the owner's Mac
# it would change the owner's permissions.
#
#   scripts/ci-runner-setup.sh build   sign MEMO with a throwaway certificate, build it, build the runner probes
#   scripts/ci-runner-setup.sh grant   grant MEMO its own Accessibility, Input Monitoring and PostEvent by writing the
#                                      system TCC database (the runner has SIP off), and clear Chrome's first prompts
set -euo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
  echo "ci-runner-setup: only on a GitHub-hosted runner" >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="${RUNNER_TEMP:?}"
bin="$root/build/runner-bin"

case "${1:-}" in
  build)
    "$root/scripts/make-signing-identity.sh"
    "$root/scripts/bundle.sh"
    mkdir -p "$bin"
    swiftc -O "$root/tests/probes/runner/probe.swift" -o "$bin/probe"
    clang -fobjc-arc -framework AppKit -framework CoreGraphics "$root/tests/probes/runner/virtual-display.m" -o "$bin/virtual-display"
    ;;
  grant)
    # MEMO started without a grant leaves macOS's own Accessibility prompt on screen.
    pkill -x universalAccessAuthWarn || true
    codesign -d -r- "$root/build/MEMO.app" 2>&1 | sed -n -E 's/^#? *designated => //p' > "$tmp/req.txt"
    cat "$tmp/req.txt"
    csreq -r "$tmp/req.txt" -b "$tmp/req.bin"
    hex=$(xxd -p "$tmp/req.bin" | tr -d '\n')
    db="/Library/Application Support/com.apple.TCC/TCC.db"
    for svc in kTCCServiceAccessibility kTCCServiceListenEvent kTCCServicePostEvent; do
      sudo sqlite3 "$db" "insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, csreq, flags, last_modified) values ('$svc', 'io.github.ikusaba-tohki-0415.memo', 0, 2, 4, 1, X'$hex', 0, $(date +%s))"
    done
    sudo pkill -9 tccd || true
    sudo xattr -dr com.apple.quarantine "/Applications/Google Chrome.app" || true
    profile="$HOME/Library/Application Support/Google/Chrome"
    mkdir -p "$profile" && touch "$profile/First Run"
    open -a "Google Chrome" --args --no-first-run --no-default-browser-check about:blank
    sleep 15
    osascript -e 'quit app "Google Chrome"' || true
    sleep 3
    open -b com.apple.finder
    sleep 2
    ;;
  *)
    echo "usage: scripts/ci-runner-setup.sh build|grant" >&2
    exit 2
    ;;
esac
