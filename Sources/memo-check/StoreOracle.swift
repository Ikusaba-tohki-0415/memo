import Foundation
import MemoCore

extension StoreOracle {
  enum StoreLaw: OracleLaw {
    case launch, history, save, outside, merge, emptyRead, unreadable, encoding, failure, unsaved, backup, editAcross

    var text: LawText {
      switch self {
      case .launch:
        LawText(
          statement: "Only nothing at the notes path is a first run, which shows and writes the starter board, creating folders and following a dangling symlink. Anything else loads as it is: a readable file is shown and left byte for byte, and an unreadable path shows an empty board.",
          authority: "BoardStore's and NotesFile.load's doc comments; 'a missing notes file is a first run', 'a first run writes the starter board and creates its folder', 'an existing notes file is not a first run', 'loading leaves a readable notes file exactly as it was', 'an unreadable notes file is not a first run', 'a symlink to a missing file is a first run', 'a first run through a dangling symlink creates the linked file and keeps the link', 'a first run has nothing to back up'.",
          limits: "The starter board's text is the owner's, written into the model as it stands.")
      case .history:
        LawText(
          statement: "The panel shows every change at once. Undo and redo step through changes; keystrokes in one note less than a second apart are one step; any other change, undo or redo, or typing in another note ends a run; taking in an outside edit forgets the history.",
          authority: "BoardStore.updateText's and apply's doc comments, typingPause; 'undo takes back a whole run of 150 keystrokes at once', 'a long typing run leaves earlier undo history in place', 'redo restores the whole run', 'a pause of over a second starts a new undo step', 'typing in another note starts a new undo step', 'another change between keystrokes ends the run'.",
          limits: "Histories stay under the 100-step undo limit. Board operations themselves are BoardChecks' business.")
      case .save:
        LawText(
          statement: "A flush writes a board with unsaved changes to the notes file as its Markdown, creating a missing folder, writing through a symlink and keeping the link; a board with none is not written.",
          authority: "NotesFile.sync's doc comment; 'typed text is saved', 'flush saves a change whose save failed earlier', 'a save recreates a deleted notes folder', 'saving through a symlinked notes file keeps the link', 'saving through a symlink writes the linked file', 'the next save keeps the restored notes'.",
          limits: "Notes are single lines of plain text, so the Markdown is the file format's plain case; escaping is MarkdownFile's business. Saves on their own after a pause are left to the plain timing examples.")
      case .outside:
        LawText(
          statement: "An outside edit, with no unsaved change in the panel, replaces what the panel shows and is not rewritten; a deleted file changes nothing shown, and a restored one is taken in like any outside edit.",
          authority: "BoardStore's doc comment; 'an outside edit reaches the panel', 'an outside edit with no local changes is not rewritten', 'a notes file restored after a delete is reloaded'.",
          limits: "Taken in at a flush; that the watcher brings it in by itself is left to the plain timing examples.")
      case .merge:
        LawText(
          statement: "An outside edit that lands while the panel has unsaved changes is merged: every entry either side added is kept, at the place it was added, ours first; an entry stays unless a side removed it; one both sides added appears once. When both sides changed the same entry differently, the outside text is also kept beside the file as a conflict copy.",
          authority: "NotesFile.takeIn's and Board.merge's doc comments; 'an outside edit that lands while a save is pending is merged, not overwritten', 'the panel shows the merged notes', 'a clean merge keeps no copy', 'a note edited on both sides keeps both versions', 'overlapping edits also keep the outside version as it was', 'notes captured while the file was unreadable join the notes already in it'.",
          limits: "Every note text and section title in a history is unique and nothing moves, so repeated entries and moves are MergeChecks' business.")
      case .emptyRead:
        LawText(
          statement: "A file found empty after holding notes is left alone once, as a writer may be halfway through saving it; found empty again it counts as cleared, keeping notes added in the panel since.",
          authority: "NotesFile.holdingEmptyRead's doc comment; 'a file caught empty in the middle of an outside save is merged once the save lands', 'a file that stays empty counts as cleared, keeping notes added since', 'a file emptied with no local changes empties the panel', 'an emptied file with no local changes is not rewritten'.",
          limits: "Each flush is one look at the file; the 500 ms wait between looks is left to the plain timing examples.")
      case .unreadable:
        LawText(
          statement: "While the notes path cannot be read (no permission, a folder, or bytes no known encoding reads back exactly), MEMO reports it unreadable and writes nothing there; undecodable bytes are kept once beside it as notes.unreadable-<time>.md, however often MEMO looks. Once readable, what was captured meanwhile joins the file.",
          authority: "SyncFailure.unreadable's and Contents' doc comments; 'an unreadable notes file is reported', 'MEMO never writes over a notes file it cannot read', 'a folder at the notes path is unreadable, not a first run', 'a folder at the notes path is left alone', 'a notes file no known encoding reads back exactly is unreadable', 'MEMO never writes over a notes file it cannot decode', 'the undecodable original is kept once', 'the kept original is byte for byte', 'notes captured while the file could not be decoded join the fixed file'.",
          limits: "Recovery comes at a flush; recovering by itself is left to the plain timing examples.")
      case .encoding:
        LawText(
          statement: "A notes file in UTF-16 with a byte order mark, Shift-JIS or EUC-JP reads without loss, is rewritten as UTF-8, and its original bytes are kept beside it; it is never backed up as the launch's backup.",
          authority: "Contents' doc comment; 'a <encoding> notes file reads without loss', 'a <encoding> notes file is rewritten as UTF-8', 'the <encoding> original is kept', 'a file that is not UTF-8 is kept as its own copy and never replaces the good backup'.",
          limits: "EUC-JP bytes that also read back exactly as Shift-JIS are taken as Shift-JIS (EUC-JP '買い物' shows as 'ﾇ网､ﾊｪ'), so histories write EUC-JP only with text that does not; every other note is ASCII.")
      case .failure:
        LawText(
          statement: "A write that fails is reported unwritable and leaves the file as it was; the board keeps its changes, and the next write that goes through clears the report.",
          authority: "SyncFailure.unwritable's doc comment; 'a failed save is reported', 'a failed save leaves the file as it was', 'a successful save clears the failure', 'a second failed save is reported'.",
          limits: "Retrying by itself, with backoff, is left to the plain timing examples.")
      case .unsaved:
        LawText(
          statement: "A flush that leaves the board unsaved keeps it as notes.unsaved-<time>.md beside the file, or else in the first fallback folder that takes it, and reports the notes lost only when no folder does; a flush that saves clears that.",
          authority: "NotesFile.flush's and lostUnsavedNotes' doc comments; 'quitting while the notes file is unreadable keeps unsaved notes beside it', 'unsaved notes the notes folder cannot take on quit go to the first fallback folder that can', 'notes kept elsewhere are reported as not saved but not lost', 'a quit with nowhere to keep the unsaved notes reports them lost', 'a save that goes through clears both warnings'.",
          limits: "Copies are judged by folder, bytes, and a name of the form notes.<kind>-<yyyyMMdd-HHmmss>.md, with -<n> before .md when that name is taken; which time is not.")
      case .backup:
        LawText(
          statement: "The first time a launch writes the notes file, it first copies the UTF-8 file it replaces to notes.md.bak; a launch tries that once, so later writes, and a launch that first replaced a missing or non-UTF-8 file, leave the backup as it was.",
          authority: "NotesFile.backedUp's doc comment; 'loading alone writes no backup', 'the first save of a launch backs up the version it replaces', 'later saves in the same launch keep that backup', 'the next launch backs up what the last one left', 'a first run has nothing to back up'.",
          limits: "A backup that cannot be written is not reported; nothing in the requirement says it should be.")
      case .editAcross:
        LawText(
          statement: "An edit saved after an outside edit replaced or removed its note comes back as a new note where the note was, just before the note that followed it or at the end of its section, and at the end of the board when both are gone; an edit left unchanged brings nothing back, and a note the outside left alone is edited in place.",
          authority: "Board.saveEdit's and Placement.after's doc comments; 'an edit of a note changed on disk meanwhile is kept beside the outside version', 'an edit of a note deleted on disk meanwhile comes back where the note was', 'an edit of the last note in a section comes back in that section', 'an edit left unchanged does not bring back a note changed on disk', 'an edit of a note the outside edit left alone replaces it in place'.",
          limits: "Judged through the store, as the old checks did; Board's own checks own saveEdit.")
      }
    }
  }

