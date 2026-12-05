import Foundation

public enum Modifier: String, CaseIterable, Codable, Sendable { case shift, option, command, control }

public enum KeyInput: Equatable, Sendable {
  /// `alongside` holds the other modifiers that are down at that moment.
  case modifierDown(Modifier, at: TimeInterval, alongside: Set<Modifier> = [])
  case modifierUp(Modifier, at: TimeInterval)
  /// Any key press, mouse button press or scroll, or a different modifier going down.
  case otherInput(at: TimeInterval)
}

/// Fires when `modifier` is tapped twice: each press shorter than `maxHold`,
/// the second press starting within `maxGap` of the first release, no other input in between,
/// and no other modifier held.
public struct DoubleTapDetector: Sendable {
  public var modifier: Modifier
  public var maxHold: TimeInterval
  public var maxGap: TimeInterval

  private enum Phase {
    case idle
    case firstDown(at: TimeInterval)
    case firstUp(at: TimeInterval)
    case secondDown(at: TimeInterval)
  }
  private var phase = Phase.idle

  public init(modifier: Modifier = .shift, maxHold: TimeInterval = 0.25, maxGap: TimeInterval = 0.35) {
    self.modifier = modifier; self.maxHold = maxHold; self.maxGap = maxGap
  }

  /// Returns true exactly on the release that completes a double tap.
  public mutating func feed(_ input: KeyInput) -> Bool {
    switch input {
    case .otherInput:
      phase = .idle
    case .modifierDown(let key, let time, let alongside):
      guard key == modifier, alongside.isEmpty else { phase = .idle; break }
      if case .firstUp(let releasedAt) = phase, time - releasedAt <= maxGap {
        phase = .secondDown(at: time)
      } else {
        phase = .firstDown(at: time)
      }
    case .modifierUp(let key, let time):
      guard key == modifier else { break }
      switch phase {
      case .firstDown(let pressedAt) where time - pressedAt <= maxHold:
        phase = .firstUp(at: time)
      case .secondDown(let pressedAt) where time - pressedAt <= maxHold:
        phase = .idle
        return true
      default:
        phase = .idle
      }
    }
    return false
  }
}

/// Which Shift keys are down after a modifier change, read from the device-dependent event flags.
public struct ShiftKeys: Equatable, Sendable {
  public var left: Bool
  public var right: Bool

  public init(left: Bool, right: Bool) { self.left = left; self.right = right }

  public static let none = ShiftKeys(left: false, right: false)
  public var both: Bool { left && right }
  public var any: Bool { left || right }
}

public enum ShiftChordInput: Equatable, Sendable {
  /// `alongside` holds the modifiers other than Shift that are down.
  case shifts(ShiftKeys, at: TimeInterval, alongside: Set<Modifier> = [])
  /// Any key press, mouse button press or scroll.
  case otherInput(at: TimeInterval)
}

/// What a chord of both Shift keys was pressed with.
public enum ShiftChord: Equatable, Sendable { case plain, withCommand }

/// Fires when both Shift keys go down together: the second within `maxSkew` of the first, with no other input in
/// between and no modifier but Command held. Fires once per chord, on the second press, as `.plain`, or as
/// `.withCommand` when Command is held at that moment. Any other modifier spoils the chord.
public struct ShiftChordDetector: Sendable {
  public var maxSkew: TimeInterval

  private enum Phase {
    case idle
    case oneDown(at: TimeInterval)
    /// Fired or spoiled. Waits for both keys to come up.
    case spent
  }
  private var phase = Phase.idle

  public init(maxSkew: TimeInterval = 0.3) { self.maxSkew = maxSkew }

  public mutating func feed(_ input: ShiftChordInput) -> ShiftChord? {
    switch input {
    case .otherInput:
      if case .oneDown = phase { phase = .spent }
    case .shifts(let keys, let time, let alongside):
      guard keys.any else { phase = .idle; break }
      guard alongside.isSubset(of: [.command]) else { phase = .spent; break }
      switch phase {
      case .idle:
        phase = keys.both ? .spent : .oneDown(at: time)
      case .oneDown(let firstAt) where keys.both:
        phase = .spent
        guard time - firstAt <= maxSkew else { return nil }
        return alongside.isEmpty ? .plain : .withCommand
      case .oneDown, .spent:
        break
      }
    }
    return nil
  }
}

/// `commandBothShifts` is both Shift keys together with Command held. It never reads as `bothShifts` or a double tap.
public enum KeyGesture: Equatable, Sendable { case doubleTap, commandDoubleTap, bothShifts, commandBothShifts }

extension Modifier {
  /// The modifiers a capture double tap can use. Command is left out because a Command double tap is a gesture of its own.
  public static let captureChoices = allCases.filter { $0 != .command }

  /// The capture modifier a stored setting names. A setting that is missing, unknown or not a capture choice reads as Shift.
  public init(captureSetting: String?) {
    if let stored = captureSetting.flatMap(Modifier.init(rawValue:)), Self.captureChoices.contains(stored) {
      self = stored
    } else {
      self = .shift
    }
  }
}

