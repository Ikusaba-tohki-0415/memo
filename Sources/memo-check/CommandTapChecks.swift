import MemoCore

private let keys: [String: (code: Int64, flags: UInt64)] = [
  "Lsh": (56, 0x20000 | 0x2), "Rsh": (60, 0x20000 | 0x4), "Lcmd": (55, 0x10_0000 | 0x8), "Rcmd": (54, 0x10_0000 | 0x10),
]

/// Plays a script the way the key tap receives it and returns each gesture with the millisecond it fired at.
/// "Lcmd+ 0" presses left Command at 0 ms, "Lcmd- 80" releases it, and "key 40" is any key press, click or scroll.
private func played(_ script: String, capture: Modifier = .shift) -> [String] {
  var gestures = KeyGestures(modifier: capture)
  var held = Set<String>()
  let tokens = script.split(separator: " ").map(String.init)
  return stride(from: 0, to: tokens.count, by: 2).compactMap { index in
    let name = tokens[index]
    let ms = Int(tokens[index + 1])!
    let time = Double(ms) / 1000
    let gesture: KeyGesture?
    if name == "key" {
      gesture = gestures.otherInput(at: time)
    } else {
      let key = String(name.dropLast())
      if name.hasSuffix("+") { held.insert(key) } else { held.remove(key) }
      let flags = held.reduce(UInt64(0)) { $0 | keys[$1]!.flags }
      gesture = gestures.flagsChanged(keyCode: keys[key]!.code, flags: flags, at: time)
    }
    return gesture.map { "\($0)@\(ms)" }
  }
}

func checkCommandDoubleTap() {
  expectEqual(
    played("Lcmd+ 0 Lcmd- 80 Lcmd+ 200 Lcmd- 280"), ["commandDoubleTap@280"],
    "two quick taps of left Command make one commandDoubleTap, on the second release")
  expectEqual(
    played("Rcmd+ 0 Rcmd- 80 Rcmd+ 200 Rcmd- 280"), ["commandDoubleTap@280"], "right Command works the same")
  expectEqual(
    played("Lcmd+ 0 Lcmd- 80 Rcmd+ 200 Rcmd- 280"), ["commandDoubleTap@280"],
    "left then right Command tapped in turn is a commandDoubleTap")
  expectEqual(
    played("Lsh+ 0 Lsh- 80 Lsh+ 200 Lsh- 280"), ["doubleTap@280"],
    "a Shift double tap still captures and is not a commandDoubleTap")
  expectEqual(
    played("Lcmd+ 0 key 40 Lcmd- 90 Lcmd+ 200 key 240 Lcmd- 290"), [], "Command-C then Command-V is not a double tap")
  expectEqual(
    played("Lcmd+ 0 key 50 Lcmd- 100 Lcmd+ 200 Lcmd- 260"), [], "a Command-click before a Command tap is not a double tap")
  expectEqual(
    played("Lcmd+ 0 key 30 Lcmd- 120 Lcmd+ 300 key 330 Lcmd- 420"), [],
    "two Command-Tab flicks whose Tab the key tap sees are not a double tap")
  expectEqual(
    played("Lcmd+ 0 Lsh+ 100 Rsh+ 150 Lsh- 250 Rsh- 260 Lcmd- 300"), ["commandBothShifts@150"],
    "the drawing chord with Command held makes only commandBothShifts")
  expectEqual(
    played("Lcmd+ 0 Lsh+ 40 Rsh+ 60 Lsh- 120 Rsh- 130 Lcmd- 160 Lcmd+ 250 Lcmd- 320"), ["commandBothShifts@60"],
    "a Command tap right after the drawing chord is not a double tap")
  expectEqual(
    played("Lcmd+ 0 Lcmd- 80 Lcmd+ 200 Lcmd- 500"), [], "a long second Command press is not a double tap")
  expectEqual(
    played("Lsh+ 0 Lcmd+ 10 Lcmd- 80 Lsh- 90 Lsh+ 200 Lcmd+ 210 Lcmd- 280 Lsh- 290"), [],
    "Shift and Command tapped together twice make neither double tap")

  expectEqual(Modifier.captureChoices.contains(.command), false, "Command is not offered as the capture modifier")
  expectEqual(Modifier(captureSetting: "command"), .shift, "a stored Command capture modifier reads as Shift")
  expectEqual(Modifier(captureSetting: "option"), .option, "a stored Option capture modifier reads as Option")
  expectEqual(Modifier(captureSetting: nil), .shift, "no stored capture modifier reads as Shift")
  expectEqual(Modifier(captureSetting: "hyper"), .shift, "an unknown stored capture modifier reads as Shift")
  expectEqual(
    played("Lcmd+ 0 Lcmd- 80 Lcmd+ 200 Lcmd- 280", capture: Modifier(captureSetting: "command")), ["commandDoubleTap@280"],
    "with Command stored as the capture modifier, a Command double tap asks and does not capture")
}