  private static let storeWords = ["milk", "eggs", "call Bob", "plan trip", "read", "fix bike", "pay rent", "water plants"]
  private static let japanese = ["日本語のメモ、ｶﾀｶﾅ"]
}

enum StoreOracle: Oracle {
  typealias Setup = StoreSetup
  typealias Action = StoreAction
  typealias Value = StoreView
  typealias Law = StoreLaw

  static let id = "store"
  static let owns = ["Sources/MemoCore/BoardStore.swift", "Sources/MemoCore/NotesFile.swift"]
  static let seeds: [UInt64] = [1, 2]
  static let runs = 40

  static func model(_ history: Run) -> [Expected<Self>] {
    var model = StoreModel(history.setup)
    var expected: [Expected<Self>] = [
      Expected(checkpoint: .start, value: model.view, law: StoreModel.launchLaw(history.setup.start, locked: history.setup.startLocked))
    ]
    for (index, action) in history.actions.enumerated() {
      let law = model.step(action)
      expected.append(Expected(checkpoint: .action(index), value: model.view, law: law))
    }
    return expected
  }

  static func verdict(_ expected: Expected<Self>, _ observed: StoreView) -> StoreLaw? {
    let want = expected.value
    guard want != observed else { return nil }
    if want.firstRun != observed.firstRun { return .launch }
    if want.board != observed.board || want.file != observed.file || want.link != observed.link { return expected.law }
    if want.failure != observed.failure { return want.failure == .unreadable || observed.failure == .unreadable ? .unreadable : .failure }
    if want.kept != observed.kept {
      let first = want.kept.indices.first { $0 >= observed.kept.count || want.kept[$0] != observed.kept[$0] } ?? want.kept.count
      switch (first < want.kept.count ? want.kept : observed.kept)[first].kind {
      case "conflict": return .merge
      case "unsaved": return .unsaved
      default: return expected.law == .encoding ? .encoding : .unreadable
      }
    }
    if want.lost != observed.lost { return .unsaved }
    return want.backup != observed.backup ? .backup : expected.law
  }

