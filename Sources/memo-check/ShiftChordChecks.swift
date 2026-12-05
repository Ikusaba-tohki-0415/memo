import MemoCore

private let none = ShiftKeys.none
private let left = ShiftKeys(left: true, right: false)
private let right = ShiftKeys(left: false, right: true)
private let both = ShiftKeys(left: true, right: true)

private func chord(_ inputs: [ShiftChordInput]) -> [ShiftChord?] {
  var detector = ShiftChordDetector()
  return inputs.map { detector.feed($0) }
}

private enum Step {
  case shift(ShiftKeys, Double, alongside: Set<Modifier> = [])
  case modifier(Modifier, down: Bool, Double)
  case other(Double)
}

/// Feeds steps the way KeyTap does and returns the gesture each one produced.
private func gestures(_ steps: [Step], modifier: Modifier = .shift) -> [KeyGesture?] {
  var router = KeyGestures(modifier: modifier)
  var shifts = ShiftKeys.none
  var held = Set<Modifier>()
  return steps.map { step in
    switch step {
    case .shift(let keys, let time, let alongside):
      shifts = keys
      held = held.subtracting([.shift]).union(alongside)
      if keys.any { held.insert(.shift) }
      return router.modifierChanged(.shift, down: held, shifts: keys, at: time)
    case .modifier(let key, let isDown, let time):
      if isDown { held.insert(key) } else { held.remove(key) }
      return router.modifierChanged(key, down: held, shifts: shifts, at: time)
    case .other(let time):
      return router.otherInput(at: time)
    }
  }
}

/// Events as the e2e helpers post them and as a key tap reports them: key code, raw flags, nanoseconds.
private func recorded(_ events: [(Int64, UInt64)], every gap: UInt64 = 40_000_000) -> [RecordedKey] {
  events.enumerated().map { index, event in RecordedKey(keyCode: event.0, flags: event.1, t: 1_000_000_000 + UInt64(index) * gap) }
}

private func replayed(_ events: [RecordedKey]) -> [String] {
  KeyGestures.replay(events).map { "\($0.gesture)@\($0.index)" }
}

/// The raw path the key tap takes, from key code and flags to a gesture.
private func checkRecordedKeys() {
  let shift: UInt64 = 0x20000
  let command: UInt64 = 0x10_0000
  // What tests/e2e/e2e-panel-helper.swift posts for both Shifts.
  expectEqual(
    replayed(recorded([(56, shift | 0x2), (60, shift | 0x6), (56, shift | 0x4), (60, 0)])), ["bothShifts@1"],
    "the e2e's both-Shift events make one bothShifts, on the second press")
  // A key tap also sees NX_NONCOALSESCEDMASK (0x100) on real key events.
  expectEqual(
    replayed(recorded([(56, shift | 0x102), (60, shift | 0x106), (60, shift | 0x102), (56, 0x100)])), ["bothShifts@1"],
    "the non-coalesced bit does not change the chord")
  expectEqual(
    replayed(recorded([(60, shift | 0x104), (56, shift | 0x106), (56, shift | 0x104), (60, 0x100)])), ["bothShifts@1"],
    "right Shift first works the same")
  // Left Command adds its own device bit, 0x8.
  expectEqual(
    replayed(recorded([(55, command | 0x108), (56, command | shift | 0x10A), (60, command | shift | 0x10E), (56, command | shift | 0x10C), (60, command | 0x108), (55, 0x100)])),
    ["commandBothShifts@2"], "Command held with both Shifts makes commandBothShifts")
  expectEqual(
    replayed(recorded([(56, shift | 0x102), (56, 0x100), (56, shift | 0x102), (56, 0x100)], every: 100_000_000)), ["doubleTap@3"],
    "two taps of left Shift make a double tap on the second release")
  // Caps Lock (57) and fn (63) are not modifiers the gestures know, so they neither fire nor spoil anything.
  expectEqual(
    replayed(recorded([(57, 0x10000), (56, shift | 0x10002), (60, shift | 0x10006), (56, shift | 0x10004), (60, 0x10000)])), ["bothShifts@2"],
    "Caps Lock on does not stop both Shifts")
  let text = "{\"keyCode\":56,\"flags\":131330,\"t\":5}\nnot an event\n{\"keyCode\":60,\"flags\":131334,\"t\":6}\n"
  expectEqual(RecordedKey.parse(text).map(\.keyCode), [56, 60], "a keylog file reads one event per line and skips the rest")
}

