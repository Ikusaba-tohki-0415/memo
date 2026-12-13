import Foundation
import MemoCore

/// The owner's timing, as MemoCore's detectors default to it. A change there must change these too, on purpose.
enum OwnerTiming {
  static let maxHold: TimeInterval = 0.25
  static let maxGap: TimeInterval = 0.35
  static let maxSkew: TimeInterval = 0.3
}

/// What a double tap of one watched modifier makes of an event.
enum TapView {
  case press(at: TimeInterval, alone: Bool)
  case release(at: TimeInterval)
  /// A key, click or scroll, or another modifier going down.
  case interruption
  /// Another modifier going up.
  case unseen
}

/// Why a release does not complete a double tap.
enum TapMiss: Hashable { case interrupted, notAlone, slowHold, lateSecond, tapUsed, noPair }

/// A release of the watched modifier, and the press, release and press before it that it would complete.
struct TapJudgement {
  let pair: (firstDown: Int, firstUp: Int, secondDown: Int)?
  let misses: Set<TapMiss>
  var fires: Bool { misses.isEmpty }
}

/// Judges every release. It completes a double tap when the watched events before it, other input set aside, are a
/// press, a release and a press; each tap is held at most `maxHold`; the second press starts at most `maxGap` after the
/// first release; nothing interrupts them; neither press has another modifier held; and the first tap did not already
/// finish a double tap.
func judgeTaps(_ views: [TapView], maxHold: TimeInterval, maxGap: TimeInterval) -> [Int: TapJudgement] {
  func watchedBefore(_ index: Int) -> (index: Int, interrupted: Bool)? {
    var interrupted = false
    for earlier in stride(from: index - 1, through: 0, by: -1) {
      switch views[earlier] {
      case .press, .release: return (earlier, interrupted)
      case .interruption: interrupted = true
      case .unseen: continue
      }
    }
    return nil
  }
  var judged: [Int: TapJudgement] = [:]
  for (index, view) in views.enumerated() {
    guard case .release(let secondUp) = view else { continue }
    guard let p2 = watchedBefore(index), case .press(let secondDown, let secondAlone) = views[p2.index],
      let r1 = watchedBefore(p2.index), case .release(let firstUp) = views[r1.index],
      let p1 = watchedBefore(r1.index), case .press(let firstDown, let firstAlone) = views[p1.index]
    else {
      judged[index] = TapJudgement(pair: nil, misses: [.noPair])
      continue
    }
    var misses = Set<TapMiss>()
    if p1.interrupted || r1.interrupted || p2.interrupted { misses.insert(.interrupted) }
    if !firstAlone || !secondAlone { misses.insert(.notAlone) }
    if firstUp - firstDown > maxHold || secondUp - secondDown > maxHold { misses.insert(.slowHold) }
    if secondDown - firstUp > maxGap { misses.insert(.lateSecond) }
    if judged[r1.index]?.fires == true { misses.insert(.tapUsed) }
    judged[index] = TapJudgement(pair: (p1.index, r1.index, p2.index), misses: misses)
  }
  return judged
}

/// A delay in milliseconds: mostly quick, and often at or just past one of `limits`, where the laws change answer.
func keyDelay(_ random: inout Lcg, limits: [TimeInterval]) -> Int {
  switch random.next(10) {
  case 0..<4: return 5 + random.next(120)
  case 4..<7:
    let limit = Int((limits[random.next(limits.count)] * 1000).rounded())
    return limit + [-1, 0, 0, 1, random.next(41) - 20][random.next(5)]
  case 7..<9: return 120 + random.next(220)
  default: return 400 + random.next(600)
  }
}

enum DoubleTapLaw: OracleLaw {
  case completes, hold, gap, interrupted, alone, onlyCompletion

