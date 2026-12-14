import Foundation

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

struct Expected<Value, Law> {
  let checkpoint: String
  let value: Value
  let law: Law
}

struct Observed<Value: Equatable>: Equatable {
  let checkpoint: String
  let value: Value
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
    case trace((O.Run, [Observed<O.Value>]) -> [Observed<O.Value>])
    case driver((O.Run, (String, O.Value) -> Void) -> Void)
  }

  let law: O.Law
  let wrong: String
  let answer: Wrong
}

protocol Oracle {
  associatedtype Setup
  associatedtype Action
  associatedtype Value: Equatable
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
  static func model(_ history: Run) -> [Expected<Value, Law>]
  /// Plays the history through production's public API and reports what it shows. Never decides pass or fail.
  static func drive(_ history: Run, _ observe: (String, Value) -> Void)
  static func broken(_ expected: Expected<Value, Law>, observed: Value) -> Law
  static var calibrations: [Calibration<Self>] { get }
  static func describe(_ setup: Setup) -> String
  static func describe(_ action: Action) -> String
  static func show(_ value: Value) -> String
}

extension Oracle {
  static func broken(_ expected: Expected<Value, Law>, observed: Value) -> Law { expected.law }
  static func describe(_ setup: Setup) -> String { String(describing: setup) }
  static func describe(_ action: Action) -> String { String(describing: action) }
  static func show(_ value: Value) -> String { String(describing: value) }

  static func trace(_ history: Run, driver: (Run, (String, Value) -> Void) -> Void = drive) -> [Observed<Value>] {
    var observed: [Observed<Value>] = []
    driver(history) { observed.append(Observed(checkpoint: $0, value: $1)) }
    return observed
  }

  static func judge(_ history: Run, _ observed: [Observed<Value>]) -> [Violation<Law>] {
    let expected = model(history)
    var found: [Violation<Law>] = []
    for (want, got) in zip(expected, observed) {
      guard want.checkpoint == got.checkpoint else {
        return found + [Violation(broken: .checkpointsDiffer, checkpoint: got.checkpoint, expected: want.checkpoint, observed: got.checkpoint)]
      }
      if want.value != got.value {
        let law = broken(want, observed: got.value)
        found.append(Violation(broken: .law(law), checkpoint: want.checkpoint, expected: show(want.value), observed: show(got.value)))
      }
    }
    if expected.count != observed.count {
      let shown = { (points: [String]) in points.isEmpty ? "none" : points.joined(separator: ", ") }
      found.append(Violation(
        broken: .checkpointsDiffer, checkpoint: "end",
        expected: shown(expected.dropFirst(observed.count).map(\.checkpoint)),
        observed: shown(observed.dropFirst(expected.count).map(\.checkpoint))))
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
      pressWithItsRelease: for second in smallest.actions.indices.dropFirst() {
        for first in 0..<second {
          var candidate = smallest
          candidate.actions.remove(at: second)
          candidate.actions.remove(at: first)
          if keeps(candidate) {
            smallest = candidate
            shrinking = true
            break pressWithItsRelease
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
    for named in fixed {
      guard wellFormed(named.history) else {
        check(false, "\(id): fixed history '\(named.name)' is one the model is written for")
        clean = false
        continue
      }
      let found = violations(named.history)
      check(found.isEmpty, "\(id): \(named.name)")
      report(found, in: named.history, origin: "fixed history '\(named.name)'")
      clean = clean && found.isEmpty
    }

    var generated: [Run] = []
    for seed in seeds {
      var random = Lcg(state: seed)
      var failure: (run: Int, history: Run, found: [Violation<Law>])?
      for run in 0..<runs {
        let history = generate(&random)
        generated.append(history)
        guard failure == nil, wellFormed(history) else { continue }
        let found = violations(history)
        if !found.isEmpty { failure = (run, history, found) }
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

    let judged = fixed.map(\.history) + generated.prefix(runs)
    for calibration in calibrations {
      var firsts: [Violation<Law>.Broken] = []
      for history in judged {
        let observed: [Observed<Value>]
        switch calibration.answer {
        case .trace(let corrupt): observed = corrupt(history, trace(history))
        case .driver(let wrong): observed = trace(history, driver: wrong)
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
  let campaign: () -> Void

  init<O: Oracle>(_ oracle: O.Type) {
    type = String(describing: O.self)
    id = O.id
    owns = O.owns
    laws = O.Law.allCases.map { ("\($0)", $0.text) }
    campaign = O.campaign
  }
}

/// Each type in memo-check's sources that conforms to Oracle and is missing from `registered`, as "path:line: what to do".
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

func checkOracles() {
  for oracle in registeredOracles() { oracle.campaign() }
}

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
