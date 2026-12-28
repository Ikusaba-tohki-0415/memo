#!/bin/bash
# Checks on Linux, with fake apps and a stand-in AppKit, that a Command double tap quotes the selection in the Ask panel.
set -euo pipefail

[[ "$(uname -s)" == Linux ]] || { echo "This check replaces AppKit, so it runs only on Linux; on a Mac run tests/e2e/e2e-capture.sh." >&2; exit 2; }
root="$(cd "$(dirname "$0")/../.." && pwd)"
app="${SELECTION_SOURCES:-$root}/Sources/Memo"
core="${SELECTION_SOURCES:-$root}/Sources/MemoCore"
parts="$root/tests/cloud/selection"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
library=(-swift-version 6 -emit-module -emit-library)
. "$root/tests/cloud/events.sh"

swiftc "${library[@]}" -module-name AppKit -o "$work/libAppKit.so" "$parts/AppKit.swift" &
appkit=$!
swiftc "${library[@]}" "${events[@]}" -module-name MemoCore -o "$work/libMemoCore.so" \
  "$core"/{CaptureRules,CaptureText,Chat,DoubleTap,FirstResult,MarkdownEscape,MarkdownItem,Model,Pasteboard}.swift "$parts/HTMLToMarkdown.swift" &
memocore=$!
wait "$appkit"
wait "$memocore"
echo '@_exported import AppKit' > "$work/ApplicationServices.swift"
swiftc "${library[@]}" -module-name ApplicationServices -I "$work" -L "$work" -lAppKit -o "$work/libApplicationServices.so" "$work/ApplicationServices.swift"

{
  printf 'import AppKit\nimport MemoCore\nimport MemoEvents\n\n@MainActor final class AskFlow {\n'
  printf '  let ask = FakeAskPanel(), panel = FakePanel(), drawings = FakePanel(), prefs = FakePreferences()\n'
  printf '  var capturePaused = false\n\n'
  sed -n '/private func askAboutSelection() {/,/^  }$/p' "$app/AppController.swift" | sed 's/private func/func/'
  printf '}\n'
} > "$work/AskFlow.swift"
grep -q 'func askAboutSelection' "$work/AskFlow.swift" || { echo "FAIL: AppController.swift has no askAboutSelection to check" >&2; exit 1; }

swiftc -swift-version 6 -I "$work" -I "$parts/carbon" "${events[@]}" -L "$work" -lAppKit -lApplicationServices -lMemoCore -o "$work/check" \
  "$app/Capture.swift" "$app/AskModel.swift" "$work/AskFlow.swift" "$parts/AppParts.swift" "$parts/main.swift" "$root/Sources/memo-check/Check.swift"
all="selected empty late rewritten parsing reasons own-copy rival rival-context first-second endless interrupted close-calls switched zero-range blank-report slow capture protected"
read -ra parts_to_play <<< "${SELECTION_PARTS:-$all}"
pids=()
for part in "${parts_to_play[@]}"; do
  LD_LIBRARY_PATH="$work" timeout --kill-after=2 25 "$work/check" "$root/tests/fixtures" "$part" > "$work/$part.txt" 2>&1 &
  pids+=($!)
done
failed=0
for i in "${!pids[@]}"; do
  wait "${pids[$i]}" || failed=1
  sed "s/^memo-check:/${parts_to_play[$i]}:/" "$work/${parts_to_play[$i]}.txt"
done
((failed)) && { echo "selection check: FAILED"; exit 1; }
echo "selection check: passed"
