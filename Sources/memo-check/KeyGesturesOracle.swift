import Foundation
import MemoCore

/// A key the key tap reports with flagsChanged.
enum Key: CaseIterable {
  case leftShift, rightShift, leftCommand, rightCommand, leftOption, rightOption, leftControl, rightControl
  /// Toggles: each press turns the lock on or off.
  case capsLock
  case function

  /// Apple's virtual key code, kVK_* in Carbon's Events.h.
  var keyCode: Int64 {
    switch self {
    case .leftShift: 56
    case .rightShift: 60
    case .leftCommand: 55
    case .rightCommand: 54
    case .leftOption: 58
    case .rightOption: 61
    case .leftControl: 59
    case .rightControl: 62
    case .capsLock: 57
    case .function: 63
    }
  }

  /// The CGEventFlags bits set while the key is held or locked: the device-independent mask, and for a modifier the
  /// device-dependent NX_DEVICE* bit of its side (IOKit's IOLLEvent.h).
  var flags: UInt64 {
    switch self {
    case .leftShift: 0x20000 | 0x2
    case .rightShift: 0x20000 | 0x4
    case .leftCommand: 0x10_0000 | 0x8
    case .rightCommand: 0x10_0000 | 0x10
    case .leftOption: 0x80000 | 0x20
    case .rightOption: 0x80000 | 0x40
    case .leftControl: 0x40000 | 0x1
    case .rightControl: 0x40000 | 0x2000
    case .capsLock: 0x10000
    case .function: 0x80_0000
    }
  }

  /// The other key of the same modifier.
  var twin: Key? {
    switch self {
    case .leftShift: .rightShift
    case .rightShift: .leftShift
    case .leftCommand: .rightCommand
    case .rightCommand: .leftCommand
    case .leftOption: .rightOption
    case .rightOption: .leftOption
    case .leftControl: .rightControl
    case .rightControl: .leftControl
    case .capsLock, .function: nil
    }
  }

  /// nil for keys the gestures do not know.
  var modifier: Modifier? {
    switch self {
    case .leftShift, .rightShift: .shift
    case .leftCommand, .rightCommand: .command
    case .leftOption, .rightOption: .option
    case .leftControl, .rightControl: .control
    case .capsLock, .function: nil
    }
  }
}

/// `at` is the event's timestamp in nanoseconds since boot, as the key tap receives it.
enum KeyEvent {
  case press(Key, at: UInt64)
  case release(Key, at: UInt64)
  /// A key press, click or scroll.
  case other(at: UInt64)

  var time: UInt64 {
    switch self {
    case .press(_, let time), .release(_, let time), .other(let time): time
    }
  }
}

struct KeySetup {
  /// The stored captureModifier setting.
  var captureSetting: String?
  /// Real key events carry NX_NONCOALSESCEDMASK (0x100); the events the e2e helpers post do not.
  var nonCoalesced: Bool
}

enum KeyGesturesLaw: OracleLaw {
  case captureTap, commandTap, chord, replay

  var text: LawText {
    switch self {
    case .captureTap:
      LawText(
        statement: "doubleTap fires exactly on the releases that complete a double tap of the capture modifier, by the double-tap laws: left and right keys are one modifier, a Shift change made while the other Shift is down is other input, and Caps Lock and fn are nothing. The capture modifier is the stored setting's; a missing or unknown setting, or Command, means Shift.",
        authority: "KeyGestures' and Modifier(captureSetting:)'s doc comments; 'left then right Shift tapped in turn is still a double tap', 'a single Shift tap right after the chord is not a double tap', 'an Option double tap passes through the router', 'a stored Command capture modifier reads as Shift'.",
        limits: "Never holds both keys of Command, Option or Control at once. Judges the gesture, not what MEMO does with it.")
    case .commandTap:
      LawText(
        statement: "commandDoubleTap fires exactly on the releases that complete a double tap of Command, whatever the capture setting: a key, click or Shift between or during the taps breaks it.",
        authority: "KeyGestures' doc comment; 'two quick taps of left Command make one commandDoubleTap, on the second release', 'Command-C then Command-V is not a double tap', 'a Command tap right after the drawing chord is not a double tap', 'with Command stored as the capture modifier, a Command double tap asks and does not capture'.",
        limits: "As captureTap's.")
    case .chord:
      LawText(
        statement: "bothShifts, or commandBothShifts with Command held, fires exactly on the presses that complete a chord, by the chord laws, read from the device-dependent Shift bits; never as a double tap.",
        authority: "KeyGestures' and ShiftChordDetector's doc comments; 'the router reports the chord and no double tap', 'the drawing chord with Command held makes only commandBothShifts', 'Caps Lock on does not stop both Shifts', 'the non-coalesced bit does not change the chord'.",
        limits: "Histories never bring both Shifts down in one event.")
    case .replay:
      LawText(
        statement: "A recording with no other input replays to the same gestures, at the same events, as the live key tap makes.",
        authority: "memo-check --replay's comment: it plays a keylog recording through the gesture detectors MEMO's key tap uses.",
        limits: "Only histories without other input, which a keylog file cannot hold.")
    }
  }
}