  static func drive(_ history: Run, _ observe: (Step, StoreView) -> Void) { drive(history, StoreDriver(), observe) }

  static func drive(_ history: Run, _ driver: StoreDriver, _ observe: (Step, StoreView) -> Void) {
    play(history, driver, observe)
    RunLoop.main.run(until: Date())
  }

  static func play(_ history: Run, _ driver: StoreDriver, _ observe: (Step, StoreView) -> Void) {
    let scene = StoreScene(history.setup)
    defer { scene.clear() }
    driver.beforeLaunch(scene)
    scene.launch(fallbacks: driver.fallbacks)
    driver.afterEach(scene)
    observe(.start, scene.view)
    for (index, action) in history.actions.enumerated() {
      if action == .relaunch { scene.launch(fallbacks: driver.fallbacks) } else { scene.play(action, undo: driver.undo) }
      driver.afterEach(scene)
      observe(.action(index), scene.view)
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    var model = StoreModel(history.setup)
    var known = Set(model.board.notes.map(\.text) + model.board.sections.compactMap(\.title))
    for action in history.actions {
      var fileThere: Bool {
        switch model.disk {
        case .text, .bytes, .undecodable: true
        case .missing, .folder: false
        }
      }
      switch action {
      case .add(let text, _), .edit(_, let text), .type(_, let text, _):
        if known.contains(text) { return false }
        known.insert(text)
      case .write(let disk):
        guard model.folderExists, !model.folderLocked, !model.fileLocked, model.disk != .folder, disk != .folder else { return false }
      case .remove: if !fileThere || model.folderLocked { return false }
      case .removeFolder: if model.folderLocked || !model.folderExists { return false }
      case .lockFile: if !fileThere { return false }
      case .lockFolder: if !model.folderExists { return false }
      default: break
      }
      _ = model.step(action)
      if model.undo.count >= 100 { return false }
      let texts = model.board.notes.map(\.text)
      if Set(texts).count != texts.count { return false }
      for text in texts { known.insert(text) }
    }
    return true
  }

  static func encoded(_ sketch: BoardSketch, _ random: inout Lcg) -> StoreDisk {
    let text = sketch.markdown
    let bytes: Data = switch random.next(4) {
    case 0: Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!
    case 1: Data([0xFE, 0xFF]) + text.data(using: .utf16BigEndian)!
    case 2: text.data(using: .shiftJIS)!
    default: text.data(using: .japaneseEUC)!
    }
    return .bytes(bytes, text: text, means: sketch)
  }

  static func undecodable(_ sketch: BoardSketch) -> StoreDisk {
    .undecodable(Data(sketch.markdown.utf8) + Data("- [ ] caf".utf8) + Data([0xE9]) + Data(" au lait\n".utf8))
  }

  static func generate(_ random: inout Lcg) -> Run {
    var used = 0
    func fresh(_ words: [String] = storeWords) -> String {
      used += 1
      return "\(words[random.next(words.count)]) \(used)"
    }
    func sketch() -> BoardSketch {
      var sketch = BoardSketch.random(&random, words: storeWords, maxNotes: 3)
      for section in sketch.sections.indices { for note in sketch.sections[section].notes.indices { sketch.sections[section].notes[note].text = fresh() } }
      return sketch
    }
    func edited(_ start: BoardSketch) -> BoardSketch {
      var board = start
      for _ in 0..<(1 + random.next(2)) {
        let places = board.sections.indices.flatMap { section in board.sections[section].notes.indices.map { (section, $0) } }
        switch random.next(6) {
        case 0 where !places.isEmpty:
          let (section, note) = places[random.next(places.count)]
          board.sections[section].notes[note].text = fresh()
        case 1 where !places.isEmpty:
          let (section, note) = places[random.next(places.count)]
          board.sections[section].notes[note].done.toggle()
        case 2 where !places.isEmpty:
          let (section, note) = places[random.next(places.count)]
          board.sections[section].notes.remove(at: note)
        case 3:
          used += 1
          board.sections.append(SectionSketch(title: "Later \(used)", notes: [NoteSketch(text: fresh())]))
        default:
          board.sections[random.next(board.sections.count)].notes.append(NoteSketch(text: fresh()))
        }
      }
      return board
    }
    func text() -> StoreDisk {
      let board = sketch()
      return .text(board.markdown, means: board)
    }
    let setup: StoreSetup
    switch random.next(20) {
    case 0..<9: setup = StoreSetup(path: .plain, start: text())
    case 9, 10: setup = StoreSetup(path: .plain, start: .missing)
    case 11: setup = StoreSetup(path: .nested, start: .missing)
    case 12: setup = StoreSetup(path: .dangling, start: .missing)
    case 13, 14: setup = StoreSetup(path: .symlink, start: text())
    case 15, 16: setup = StoreSetup(path: .plain, start: text(), startLocked: true)
    case 17: setup = StoreSetup(path: .plain, start: .folder)
    case 18 where random.next(2) == 0: setup = StoreSetup(path: .plain, start: .folder)
    case 18:
      var board = sketch()
      board.sections[0].notes.append(NoteSketch(text: fresh(japanese)))
      setup = StoreSetup(path: .plain, start: encoded(board, &random))
    default: setup = StoreSetup(path: .plain, start: undecodable(sketch()))
    }
    var model = StoreModel(setup)
    var actions: [StoreAction] = []
    func meaning() -> BoardSketch {
      switch model.disk {
      case .text(_, let means), .bytes(_, _, let means): means
      default: model.base
      }
    }
    func outsideSave(_ model: StoreModel) -> [StoreAction] {
      var episode: [StoreAction] = random.next(2) == 0 ? [.add(fresh(), to: model.board.sections.last?.title)] : []
      episode += [.write(.text("", means: .empty)), .flush]
      guard random.next(2) == 0 else { return episode + [.flush] }
      var after = model
      for action in episode { _ = after.step(action) }
      let board = edited(after.base)
      return episode + [.write(.text(board.markdown, means: board)), .flush]
    }
    func sameChange(_ model: StoreModel) -> [StoreAction] {
      guard let note = meaning().notes.first(where: { model.place(of: $0.text) != nil }) else { return [.flush] }
      var board = meaning()
      for section in board.sections.indices {
        for index in board.sections[section].notes.indices where board.sections[section].notes[index].text == note.text {
          board.sections[section].notes[index].done.toggle()
        }
      }
      return [.toggle(note.text), .write(.text(board.markdown, means: board)), .flush]
    }
    func nowhereToKeep(_ model: StoreModel) -> [StoreAction] {
      (model.folderLocked ? [] : [.lockFolder]) + (model.fallbackLocked ? [] : [.lockFallback])
        + [.add(fresh(), to: model.board.sections.last?.title), .flush, .unlockFolder, .unlockFallback, .flush]
    }
    func unreadableLaunch(_ model: StoreModel) -> [StoreAction] {
      [.lockFile, .relaunch, .add(fresh(), to: nil), .unlockFile, .flush]
    }
    func converted(_ model: StoreModel) -> [StoreAction] {
      var board = edited(meaning())
      board.sections[0].notes.append(NoteSketch(text: fresh(japanese)))
      return [.write(random.next(4) == 0 ? undecodable(board) : encoded(board, &random)), .flush, .flush]
    }
    var clock = 0
    for _ in 0..<(4 + random.next(14)) {
      var nudge: StoreAction?
      let writable = model.folderExists && !model.folderLocked && !model.fileLocked && model.disk != .folder
      if writable, random.next(6) == 0 {
        let episode: [StoreAction] = switch random.next(5) {
        case 0: outsideSave(model)
        case 1: sameChange(model)
        case 2: nowhereToKeep(model)
        case 3 where model.disk != .missing: unreadableLaunch(model)
        default: converted(model)
        }
        for action in episode { _ = model.step(action) }
        actions += episode
        continue
      }
      if actions.last == .undo, random.next(2) == 0 {
        nudge = .redo
      } else if let typing = model.typing, model.place(of: typing.note) != nil, random.next(2) == 0 {
        clock += [300, 999, 1000, 1001][random.next(4)]
        used += 1
        nudge = .type(typing.note, to: "typed \(used)", atMs: clock)
      }
      if let nudge {
        actions.append(nudge)
        _ = model.step(nudge)
        continue
      }
      let texts = model.board.notes.map(\.text)
      let note = texts.isEmpty ? nil : texts[random.next(texts.count)]
      let fileThere = switch model.disk {
      case .text, .bytes, .undecodable: true
      case .missing, .folder: false
      }
      var action: StoreAction?
      switch random.next(40) {
      case 0..<5:
        let titles = model.board.sections.map(\.title)
        action = .add(fresh(), to: titles[random.next(titles.count)])
      case 5, 6: action = note.map { .edit($0, to: fresh()) }
      case 7, 8: action = note.map { .toggle($0) }
      case 9: action = note.map { .delete($0) }
      case 10..<13:
        guard let note else { break }
        let typed = model.typing.map { $0.note } ?? note
        clock += [100, 300, 999, 1000, 1001, 2000][random.next(6)]
        used += 1
        action = .type(model.place(of: typed) != nil && random.next(3) > 0 ? typed : note, to: "\(typed.split(separator: " ").first ?? "x") \(used)", atMs: clock)
      case 13: action = .undo
      case 14: action = actions.last == .undo || random.next(2) == 0 ? .redo : .undo
      case 15..<20 where writable:
        let board = edited(meaning())
        action = .write(.text(board.markdown, means: board))
      case 20 where writable: action = .write(.text("", means: .empty))
      case 21 where writable:
        var board = edited(meaning())
        board.sections[0].notes.append(NoteSketch(text: fresh(japanese)))
        action = .write(encoded(board, &random))
      case 22 where writable: action = .write(undecodable(meaning()))
      case 23 where fileThere && !model.folderLocked: action = .remove
      case 24 where fileThere: action = model.fileLocked ? .unlockFile : .lockFile
      case 25..<27 where model.folderExists: action = model.folderLocked ? .unlockFolder : .lockFolder
      case 27: action = model.fallbackLocked ? .unlockFallback : .lockFallback
      case 28: action = .relaunch
      default: action = .flush
      }
      guard let action else { continue }
      actions.append(action)
      _ = model.step(action)
    }
    return History(setup: setup, actions: actions)
  }
}

extension StoreOracle {
  static func board(_ sections: (String?, [String])...) -> BoardSketch {
    BoardSketch(sections: sections.map { title, notes in
      SectionSketch(title: title, notes: notes.map { $0.hasPrefix("x ") ? NoteSketch(text: String($0.dropFirst(2)), done: true) : NoteSketch(text: $0) })
    })
  }

