// Records left mouse button presses, drags and releases, the way a drag of a MEMO card reaches the system, and nothing
// else: no keys, no plain pointer moves, and no event a program posted. The drag bench replays what it records
// (verify.sh drag-bench --mouselog).
//
//   .claude/skills/verify-memo/scripts/verify.sh mouselog build/mouse/me.jsonl     # drag as you do, then Control-C
//   python3 .claude/skills/verify-memo/scripts/drag-bench.py speeds build/mouse/me.jsonl
//
// Each line of the file is one event: {"type":"dragged","x":812.5,"y":440.0,"t":123456789000}. `type` is down, dragged
// or up, `x` and `y` are global display points with the origin at the top left of the main display, and `t` is the
// event's own timestamp in nanoseconds. The terminal shows each press and release, and the drag between. The app that
// runs this (Terminal, T3 Code) needs Accessibility or Input Monitoring for the tap to see other apps' events.
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let path = CommandLine.arguments.dropFirst().first
var file: FileHandle?
if let path {
  try? FileManager.default.createDirectory(
    atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
  FileManager.default.createFile(atPath: path, contents: nil)
  file = FileHandle(forWritingAtPath: path)
}

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
/// An event's timestamp in nanoseconds since startup. Some macOS versions stamp events in mach ticks instead, so the
/// unit is the one closer to the clock now.
func nanoseconds(_ stamp: UInt64) -> UInt64 {
  let ticks = mach_absolute_time()
  let now = ticks * UInt64(timebase.numer) / UInt64(timebase.denom)
  let asTicks = stamp * UInt64(timebase.numer) / UInt64(timebase.denom)
  return now.distance(to: stamp).magnitude <= now.distance(to: asTicks).magnitude ? stamp : asTicks
}

let names: [CGEventType: String] = [.leftMouseDown: "down", .leftMouseDragged: "dragged", .leftMouseUp: "up"]
var first: UInt64 = 0
var press: (t: UInt64, at: CGPoint)?
var dragged = 0

let callback: CGEventTapCallBack = { _, type, event, _ in
  if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
    print("tap disabled by the system (\(type.rawValue)), turning it back on")
    return Unmanaged.passUnretained(event)
  }
  // A person's events carry source pid 0; a program's, such as the bench's or an e2e's, carry its own (probe,
  // 2026-12-07). Only a person's drags belong in a recording.
  guard let name = names[type], event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return Unmanaged.passUnretained(event) }
  let at = event.location
  let t = nanoseconds(event.timestamp)
  if first == 0 { first = t }
  let line = "{\"type\":\"\(name)\",\"x\":\(at.x),\"y\":\(at.y),\"t\":\(t)}\n"
  file?.write(line.data(using: .utf8)!)
  let ms = String(format: "%8.1f ms", Double(t - first) / 1e6)
  switch type {
  case .leftMouseDown:
    press = (t, at)
    dragged = 0
    print("\(ms)  down at (\(Int(at.x)), \(Int(at.y)))")
  case .leftMouseDragged:
    dragged += 1
  default:
    let held = press.map { String(format: "%.1f ms", Double(t - $0.t) / 1e6) } ?? "?"
    let distance = press.map { String(format: "%.0f pt", hypot(at.x - $0.at.x, at.y - $0.at.y)) } ?? "?"
    print("\(ms)  up at (\(Int(at.x)), \(Int(at.y)))  held \(held), \(distance), \(dragged) dragged events")
    press = nil
  }
  return Unmanaged.passUnretained(event)
}

let mask = CGEventMask(
  1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.leftMouseDragged.rawValue
    | 1 << CGEventType.leftMouseUp.rawValue)
guard
  let tap = CGEvent.tapCreate(
    tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
    callback: callback, userInfo: nil)
else {
  print("Could not create the event tap. Give this terminal app Accessibility or Input Monitoring and run it again.")
  exit(1)
}
CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)
print("Recording left mouse presses, drags and releases\(path.map { " to \($0)" } ?? ""). Press Control-C to stop.")
signal(SIGINT) { _ in
  print("\nstopped")
  exit(0)
}
CFRunLoopRun()
