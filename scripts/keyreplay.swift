// Plays back a file recorded by keylog.swift: the same key codes and flags, with the same gaps between events.
//
//   swiftc -O scripts/keyreplay.swift -o build/keyreplay
//   build/keyreplay build/keys/real.jsonl            # into the HID stream, where MEMO's key tap reads keys
//   build/keyreplay build/keys/real.jsonl --to-pid   # straight to MEMO's pid, past every event tap
//
// Into the HID stream, the events also reach whichever app is in front. So it refuses unless MEMO, or a pid given
// with --allow-front, is frontmost. --any-front lifts that, for the owner running it by hand.
import AppKit
import CoreGraphics
import Foundation

struct Recorded: Decodable {
  var keyCode: Int64
  var flags: UInt64
  var t: UInt64
}

var arguments = Array(CommandLine.arguments.dropFirst())
func take(_ flag: String) -> Bool {
  guard let index = arguments.firstIndex(of: flag) else { return false }
  arguments.remove(at: index)
  return true
}
func value(_ flag: String) -> String? {
  guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
  let found = arguments[index + 1]
  arguments.removeSubrange(index...(index + 1))
  return found
}

let toPid = take("--to-pid")
let anyFront = take("--any-front")
let allowed = value("--allow-front").flatMap(Int32.init)
guard let path = arguments.first, let text = try? String(contentsOfFile: path, encoding: .utf8) else {
  print("usage: keyreplay FILE [--to-pid] [--allow-front PID] [--any-front]")
  exit(2)
}
let events = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Recorded.self, from: Data($0.utf8)) }
guard !events.isEmpty else {
  print("no events in \(path)")
  exit(2)
}
guard let memo = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.ikusaba-tohki-0415.memo").first else {
  print("MEMO is not running")
  exit(1)
}

if !toPid && !anyFront {
  let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
  guard front == memo.processIdentifier || (allowed != nil && front == allowed) else {
    print("refused: the frontmost app (pid \(front.map(String.init) ?? "none")) is neither MEMO nor the allowed pid")
    exit(1)
  }
}

let source = CGEventSource(stateID: .hidSystemState)
var previous = events[0].t
for recorded in events {
  let gap = Double(recorded.t &- previous) / 1e9
  if gap > 0 { Thread.sleep(forTimeInterval: min(gap, 2)) }
  previous = recorded.t
  guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(recorded.keyCode), keyDown: true) else {
    continue
  }
  event.type = .flagsChanged
  event.flags = CGEventFlags(rawValue: recorded.flags)
  if toPid { event.postToPid(memo.processIdentifier) } else { event.post(tap: .cghidEventTap) }
  print("posted keyCode=\(recorded.keyCode) flags=0x\(String(recorded.flags, radix: 16))")
}
