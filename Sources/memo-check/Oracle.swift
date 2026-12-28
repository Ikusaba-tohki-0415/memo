import Foundation

@MainActor
func registeredOracles() -> [OracleEntry] {
  [
    OracleEntry(DoubleTapOracle.self),
    OracleEntry(ShiftChordOracle.self),
    OracleEntry(KeyGesturesOracle.self),
    OracleEntry(BoardOracle.self),
    OracleEntry(MarkdownFileOracle.self),
    OracleEntry(MergeOracle.self),
    OracleEntry(MarkdownEscapeOracle.self),
    OracleEntry(HTMLShapeOracle.self),
    OracleEntry(MarkdownBlockOracle.self),
    OracleEntry(DrawingShapeOracle.self),
    OracleEntry(DrawingEditorOracle.self),
    OracleEntry(DrawingNoteOracle.self),
    OracleEntry(VisibleBoardOracle.self),
    OracleEntry(SelectionOracle.self),
    OracleEntry(PanelFocusOracle.self),
    OracleEntry(HandBackOracle.self),
    OracleEntry(NotesLockOracle.self),
    OracleEntry(StoreOracle.self),
  ]
}

/// One claim an oracle judges. `authority` says where its truth comes from, which is never production's own output, and
/// `limits` what it does not claim.
struct LawText {
  let statement: String
  let authority: String
  let limits: String
}

protocol OracleLaw: CaseIterable, Equatable {
  var text: LawText { get }
}

struct History<Setup, Action> {
  var setup: Setup
  var actions: [Action]
}

struct FixedHistory<Setup, Action> {
  let name: String
  let history: History<Setup, Action>
}

struct DeclaredState<Setup, Action> {
  let name: String
  let reached: (History<Setup, Action>) -> Bool
}

enum Step: Hashable, CustomStringConvertible {
  case start
  case action(Int)

  var description: String {
    switch self {
    case .start: "start"
    case .action(let index): "action \(index)"
    }
  }
}

struct Expected<O: Oracle> {
  let checkpoint: O.Checkpoint
  let value: O.Expectation
  let law: O.Law
}

struct Observed<O: Oracle>: Equatable {
  let checkpoint: O.Checkpoint
  let value: O.Value
}

struct Violation<Law: OracleLaw> {
  enum Broken: Equatable {
    case law(Law)
    case checkpointsDiffer

    var name: String {
      switch self {
      case .law(let law): "law \(law)"
      case .checkpointsDiffer: "the checkpoints"
      }
    }
  }

  let broken: Broken
  let checkpoint: String
  let expected: String
  let observed: String
}

struct Calibration<O: Oracle> {
  enum Wrong {
    case trace(@MainActor (O.Run, [Observed<O>]) -> [Observed<O>])
    /// Also gets production's own trace of the history, so it can reuse the answers it does not get wrong.
    case driver(@MainActor (O.Run, [Observed<O>], (O.Checkpoint, O.Value) -> Void) -> Void)
  }

  let law: O.Law
  let wrong: String
  let answer: Wrong
}

extension Calibration.Wrong {
  static func answers(_ change: @escaping @MainActor (O.Value) -> O.Value) -> Self {
    .trace { _, observed in observed.map { Observed(checkpoint: $0.checkpoint, value: change($0.value)) } }
  }
}

extension Calibration.Wrong where O.Checkpoint == Step {
  static func answersToActions(_ change: @escaping @MainActor (O.Setup, O.Action, O.Value) -> O.Value) -> Self {
    .trace { history, observed in
      observed.map { seen in
        guard case .action(let index) = seen.checkpoint else { return seen }
        return Observed(checkpoint: seen.checkpoint, value: change(history.setup, history.actions[index], seen.value))
      }
    }
  }
}

@MainActor
protocol Oracle {
  associatedtype Setup
  associatedtype Action
  associatedtype Checkpoint: Hashable & CustomStringConvertible = Step
  associatedtype Value: Equatable
  associatedtype Expectation = Value
  associatedtype Law: OracleLaw
  typealias Run = History<Setup, Action>

  static var id: String { get }
  static var owns: [String] { get }
  static var fixed: [FixedHistory<Setup, Action>] { get }
  static var seeds: [UInt64] { get }
  static var runs: Int { get }
  static func generate(_ random: inout Lcg) -> Run
  static var states: [DeclaredState<Setup, Action>] { get }
  static func wellFormed(_ history: Run) -> Bool
  /// Pure: from the requirement alone. Never calls production's detectors or repeats their state machines.
  static func model(_ history: Run) -> [Expected<Self>]
  /// Plays the history through production's public API and reports what it shows. Never decides pass or fail.
  static func drive(_ history: Run, _ observe: (Checkpoint, Value) -> Void)
  /// Nil when what production showed satisfies what the model expected, otherwise the law it breaks.
  static func verdict(_ expected: Expected<Self>, _ observed: Value) -> Law?
  static var calibrations: [Calibration<Self>] { get }
  static func describe(_ setup: Setup) -> String
  static func describe(_ action: Action) -> String
  static func show(_ value: Value) -> String
  static func show(expected: Expectation) -> String
}

