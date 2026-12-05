#!/bin/bash
# Checks that the scripts give the clipboard back whole: text, a PNG, a file URL and an app's own type, each its own item, on a private
# pasteboard, so the owner's clipboard is never touched. "text round trip" is what e2e-capture.sh did before
# (pbpaste, then pbcopy); "snapshot and restore" is the e2e helpers' way, which every script now uses.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -O "$root/tests/e2e/e2e-panel-helper.swift" -o "$work/helper" 2> /dev/null
cat > "$work/fill.swift" << 'SWIFT'
import AppKit
let board = NSPasteboard(name: NSPasteboard.Name(CommandLine.arguments[2]))
func describe() -> String {
  (board.pasteboardItems ?? []).map { item in
    item.types.map { "\($0.rawValue)=\(item.data(forType: $0)?.count ?? -1)" }.sorted().joined(separator: ",")
  }.joined(separator: " | ")
}
switch CommandLine.arguments[1] {
case "fill":
  board.clearContents()
  let text = NSPasteboardItem(); text.setString("owner's text", forType: .string)
  let picture = NSPasteboardItem(); picture.setData(Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]), forType: .png)
  let file = NSPasteboardItem(); file.setString(URL(fileURLWithPath: "/tmp/owner file.pdf").absoluteString, forType: .fileURL)
  // A type an app made up, which macOS names dyn.…, as some apps put on the clipboard beside their own data.
  let custom = NSPasteboardItem(); custom.setData(Data([1, 2, 3]), forType: NSPasteboard.PasteboardType("dyn.ah62d4rv4gu8yc6durvwwa3xmrvw1gkdusm1044pxqyuha2pxsvw0e55bsmwca7d3sbwu"))
  board.writeObjects([text, picture, file, custom])
  print(describe())
case "text-round-trip":
  let saved = board.string(forType: .string) ?? ""
  board.clearContents(); board.setString("sentinel-123", forType: .string)
  board.clearContents(); board.setString(saved, forType: .string)
  print(describe())
case "describe": print(describe())
case "sentinel": board.clearContents(); board.setString("sentinel-123", forType: .string)
case "release": board.releaseGlobally()
default: exit(2)
}
SWIFT
swiftc -O "$work/fill.swift" -o "$work/fill" 2> /dev/null
name="io.github.ikusaba-tohki-0415.memo.check.clipboard.$$"
status=0
before="$("$work/fill" fill "$name")"
after="$("$work/fill" text-round-trip "$name")"
# The old way, for comparison only: it loses everything but the text.
if [[ "$after" == "$before" ]]; then echo "OLD WAY: text round trip keeps the clipboard"; else echo "OLD WAY: text round trip loses part of the clipboard (before: $before; after: $after)"; fi
"$work/fill" fill "$name" > /dev/null
"$work/helper" snapshot-clipboard "$work/clip.plist" "$name"
"$work/fill" sentinel "$name"
"$work/helper" restore-clipboard "$work/clip.plist" "$name"
after="$("$work/fill" describe "$name")"
if [[ "$after" == "$before" ]]; then echo "PASS: snapshot and restore keep the clipboard"; else echo "FAIL: snapshot and restore keep the clipboard (before: $before; after: $after)"; status=1; fi
# A snapshot that cannot be read must not pass for a restored clipboard, or the script would delete it as done.
if "$work/helper" restore-clipboard "$work/missing.plist" "$name"; then echo "FAIL: restoring from a missing snapshot reports failure"; status=1; else echo "PASS: restoring from a missing snapshot reports failure"; fi
"$work/fill" release "$name"
exit $status
