import Foundation
import MemoCore

enum NotesLockLaw: OracleLaw {
  case exclusive, symlink, released, unlockable

  var text: LawText {
    switch self {
    case .exclusive:
      LawText(
        statement: "While one MEMO holds the lock on a notes file, another MEMO on that file is turned away, in this process or another; a different notes file has a lock of its own.",
        authority: "NotesLock's doc comment ('so a second MEMO on the same file can tell and step aside'); 'the first MEMO on a notes file takes the lock', 'a second MEMO on the same notes file is turned away', 'a MEMO on a different notes file still runs'.",
        limits: "Another process is asked only in the fixed histories, as each ask starts one.")
    case .symlink:
      LawText(
        statement: "A notes file reached through a symlink shares the lock of the file it points to.",
        authority: "'a second MEMO reaching the same file through a symlink is turned away'.",
        limits: "One link, to a file beside it.")
    case .released:
      LawText(
        statement: "The lock is free again once the MEMO that held it is gone.",
        authority: "NotesLock's doc comment ('held for the life of the process'); 'the lock is free once the first MEMO is gone'.",
        limits: "A MEMO in this process goes when its lock is released; a crash is the kernel's business.")
    case .unlockable:
      LawText(
        statement: "When the lock file cannot be locked at all, MEMO runs without the lock and turns no one away.",
        authority: "NotesLock.init's doc comment ('any other failure to take it says nothing about a second MEMO'); 'a lock file that cannot be locked lets MEMO run instead of passing for a second one'.",
        limits: "The lock file is a FIFO, which flock refuses.")
    }
  }
}

enum LockPath: CaseIterable {
  case notes, link, other, fifo

  var name: String {
    switch self {
    case .notes: "notes.md"
    case .link: "link.md"
    case .other: "other.md"
    case .fifo: "fifo.md"
    }
  }

  /// The notes file a MEMO on this path ends up on.
  var file: LockPath { self == .link ? .notes : self }
}

enum NotesLockAction: Equatable {
  /// A MEMO in this process starts on a path, and says whether it runs.
  case start(LockPath)
  /// The MEMO started by the given start action goes.
  case quit(Int)
  /// A MEMO in another process tries a path.
  case ask(LockPath)
}

enum NotesLockOracle: Oracle {
  typealias Setup = Void
  typealias Action = NotesLockAction
  typealias Value = Bool
  typealias Law = NotesLockLaw

  static let id = "notes-lock"
  static let owns = ["Sources/MemoCore/NotesLock.swift"]
  static let seeds: [UInt64] = [1]
  static let runs = 30

  static func model(_ history: Run) -> [Expected<Bool, NotesLockLaw>] {
    var holder: [LockPath: (start: Int, path: LockPath)] = [:]
    var freed = Set<LockPath>()
    var expected: [Expected<Bool, NotesLockLaw>] = []
    for (index, action) in history.actions.enumerated() {
      switch action {
      case .start(let path), .ask(let path):
        let held = path.file == .fifo ? nil : holder[path.file]
        if case .start = action, held == nil, path.file != .fifo { holder[path.file] = (index, path) }
        let law: NotesLockLaw =
          if path.file == .fifo { .unlockable }
          else if let held { held.path == path ? .exclusive : .symlink }
          else if freed.contains(path.file) { .released }
          else { path == .link ? .symlink : .exclusive }
        expected.append(Expected(checkpoint: "action \(index)", value: held == nil, law: law))
      case .quit(let started):
        for (file, held) in holder where held.start == started {
          holder[file] = nil
          freed.insert(file)
        }
      }
    }
    return expected
  }

  static func drive(_ history: Run, _ observe: (String, Bool) -> Void) {
    drive(history, start: { NotesLock(notesURL: $0) }, quit: true, asking: true, observe)
  }

