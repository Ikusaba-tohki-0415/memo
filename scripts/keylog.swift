// Records the modifier key events (flagsChanged) a keyboard sends, the way MEMO's key tap sees them, and nothing else.
// No letters or other keys are recorded.
//
//   swiftc -O scripts/keylog.swift -o build/keylog
//   build/keylog build/keys/real.jsonl      # press the keys, then Control-C
//
// Each line of the file is one event: {"keyCode":56,"flags":131330,"t":123456789000}. `t` is the event's own timestamp
// in nanoseconds since boot. The terminal shows the same event with the flags in hex and the Shift device bits.
// The app that runs this (Terminal, T3 Code) needs Accessibility or Input Monitoring for the tap to see other apps' keys.
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let path = CommandLine.arguments.dropFirst().first
var file: FileHandle?
if let path {
  FileManager.default.createFile(atPath: path, contents: nil)
  file = FileHandle(forWritingAtPath: path)
}

let names: [Int64: String] = [
  56: "left Shift", 60: "right Shift", 55: "left Command", 54: "right Command", 58: "left Option", 61: "right Option",
  59: "left Control", 62: "right Control", 57: "Caps Lock", 63: "fn",
]
var first: UInt64 = 0

let callback: CGEventTapCallBack = { _, type, event, _ in
  if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
    print("tap disabled by the system (\(type.rawValue)), turning it back on")
    return Unmanaged.passUnretained(event)
  }
  let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
  let flags = event.flags.rawValue
  let t = event.timestamp
  if first == 0 { first = t }
  let line = "{\"keyCode\":\(keyCode),\"flags\":\(flags),\"t\":\(t)}\n"
  file?.write(line.data(using: .utf8)!)
  let ms = String(format: "%8.1f ms", Double(t - first) / 1e6)
  let bits = "L=\(flags & 0x2 != 0 ? 1 : 0) R=\(flags & 0x4 != 0 ? 1 : 0) shift=\(flags & 0x20000 != 0 ? 1 : 0)"
  print("\(ms)  \(names[keyCode] ?? "key \(keyCode)")  flags=0x\(String(flags, radix: 16))  \(bits)")
  return Unmanaged.passUnretained(event)
}

let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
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
print("Recording modifier keys\(path.map { " to \($0)" } ?? ""). Press Control-C to stop.")
signal(SIGINT) { _ in
  print("\nstopped")
  exit(0)
}
CFRunLoopRun()