  var text: LawText {
    switch self {
    case .completes:
      LawText(
        statement: "Two taps of the watched modifier fire once, on the second release, when each is held at most maxHold and the second press starts at most maxGap after the first release.",
        authority: "DoubleTapDetector's doc comment; the owner's maxHold 0.25 s and maxGap 0.35 s, inclusive ('hold and gap exactly at the limits still count'); custom limits honored.",
        limits: "Judges KeyInput as the detector receives it, not raw key events; KeyGesturesOracle covers those.")
    case .hold:
      LawText(
        statement: "A press held longer than maxHold is not a tap, so no pair it is part of fires.",
        authority: "'slow first hold never fires', 'slow second hold never fires'; the owner's maxHold.",
        limits: "Time is the TimeInterval each input carries; how late an event reaches the detector is not judged here.")
    case .gap:
      LawText(
        statement: "A second press more than maxGap after the first release does not complete the pair; its tap may start the next one.",
        authority: "'gap longer than maxGap never fires', 'after a too-late second tap, that tap counts as the first of a new pair'; the owner's maxGap.",
        limits: "None beyond completes'.")
    case .interrupted:
      LawText(
        statement: "Other input, or another modifier going down, anywhere from the first press to the second release cancels the pair; another modifier going up does not.",
        authority: "KeyInput.otherInput's doc comment; 'typing Shift+A twice never fires', 'a key between the two taps cancels the pair', 'a different modifier going down between taps cancels the pair', 'releasing an unrelated modifier does not cancel the pair'.",
        limits: "Which real events count as other input is the router's business, judged by KeyGesturesOracle.")
    case .alone:
      LawText(
        statement: "A press made while another modifier is held is not a tap.",
        authority: "DoubleTapDetector's doc comment ('no other modifier held'); 'Command held through both Shift taps never fires', 'Command held on the second Shift tap only never fires', 'a Command detector ignores taps made with Shift held'.",
        limits: "Reads the alongside set as given; whether it matches the keys really held is the router's business.")
    case .onlyCompletion:
      LawText(
        statement: "Nothing fires on any other event: a press, other input, another modifier, a release that closes no pair, or a pair whose first tap already finished a double tap.",
        authority: "'Returns true exactly on the release that completes a double tap'; 'a third tap starts over, and the fourth completes a new pair'; 'a stray release after firing does not fire again'; 'input after a fired double tap starts over'.",
        limits: "Histories never press the watched modifier twice without a release between.")
    }
  }
}

struct DoubleTapSetup {
  var modifier: Modifier
  /// nil keeps the detector's defaults, which the model reads as the owner's timing.
  var timing: (maxHold: TimeInterval, maxGap: TimeInterval)?
}

private func down(_ time: Double, _ key: Modifier = .shift, alongside: Set<Modifier> = []) -> KeyInput {
  .modifierDown(key, at: time, alongside: alongside)
}
private func up(_ time: Double, _ key: Modifier = .shift) -> KeyInput { .modifierUp(key, at: time) }
private func other(_ time: Double) -> KeyInput { .otherInput(at: time) }

enum DoubleTapOracle: Oracle {
  typealias Setup = DoubleTapSetup
  typealias Action = KeyInput
  typealias Value = Bool
  typealias Law = DoubleTapLaw