  /// Calibrations pass `asking` false: they run only once production answered every ask as the model does, and none of
  /// their wrong answers is in another process, so they take the model's answer instead of starting one.
  static func drive(_ history: Run, start: (URL) -> NotesLock?, quit: Bool, asking: Bool = false, _ observe: (String, Bool) -> Void) {
    let answers = asking ? [:] : Dictionary(uniqueKeysWithValues: model(history).map { ($0.checkpoint, $0.value) })
    let dir = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())/lock-oracle/\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try? FileManager.default.createSymbolicLink(atPath: dir.appending(path: LockPath.link.name).path, withDestinationPath: LockPath.notes.name)
    mkfifo(dir.appending(path: ".\(LockPath.fifo.name).lock").path, 0o644)
    var running: [Int: NotesLock] = [:]
    for (index, action) in history.actions.enumerated() {
      switch action {
      case .start(let path):
        let lock = path == .fifo ? quietly { start(dir.appending(path: path.name)) } : start(dir.appending(path: path.name))
        if let lock { running[index] = lock }
        observe("action \(index)", lock != nil)
      case .quit(let started): if quit { running[started] = nil }
      case .ask(let path): observe("action \(index)", answers["action \(index)"] ?? otherProcessCanLock(dir.appending(path: path.name)))
      }
    }
    withExtendedLifetime(running) {}
  }

  /// NotesLock logs each time it runs without the lock, which the FIFO histories make it do on purpose.
  static func quietly<T>(_ body: () -> T) -> T {
    let saved = dup(STDERR_FILENO)
    let null = open("/dev/null", O_WRONLY)
    dup2(null, STDERR_FILENO)
    defer {
      dup2(saved, STDERR_FILENO)
      close(saved)
      close(null)
    }
    return body()
  }

  static func otherProcessCanLock(_ url: URL) -> Bool {
    let process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--try-lock", url.path]
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  static func wellFormed(_ history: Run) -> Bool {
    history.actions.enumerated().allSatisfy { index, action in
      guard case .quit(let started) = action else { return true }
      guard started < index, case .start = history.actions[started] else { return false }
      return !history.actions[..<index].contains(.quit(started))
    }
  }

  /// Generated histories start MEMOs in this process only: flock locks belong to each open file, so a second NotesLock
  /// here meets the first as a second process would, and asking another process stays with the fixed histories.
  static func generate(_ random: inout Lcg) -> Run {
    var actions: [NotesLockAction] = []
    for _ in 0..<(2 + random.next(7)) {
      let alive = actions.indices.filter { index in
        if case .start = actions[index] { !actions.contains(.quit(index)) } else { false }
      }
      if !alive.isEmpty, random.next(3) == 0 {
        actions.append(.quit(alive[random.next(alive.count)]))
      } else {
        actions.append(.start([LockPath.notes, .notes, .link, .other, .fifo][random.next(5)]))
      }
    }
    return History(setup: (), actions: actions)
  }

  static var fixed: [FixedHistory<Void, NotesLockAction>] {
    func named(_ name: String, _ actions: [NotesLockAction]) -> FixedHistory<Void, NotesLockAction> {
      FixedHistory(name: name, history: History(setup: (), actions: actions))
    }
    return [
      named("the first MEMO on a notes file takes the lock, and a second MEMO on the same notes file is turned away", [.start(.notes), .ask(.notes)]),
      named("a second MEMO reaching the same file through a symlink is turned away", [.start(.notes), .ask(.link)]),
      named("a MEMO on a different notes file still runs", [.start(.notes), .ask(.other)]),
      named("the lock is free once the first MEMO is gone", [.start(.notes), .quit(0), .ask(.notes)]),
      named("a lock file that cannot be locked lets MEMO run instead of passing for a second one", [.start(.fifo), .ask(.fifo)]),
    ]
  }

  static var states: [DeclaredState<Void, NotesLockAction>] {
    func after(_ name: String, _ test: @escaping ([NotesLockAction], NotesLockAction) -> Bool) -> DeclaredState<Void, NotesLockAction> {
      DeclaredState(name: name) { history in history.actions.indices.contains { test(Array(history.actions[..<$0]), history.actions[$0]) } }
    }
    func held(_ before: [NotesLockAction], _ file: LockPath) -> Bool {
      model(History(setup: (), actions: before + [.start(file)])).last?.value == false
    }
    return [
      after("a second MEMO in this process is turned away") { before, action in action == .start(.notes) && held(before, .notes) },
      after("a MEMO through the link is turned away") { before, action in action == .start(.link) && held(before, .notes) },
      after("a MEMO on the notes file is turned away by one through the link") { before, action in
        action == .start(.notes) && before.contains(.start(.link)) && held(before, .notes)
      },
      after("a MEMO runs on a lock freed by a quit") { before, action in
        if case .start(let path) = action { before.contains { if case .quit = $0 { true } else { false } } && !held(before, path.file) } else { false }
      },
      after("a quit of a MEMO that never got the lock") { before, action in
        if case .quit(let started) = action { model(History(setup: (), actions: Array(before.prefix(started + 1)))).last?.value == false } else { false }
      },
      after("a second MEMO on the unlockable file runs") { before, action in action == .start(.fifo) && before.contains(.start(.fifo)) },
    ]
  }

  static var calibrations: [Calibration<NotesLockOracle>] {
    [
      Calibration(law: .exclusive, wrong: "a second MEMO on other.md given a lock of its own", answer: .driver { history, observe in
        let elsewhere = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())/lock-oracle/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        var started: [String: Int] = [:]
        drive(history, start: { url in
          let name = url.lastPathComponent
          started[name, default: 0] += 1
          let again = started[name]! > 1 && name == LockPath.other.name
          return NotesLock(notesURL: again ? elsewhere.appending(path: "\(started[name]!)/\(name)") : url)
        }, quit: true, observe)
      }),
      Calibration(law: .symlink, wrong: "a lock that does not follow the link", answer: .driver { history, observe in
        drive(history, start: { url in
          NotesLock(notesURL: url.lastPathComponent == LockPath.link.name ? url.deletingLastPathComponent().appending(path: "link-itself.md") : url)
        }, quit: true, observe)
      }),
      Calibration(law: .released, wrong: "a lock kept after its MEMO quits", answer: .driver { history, observe in
        drive(history, start: { NotesLock(notesURL: $0) }, quit: false, observe)
      }),
      Calibration(law: .unlockable, wrong: "an unlockable lock file taken for a second MEMO", answer: .driver { history, observe in
        drive(history, start: { url in url.lastPathComponent == LockPath.fifo.name ? nil : NotesLock(notesURL: url) }, quit: true, observe)
      }),
    ]
  }

  static func describe(_ setup: Void) -> String { "notes.md, link.md pointing at it, other.md, and fifo.md whose lock file is a FIFO" }
}
