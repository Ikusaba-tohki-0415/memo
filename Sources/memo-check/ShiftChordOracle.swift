import Foundation
import MemoCore

/// What the chord makes of an event.
enum ChordView {
  case shifts(left: Bool, right: Bool, at: TimeInterval, others: Set<Modifier>)
  case interruption
  case unseen
}

/// Why an event that has both Shifts held does not fire.
enum ChordMiss: Hashable { case late, interrupted, otherModifier, again }

/// An event after which both Shifts are held, and the first Shift press of the chord it belongs to.
struct ChordJudgement {
  let firstPress: Int
  let misses: Set<ChordMiss>
  let withCommand: Bool
  var fires: Bool { misses.isEmpty }
}

/// Judges every event after which both Shifts are held. A chord runs from a Shift press with neither held until both
/// are up again. It fires once, on the press that first has both held, when that press is at most `maxSkew` after the
/// chord's first press, no other input came between them, and from the first press through the second no modifier
/// but Command was held. It carries Command when Command is held at the second press.
func judgeChords(_ views: [ChordView], maxSkew: TimeInterval) -> [Int: ChordJudgement] {
  var first: (index: Int, time: TimeInterval)?
  var spoiled = Set<ChordMiss>()
  var bothSeen = false
  var judged: [Int: ChordJudgement] = [:]
  for (index, view) in views.enumerated() {
    switch view {
    case .unseen: continue
    case .interruption: if first != nil && !bothSeen { spoiled.insert(.interrupted) }
    case .shifts(let left, let right, let time, let others):
      guard left || right else {
        (first, spoiled, bothSeen) = (nil, [], false)
        continue
      }
      let start = first ?? (index, time)
      first = start
      if !bothSeen && !others.isSubset(of: [.command]) { spoiled.insert(.otherModifier) }
      guard left && right else { continue }
      var misses: Set<ChordMiss> = bothSeen ? [.again] : spoiled
      if !bothSeen && time - start.time > maxSkew { misses.insert(.late) }
      bothSeen = true
      judged[index] = ChordJudgement(firstPress: start.index, misses: misses, withCommand: others.contains(.command))
    }
  }
  return judged
}

enum ShiftChordLaw: OracleLaw {
  case fires, skew, spoiled, once

  var text: LawText {
    switch self {
    case .fires:
      LawText(
        statement: "Both Shifts pressed at most maxSkew apart, with nothing between and no modifier but Command held, fire one chord on the second press: withCommand when Command is held then, plain otherwise.",
        authority: "ShiftChordDetector's doc comment; the owner's maxSkew 0.3 s, inclusive ('right then left within maxSkew fires'); 'Command pressed between the two Shifts still makes the Command chord'.",
        limits: "Judges ShiftChordInput as the detector receives it; KeyGesturesOracle covers raw key events.")
    case .skew:
      LawText(
        statement: "A second Shift more than maxSkew after the first fires nothing.",
        authority: "'a second Shift later than maxSkew never fires', and the same for the Command chord; the owner's maxSkew.",
        limits: "Time is the TimeInterval each input carries.")
    case .spoiled:
      LawText(
        statement: "Other input between the two presses, or Option or Control held at any change from the first press through the second, fires nothing.",
        authority: "'typing with one Shift held spoils the chord', 'Option held spoils the chord', 'Command with Option spoils the chord', 'Command with Control spoils the chord'.",
        limits: "Other input after the chord has fired is not judged; it changes nothing the detector reports.")
    case .once:
      LawText(
        statement: "Nothing fires on any other event: one chord per press of both Shifts, and the next only after both have come up.",
        authority: "'both Shifts fire once, on the second press', 'one chord per press of both keys, and the next chord fires after both come up', 'releasing both Shifts clears a spoiled chord'.",
        limits: "Histories never bring both Shifts down in one event; whether that is a chord, no requirement says.")
    }
  }
}