  static func file(_ sketch: BoardSketch) -> StoreDisk { .text(sketch.markdown, means: sketch) }

  static var fixed: [FixedHistory<StoreSetup, StoreAction>] {
    func named(_ name: String, _ setup: StoreSetup, _ actions: [StoreAction]) -> FixedHistory<StoreSetup, StoreAction> {
      FixedHistory(name: name, history: History(setup: setup, actions: actions))
    }
    let work = file(board(("Work", ["a"])))
    let plain = StoreSetup(path: .plain, start: work)
    let japaneseText = "## 仕事\n- [x] 日本語のメモ、ｶﾀｶﾅ\n- [ ] ascii\n"
    let japaneseBoard = board(("仕事", ["x 日本語のメモ、ｶﾀｶﾅ", "ascii"]))
    let encodings: [(String, Data)] = [
      ("UTF-16 with a little-endian mark", Data([0xFF, 0xFE]) + japaneseText.data(using: .utf16LittleEndian)!),
      ("UTF-16 with a big-endian mark", Data([0xFE, 0xFF]) + japaneseText.data(using: .utf16BigEndian)!),
      ("Shift-JIS", japaneseText.data(using: .shiftJIS)!),
      ("EUC-JP", japaneseText.data(using: .japaneseEUC)!),
    ]
    let cafe = Data("## Work\n- [ ] caf".utf8) + Data([0xE9]) + Data(" au lait\n".utf8)
    func across(_ name: String, _ before: BoardSketch, note: String, outside: BoardSketch, draft: String) -> FixedHistory<StoreSetup, StoreAction> {
      named(name, StoreSetup(path: .plain, start: file(before)), [.beginEdit(note), .write(file(outside)), .flush, .saveEdit(draft: draft), .flush])
    }
    let typed = (1...150).map { "a" + String(repeating: "x", count: $0) }
    let run = zip(["a"] + typed.dropLast(), typed).enumerated().map { StoreAction.type($1.0, to: $1.1, atMs: 300 * $0) }
    let ab = StoreSetup(path: .plain, start: file(board((nil, ["a", "b"]))))
    return [
      named("a missing notes file is a first run, which writes the starter board, creates its folder, and has nothing to back up", StoreSetup(path: .nested, start: .missing), []),
      named(
        "an existing notes file is not a first run, and loading leaves a readable notes file exactly as it was",
        StoreSetup(path: .plain, start: .text("- plain bullet\n## Work\n- [X] shouted done\n", means: board((nil, ["plain bullet"]), ("Work", ["x shouted done"])))), []),
      named(
        "an unreadable notes file is not a first run and is reported; MEMO never writes over it, and quitting keeps unsaved notes beside it",
        StoreSetup(path: .plain, start: file(board(("Work", ["keep me"]))), startLocked: true),
        [.add("captured while unreadable", to: nil), .flush, .unlockFile]),
      named("a folder at the notes path is unreadable, not a first run, and is left alone", StoreSetup(path: .plain, start: .folder), [.add("captured", to: nil), .flush]),
      named(
        "notes captured while the file was unreadable join the notes already in it, and the panel shows both",
        StoreSetup(path: .plain, start: file(board(("Work", ["keep me"]))), startLocked: true),
        [.add("captured while unreadable", to: nil), .unlockFile, .flush]),
      named(
        "a notes file no known encoding reads back exactly is unreadable and never written over; its original is kept once, byte for byte, however often MEMO looks",
        StoreSetup(path: .plain, start: .undecodable(cafe)), [.add("captured meanwhile", to: nil), .flush, .flush]),
      named(
        "notes captured while the file could not be decoded join the fixed file",
        StoreSetup(path: .plain, start: .undecodable(cafe)),
        [.add("captured meanwhile", to: nil), .write(file(board(("Work", ["café au lait"])))), .flush]),
    ] + encodings.map { name, bytes in
      named("a \(name) notes file reads without loss, is rewritten as UTF-8, and its original is kept", StoreSetup(path: .plain, start: .bytes(bytes, text: japaneseText, means: japaneseBoard)), [])
    } + [
      named(
        "a failed save is reported and leaves the file as it was; flush saves a change whose save failed earlier, a successful save clears the failure, and a second failed save is reported",
        plain, [.lockFolder, .add("b", to: "Work"), .flush, .unlockFolder, .flush, .lockFolder, .add("c", to: "Work"), .flush, .unlockFolder, .flush]),
      named("a save recreates a deleted notes folder", plain, [.removeFolder, .add("d", to: "Work"), .flush]),
      named(
        "unsaved notes the notes folder cannot take on quit go to the first fallback folder that can, and are reported as not saved but not lost",
        plain, [.lockFolder, .add("b", to: "Work"), .flush]),
      named(
        "a quit with nowhere to keep the unsaved notes reports them lost, and a save that goes through clears both warnings",
        plain, [.lockFolder, .add("b", to: "Work"), .flush, .lockFallback, .add("c", to: "Work"), .flush, .unlockFolder, .unlockFallback, .flush]),
      named(
        "an outside edit that lands while a save is pending is merged, not overwritten; the panel shows the merged notes, and a clean merge keeps no copy",
        plain, [.add("mine", to: "Work"), .write(file(board(("Work", ["a", "theirs"])))), .flush]),
      named(
        "a note edited on both sides keeps both versions, and the outside version is also kept as it was",
        plain, [.edit("a", to: "a, mine"), .write(file(board(("Work", ["a, theirs"])))), .flush]),
      named(
        "an outside edit reaches the panel, and with no local changes is not rewritten",
        plain, [.write(.text("- loose bullet\n## Work\n- [X] a\n", means: board((nil, ["loose bullet"]), ("Work", ["x a"])))), .flush]),
      across(
        "an edit of a note changed on disk meanwhile is kept beside the outside version",
        board(("Work", ["a", "b"])), note: "a", outside: board(("Work", ["a, theirs", "b"])), draft: "a, mine"),
      across(
        "an edit of a note deleted on disk meanwhile comes back where the note was",
        board(("Work", ["a", "b", "c"])), note: "b", outside: board(("Work", ["a", "c"])), draft: "b, mine"),
      across(
        "an edit of the last note in a section comes back in that section",
        board(("Work", ["a"]), ("Home", ["h"])), note: "a", outside: board(("Work", []), ("Home", ["h"])), draft: "a, mine"),
      across(
        "an edit left unchanged does not bring back a note changed on disk",
        board(("Work", ["a", "b"])), note: "a", outside: board(("Work", ["a, theirs", "b"])), draft: "a"),
      across(
        "an edit of a note the outside edit left alone replaces it in place",
        board(("Work", ["a", "b"])), note: "a", outside: board(("Work", ["a", "b", "c"])), draft: "a, mine"),
      named(
        "a file caught empty in the middle of an outside save is merged once the save lands, and the panel keeps both notes",
        plain, [.add("mine", to: "Work"), .write(.text("", means: .empty)), .flush, .write(file(board(("Work", ["a", "theirs"])))), .flush]),
      named("a file that stays empty counts as cleared, keeping notes added since", plain, [.add("mine", to: "Work"), .write(.text("", means: .empty)), .flush, .flush]),
      named("a file emptied with no local changes empties the panel and is not rewritten", plain, [.write(.text("", means: .empty)), .flush, .flush]),
      named(
        "saving through a symlinked notes file keeps the link and writes the linked file, and an edit to the linked file reaches the panel",
        StoreSetup(path: .symlink, start: work), [.add("b", to: "Work"), .flush, .write(file(board(("Work", ["a", "b", "outside"])))), .flush]),
      named("a symlink to a missing file is a first run, which creates the linked file and keeps the link", StoreSetup(path: .dangling, start: .missing), []),
      named(
        "a notes file restored after a delete is reloaded, and the next save keeps the restored notes",
        plain, [.remove, .flush, .write(file(board(("Work", ["restored"])))), .flush, .add("after restore", to: "Work"), .flush]),
      named(
        "loading alone writes no backup; the first save of a launch backs up the version it replaces, later saves keep it, and the next launch backs up what the last one left",
        plain, [.add("b", to: "Work"), .flush, .add("c", to: "Work"), .flush, .relaunch, .add("d", to: "Work"), .flush]),
      named(
        "a file that is not UTF-8 is kept as its own copy and never replaces the good backup",
        plain, [.add("b", to: "Work"), .flush, .relaunch, .add("c", to: "Work"), .flush, .write(.undecodable(Data("- [ ] caf".utf8) + Data([0xE9]))), .relaunch]),
      named(
        "undo takes back a whole run of 150 keystrokes at once, a long typing run leaves earlier undo history in place, and redo restores the whole run",
        ab, [.add("kept", to: nil)] + run + [.undo, .undo, .redo, .redo]),
      named(
        "a pause of over a second starts a new undo step; typing in another note starts one too, and another change between keystrokes ends the run; typed text is saved",
        ab, [
          .type("a", to: "a1", atMs: 0), .type("a1", to: "a12", atMs: 1500), .undo,
          .type("a1", to: "a1!", atMs: 3000), .type("b", to: "b!", atMs: 3200), .undo,
          .type("a1!", to: "a1!?", atMs: 5000), .toggle("b"), .type("a1!?", to: "a1!?#", atMs: 5200), .undo,
          .flush,
        ]),
      named(
        "a keystroke exactly a second after the last starts a new undo step",
        ab, [.type("a", to: "a1", atMs: 0), .type("a1", to: "a12", atMs: 1000), .undo]),
    ]
  }