func checkShiftChord() {
  checkRecordedKeys()
  expectEqual(
    chord([.shifts(left, at: 0), .shifts(both, at: 0.05), .shifts(right, at: 0.2), .shifts(none, at: 0.25)]),
    [nil, .plain, nil, nil],
    "both Shifts fire once, on the second press")

  expectEqual(
    chord([.shifts(right, at: 0), .shifts(both, at: 0.3)]),
    [nil, .plain],
    "right then left within maxSkew fires")

  expectEqual(
    chord([.shifts(left, at: 0), .shifts(both, at: 0.31)]),
    [nil, nil],
    "a second Shift later than maxSkew never fires")

  expectEqual(
    chord([.shifts(left, at: 0), .otherInput(at: 0.05), .shifts(both, at: 0.1)]),
    [nil, nil, nil],
    "typing with one Shift held spoils the chord")

  expectEqual(
    chord([.shifts(left, at: 0, alongside: [.option]), .shifts(both, at: 0.05, alongside: [.option])]),
    [nil, nil],
    "Option held spoils the chord")

  expectEqual(
    chord([
      .shifts(left, at: 0), .shifts(both, at: 0.05), .shifts(left, at: 0.1), .shifts(both, at: 0.15),
      .shifts(none, at: 0.3), .shifts(left, at: 1), .shifts(both, at: 1.05),
    ]),
    [nil, .plain, nil, nil, nil, nil, .plain],
    "one chord per press of both keys, and the next chord fires after both come up")

  expectEqual(
    chord([.shifts(left, at: 0), .otherInput(at: 0.05), .shifts(none, at: 0.1), .shifts(right, at: 0.2), .shifts(both, at: 0.25)]),
    [nil, nil, nil, nil, .plain],
    "releasing both Shifts clears a spoiled chord")

  expectEqual(
    gestures([.shift(left, 0), .shift(both, 0.04), .shift(right, 0.1), .shift(none, 0.13)]),
    [nil, .bothShifts, nil, nil],
    "the router reports the chord and no double tap")

  expectEqual(
    gestures([
      .shift(left, 0), .shift(both, 0.04), .shift(right, 0.1), .shift(none, 0.13),
      .shift(left, 0.2), .shift(none, 0.25),
    ]),
    [nil, .bothShifts, nil, nil, nil, nil],
    "a single Shift tap right after the chord is not a double tap")

  expectEqual(
    gestures([.shift(left, 0), .shift(none, 0.1), .shift(right, 0.2), .shift(none, 0.3)]),
    [nil, nil, nil, .doubleTap],
    "left then right Shift tapped in turn is still a double tap")

  expectEqual(
    gestures([.shift(left, 0), .shift(none, 0.1), .shift(left, 0.2), .other(0.25), .shift(none, 0.3)]),
    [nil, nil, nil, nil, nil],
    "other input still breaks a double tap through the router")

  expectEqual(
    gestures(
      [.modifier(.option, down: true, 0), .modifier(.option, down: false, 0.1), .modifier(.option, down: true, 0.2),
       .modifier(.option, down: false, 0.3)],
      modifier: .option),
    [nil, nil, nil, .doubleTap],
    "an Option double tap passes through the router")

  expectEqual(
    gestures(
      [.modifier(.option, down: true, 0), .modifier(.option, down: false, 0.1), .shift(left, 0.15), .shift(both, 0.18),
       .shift(none, 0.22), .modifier(.option, down: true, 0.25), .modifier(.option, down: false, 0.3)],
      modifier: .option),
    [nil, nil, nil, .bothShifts, nil, nil, nil],
    "a Shift chord between Option taps opens the panel and breaks the Option double tap")

  checkCommandChord()
}