private let none = ShiftKeys.none
private let left = ShiftKeys(left: true, right: false)
private let right = ShiftKeys(left: false, right: true)
private let both = ShiftKeys(left: true, right: true)

enum ShiftChordOracle: Oracle {
  typealias Setup = TimeInterval?
  typealias Action = ShiftChordInput
  typealias Value = ShiftChord?
  typealias Law = ShiftChordLaw

  static let id = "shift-chord"
  static let owns = ["Sources/MemoCore/DoubleTap.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 400

  static func views(_ history: Run) -> [ChordView] {
    history.actions.map { input in
      switch input {
      case .shifts(let keys, let time, let alongside): .shifts(left: keys.left, right: keys.right, at: time, others: alongside)
      case .otherInput: .interruption
      }
    }
  }

  static func judged(_ history: Run) -> [Int: ChordJudgement] {
    judgeChords(views(history), maxSkew: history.setup ?? OwnerTiming.maxSkew)
  }

  static func model(_ history: Run) -> [Expected<ShiftChord?, ShiftChordLaw>] {
    let judged = judged(history)
    return history.actions.indices.map { index in
      guard let judgement = judged[index] else { return Expected(checkpoint: "event \(index)", value: nil, law: .once) }
      let misses = judgement.misses
      let law: ShiftChordLaw =
        if misses.isEmpty { .fires }
        else if !misses.isDisjoint(with: [.interrupted, .otherModifier]) { .spoiled }
        else if misses.contains(.late) { .skew }
        else { .once }
      return Expected(checkpoint: "event \(index)", value: judgement.fires ? (judgement.withCommand ? .withCommand : .plain) : nil, law: law)
    }
  }

  static func drive(_ history: Run, _ observe: (String, ShiftChord?) -> Void) {
    var detector = detector(history.setup)
    for (index, input) in history.actions.enumerated() { observe("event \(index)", detector.feed(input)) }
  }

  static func detector(_ maxSkew: TimeInterval?) -> ShiftChordDetector {
    maxSkew.map(ShiftChordDetector.init(maxSkew:)) ?? ShiftChordDetector()
  }

  static func wellFormed(_ history: Run) -> Bool {
    var held = ShiftKeys.none
    for case .shifts(let keys, _, let alongside) in history.actions {
      if alongside.contains(.shift) || (!held.any && keys.both) { return false }
      held = keys
    }
    return true
  }

  static func generate(_ random: inout Lcg) -> Run {
    let maxSkew = random.next(4) == 0 ? Double(100 + random.next(500)) / 1000 : nil
    var ms = random.next(1000)
    var keys = ShiftKeys.none
    var held = Set<Modifier>()
    var actions: [ShiftChordInput] = []
    for _ in 0..<(2 + random.next(12)) {
      ms += keyDelay(&random, limits: [maxSkew ?? OwnerTiming.maxSkew])
      let time = Double(ms) / 1000
      switch random.next(20) {
      case 0..<6: keys.left.toggle()
      case 6..<12: keys.right.toggle()
      case 12..<15:
        actions.append(.otherInput(at: time))
        continue
      default:
        let modifier = [Modifier.command, .command, .option, .control][random.next(4)]
        if held.remove(modifier) == nil { held.insert(modifier) }
        // A caller may feed only Shift changes, so the detector can see Command appear with the next Shift change.
        if random.next(4) == 0 { continue }
      }
      actions.append(.shifts(keys, at: time, alongside: held))
    }
    return History(setup: maxSkew, actions: actions)
  }

  static var fixed: [FixedHistory<TimeInterval?, ShiftChordInput>] {
    let command: Set<Modifier> = [.command]
    func named(_ name: String, _ actions: [ShiftChordInput]) -> FixedHistory<TimeInterval?, ShiftChordInput> {
      FixedHistory(name: name, history: History(setup: nil, actions: actions))
    }
    return [
      named("both Shifts fire once, on the second press", [.shifts(left, at: 0), .shifts(both, at: 0.05), .shifts(right, at: 0.2), .shifts(none, at: 0.25)]),
      named("right then left within maxSkew fires", [.shifts(right, at: 0), .shifts(both, at: 0.3)]),
      named("a second Shift later than maxSkew never fires", [.shifts(left, at: 0), .shifts(both, at: 0.31)]),
      named("typing with one Shift held spoils the chord", [.shifts(left, at: 0), .otherInput(at: 0.05), .shifts(both, at: 0.1)]),
      named("Option held spoils the chord", [.shifts(left, at: 0, alongside: [.option]), .shifts(both, at: 0.05, alongside: [.option])]),
      named(
        "one chord per press of both keys, and the next chord fires after both come up",
        [
          .shifts(left, at: 0), .shifts(both, at: 0.05), .shifts(left, at: 0.1), .shifts(both, at: 0.15),
          .shifts(none, at: 0.3), .shifts(left, at: 1), .shifts(both, at: 1.05),
        ]),
      named(
        "releasing both Shifts clears a spoiled chord",
        [.shifts(left, at: 0), .otherInput(at: 0.05), .shifts(none, at: 0.1), .shifts(right, at: 0.2), .shifts(both, at: 0.25)]),
      named(
        "Command held while both Shifts go down fires the Command chord once",
        [.shifts(left, at: 0, alongside: command), .shifts(both, at: 0.05, alongside: command), .shifts(right, at: 0.1, alongside: command)]),
      named("the Command chord takes either Shift first", [.shifts(right, at: 0, alongside: command), .shifts(both, at: 0.3, alongside: command)]),
      named(
        "Command pressed between the two Shifts still makes the Command chord",
        [.shifts(left, at: 0), .shifts(left, at: 0.02, alongside: command), .shifts(both, at: 0.05, alongside: command)]),
      named(
        "a second Shift later than maxSkew never fires the Command chord",
        [.shifts(left, at: 0, alongside: command), .shifts(both, at: 0.31, alongside: command)]),
      named(
        "typing between the Shifts spoils the Command chord",
        [.shifts(left, at: 0, alongside: command), .otherInput(at: 0.05), .shifts(both, at: 0.1, alongside: command)]),
      named(
        "Command with Option spoils the chord",
        [.shifts(left, at: 0, alongside: [.command, .option]), .shifts(both, at: 0.05, alongside: [.command, .option])]),
      named(
        "Command with Control spoils the chord",
        [.shifts(left, at: 0, alongside: [.command, .control]), .shifts(both, at: 0.05, alongside: [.command, .control])]),
      named(
        "with Command still held, the next press of both Shifts fires again once both have come up",
        [
          .shifts(left, at: 0, alongside: command), .shifts(both, at: 0.05, alongside: command),
          .shifts(none, at: 0.3, alongside: command), .shifts(left, at: 0.4, alongside: command),
          .shifts(both, at: 0.45, alongside: command),
        ]),
    ]
  }

  static var states: [DeclaredState<TimeInterval?, ShiftChordInput>] {
    typealias Test = (_ judgement: ChordJudgement, _ index: Int, _ history: Run) -> Bool
    func some(_ name: String, _ test: @escaping Test) -> DeclaredState<TimeInterval?, ShiftChordInput> {
      DeclaredState(name: name) { history in judged(history).contains { test($0.value, $0.key, history) } }
    }
    func time(_ history: Run, _ index: Int) -> TimeInterval {
      switch history.actions[index] {
      case .shifts(_, let time, _), .otherInput(let time): time
      }
    }
    return [
      some("a plain chord fires") { judgement, _, _ in judgement.fires && !judgement.withCommand },
      some("a Command chord fires") { judgement, _, _ in judgement.fires && judgement.withCommand },
      some("right Shift first makes a chord") { judgement, _, history in
        guard judgement.fires, case .shifts(let keys, _, _) = history.actions[judgement.firstPress] else { return false }
        return keys.right
      },
      some("the second Shift exactly maxSkew after the first fires") { judgement, index, history in
        judgement.fires && time(history, index) - time(history, judgement.firstPress) == (history.setup ?? OwnerTiming.maxSkew)
      },
      some("only lateness keeps a chord from firing") { judgement, _, _ in judgement.misses == [.late] },
      some("only other input spoils a chord") { judgement, _, _ in judgement.misses == [.interrupted] },
      some("only Option or Control held spoils a chord") { judgement, _, _ in judgement.misses == [.otherModifier] },
      some("Command pressed between the two Shifts makes a Command chord") { judgement, _, history in
        guard judgement.fires, judgement.withCommand, case .shifts(_, _, let alongside) = history.actions[judgement.firstPress] else { return false }
        return !alongside.contains(.command)
      },
      some("both Shifts held again before both came up") { judgement, _, _ in judgement.misses == [.again] },
      some("a chord fires after an earlier one, once both came up") { judgement, index, history in
        judgement.fires && judged(history).contains { $0.key < index && $0.value.fires }
      },
      some("custom maxSkew fires where the owner's would not") { judgement, index, history in
        judgement.fires && history.setup != nil && time(history, index) - time(history, judgement.firstPress) > OwnerTiming.maxSkew
      },
    ]
  }

  static var calibrations: [Calibration<ShiftChordOracle>] {
    func drive(_ history: Run, detector start: ShiftChordDetector, feeding: (ShiftChordInput) -> ShiftChordInput?, resetsOnOneUp: Bool = false, _ observe: (String, ShiftChord?) -> Void) {
      var detector = start
      var bothHeld = false
      for (index, input) in history.actions.enumerated() {
        if case .shifts(let keys, _, _) = input {
          if resetsOnOneUp && bothHeld && keys.any && !keys.both { detector = start }
          bothHeld = keys.both
        }
        observe("event \(index)", feeding(input).flatMap { detector.feed($0) })
      }
    }
    return [
      Calibration(law: .fires, wrong: "a detector that forgets Command", answer: .trace { _, observed in
        observed.map { Observed(checkpoint: $0.checkpoint, value: $0.value.map { _ in .plain }) }
      }),
      Calibration(law: .skew, wrong: "a detector that allows 0.2 s more skew", answer: .driver { history, observe in
        drive(history, detector: ShiftChordDetector(maxSkew: (history.setup ?? OwnerTiming.maxSkew) + 0.2), feeding: { $0 }, observe)
      }),
      Calibration(law: .spoiled, wrong: "a detector that hears neither other input nor Option and Control", answer: .driver { history, observe in
        drive(history, detector: detector(history.setup), feeding: { input in
          guard case .shifts(let keys, let time, let alongside) = input else { return nil }
          return .shifts(keys, at: time, alongside: alongside.intersection([.command]))
        }, observe)
      }),
      Calibration(law: .once, wrong: "a detector that starts over when one Shift of the chord comes up", answer: .driver { history, observe in
        drive(history, detector: detector(history.setup), feeding: { $0 }, resetsOnOneUp: true, observe)
      }),
    ]
  }

  static func describe(_ maxSkew: TimeInterval?) -> String { maxSkew.map { "maxSkew \($0)" } ?? "default maxSkew" }

  static func describe(_ input: ShiftChordInput) -> String {
    switch input {
    case .shifts(let keys, let time, let alongside):
      let held = [keys.left ? "left" : nil, keys.right ? "right" : nil].compactMap { $0 }
      return "Shifts \(held.isEmpty ? "up" : held.joined(separator: "+")) at \(time)"
        + (alongside.isEmpty ? "" : " with \(alongside.map { "\($0)" }.sorted().joined(separator: "+"))")
    case .otherInput(let time): return "other input at \(time)"
    }
  }

  static func show(_ value: ShiftChord?) -> String { value.map { "\($0)" } ?? "nothing" }
}