  static func steps(_ history: Run) -> [(before: StoreModel, action: StoreAction, after: StoreModel, law: StoreLaw)] {
    var model = StoreModel(history.setup)
    return history.actions.map { action in
      let before = model
      let law = model.step(action)
      return (before, action, model, law)
    }
  }

  static var states: [DeclaredState<StoreSetup, StoreAction>] {
    typealias Step = (before: StoreModel, action: StoreAction, after: StoreModel, law: StoreLaw)
    func some(_ name: String, _ test: @escaping (Step) -> Bool) -> DeclaredState<StoreSetup, StoreAction> {
      DeclaredState(name: name) { history in steps(history).contains(where: test) }
    }
    func setup(_ name: String, _ test: @escaping (StoreSetup) -> Bool) -> DeclaredState<StoreSetup, StoreAction> {
      DeclaredState(name: name) { history in test(history.setup) && !history.actions.isEmpty }
    }
    let flush = { (step: Step) in step.action == .flush }
    let keptKind = { (step: Step, kind: String) in step.after.kept.count { $0.kind == kind } > step.before.kept.count { $0.kind == kind } }
    return [
      setup("a first run in a folder that is not there yet") { $0.path == .nested },
      setup("a first run through a dangling symlink") { $0.path == .dangling },
      setup("a launch on a folder at the notes path") { $0.start == .folder },
      setup("a launch on an unreadable file") { $0.startLocked },
      some("a flush writes through a symlink") { step in flush(step) && step.after.path == .symlink && step.after.seen != step.before.seen },
      some("a flush saves local changes") { step in step.law == .save && step.before.unsaved && !step.after.unsaved },
      some("a flush with nothing unsaved writes nothing") { step in flush(step) && step.law == .save && !step.before.unsaved && step.before.disk == step.after.disk },
      some("an outside edit replaces a board with nothing unsaved") { step in step.law == .outside && flush(step) && step.before.board != step.after.board },
      some("a merge keeps notes from both sides") { step in step.law == .merge && step.after.board != step.before.board },
      some("a merge keeps a conflict copy") { step in step.law == .merge && keptKind(step, "conflict") },
      some("a merge takes in a new outside section") { step in
        step.law == .merge && step.after.board.sections.count > step.before.board.sections.count
      },
      some("both sides made the same change") { step in
        guard step.law == .merge, case .text(_, let theirs) = step.before.disk else { return false }
        return theirs.notes.contains { note in step.before.board.notes.contains(note) && !step.before.base.notes.contains(note) }
      },
      some("an empty file is held once") { step in step.law == .emptyRead && step.after.holdingEmpty },
      some("an empty file held once is cleared") { step in step.law == .emptyRead && step.before.holdingEmpty && !step.after.holdingEmpty },
      some("an empty file held once is cleared, keeping notes added since") { step in
        step.law == .emptyRead && step.before.holdingEmpty && step.before.unsaved && !step.after.board.notes.isEmpty
      },
      some("an empty file held once turns out to be a write in progress") { step in
        step.before.holdingEmpty && flush(step) && !step.after.holdingEmpty && step.law != .emptyRead
      },
      some("an unreadable file is flushed with notes captured") { step in step.law == .unreadable && flush(step) && step.before.unsaved },
      some("notes captured while unreadable join the file") { step in
        flush(step) && step.before.failure == .unreadable && step.after.failure == nil && step.law == .merge
      },
      some("an undecodable file is kept once across two looks") { step in
        guard step.law == .unreadable, case .undecodable = step.before.disk else { return false }
        return step.before.keptUndecodable != nil && !keptKind(step, "unreadable")
      },
      some("a file in another encoding is converted") { step in step.law == .encoding && keptKind(step, "unreadable") },
      some("a save fails") { step in step.after.failure == .unwritable && step.before.failure == nil },
      some("a save goes through after a failed one") { step in step.before.failure == .unwritable && step.after.failure == nil },
      some("unsaved notes are kept beside the file") { step in keptKind(step, "unsaved") && step.after.kept.last?.place == .beside },
      some("unsaved notes are kept in the fallback folder") { step in keptKind(step, "unsaved") && step.after.kept.last?.place == .fallback },
      some("unsaved notes are lost") { step in step.after.lost },
      some("a save after lost notes clears the warning") { step in step.before.lost && !step.after.lost },
      some("the first save of a launch backs up") { step in step.after.backup != step.before.backup && step.after.backup != nil },
      some("a later save of a launch keeps the backup") { step in
        step.before.backedUp && step.before.seen != step.after.seen && step.before.backup != nil
      },
      some("a relaunch") { step in step.action == .relaunch },
      some("a keystroke continues a typing run") { step in
        if case .type = step.action { step.before.typing != nil && step.after.undo.count == step.before.undo.count } else { false }
      },
      some("a keystroke exactly a second after the last starts a new step") { step in
        if case .type(_, _, let ms) = step.action, let typing = step.before.typing { ms - typing.ms == 1000 && step.after.undo.count > step.before.undo.count } else { false }
      },
      some("an undo") { step in step.action == .undo && step.before.undo.count > 0 },
      some("a redo") { step in step.action == .redo && step.before.redo.count > 0 },
      some("taking in an outside edit forgets the undo history") { step in flush(step) && !step.before.undo.isEmpty && step.after.undo.isEmpty },
      some("a deleted file is restored by an outside write") { step in
        if case .write = step.action { step.before.disk == .missing && step.before.seen != nil } else { false }
      },
    ]
  }

