#!/bin/bash
# Run the real gate on a Mac and the portable parts of MEMO's checks in a Linux worktree.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
if [[ $(uname -s) == Darwin ]]; then
  exec scripts/gate.sh
fi
export PATH="$HOME/.memo-swift-6.3.3/usr/bin:$PATH"

echo 'Linux only: Swift syntax, keyboard gestures, capture rules, clipboard, Ask and event logs where available. Run scripts/gate.sh on macOS before pushing.'
git diff --check HEAD
targets=(MemoCore Memo memo-check)
if [[ -d Sources/MemoEvents ]]; then targets+=(MemoEvents); fi
for target in "${targets[@]}"; do
  swiftc -frontend -parse -swift-version 6 Sources/"$target"/*.swift
  echo "PASS Swift syntax: $target"
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
core=(DoubleTap CaptureRules Pasteboard)
checks=(Check DoubleTapChecks ShiftChordChecks CommandTapChecks CaptureRulesChecks PasteboardChecks RepoChecks)
# The launch command also copies this script to ~/.local/bin for use in older worktrees.
if [[ -f scripts/boat-check.sh ]]; then
  core+=(Chat Gemini)
  checks+=(ChatChecks)
fi
if [[ -f Sources/MemoCore/GeminiAnswer.swift ]]; then
  core+=(GeminiAnswer)
  checks+=(GeminiAnswerChecks)
fi
if [[ -f Sources/MemoCore/CancellableStart.swift ]]; then
  core+=(CancellableStart)
  checks+=(CancellableStartChecks)
fi
sources=()
cases=()
for f in "${core[@]}"; do sources+=("$PWD/Sources/MemoCore/$f.swift"); done
for f in "${checks[@]}"; do cases+=("$PWD/Sources/memo-check/$f.swift"); done
flags=(-swift-version 6 -warnings-as-errors -Xfrontend -import-module -Xfrontend FoundationNetworking)
swiftc "${flags[@]}" -emit-module -emit-library -module-name MemoCore -o "$tmp/libMemoCore.so" "${sources[@]}"
cat > "$tmp/checks" <<'SWIFT'
checkDoubleTap()
checkShiftChord()
checkCommandDoubleTap()
checkCaptureRules()
checkPasteboard()
SWIFT
if [[ -f scripts/boat-check.sh ]]; then echo 'checkChat()' >> "$tmp/checks"; fi
if [[ -f Sources/MemoCore/GeminiAnswer.swift ]]; then echo 'checkGeminiAnswer()' >> "$tmp/checks"; fi
if [[ -f Sources/MemoCore/CancellableStart.swift ]]; then echo 'checkCancellableStart()' >> "$tmp/checks"; fi
events=()
: > "$tmp/main.swift"
if python3 - <<'PY'
import errno, socket
try:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        s.connect(s.getsockname())
except OSError as error:
    if error.errno not in (errno.EPERM, errno.EACCES, errno.EADDRNOTAVAIL, errno.ENETUNREACH):
        raise
    raise SystemExit(77)
PY
then
  echo 'Including repository checks.'
  if [[ -f Sources/memo-check/EventChecks.swift ]]; then
    root=$PWD
    . "$root/tests/cloud/events.sh"
    cases+=("$root/Sources/memo-check/EventChecks.swift")
    cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--event-session" {
  runEventSession(CommandLine.arguments[2], CommandLine.arguments[3])
}
checkEvents()
SWIFT
  fi
  echo 'checkRepo()' >> "$tmp/checks"
else
  status=$?
  [[ $status == 77 ]] || exit "$status"
  echo 'SKIP repository checks: Swift Process needs loopback UDP. Run memo-check-cloud in the Boat terminal.'
fi
echo 'finishChecks()' >> "$tmp/checks"
cat "$tmp/checks" >> "$tmp/main.swift"
swiftc "${flags[@]}" "${events[@]}" -I "$tmp" -L "$tmp" -lMemoCore -o "$tmp/check" \
  "$tmp/main.swift" "${cases[@]}"
LD_LIBRARY_PATH="$tmp" timeout --kill-after=5 60 "$tmp/check"

if [[ -x tests/cloud/selection.sh ]]; then tests/cloud/selection.sh; fi