  static let id = "double-tap"
  static let owns = ["Sources/MemoCore/DoubleTap.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 400

  static func limits(_ setup: DoubleTapSetup) -> (maxHold: TimeInterval, maxGap: TimeInterval) {
    setup.timing ?? (OwnerTiming.maxHold, OwnerTiming.maxGap)
  }

  static func views(_ history: Run) -> [TapView] {
    let watched = history.setup.modifier
    return history.actions.map { input in
      switch input {
      case .otherInput: .interruption
      case .modifierDown(let key, let time, let alongside): key == watched ? .press(at: time, alone: alongside.isEmpty) : .interruption
      case .modifierUp(let key, let time): key == watched ? .release(at: time) : .unseen
      }
    }
  }

  static func judged(_ history: Run) -> [Int: TapJudgement] {
    let timing = limits(history.setup)
    return judgeTaps(views(history), maxHold: timing.maxHold, maxGap: timing.maxGap)
  }

  static func law(_ judgement: TapJudgement?) -> DoubleTapLaw {
    guard let judgement else { return .onlyCompletion }
    let misses = judgement.misses
    if misses.isEmpty { return .completes }
    if misses.contains(.interrupted) { return .interrupted }
    if misses.contains(.notAlone) { return .alone }
    if misses.contains(.slowHold) { return .hold }
    if misses.contains(.lateSecond) { return .gap }
    return .onlyCompletion
  }

  static func model(_ history: Run) -> [Expected<Bool, DoubleTapLaw>] {
    let judged = judged(history)
    return history.actions.indices.map { index in
      Expected(checkpoint: "event \(index)", value: judged[index]?.fires ?? false, law: law(judged[index]))
    }
  }

  static func drive(_ history: Run, _ observe: (String, Bool) -> Void) {
    drive(history, detector: detector(history.setup), observe)
  }

  static func detector(_ setup: DoubleTapSetup) -> DoubleTapDetector {
    guard let timing = setup.timing else { return DoubleTapDetector(modifier: setup.modifier) }
    return DoubleTapDetector(modifier: setup.modifier, maxHold: timing.maxHold, maxGap: timing.maxGap)
  }

  static func drive(_ history: Run, detector: DoubleTapDetector, feeding: (KeyInput) -> KeyInput? = { $0 }, _ observe: (String, Bool) -> Void) {
    var detector = detector
    for (index, input) in history.actions.enumerated() {
      observe("event \(index)", feeding(input).map { detector.feed($0) } ?? false)
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    var down = false
    for input in history.actions {
      switch input {
      case .modifierDown(let key, _, _) where key == history.setup.modifier:
        if down { return false }
        down = true
      case .modifierUp(let key, _) where key == history.setup.modifier: down = false
      default: continue
      }
    }
    return true
  }

  static func generate(_ random: inout Lcg) -> Run {
    let watched = random.next(3) == 0 ? Modifier.allCases[random.next(4)] : .shift
    let others = Modifier.allCases.filter { $0 != watched }
    let timing = random.next(4) == 0 ? (maxHold: Double(100 + random.next(400)) / 1000, maxGap: Double(100 + random.next(500)) / 1000) : nil
    let setup = DoubleTapSetup(modifier: watched, timing: timing)
    let limit = limits(setup)
    var ms = random.next(1000)
    var held = Set<Modifier>()
    var actions: [KeyInput] = []
    func move(_ key: Modifier, at time: TimeInterval, extra: Modifier? = nil) {
      if held.remove(key) != nil {
        actions.append(.modifierUp(key, at: time))
      } else {
        actions.append(.modifierDown(key, at: time, alongside: held.union(extra.map { [$0] } ?? [])))
        held.insert(key)
      }
    }
    for _ in 0..<(2 + random.next(10)) {
      ms += keyDelay(&random, limits: [limit.maxHold, limit.maxGap])
      let extra = random.next(10) == 0 ? others[random.next(others.count)] : nil
      switch random.next(20) {
      case 0..<8 where !held.contains(watched):
        move(watched, at: Double(ms) / 1000, extra: extra)
        ms += keyDelay(&random, limits: [limit.maxHold, limit.maxGap])
        move(watched, at: Double(ms) / 1000)
      case 0..<11: move(watched, at: Double(ms) / 1000, extra: extra)
      case 11..<14: actions.append(.otherInput(at: Double(ms) / 1000))
      case 14..<18: move(others[random.next(others.count)], at: Double(ms) / 1000)
      default:
        // A release whose press the detector never saw, as when MEMO starts with a key held.
        let key = Modifier.allCases[random.next(4)]
        if !held.contains(key) { actions.append(.modifierUp(key, at: Double(ms) / 1000)) }
      }
    }
    return History(setup: setup, actions: actions)
  }

  static var fixed: [FixedHistory<DoubleTapSetup, KeyInput>] {
    let shift = DoubleTapSetup(modifier: .shift)
    func named(_ name: String, _ actions: [KeyInput], _ setup: DoubleTapSetup? = nil) -> FixedHistory<DoubleTapSetup, KeyInput> {
      FixedHistory(name: name, history: History(setup: setup ?? shift, actions: actions))
    }
    let scrollBurst = { (start: Double) -> [KeyInput] in (1...12).map { other(start + Double($0) * 0.01) } }
    return [
      named("double tap fires on the second release only", [down(0), up(0.1), down(0.2), up(0.3)]),
      named("hold and gap exactly at the limits still count", [down(0), up(0.25), down(0.6), up(0.85)]),
      named("slow first hold never fires", [down(0), up(0.5), down(0.6), up(0.7)]),
      named("slow second hold never fires", [down(0), up(0.1), down(0.2), up(0.6)]),
      named("gap longer than maxGap never fires", [down(0), up(0.1), down(0.6), up(0.7)]),
      named("after a too-late second tap, that tap counts as the first of a new pair", [down(0), up(0.1), down(0.6), up(0.7), down(0.8), up(0.9)]),
      named("typing Shift+A, or Shift+click, twice never fires", [down(0), other(0.05), up(0.1), down(0.2), other(0.25), up(0.3)]),
      named("a key pressed while the second Shift is held cancels it", [down(0), up(0.1), down(0.2), other(0.22), up(0.3)]),
      named("a key or click between the two taps cancels the pair", [down(0), up(0.1), other(0.15), down(0.2), up(0.3)]),
      named("Shift+drag to extend a selection, then one Shift tap, never fires", [down(0), other(0.05), other(0.08), other(0.12), up(0.2), down(0.3), up(0.4)]),
      named("Shift+scroll twice never fires", [down(0)] + scrollBurst(0) + [up(0.2), down(0.3)] + scrollBurst(0.3) + [up(0.45)]),
      named("input after a fired double tap starts over", [down(0), up(0.1), down(0.2), up(0.3), other(0.31), down(0.4), up(0.5)]),
      named("Command held through both Shift taps never fires", [down(0, alongside: [.command]), up(0.1), down(0.2, alongside: [.command]), up(0.3)]),
      named("Control held through both Shift taps never fires", [down(0, alongside: [.control]), up(0.1), down(0.2, alongside: [.control]), up(0.3)]),
      named("Command held on the second Shift tap only never fires", [down(0), up(0.1), down(0.2, alongside: [.command]), up(0.3)]),
      named("Control held on the first Shift tap only never fires", [down(0, alongside: [.control]), up(0.1), down(0.2), up(0.3)]),
      named("Option held through both Shift taps never fires", [down(0, alongside: [.option]), up(0.1), down(0.2, alongside: [.option]), up(0.3)]),
      named("after Command is released, a clean double tap fires again", [down(0, alongside: [.command]), up(0.1), down(0.5), up(0.6), down(0.7), up(0.8)]),
      named(
        "a Command detector ignores taps made with Shift held",
        [down(0, .command, alongside: [.shift]), up(0.1, .command), down(0.2, .command, alongside: [.shift]), up(0.3, .command)],
        DoubleTapSetup(modifier: .command)),
      named("a different modifier going down between taps cancels the pair", [down(0), up(0.1), down(0.2, .command), up(0.25, .command), down(0.3), up(0.4)]),
      named("releasing an unrelated modifier does not cancel the pair", [down(0), up(0.1), up(0.15, .option), down(0.2), up(0.3)]),
      named("a third tap starts over, and the fourth completes a new pair", [down(0), up(0.1), down(0.2), up(0.3), down(0.4), up(0.5), down(0.6), up(0.7)]),
      named("a stray release after firing does not fire again", [down(0), up(0.1), down(0.2), up(0.3), up(0.35)]),
      named("taps of another modifier are ignored by an option detector", [down(0), up(0.1), down(0.2), up(0.3)], DoubleTapSetup(modifier: .option)),
      named(
        "an option detector fires on option taps", [down(0, .option), up(0.1, .option), down(0.2, .option), up(0.3, .option)],
        DoubleTapSetup(modifier: .option)),
      named(
        "custom maxHold and maxGap are honored", [down(0), up(0.4), down(0.5), up(0.8)],
        DoubleTapSetup(modifier: .shift, timing: (maxHold: 0.5, maxGap: 0.5))),
    ]
  }

  /// The holds and the gap of a judged pair, in seconds.
  static func spans(_ judgement: TapJudgement, release: Int, _ history: Run) -> (firstHold: TimeInterval, gap: TimeInterval, secondHold: TimeInterval)? {
    guard let pair = judgement.pair else { return nil }
    let time = { (index: Int) -> TimeInterval in
      switch history.actions[index] {
      case .modifierDown(_, let time, _), .modifierUp(_, let time), .otherInput(let time): time
      }
    }
    return (time(pair.firstUp) - time(pair.firstDown), time(pair.secondDown) - time(pair.firstUp), time(release) - time(pair.secondDown))
  }

  static var states: [DeclaredState<DoubleTapSetup, KeyInput>] {
    typealias Test = (_ judgement: TapJudgement, _ release: Int, _ history: Run) -> Bool
    func some(_ name: String, _ test: @escaping Test) -> DeclaredState<DoubleTapSetup, KeyInput> {
      DeclaredState(name: name) { history in judged(history).contains { test($0.value, $0.key, history) } }
    }
    func between(_ judgement: TapJudgement, _ release: Int, _ history: Run, _ test: (KeyInput) -> Bool) -> Bool {
      guard let pair = judgement.pair else { return false }
      return history.actions[pair.firstDown...release].contains(where: test)
    }
    let isOther = { (input: KeyInput) in if case .otherInput = input { true } else { false } }
    return [
      some("a double tap fires") { judgement, _, _ in judgement.fires },
      some("a double tap fires with a tap held exactly maxHold") { judgement, release, history in
        guard judgement.fires, let spans = spans(judgement, release: release, history) else { return false }
        return [spans.firstHold, spans.secondHold].contains(limits(history.setup).maxHold)
      },
      some("a double tap fires with the second press exactly maxGap after the first release") { judgement, release, history in
        judgement.fires && spans(judgement, release: release, history)?.gap == limits(history.setup).maxGap
      },
      some("only the first tap is held too long") { judgement, release, history in
        judgement.misses == [.slowHold] && spans(judgement, release: release, history).map { $0.firstHold > limits(history.setup).maxHold } == true
      },
      some("only the second tap is held too long") { judgement, release, history in
        judgement.misses == [.slowHold] && spans(judgement, release: release, history).map { $0.secondHold > limits(history.setup).maxHold } == true
      },
      some("only the gap is too long") { judgement, _, _ in judgement.misses == [.lateSecond] },
      some("a tap too late for one pair starts the next, which fires") { judgement, _, history in
        guard judgement.fires, let pair = judgement.pair else { return false }
        return judged(history)[pair.firstUp]?.misses == [.lateSecond]
      },
      some("only other input breaks a pair") { judgement, release, history in
        judgement.misses == [.interrupted] && between(judgement, release, history, isOther)
      },
      some("only another modifier going down breaks a pair") { judgement, release, history in
        judgement.misses == [.interrupted] && !between(judgement, release, history, isOther)
      },
      some("a double tap fires with another modifier released between its taps") { judgement, release, history in
        judgement.fires && between(judgement, release, history) { if case .modifierUp(let key, _) = $0 { key != history.setup.modifier } else { false } }
      },
      some("only another modifier held at the first press breaks a pair") { judgement, _, history in
        guard judgement.misses == [.notAlone], let pair = judgement.pair, case .modifierDown(_, _, let alongside) = history.actions[pair.firstDown] else { return false }
        return !alongside.isEmpty
      },
      some("only another modifier held at the second press breaks a pair") { judgement, _, history in
        guard judgement.misses == [.notAlone], let pair = judgement.pair, case .modifierDown(_, _, let alongside) = history.actions[pair.secondDown] else { return false }
        return !alongside.isEmpty
      },
      some("only a tap that already finished a double tap keeps a pair from firing") { judgement, _, _ in judgement.misses == [.tapUsed] },
      some("a fourth tap completes a new pair") { judgement, _, history in
        guard judgement.fires, let pair = judgement.pair else { return false }
        return judged(history)[pair.firstUp]?.misses == [.tapUsed]
      },
      some("a release closes no pair") { judgement, _, _ in judgement.misses == [.noPair] },
      some("custom timing fires where the owner's would not") { judgement, release, history in
        guard judgement.fires, history.setup.timing != nil, let spans = spans(judgement, release: release, history) else { return false }
        return max(spans.firstHold, spans.secondHold) > OwnerTiming.maxHold || spans.gap > OwnerTiming.maxGap
      },
      some("a detector of another modifier than Shift fires") { judgement, _, history in judgement.fires && history.setup.modifier != .shift },
    ]
  }

  static var calibrations: [Calibration<DoubleTapOracle>] {
    [
      Calibration(law: .completes, wrong: "each double tap reported one event late", answer: .trace { _, observed in
        observed.indices.map { Observed(checkpoint: observed[$0].checkpoint, value: $0 > 0 && observed[$0 - 1].value) }
      }),
      Calibration(law: .hold, wrong: "a detector that allows 0.1 s more hold", answer: .driver { history, observe in
        let timing = limits(history.setup)
        drive(history, detector: DoubleTapDetector(modifier: history.setup.modifier, maxHold: timing.maxHold + 0.1, maxGap: timing.maxGap), observe)
      }),
      Calibration(law: .gap, wrong: "a detector that allows 0.15 s more gap", answer: .driver { history, observe in
        let timing = limits(history.setup)
        drive(history, detector: DoubleTapDetector(modifier: history.setup.modifier, maxHold: timing.maxHold, maxGap: timing.maxGap + 0.15), observe)
      }),
      Calibration(law: .interrupted, wrong: "a detector that never hears other input", answer: .driver { history, observe in
        drive(history, detector: detector(history.setup), feeding: { if case .otherInput = $0 { nil } else { $0 } }, observe)
      }),
      Calibration(law: .alone, wrong: "a detector told nothing about other modifiers held", answer: .driver { history, observe in
        drive(history, detector: detector(history.setup), feeding: { input in
          if case .modifierDown(let key, let time, _) = input { .modifierDown(key, at: time, alongside: []) } else { input }
        }, observe)
      }),
      Calibration(law: .onlyCompletion, wrong: "a detector that fires again on the event after a double tap", answer: .trace { _, observed in
        observed.indices.map { Observed(checkpoint: observed[$0].checkpoint, value: observed[$0].value || ($0 > 0 && observed[$0 - 1].value)) }
      }),
    ]
  }

  static func describe(_ setup: DoubleTapSetup) -> String {
    "\(setup.modifier) detector" + (setup.timing.map { ", maxHold \($0.maxHold), maxGap \($0.maxGap)" } ?? ", default timing")
  }

  static func describe(_ input: KeyInput) -> String {
    switch input {
    case .modifierDown(let key, let time, let alongside):
      "\(key) down at \(time)" + (alongside.isEmpty ? "" : " with \(alongside.map { "\($0)" }.sorted().joined(separator: "+"))")
    case .modifierUp(let key, let time): "\(key) up at \(time)"
    case .otherInput(let time): "other input at \(time)"
    }
  }
}