  static var calibrations: [Calibration<StoreOracle>] {
    func corrupting(_ law: StoreLaw, _ change: @escaping (inout StoreView) -> Void) -> Calibration<StoreOracle>.Wrong {
      .trace { history, production in
        let laws = Dictionary(uniqueKeysWithValues: model(history).map { ($0.checkpoint, $0.law) })
        return production.map { seen in
          var value = seen.value
          if laws[seen.checkpoint] == law { change(&value) }
          return Observed(checkpoint: seen.checkpoint, value: value)
        }
      }
    }
    let tamper = { (view: inout StoreView) in view.board.sections.append(SectionSketch(title: "tampered")) }
    return [
      Calibration(law: .launch, wrong: "an empty file where nothing was", answer: .driver { history, _, observe in
        drive(history, StoreDriver(beforeLaunch: { scene in
          if !FileManager.default.fileExists(atPath: scene.target.path) {
            try? FileManager.default.createDirectory(at: scene.folder, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: scene.target.path, contents: Data())
          }
        }), observe)
      }),
      Calibration(law: .history, wrong: "undo that does nothing", answer: .driver { history, _, observe in drive(history, StoreDriver(undo: false), observe) }),
      Calibration(law: .save, wrong: "a save that writes something else", answer: corrupting(.save) { $0.file = .bytes(Data("tampered".utf8)) }),
      Calibration(law: .outside, wrong: "an outside edit shown with an extra section", answer: corrupting(.outside, tamper)),
      Calibration(law: .merge, wrong: "a merge shown with an extra section", answer: corrupting(.merge, tamper)),
      Calibration(law: .emptyRead, wrong: "an empty read shown with an extra section", answer: corrupting(.emptyRead, tamper)),
      Calibration(law: .unreadable, wrong: "an unreadable file reported as fine", answer: corrupting(.unreadable) { $0.failure = nil }),
      Calibration(law: .encoding, wrong: "a converted file shown with an extra section", answer: corrupting(.encoding, tamper)),
      Calibration(law: .failure, wrong: "a failed save not reported", answer: corrupting(.failure) { $0.failure = nil }),
      Calibration(law: .unsaved, wrong: "no fallback folders", answer: .driver { history, _, observe in drive(history, StoreDriver(fallbacks: false), observe) }),
      Calibration(law: .backup, wrong: "a store that keeps no backup", answer: .driver { history, _, observe in
        drive(history, StoreDriver(afterEach: { scene in try? FileManager.default.removeItem(atPath: scene.target.path + ".bak") }), observe)
      }),
      Calibration(law: .editAcross, wrong: "a saved edit shown with an extra section", answer: corrupting(.editAcross, tamper)),
    ]
  }