extension Oracle where Expectation == Value {
  static func verdict(_ expected: Expected<Self>, _ observed: Value) -> Law? { expected.value == observed ? nil : expected.law }
  static func show(expected: Expectation) -> String { show(expected) }
}

extension Oracle {
  static func describe(_ setup: Setup) -> String { String(describing: setup) }
  static func describe(_ action: Action) -> String { String(describing: action) }
  static func show(_ value: Value) -> String { String(describing: value) }
  static func show(expected: Expectation) -> String { String(describing: expected) }

  static func trace(_ history: Run, driver: (Run, (Checkpoint, Value) -> Void) -> Void) -> [Observed<Self>] {
    var observed: [Observed<Self>] = []
    driver(history) { observed.append(Observed(checkpoint: $0, value: $1)) }
    return observed
  }

  static func trace(_ history: Run) -> [Observed<Self>] { trace(history) { drive($0, $1) } }

  static func judge(_ history: Run, _ observed: [Observed<Self>]) -> [Violation<Law>] {
    let expected = model(history)
    var found: [Violation<Law>] = []
    for (want, got) in zip(expected, observed) {
      guard want.checkpoint == got.checkpoint else {
        return found + [Violation(broken: .checkpointsDiffer, checkpoint: "\(got.checkpoint)", expected: "\(want.checkpoint)", observed: "\(got.checkpoint)")]
      }
      if let law = verdict(want, got.value) {
        found.append(Violation(broken: .law(law), checkpoint: "\(want.checkpoint)", expected: show(expected: want.value), observed: show(got.value)))
      }
    }
    if expected.count != observed.count {
      let shown = { (points: [String]) in points.isEmpty ? "none" : points.joined(separator: ", ") }
      found.append(Violation(
        broken: .checkpointsDiffer, checkpoint: "end",
        expected: shown(expected.dropFirst(observed.count).map(\.checkpoint.description)),
        observed: shown(observed.dropFirst(expected.count).map(\.checkpoint.description))))
    }
    return found
  }

  static func violations(_ history: Run) -> [Violation<Law>] { judge(history, trace(history)) }

  static func shrink(_ history: Run, keeping broken: Violation<Law>.Broken) -> Run {
    func keeps(_ candidate: Run) -> Bool { wellFormed(candidate) && violations(candidate).first?.broken == broken }
    var smallest = history
    var shrinking = true
    while shrinking {
      shrinking = false
      var chunk = max(1, smallest.actions.count / 2)
      while chunk > 0 {
        var start = 0
        while start < smallest.actions.count {
          var candidate = smallest
          candidate.actions.removeSubrange(start..<min(start + chunk, candidate.actions.count))
          if keeps(candidate) {
            smallest = candidate
            shrinking = true
          } else {
            start += chunk
          }
        }
        chunk /= 2
      }
      removingAPair: for second in smallest.actions.indices.dropFirst() {
        for first in 0..<second {
          var candidate = smallest
          candidate.actions.remove(at: second)
          candidate.actions.remove(at: first)
          if keeps(candidate) {
            smallest = candidate
            shrinking = true
            break removingAPair
          }
        }
      }
    }
    return smallest
  }

  static func report(_ found: [Violation<Law>], in history: Run, origin: String) {
    guard let first = found.first else { return }
    if case .law(let law) = first.broken {
      print("  law \(law): \(law.text.statement)")
      print("    authority: \(law.text.authority)")
    } else {
      print("  the driver's checkpoints differ from the model's")
    }
    print("  at \(first.checkpoint): expected \(first.expected), observed \(first.observed)\(found.count > 1 ? " (and \(found.count - 1) more)" : "")")
    let small = shrink(history, keeping: first.broken)
    print("  \(origin), shrunk from \(history.actions.count) to \(small.actions.count) actions:")
    print("    setup \(describe(small.setup))")
    for (index, action) in small.actions.enumerated() { print("    \(index): \(describe(action))") }
    if let again = violations(small).first {
      print("    at \(again.checkpoint): expected \(again.expected), observed \(again.observed)")
    }
  }