/// Command held with both Shifts is a gesture of its own: it opens a drawing, never the panel, and never captures.
private func checkCommandChord() {
  let command: Set<Modifier> = [.command]
  expectEqual(
    chord([.shifts(left, at: 0, alongside: command), .shifts(both, at: 0.05, alongside: command), .shifts(right, at: 0.1, alongside: command)]),
    [nil, .withCommand, nil],
    "Command held while both Shifts go down fires the Command chord once")

  expectEqual(
    chord([.shifts(right, at: 0, alongside: command), .shifts(both, at: 0.3, alongside: command)]),
    [nil, .withCommand],
    "the Command chord takes either Shift first")

  expectEqual(
    chord([.shifts(left, at: 0), .shifts(left, at: 0.02, alongside: command), .shifts(both, at: 0.05, alongside: command)]),
    [nil, nil, .withCommand],
    "Command pressed between the two Shifts still makes the Command chord")

  expectEqual(
    chord([.shifts(left, at: 0, alongside: command), .shifts(both, at: 0.31, alongside: command)]),
    [nil, nil],
    "a second Shift later than maxSkew never fires the Command chord")

  expectEqual(
    chord([.shifts(left, at: 0, alongside: command), .otherInput(at: 0.05), .shifts(both, at: 0.1, alongside: command)]),
    [nil, nil, nil],
    "typing between the Shifts spoils the Command chord")

  expectEqual(
    chord([.shifts(left, at: 0, alongside: [.command, .option]), .shifts(both, at: 0.05, alongside: [.command, .option])]),
    [nil, nil],
    "Command with Option spoils the chord")

  expectEqual(
    chord([.shifts(left, at: 0, alongside: [.command, .control]), .shifts(both, at: 0.05, alongside: [.command, .control])]),
    [nil, nil],
    "Command with Control spoils the chord")

  expectEqual(
    chord([
      .shifts(left, at: 0, alongside: command), .shifts(both, at: 0.05, alongside: command),
      .shifts(none, at: 0.3, alongside: command), .shifts(left, at: 0.4, alongside: command),
      .shifts(both, at: 0.45, alongside: command),
    ]),
    [nil, .withCommand, nil, nil, .withCommand],
    "with Command still held, the next press of both Shifts fires again once both have come up")

  expectEqual(
    gestures([
      .modifier(.command, down: true, 0), .shift(left, 0.1), .shift(both, 0.14), .shift(right, 0.2), .shift(none, 0.25),
      .modifier(.command, down: false, 0.3),
    ]),
    [nil, nil, .commandBothShifts, nil, nil, nil],
    "the router reports the Command chord once, and neither the panel chord nor a double tap")

  expectEqual(
    gestures([
      .modifier(.command, down: true, 0), .shift(left, 0.1), .shift(both, 0.14), .shift(none, 0.2),
      .shift(left, 0.25), .shift(none, 0.3), .shift(left, 0.35), .shift(none, 0.4), .modifier(.command, down: false, 0.45),
    ]),
    [nil, nil, .commandBothShifts, nil, nil, nil, nil, nil, nil],
    "Shift taps with Command held after the chord are not a double tap")

  expectEqual(
    gestures([.shift(left, 0), .shift(both, 0.04), .modifier(.command, down: true, 0.1), .shift(none, 0.15), .modifier(.command, down: false, 0.2)]),
    [nil, .bothShifts, nil, nil, nil],
    "Command pressed after both Shifts leaves the panel chord as it was")

  expectEqual(
    gestures([
      .modifier(.command, down: true, 0), .modifier(.command, down: false, 0.1), .modifier(.command, down: true, 0.2),
      .shift(left, 0.25), .shift(both, 0.28), .shift(none, 0.35), .modifier(.command, down: false, 0.4),
    ]),
    [nil, nil, nil, nil, .commandBothShifts, nil, nil],
    "a Command tap just before the Command chord draws and does not ask")

  expectEqual(
    gestures([.modifier(.command, down: true, 0), .shift(left, 0.1), .shift(none, 0.15), .shift(left, 0.2), .shift(none, 0.25)]),
    [nil, nil, nil, nil, nil],
    "Shift tapped twice with Command held neither captures nor draws")
}