private func press(_ key: Key, _ ms: UInt64) -> KeyEvent { .press(key, at: 1_000_000_000 + ms * 1_000_000) }
private func release(_ key: Key, _ ms: UInt64) -> KeyEvent { .release(key, at: 1_000_000_000 + ms * 1_000_000) }
private func other(_ ms: UInt64) -> KeyEvent { .other(at: 1_000_000_000 + ms * 1_000_000) }

/// The router as MEMO's key tap drives it: raw key codes and flags in, gestures out, live and from a recording.
enum KeyGesturesOracle: Oracle {
  typealias Setup = KeySetup
  typealias Action = KeyEvent
  typealias Value = KeyGesture?
  typealias Law = KeyGesturesLaw

  static let id = "key-gestures"
  static let owns = ["Sources/MemoCore/DoubleTap.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 400

  /// The capture modifier a stored setting names: Shift, Option or Control; anything else, Command included, is Shift.
  static func capture(_ setting: String?) -> Modifier {
    ["shift": .shift, "option": .option, "control": .control][setting ?? ""] ?? .shift
  }

  /// What each detector makes of one event.
  struct EventView {
    let capture: TapView
    let command: TapView
    let chord: ChordView
    /// A Shift change made while the other Shift is down.
    let inChord: Bool
  }

  static func views(_ history: Run) -> [EventView] {
    let capture = capture(history.setup.captureSetting)
    var held = Set<Key>()
    return history.actions.map { event in
      let (key, isPress): (Key, Bool)
      switch event {
      case .other: return EventView(capture: .interruption, command: .interruption, chord: .interruption, inChord: false)
      case .press(let pressed, _): (key, isPress) = (pressed, true)
      case .release(let released, _): (key, isPress) = (released, false)
      }
      guard let modifier = key.modifier else { return EventView(capture: .unseen, command: .unseen, chord: .unseen, inChord: false) }
      let time = TimeInterval(event.time) / 1e9
      let inChord = modifier == .shift && key.twin.map(held.contains) == true
      if isPress { held.insert(key) } else { held.remove(key) }
      let down = Set(held.compactMap(\.modifier))
      func tap(_ watched: Modifier) -> TapView {
        if inChord { return .interruption }
        guard modifier == watched else { return isPress ? .interruption : .unseen }
        return isPress ? .press(at: time, alone: down.subtracting([watched]).isEmpty) : .release(at: time)
      }
      return EventView(
        capture: tap(capture), command: tap(.command),
        chord: .shifts(left: held.contains(.leftShift), right: held.contains(.rightShift), at: time, others: down.subtracting([.shift])),
        inChord: inChord)
    }
  }

  struct Judged {
    let views: [EventView]
    let capture: [Int: TapJudgement]
    let command: [Int: TapJudgement]
    let chords: [Int: ChordJudgement]
  }

  static func judged(_ history: Run) -> Judged {
    let views = views(history)
    return Judged(
      views: views,
      capture: judgeTaps(views.map(\.capture), maxHold: OwnerTiming.maxHold, maxGap: OwnerTiming.maxGap),
      command: judgeTaps(views.map(\.command), maxHold: OwnerTiming.maxHold, maxGap: OwnerTiming.maxGap),
      chords: judgeChords(views.map(\.chord), maxSkew: OwnerTiming.maxSkew))
  }

  static func gesture(_ judged: Judged, at index: Int) -> KeyGesture? {
    if judged.capture[index]?.fires == true { return .doubleTap }
    if judged.command[index]?.fires == true { return .commandDoubleTap }
    guard let chord = judged.chords[index], chord.fires else { return nil }
    return chord.withCommand ? .commandBothShifts : .bothShifts
  }

  static func law(of gesture: KeyGesture) -> KeyGesturesLaw {
    switch gesture {
    case .doubleTap: .captureTap
    case .commandDoubleTap: .commandTap
    case .bothShifts, .commandBothShifts: .chord
    }
  }

  static func replays(_ history: Run) -> Bool {
    !history.actions.contains { if case .other = $0 { true } else { false } }
  }

  static func model(_ history: Run) -> [Expected<KeyGesture?, KeyGesturesLaw>] {
    let judged = judged(history)
    let live = history.actions.indices.map { index in
      let gesture = gesture(judged, at: index)
      let law: KeyGesturesLaw =
        if let gesture { law(of: gesture) }
        else if judged.command[index] != nil { .commandTap }
        else if judged.chords[index] != nil { .chord }
        else { .captureTap }
      return Expected(checkpoint: "event \(index)", value: gesture, law: law)
    }
    guard replays(history) else { return live }
    return live + live.indices.map { Expected(checkpoint: "replay \($0)", value: live[$0].value, law: .replay) }
  }

  /// A difference breaks the law of the gesture involved: the one expected, or else the one observed.
  static func broken(_ expected: Expected<KeyGesture?, KeyGesturesLaw>, observed: KeyGesture?) -> KeyGesturesLaw {
    guard expected.law != .replay, let involved = expected.value ?? observed else { return expected.law }
    return law(of: involved)
  }

  /// Each event as the key tap receives it: key code, the flags after the change, and the timestamp. nil for other input.
  static func recording(_ history: Run) -> [RecordedKey?] {
    var held = Set<Key>()
    var locked = false
    return history.actions.map { event in
      let key: Key
      switch event {
      case .other: return nil
      case .press(let pressed, _):
        key = pressed
        if key == .capsLock { locked.toggle() } else { held.insert(key) }
      case .release(let released, _):
        key = released
        held.remove(key)
      }
      let flags = held.reduce(locked ? Key.capsLock.flags : 0) { $0 | $1.flags } | (history.setup.nonCoalesced ? 0x100 : 0)
      return RecordedKey(keyCode: key.keyCode, flags: flags, t: event.time)
    }
  }

  static func drive(_ history: Run, _ observe: (String, KeyGesture?) -> Void) {
    drive(history, capture: Modifier(captureSetting: history.setup.captureSetting), observe)
  }

  static func drive(_ history: Run, capture: Modifier, replayClock: (UInt64) -> UInt64 = { $0 }, _ observe: (String, KeyGesture?) -> Void) {
    let recorded = recording(history)
    var gestures = KeyGestures(modifier: capture)
    for (index, event) in history.actions.enumerated() {
      let made =
        if let key = recorded[index] { gestures.flagsChanged(keyCode: key.keyCode, flags: key.flags, at: TimeInterval(key.t) / 1e9) }
        else { gestures.otherInput(at: TimeInterval(event.time) / 1e9) }
      observe("event \(index)", made)
    }
    guard replays(history) else { return }
    let replayed = KeyGestures.replay(recorded.compactMap { $0 }.map { RecordedKey(keyCode: $0.keyCode, flags: $0.flags, t: replayClock($0.t)) }, modifier: capture)
    for index in history.actions.indices { observe("replay \(index)", replayed.first { $0.index == index }?.gesture) }
  }

  static func wellFormed(_ history: Run) -> Bool {
    var held = Set<Key>()
    for event in history.actions {
      switch event {
      case .press(.capsLock, _), .other: continue
      case .press(let key, _):
        let twinHeld = key.modifier != .shift && key.twin.map(held.contains) == true
        if twinHeld || !held.insert(key).inserted { return false }
      case .release(let key, _):
        if held.remove(key) == nil { return false }
      }
    }
    return true
  }

  static func generate(_ random: inout Lcg) -> Run {
    let settings: [String?] = [nil, nil, "shift", "option", "control", "command", "hyper"]
    let setup = KeySetup(captureSetting: settings[random.next(settings.count)], nonCoalesced: random.next(2) == 0)
    let captureKeys: [Key] =
      switch capture(setup.captureSetting) {
      case .option: [.leftOption, .rightOption]
      case .control: [.leftControl, .rightControl]
      default: []
      }
    let tapped: [Key] = [.leftShift, .rightShift, .leftShift, .rightShift, .leftCommand, .rightCommand] + captureKeys + captureKeys
    let moved: [Key] = [.leftShift, .rightShift, .leftShift, .rightShift, .leftCommand, .rightCommand, .leftOption, .rightOption, .leftControl, .rightControl]
    let quiet = random.next(3) == 0
    let limits = [OwnerTiming.maxHold, OwnerTiming.maxGap, OwnerTiming.maxSkew]
    var ms = UInt64(random.next(1000))
    var held = Set<Key>()
    var events: [KeyEvent] = []
    func toggle(_ key: Key) {
      let at = 1_000_000_000 + ms * 1_000_000
      if key == .capsLock {
        events.append(.press(key, at: at))
      } else if held.remove(key) != nil {
        events.append(.release(key, at: at))
      } else if key.modifier != .shift, let twin = key.twin, held.remove(twin) != nil {
        events.append(.release(twin, at: at))
      } else {
        held.insert(key)
        events.append(.press(key, at: at))
      }
    }
    for _ in 0..<(2 + random.next(10)) {
      ms += UInt64(keyDelay(&random, limits: limits))
      switch random.next(20) {
      case 0..<7:
        let key = tapped[random.next(tapped.count)]
        toggle(key)
        ms += UInt64(keyDelay(&random, limits: limits))
        toggle(key)
      case 7..<10:
        let order: [Key] = random.next(2) == 0 ? [.leftShift, .rightShift] : [.rightShift, .leftShift]
        for key in order + (random.next(2) == 0 ? order : order.reversed()) {
          toggle(key)
          ms += UInt64(random.next(4) == 0 ? keyDelay(&random, limits: limits) : 5 + random.next(60))
        }
      case 10..<15: toggle(moved[random.next(moved.count)])
      case 15..<18: if !quiet { events.append(.other(at: 1_000_000_000 + ms * 1_000_000)) }
      default: toggle([.capsLock, .function][random.next(2)])
      }
    }
    return History(setup: setup, actions: events)
  }

  static var fixed: [FixedHistory<KeySetup, KeyEvent>] {
    func named(_ name: String, _ events: [KeyEvent], setting: String? = nil, nonCoalesced: Bool = false) -> FixedHistory<KeySetup, KeyEvent> {
      FixedHistory(name: name, history: History(setup: KeySetup(captureSetting: setting, nonCoalesced: nonCoalesced), actions: events))
    }
    /// Events 40 ms apart from 1 s, as the e2e helpers post them.
    func posted(_ events: [(Key, Bool)], every gap: UInt64 = 40) -> [KeyEvent] {
      events.enumerated().map { index, event in event.1 ? press(event.0, UInt64(index) * gap) : release(event.0, UInt64(index) * gap) }
    }
    let shiftTwice = [press(.leftShift, 0), release(.leftShift, 80), press(.leftShift, 200), release(.leftShift, 280)]
    return [
      // What tests/e2e/e2e-panel-helper.swift posts for both Shifts.
      named(
        "the e2e's both-Shift events make one bothShifts, on the second press",
        posted([(.leftShift, true), (.rightShift, true), (.leftShift, false), (.rightShift, false)])),
      named(
        "the non-coalesced bit does not change the chord",
        posted([(.leftShift, true), (.rightShift, true), (.rightShift, false), (.leftShift, false)]), nonCoalesced: true),
      named(
        "right Shift first works the same",
        posted([(.rightShift, true), (.leftShift, true), (.leftShift, false), (.rightShift, false)]), nonCoalesced: true),
      named(
        "Command held with both Shifts makes commandBothShifts",
        posted([(.leftCommand, true), (.leftShift, true), (.rightShift, true), (.leftShift, false), (.rightShift, false), (.leftCommand, false)]),
        nonCoalesced: true),
      named(
        "two taps of left Shift make a double tap on the second release",
        posted([(.leftShift, true), (.leftShift, false), (.leftShift, true), (.leftShift, false)], every: 100), nonCoalesced: true),
      named(
        "Caps Lock on does not stop both Shifts",
        posted([(.capsLock, true), (.leftShift, true), (.rightShift, true), (.leftShift, false), (.rightShift, false)])),
      named(
        "the router reports the chord and no double tap",
        [press(.leftShift, 0), press(.rightShift, 40), release(.leftShift, 100), release(.rightShift, 130)]),
      named(
        "a single Shift tap right after the chord is not a double tap",
        [
          press(.leftShift, 0), press(.rightShift, 40), release(.leftShift, 100), release(.rightShift, 130),
          press(.leftShift, 200), release(.leftShift, 250),
        ]),
      named(
        "left then right Shift tapped in turn is still a double tap",
        [press(.leftShift, 0), release(.leftShift, 100), press(.rightShift, 200), release(.rightShift, 300)]),
      named(
        "other input still breaks a double tap through the router",
        [press(.leftShift, 0), release(.leftShift, 100), press(.leftShift, 200), other(250), release(.leftShift, 300)]),
      named(
        "an Option double tap passes through the router",
        [press(.leftOption, 0), release(.leftOption, 100), press(.leftOption, 200), release(.leftOption, 300)], setting: "option"),
      named(
        "a Shift chord between Option taps opens the panel and breaks the Option double tap",
        [
          press(.leftOption, 0), release(.leftOption, 100), press(.leftShift, 150), press(.rightShift, 180),
          release(.leftShift, 220), release(.rightShift, 220), press(.leftOption, 250), release(.leftOption, 300),
        ],
        setting: "option"),
      named(
        "the router reports the Command chord once, and neither the panel chord nor a double tap",
        [
          press(.leftCommand, 0), press(.leftShift, 100), press(.rightShift, 140), release(.leftShift, 200),
          release(.rightShift, 250), release(.leftCommand, 300),
        ]),
      named(
        "Shift taps with Command held after the chord are not a double tap",
        [
          press(.leftCommand, 0), press(.leftShift, 100), press(.rightShift, 140), release(.rightShift, 200),
          release(.leftShift, 200), press(.leftShift, 250), release(.leftShift, 300), press(.leftShift, 350),
          release(.leftShift, 400), release(.leftCommand, 450),
        ]),
      named(
        "Command pressed after both Shifts leaves the panel chord as it was",
        [press(.leftShift, 0), press(.rightShift, 40), press(.leftCommand, 100), release(.leftShift, 150), release(.rightShift, 150), release(.leftCommand, 200)]),
      named(
        "a Command tap just before the Command chord draws and does not ask",
        [
          press(.leftCommand, 0), release(.leftCommand, 100), press(.leftCommand, 200), press(.leftShift, 250),
          press(.rightShift, 280), release(.leftShift, 350), release(.rightShift, 350), release(.leftCommand, 400),
        ]),
      named(
        "Shift tapped twice with Command held neither captures nor draws",
        [press(.leftCommand, 0), press(.leftShift, 100), release(.leftShift, 150), press(.leftShift, 200), release(.leftShift, 250)]),
      named(
        "two quick taps of left Command make one commandDoubleTap, on the second release",
        [press(.leftCommand, 0), release(.leftCommand, 80), press(.leftCommand, 200), release(.leftCommand, 280)]),
      named(
        "right Command works the same",
        [press(.rightCommand, 0), release(.rightCommand, 80), press(.rightCommand, 200), release(.rightCommand, 280)]),
      named(
        "left then right Command tapped in turn is a commandDoubleTap",
        [press(.leftCommand, 0), release(.leftCommand, 80), press(.rightCommand, 200), release(.rightCommand, 280)]),
      named("a Shift double tap still captures and is not a commandDoubleTap", shiftTwice),
      named(
        "Command-C then Command-V is not a double tap",
        [press(.leftCommand, 0), other(40), release(.leftCommand, 90), press(.leftCommand, 200), other(240), release(.leftCommand, 290)]),
      named(
        "a Command-click before a Command tap is not a double tap",
        [press(.leftCommand, 0), other(50), release(.leftCommand, 100), press(.leftCommand, 200), release(.leftCommand, 260)]),
      named(
        "two Command-Tab flicks whose Tab the key tap sees are not a double tap",
        [press(.leftCommand, 0), other(30), release(.leftCommand, 120), press(.leftCommand, 300), other(330), release(.leftCommand, 420)]),
      named(
        "the drawing chord with Command held makes only commandBothShifts",
        [
          press(.leftCommand, 0), press(.leftShift, 100), press(.rightShift, 150), release(.leftShift, 250),
          release(.rightShift, 260), release(.leftCommand, 300),
        ]),
      named(
        "a Command tap right after the drawing chord is not a double tap",
        [
          press(.leftCommand, 0), press(.leftShift, 40), press(.rightShift, 60), release(.leftShift, 120),
          release(.rightShift, 130), release(.leftCommand, 160), press(.leftCommand, 250), release(.leftCommand, 320),
        ]),
      named(
        "a long second Command press is not a double tap",
        [press(.leftCommand, 0), release(.leftCommand, 80), press(.leftCommand, 200), release(.leftCommand, 500)]),
      named(
        "Shift and Command tapped together twice make neither double tap",
        [
          press(.leftShift, 0), press(.leftCommand, 10), release(.leftCommand, 80), release(.leftShift, 90),
          press(.leftShift, 200), press(.leftCommand, 210), release(.leftCommand, 280), release(.leftShift, 290),
        ]),
      named(
        "with Command stored as the capture modifier, a Command double tap asks and does not capture",
        [press(.leftCommand, 0), release(.leftCommand, 80), press(.leftCommand, 200), release(.leftCommand, 280)], setting: "command"),
      named("a stored Command capture modifier reads as Shift", shiftTwice, setting: "command"),
      named(
        "a stored Option capture modifier reads as Option",
        [press(.leftOption, 0), release(.leftOption, 80), press(.leftOption, 200), release(.leftOption, 280)] + shiftTwice.map(later),
        setting: "option"),
      named("no stored capture modifier reads as Shift", shiftTwice, setting: nil),
      named("an unknown stored capture modifier reads as Shift", shiftTwice, setting: "hyper"),
    ]
  }

  private static func later(_ event: KeyEvent) -> KeyEvent {
    let second: UInt64 = 1_000_000_000
    switch event {
    case .press(let key, let time): return .press(key, at: time + second)
    case .release(let key, let time): return .release(key, at: time + second)
    case .other(let time): return .other(at: time + second)
    }
  }

  static var states: [DeclaredState<KeySetup, KeyEvent>] {
    func some(_ name: String, _ test: @escaping (Judged, Run) -> Bool) -> DeclaredState<KeySetup, KeyEvent> {
      DeclaredState(name: name) { history in test(judged(history), history) }
    }
    func fires(_ gesture: KeyGesture, _ judged: Judged, _ history: Run) -> Bool {
      history.actions.indices.contains { self.gesture(judged, at: $0) == gesture }
    }
    func key(_ history: Run, _ index: Int) -> Key? {
      switch history.actions[index] {
      case .press(let key, _), .release(let key, _): key
      case .other: nil
      }
    }
    func doubleTap(withSetting setting: String?, tapping modifier: Modifier) -> DeclaredState<KeySetup, KeyEvent> {
      some("a \(modifier) doubleTap fires with \(setting.map { "'\($0)'" } ?? "no setting") stored") { judged, history in
        history.setup.captureSetting == setting && judged.capture.contains { index, judgement in
          judgement.fires && key(history, index)?.modifier == modifier
        }
      }
    }
    /// Whether something in `range` of the history passes `test`.
    func within(_ history: Run, _ range: ClosedRange<Int>, _ test: (KeyEvent) -> Bool) -> Bool { history.actions[range].contains(where: test) }
    let lockOrFunction = { (event: KeyEvent) -> Bool in
      switch event {
      case .press(.capsLock, _), .press(.function, _), .release(.function, _): true
      default: false
      }
    }
    return [
      doubleTap(withSetting: nil, tapping: .shift),
      doubleTap(withSetting: "command", tapping: .shift),
      doubleTap(withSetting: "hyper", tapping: .shift),
      doubleTap(withSetting: "option", tapping: .option),
      doubleTap(withSetting: "control", tapping: .control),
      some("left then right Shift make a doubleTap") { judged, history in
        judged.capture.contains { index, judgement in
          guard judgement.fires, let pair = judgement.pair else { return false }
          return key(history, pair.firstDown) != key(history, index) && key(history, index)?.modifier == .shift
        }
      },
      some("a commandDoubleTap fires") { judged, history in fires(.commandDoubleTap, judged, history) },
      some("left then right Command make a commandDoubleTap") { judged, history in
        judged.command.contains { index, judgement in
          guard judgement.fires, let pair = judgement.pair else { return false }
          return key(history, pair.firstDown) != key(history, index)
        }
      },
      some("Shift held at a Command press is all that keeps a Command pair from firing") { judged, _ in
        judged.command.values.contains { $0.misses == [.notAlone] }
      },
      some("bothShifts fires") { judged, history in fires(.bothShifts, judged, history) },
      some("commandBothShifts fires") { judged, history in fires(.commandBothShifts, judged, history) },
      some("a Shift change made while the other Shift is down is all that breaks a capture pair") { judged, history in
        judged.capture.contains { index, judgement in
          guard judgement.misses == [.interrupted], let pair = judgement.pair else { return false }
          return judged.views[pair.firstDown...index].contains(where: \.inChord)
            && !within(history, pair.firstDown...index) { if case .other = $0 { true } else { false } }
        }
      },
      some("Caps Lock or fn changes inside a double tap that fires") { judged, history in
        (judged.capture.merging(judged.command) { first, _ in first }).contains { index, judgement in
          guard judgement.fires, let pair = judgement.pair else { return false }
          return within(history, pair.firstDown...index, lockOrFunction)
        }
      },
      some("Caps Lock or fn changes inside a chord that fires") { judged, history in
        judged.chords.contains { index, judgement in judgement.fires && within(history, judgement.firstPress...index, lockOrFunction) }
      },
      some("a recording with no other input replays a gesture") { judged, history in
        replays(history) && history.actions.indices.contains { gesture(judged, at: $0) != nil }
      },
      some("a gesture fires with the non-coalesced bit set") { judged, history in
        history.setup.nonCoalesced && history.actions.indices.contains { gesture(judged, at: $0) != nil }
      },
    ]
  }

  static var calibrations: [Calibration<KeyGesturesOracle>] {
    func swapped(_ from: KeyGesture, _ to: KeyGesture) -> Calibration<KeyGesturesOracle>.Wrong {
      .trace { _, observed in observed.map { Observed(checkpoint: $0.checkpoint, value: $0.value == from ? to : $0.value) } }
    }
    return [
      Calibration(law: .captureTap, wrong: "a key tap that ignores the stored setting", answer: .driver { history, observe in
        drive(history, capture: .shift, observe)
      }),
      Calibration(law: .commandTap, wrong: "a router that sends a Command double tap to capture", answer: swapped(.commandDoubleTap, .doubleTap)),
      Calibration(law: .chord, wrong: "a router that forgets Command at the chord", answer: swapped(.commandBothShifts, .bothShifts)),
      Calibration(law: .replay, wrong: "a replay that reads timestamps as microseconds", answer: .driver { history, observe in
        drive(history, capture: Modifier(captureSetting: history.setup.captureSetting), replayClock: { $0 / 1000 }, observe)
      }),
    ]
  }

  static func describe(_ setup: KeySetup) -> String {
    "capture setting \(setup.captureSetting.map { "'\($0)'" } ?? "missing")" + (setup.nonCoalesced ? ", non-coalesced bit set" : "")
  }

  static func describe(_ event: KeyEvent) -> String {
    let ms = { (time: UInt64) in "\(Double(time) / 1e6) ms" }
    switch event {
    case .press(let key, let time): return "\(key) down at \(ms(time))"
    case .release(let key, let time): return "\(key) up at \(ms(time))"
    case .other(let time): return "other input at \(ms(time))"
    }
  }

  static func show(_ value: KeyGesture?) -> String { value.map { "\($0)" } ?? "nothing" }
}

/// Facts with no history to vary, so no oracle: the choices the settings window offers, and a keylog file's format.
func checkKeyGestureExamples() {
  expectEqual(Modifier.captureChoices.contains(.command), false, "Command is not offered as the capture modifier")
  let text = "{\"keyCode\":56,\"flags\":131330,\"t\":5}\nnot an event\n{\"keyCode\":60,\"flags\":131334,\"t\":6}\n"
  expectEqual(RecordedKey.parse(text).map(\.keyCode), [56, 60], "a keylog file reads one event per line and skips the rest")
}