  static func campaign() {
    var clean = true
    var judged: [(history: Run, production: [Observed<Self>])] = []
    for named in fixed {
      guard wellFormed(named.history) else {
        check(false, "\(id): fixed history '\(named.name)' is one the model is written for")
        clean = false
        continue
      }
      let production = trace(named.history)
      let found = judge(named.history, production)
      check(found.isEmpty, "\(id): \(named.name)")
      report(found, in: named.history, origin: "fixed history '\(named.name)'")
      clean = clean && found.isEmpty
      judged.append((named.history, production))
    }

    var generated: [Run] = []
    for (index, seed) in seeds.enumerated() {
      var random = Lcg(state: seed)
      var failure: (run: Int, history: Run, found: [Violation<Law>])?
      for run in 0..<runs {
        let history = generate(&random)
        generated.append(history)
        guard failure == nil, wellFormed(history) else { continue }
        let production = trace(history)
        let found = judge(history, production)
        if !found.isEmpty { failure = (run, history, found) }
        if index == 0 { judged.append((history, production)) }
      }
      check(failure == nil, "\(id): \(runs) histories generated from seed \(seed) keep every law")
      if let failure { report(failure.found, in: failure.history, origin: "seed \(seed), run \(failure.run)") }
      clean = clean && failure == nil
    }

    let malformed = generated.firstIndex { !wellFormed($0) }
    check(malformed == nil, "\(id): the generator makes only histories the model is written for")
    if let malformed { print("  history \(malformed): \(generated[malformed].actions.map(describe).joined(separator: "; "))") }
    clean = clean && malformed == nil

    for state in states {
      check(generated.contains(where: state.reached), "\(id): generated histories reach the state '\(state.name)'")
    }

    if let once = fixed.first?.history ?? generated.first {
      check(trace(once) == trace(once), "\(id): one history driven twice shows the same observations")
    }

    for calibration in calibrations {
      var firsts: [Violation<Law>.Broken] = []
      for (history, production) in clean ? judged : [] {
        let observed: [Observed<Self>]
        switch calibration.answer {
        case .trace(let corrupt): observed = corrupt(history, production)
        case .driver(let wrong): observed = trace(history) { wrong($0, production, $1) }
        }
        if let first = judge(history, observed).first { firsts.append(first.broken) }
      }
      let named = Violation<Law>.Broken.law(calibration.law)
      let others = Set(firsts.filter { $0 != named }.map(\.name))
      check(
        clean && !firsts.isEmpty && others.isEmpty,
        "\(id): law \(calibration.law) rejects the wrong answer '\(calibration.wrong)'")
      if !clean {
        print("  the oracle fails on production itself, so no calibration can be trusted")
      } else if firsts.isEmpty {
        print("  no history caught it")
      } else if !others.isEmpty {
        print("  caught first by \(others.sorted().joined(separator: ", ")) in some histories")
      }
    }
  }
}

struct OracleEntry {
  let type: String
  let id: String
  let owns: [String]
  let laws: [(name: String, text: LawText)]
  let campaign: @MainActor () -> Void

  @MainActor
  init<O: Oracle>(_ oracle: O.Type) {
    type = String(describing: O.self)
    id = O.id
    owns = O.owns
    laws = O.Law.allCases.map { ("\($0)", $0.text) }
    campaign = { O.campaign() }
  }
}

/// Each type in memo-check's sources that conforms to Oracle and is missing from `registered`, as "path:line: what to do".
@MainActor
func unregisteredOracles(root: URL = repoRoot, registered: [String] = registeredOracles().map(\.type)) -> [String] {
  let folder = root.appending(path: "Sources/memo-check")
  let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
  return files.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }.flatMap { file -> [String] in
    let lines = (try? String(contentsOf: file, encoding: .utf8))?.components(separatedBy: "\n") ?? []
    return lines.enumerated().compactMap { number, line in
      guard let match = line.firstMatch(of: /^(?:enum|struct|final class|class) (\w+): Oracle\b/), !registered.contains(String(match.1)) else {
        return nil
      }
      return "Sources/memo-check/\(file.lastPathComponent):\(number + 1): \(match.1) conforms to Oracle, but registeredOracles() "
        + "leaves it out, so it never runs; add OracleEntry(\(match.1).self)"
    }
  }
}

@MainActor
func checkOracles() {
  for oracle in registeredOracles() { oracle.campaign() }
}

@MainActor
func runOracleCommand(_ id: String) -> Never {
  let oracles = registeredOracles()
  if id == "list" {
    for oracle in oracles {
      print("\(oracle.id)\t\(oracle.owns.joined(separator: " "))")
      for law in oracle.laws { print("  \(law.name): \(law.text.statement)") }
    }
    exit(0)
  }
  guard let oracle = oracles.first(where: { $0.id == id }) else {
    print("memo-check: no oracle \(id); memo-check --oracle list names them")
    exit(2)
  }
  oracle.campaign()
  finishChecks()
}