/// Turns modifier changes into gestures. Every detector sees every event, but a Shift change made while the other
/// Shift is down belongs to the chord, so the double taps see it as other input.
public struct KeyGestures: Sendable {
  public var doubleTap: DoubleTapDetector
  private var commandDoubleTap = DoubleTapDetector(modifier: .command)
  public var chord = ShiftChordDetector()
  private var shifts = ShiftKeys.none

  public init(modifier: Modifier = .shift) { doubleTap = DoubleTapDetector(modifier: modifier) }

  /// `changed` is the modifier whose key moved, `down` the modifiers held afterwards, and `shifts` which Shift keys
  /// are held afterwards.
  public mutating func modifierChanged(
    _ changed: Modifier, down: Set<Modifier>, shifts now: ShiftKeys, at time: TimeInterval
  ) -> KeyGesture? {
    let inChord = changed == .shift && shifts.any && now.any
    shifts = now
    let chorded: KeyGesture? =
      switch chord.feed(.shifts(now, at: time, alongside: down.subtracting([.shift]))) {
      case .plain: .bothShifts
      case .withCommand: .commandBothShifts
      case nil: nil
      }
    let tapped = feedDoubleTaps { watched in
      if inChord { return .otherInput(at: time) }
      let isDown = down.contains(changed)
      if changed == watched {
        return isDown ? .modifierDown(changed, at: time, alongside: down.subtracting([changed])) : .modifierUp(changed, at: time)
      }
      return isDown ? .otherInput(at: time) : nil
    }
    return tapped ?? chorded
  }

  public mutating func otherInput(at time: TimeInterval) -> KeyGesture? {
    _ = chord.feed(.otherInput(at: time))
    return feedDoubleTaps { _ in .otherInput(at: time) }
  }

  /// Feeds each double tap detector what `input` makes of the event for the modifier it watches; nil leaves it as it is.
  private mutating func feedDoubleTaps(_ input: (Modifier) -> KeyInput?) -> KeyGesture? {
    var gesture: KeyGesture?
    if let made = input(doubleTap.modifier), doubleTap.feed(made) { gesture = .doubleTap }
    if let made = input(commandDoubleTap.modifier), commandDoubleTap.feed(made) { gesture = .commandDoubleTap }
    return gesture
  }
}

// MARK: Raw key events

extension Modifier {
  private static let byKeyCode: [Int64: Modifier] = [
    56: .shift, 60: .shift, 58: .option, 61: .option, 55: .command, 54: .command, 59: .control, 62: .control,
  ]

  /// The modifier a virtual key code belongs to, left or right.
  public init?(keyCode: Int64) {
    guard let modifier = Self.byKeyCode[keyCode] else { return nil }
    self = modifier
  }

  /// The device-independent bit of CGEventFlags that is set while this modifier is held.
  public var flagMask: UInt64 {
    switch self {
    case .shift: 0x20000
    case .control: 0x40000
    case .option: 0x80000
    case .command: 0x10_0000
    }
  }
}

extension ShiftKeys {
  /// Reads the device-dependent bits NX_DEVICELSHIFTKEYMASK (0x2) and NX_DEVICERSHIFTKEYMASK (0x4) of CGEventFlags.
  public init(flags: UInt64) {
    self.init(left: flags & 0x2 != 0, right: flags & 0x4 != 0)
  }
}

/// One flagsChanged event as a keyboard sent it, the way scripts/keylog.swift records it: the virtual key code, the
/// raw CGEventFlags, and the event's own timestamp in nanoseconds since boot.
public struct RecordedKey: Equatable, Sendable, Codable {
  public var keyCode: Int64
  public var flags: UInt64
  public var t: UInt64

  public init(keyCode: Int64, flags: UInt64, t: UInt64) {
    self.keyCode = keyCode; self.flags = flags; self.t = t
  }

  /// Reads a keylog file: one JSON object per line. Lines that are not events are skipped.
  public static func parse(_ text: String) -> [RecordedKey] {
    text.split(whereSeparator: \.isNewline).compactMap { try? JSONDecoder().decode(RecordedKey.self, from: Data($0.utf8)) }
  }
}

extension KeyGestures {
  /// A flagsChanged event as the key tap receives it. Keys that are not modifiers, such as Caps Lock or fn, are not
  /// gestures and leave the detectors as they are.
  public mutating func flagsChanged(keyCode: Int64, flags: UInt64, at time: TimeInterval) -> KeyGesture? {
    guard let changed = Modifier(keyCode: keyCode) else { return nil }
    let down = Set(Modifier.allCases.filter { flags & $0.flagMask != 0 })
    return modifierChanged(changed, down: down, shifts: ShiftKeys(flags: flags), at: time)
  }

  /// Every gesture a recording makes, with the index of the event that made it.
  public static func replay(_ events: [RecordedKey], modifier: Modifier = .shift) -> [(index: Int, gesture: KeyGesture)] {
    var gestures = KeyGestures(modifier: modifier)
    return events.enumerated().compactMap { index, event in
      gestures.flagsChanged(keyCode: event.keyCode, flags: event.flags, at: TimeInterval(event.t) / 1e9).map { (index, $0) }
    }
  }
}