  static func describe(_ setup: StoreSetup) -> String {
    "\(setup.path) notes path, starting with \(describe(setup.start))" + (setup.startLocked ? ", unreadable" : "")
  }

  static func describe(_ disk: StoreDisk) -> String {
    switch disk {
    case .missing: "nothing"
    case .folder: "a folder"
    case .text(let text, _): "text \(String(reflecting: text))"
    case .bytes(let bytes, let text, _): "\(bytes.count) bytes of \(String(reflecting: text)) in another encoding"
    case .undecodable(let bytes): "\(bytes.count) undecodable bytes"
    }
  }

  static func describe(_ action: StoreAction) -> String {
    if case .write(let disk) = action { return "the outside writes \(describe(disk))" }
    return String(describing: action)
  }

  static func show(_ view: StoreView) -> String {
    let bytes = { (data: Data?) in data.map { String(data: $0, encoding: .utf8).map { String(reflecting: $0) } ?? "\($0.count) bytes" } ?? "none" }
    let file: String = switch view.file {
    case .bytes(let data): bytes(data)
    default: "\(view.file)"
    }
    let kept = view.kept.map { "\($0.kind) \($0.place) \(bytes($0.bytes))" }.joined(separator: "; ")
    return "first run \(view.firstRun), board \(VisibleBoardOracle.describe(view.board)), file \(file)" + (view.link.map { ", link \($0)" } ?? "")
      + ", failure \(view.failure.map { "\($0)" } ?? "none"), kept [\(kept)], lost \(view.lost), backup \(bytes(view.backup))"
  }
}
