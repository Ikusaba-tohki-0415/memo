#!/bin/bash
# Run the real gate on a Mac and the portable parts of MEMO's checks in a Linux worktree.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
if [[ $(uname -s) == Darwin ]]; then
  exec scripts/gate.sh
fi
export PATH="$HOME/.memo-swift-6.3.3/usr/bin:$PATH"

echo 'Linux only: Swift syntax, keyboard gestures, capture rules, clipboard, and Ask. Run scripts/gate.sh on macOS before pushing.'
git diff --check HEAD
targets=(MemoCore Memo memo-check)
for target in "${targets[@]}"; do
  swiftc -frontend -parse -swift-version 6 Sources/"$target"/*.swift
  echo "PASS Swift syntax: $target"
done

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
core=(DoubleTap CaptureRules Pasteboard Chat Gemini GeminiAnswer CancellableStart)
checks=(Check DoubleTapChecks ShiftChordChecks CommandTapChecks CaptureRulesChecks PasteboardChecks RepoChecks ChatChecks GeminiAnswerChecks CancellableStartChecks)
sources=()
cases=()
for f in "${core[@]}"; do sources+=("$PWD/Sources/MemoCore/$f.swift"); done
for f in "${checks[@]}"; do cases+=("$PWD/Sources/memo-check/$f.swift"); done
flags=(-swift-version 6 -warnings-as-errors -Xfrontend -import-module -Xfrontend FoundationNetworking)
swiftc "${flags[@]}" -emit-module -emit-library -module-name MemoCore -o "$tmp/libMemoCore.so" "${sources[@]}"
cat > "$tmp/main.swift" <<'SWIFT'
checkDoubleTap()
checkShiftChord()
checkCommandDoubleTap()
checkCaptureRules()
checkPasteboard()
checkChat()
checkGeminiAnswer()
checkCancellableStart()
SWIFT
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
  echo 'checkRepo()' >> "$tmp/main.swift"
else
  status=$?
  [[ $status == 77 ]] || exit "$status"
  echo 'SKIP repository checks: Swift Process needs loopback UDP. Run scripts/boat-check.sh in the Boat terminal.'
fi
echo 'finishChecks()' >> "$tmp/main.swift"
swiftc "${flags[@]}" -I "$tmp" -L "$tmp" -lMemoCore -o "$tmp/check" \
  "$tmp/main.swift" "${cases[@]}"
LD_LIBRARY_PATH="$tmp" timeout --kill-after=5 60 "$tmp/check"

tests/cloud/selection.sh
