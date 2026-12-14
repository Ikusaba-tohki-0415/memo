import CoreGraphics
import Foundation
import MemoCore

extension DrawingNoteOracle {
  struct Shelf: Equatable {
    var title: String?
    var notes: [String]
  }

  struct Moment {
    var year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int

    func adding(seconds: Int) -> Moment {
      var next = self
      next.second += seconds
      while next.second >= 60 { (next.second, next.minute) = (next.second - 60, next.minute + 1) }
      while next.minute >= 60 { (next.minute, next.hour) = (next.minute - 60, next.hour + 1) }
      while next.hour >= 24 { (next.hour, next.day) = (next.hour - 24, next.day + 1) }
      while next.day > next.daysInMonth {
        (next.day, next.month) = (next.day - next.daysInMonth, next.month + 1)
        if next.month > 12 { (next.month, next.year) = (1, next.year + 1) }
      }
      return next
    }

    var daysInMonth: Int {
      let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
      return [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    var stem: String {
      func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
      return "Drawing-\(year)-\(two(month))-\(two(day))-\(two(hour))\(two(minute))\(two(second))"
    }
  }

  struct NoteDesk {
    var shelves: [Shelf]
    var moment: Moment
  }

  enum Aim: Equatable {
    case section(Int)
    case gone
  }

  enum DrawingSave {
    case save(picture: Int, after: Int, to: Aim)
    case saveNothing(to: Aim)
    case undo
    case redo
    case flush
  }

  enum NotePlace: Equatable {
    case at(section: Int, index: Int)
    case offBoard
  }

  enum DeskAnswer: Equatable {
    case none
    case saved(names: [String], note: NotePlace?)
    case written([Shelf])
  }

  enum FolderFile: Equatable, CustomStringConvertible {
    case picture(Int)
    case notAPicture

    var description: String {
      switch self {
      case .picture(let index): "picture \(index)"
      case .notAPicture: "not a picture"
      }
    }
  }

  struct DeskView: Equatable {
    var shelves: [Shelf]
    var folder: [String: FolderFile]
    var answer: DeskAnswer
  }

  enum NoteLaw: OracleLaw {
    case named, placed, history, nothing, written

    var text: LawText {
      switch self {
      case .named:
        LawText(
          statement: "Each saved drawing becomes one file in the attachments folder holding its picture's bytes, named Drawing-YYYY-MM-DD-HHMMSS.png for the moment it was saved; a name already taken gets -2, -3 and so on before the extension.",
          authority: "AttachmentSource.image's doc comment ('Drawing-2026-11-18-153012.png'); AttachmentName.numbered's ('name-2.ext, name-3.ext'); 'a drawing is saved under a name that says when', 'the file in the folder is the picture', 'a second drawing in the same second gets its own file'.",
          limits: "Moments are Gregorian wall-clock times far from any daylight saving change; time zones are not judged.")
      case .placed:
        LawText(
          statement: "The saved drawing becomes a new note holding only its reference, ![](attachments/NAME), at the end of the section the panel aims at, or of the last section when that one is gone, and no other note or section changes.",
          authority: "BoardStore.addNote(referencing:to:)'s doc comment; 'the note holds the reference and no other text', 'it lands at the end of the section the panel is aiming at', 'and no other section changes', 'a section that is gone sends the note to the last one, as a capture does'.",
          limits: "Only the two calls Save makes, AttachmentFolder.addAll and BoardStore.addNote; the panel and window around them are not driven.")
      case .history:
        LawText(
          statement: "Undo takes a saved drawing's note out in one step and redo puts it back; neither touches the attachments folder. A new save ends the redo history.",
          authority: "BoardStore.addNote's 'as one undo step'; AttachmentFolder.discard's 'MEMO never deletes one on its own'; 'undo takes the note out in one step', 'and leaves its picture in the folder'.",
          limits: "Undo depth stays far below BoardStore's cap of 100.")
      case .nothing:
        LawText(
          statement: "A save with nothing to reference adds no note, no file, and changes nothing.",
          authority: "BoardStore.addNote's 'Returns nil when there is nothing to reference'; 'nothing to reference adds no note'.",
          limits: "None.")
      case .written:
        LawText(
          statement: "A flush leaves the notes file holding every section's title and notes as the board has them.",
          authority: "BoardStore.flush; 'the notes file holds the note'.",
          limits: "Reads the file back only as section titles and unchecked note lines; the exact Markdown layout is MarkdownFileChecks'.")
      }
    }
  }

  struct DeskModel {
    var shelves: [Shelf]
    var folder: [String: FolderFile] = [:]
    var past: [[Shelf]] = []
    var future: [[Shelf]] = []
    var tags: Set<String> = []

    var view: DeskView { DeskView(shelves: shelves, folder: folder, answer: .none) }

    mutating func apply(_ action: DrawingSave, at moment: Moment) -> (DeskAnswer, NoteLaw) {
      switch action {
      case .save(let picture, let after, let aim):
        let when = moment.adding(seconds: after)
        var name = "\(when.stem).png"
        var attempt = 1
        while folder[name] != nil {
          attempt += 1
          name = "\(when.stem)-\(attempt).png"
        }
        if attempt == 2 { tags.insert("a second save in the same second gets -2") }
        if attempt >= 3 { tags.insert("a third save in the same second gets -3") }
        if folder.keys.contains(where: { $0.hasPrefix("Drawing-") && !$0.hasPrefix(when.stem) }) { tags.insert("a save in a later second gets a new stamp") }
        if when.day != moment.day { tags.insert("a stamp rolls over into the next day") }
        if when.year != moment.year { tags.insert("a stamp rolls over into the next year") }
        if when.month == 2, when.day == 29 { tags.insert("a stamp on a leap day") }
        folder[name] = .picture(picture)
        let target: Int
        switch aim {
        case .section(let index):
          target = index
          tags.insert(index == 0 ? "a save lands in the untitled first section" : "a save lands in a titled section")
          if index != shelves.count - 1 { tags.insert("a save aimed at a section other than the last") }
        case .gone:
          target = shelves.count - 1
          tags.insert("a save aimed at a gone section lands in the last one")
        }
        if !future.isEmpty { tags.insert("a save after undo ends the redo history") }
        past.append(shelves)
        future = []
        shelves[target].notes.append("![](attachments/\(name))")
        return (.saved(names: [name], note: .at(section: target, index: shelves[target].notes.count - 1)), .placed)
      case .saveNothing:
        tags.insert("nothing to reference adds no note")
        return (.saved(names: [], note: nil), .nothing)
      case .undo:
        guard let previous = past.popLast() else { return (.none, .history) }
        tags.insert("undo takes a saved note out and keeps its file")
        future.append(shelves)
        shelves = previous
        return (.none, .history)
      case .redo:
        guard let next = future.popLast() else { return (.none, .history) }
        tags.insert("redo puts a saved note back")
        past.append(shelves)
        shelves = next
        return (.none, .history)
      case .flush:
        if !folder.isEmpty { tags.insert("the notes file is written after a save") }
        return (.written(shelves), .written)
      }
    }
  }
}

enum DrawingNoteOracle: Oracle {
  typealias Setup = NoteDesk
  typealias Action = DrawingSave
  typealias Value = DeskView
  typealias Law = NoteLaw

  static let id = "drawing-note"
  static let owns = ["Sources/MemoCore/AttachmentFolder.swift", "Sources/MemoCore/BoardStore.swift"]
  static let seeds: [UInt64] = [1, 2]
  static let runs = 100

  static let pictures: [Data] = (0..<3).map { index in
    let box = DrawingShape(kind: .rectangle(CGRect(x: 10, y: 10, width: 60 + 40 * CGFloat(index), height: 40)))
    return DrawingRenderer.pngData(of: [box]) ?? Data()
  }

  static func replay(_ history: Run) -> DeskModel {
    var model = DeskModel(shelves: history.setup.shelves)
    for action in history.actions { _ = model.apply(action, at: history.setup.moment) }
    return model
  }

  static func wellFormed(_ history: Run) -> Bool {
    let count = history.setup.shelves.count
    guard count > 0, history.setup.shelves[0].title == nil, history.setup.shelves.dropFirst().allSatisfy({ $0.title != nil }) else { return false }
    return history.actions.allSatisfy { action in
      switch action {
      case .save(let picture, _, .section(let index)): pictures.indices.contains(picture) && index < count
      case .save(let picture, _, .gone): pictures.indices.contains(picture)
      case .saveNothing(.section(let index)): index < count
      default: true
      }
    }
  }

  static func model(_ history: Run) -> [Expected<Self>] {
    var model = DeskModel(shelves: history.setup.shelves)
    var expected: [Expected<Self>] = [Expected(checkpoint: .start, value: model.view, law: .placed)]
    for (index, action) in history.actions.enumerated() {
      let (answer, law) = model.apply(action, at: history.setup.moment)
      var view = model.view
      view.answer = answer
      expected.append(Expected(checkpoint: .action(index), value: view, law: law))
    }
    return expected
  }

  static func verdict(_ expected: Expected<Self>, _ observed: DeskView) -> NoteLaw? {
    guard expected.value != observed else { return nil }
    guard expected.law == .placed else { return expected.law }
    if case .saved(let names, _) = expected.value.answer, case .saved(let seen, _) = observed.answer, names != seen { return .named }
    return expected.value.folder != observed.folder ? .named : .placed
  }

  static func markdown(_ shelves: [Shelf]) -> String {
    shelves.map { shelf in
      (shelf.title.map { "## \($0)\n" } ?? "") + shelf.notes.map { "- [ ] \($0)\n" }.joined()
    }.joined(separator: "\n")
  }

  static func readBack(_ text: String) -> [Shelf] {
    var shelves = [Shelf(title: nil, notes: [])]
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
      if line.hasPrefix("## ") {
        shelves.append(Shelf(title: String(line.dropFirst(3)), notes: []))
      } else if line.hasPrefix("- [ ] ") {
        shelves[shelves.count - 1].notes.append(String(line.dropFirst(6)))
      }
    }
    return shelves
  }

  struct Save {
    var date: @Sendable (Date) -> Date = { $0 }
    var aim: @Sendable (Aim) -> Aim = { $0 }
    var skipUndo = false
    var nothingSaves = false
    var skipFlush = false
  }

  static func drive(_ history: Run, _ observe: (Step, DeskView) -> Void) { drive(history, as: Save(), observe) }

  static func drive(_ history: Run, as wrong: Save, _ observe: (Step, DeskView) -> Void) {
    let dir = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())/drawing-note-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "notes.md")
    write(markdown(history.setup.shelves), to: url)
    let m = history.setup.moment
    let start = Calendar(identifier: .gregorian).date(
      from: DateComponents(year: m.year, month: m.month, day: m.day, hour: m.hour, minute: m.minute, second: m.second))!
    let store = BoardStore(fileURL: url, fallbackFolders: [dir])
    func view(_ answer: DeskAnswer) -> DeskView {
      let folder = store.attachments.url
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
      let files = Dictionary(uniqueKeysWithValues: names.map { name in
        (name, FileManager.default.contents(atPath: folder.appending(path: name).path).flatMap { pictures.firstIndex(of: $0) }.map(FolderFile.picture) ?? .notAPicture)
      })
      return DeskView(shelves: store.board.sections.map { Shelf(title: $0.title, notes: $0.notes.map(\.text)) }, folder: files, answer: answer)
    }
    func section(_ aim: Aim) -> SectionID {
      switch wrong.aim(aim) {
      case .section(let index): store.board.sections[index].id
      case .gone: SectionID()
      }
    }
    func place(_ id: NoteID) -> NotePlace {
      store.board.sections.enumerated().lazy.compactMap { s, sec in sec.notes.firstIndex { $0.id == id }.map { NotePlace.at(section: s, index: $0) } }.first
        ?? .offBoard
    }
    func save(_ picture: Int, after: Int, to aim: Aim) -> DeskAnswer {
      let date = wrong.date(start.addingTimeInterval(TimeInterval(after)))
      let added = store.attachments.addAll([.image(pictures[picture], title: "Drawing", at: date)]).added
      return .saved(names: added.map(\.name), note: store.addNote(referencing: added, to: section(aim)).map(place))
    }
    observe(.start, view(.none))
    for (index, action) in history.actions.enumerated() {
      let answer: DeskAnswer
      switch action {
      case .save(let picture, let after, let aim): answer = save(picture, after: after, to: aim)
      case .saveNothing(let aim):
        if wrong.nothingSaves {
          answer = save(0, after: 0, to: aim)
        } else {
          answer = .saved(names: [], note: store.addNote(referencing: store.attachments.addAll([]).added, to: section(aim)).map(place))
        }
      case .undo:
        if !wrong.skipUndo { store.undo() }
        answer = .none
      case .redo:
        store.redo()
        answer = .none
      case .flush:
        if !wrong.skipFlush { store.flush() }
        answer = .written(readBack(read(url) ?? ""))
      }
      observe(.action(index), view(answer))
    }
  }

  static let moments = [
    Moment(year: 2026, month: 11, day: 18, hour: 15, minute: 30, second: 12),
    Moment(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 58),
    Moment(year: 2028, month: 2, day: 28, hour: 23, minute: 59, second: 59),
    Moment(year: 2027, month: 1, day: 9, hour: 9, minute: 5, second: 7),
  ]

  static func generate(_ random: inout Lcg) -> Run {
    let titles = ["Work", "Ideas", "Later", "メモ"]
    let words = ["first", "second", "buy milk", "call back"]
    func notes() -> [String] { (0..<random.next(3)).map { _ in words[random.next(words.count)] } }
    let shelves = [Shelf(title: nil, notes: random.next(2) == 0 ? [] : notes())]
      + (0..<(1 + random.next(3))).map { Shelf(title: titles[$0], notes: notes()) }
    func aim() -> Aim { random.next(5) == 0 ? .gone : .section(random.next(shelves.count)) }
    var after = 0
    var actions: [DrawingSave] = []
    for _ in 0..<(1 + random.next(8)) {
      switch random.next(20) {
      case 0..<10:
        after += random.next(3) == 0 ? 1 : 0
        actions.append(.save(picture: random.next(pictures.count), after: after, to: aim()))
      case 10: actions.append(.saveNothing(to: aim()))
      case 11..<14: actions.append(.undo)
      case 14..<16: actions.append(.redo)
      default: actions.append(.flush)
      }
    }
    return History(setup: NoteDesk(shelves: shelves, moment: moments[random.next(moments.count)]), actions: actions)
  }

  static var fixed: [FixedHistory<NoteDesk, DrawingSave>] {
    let desk = NoteDesk(
      shelves: [Shelf(title: nil, notes: []), Shelf(title: "Work", notes: ["first"]), Shelf(title: "Ideas", notes: ["second"])], moment: moments[0])
    return [
      FixedHistory(
        name: "a drawing is saved under a name that says when; the file in the folder is the picture; the note holds the reference and no other text; it lands at the end of the section the panel is aiming at; and no other section changes; the notes file holds the note; a second drawing in the same second gets its own file; a section that is gone sends the note to the last one, as a capture does; undo takes the note out in one step; and leaves its picture in the folder; nothing to reference adds no note",
        history: History(setup: desk, actions: [
          .save(picture: 0, after: 0, to: .section(1)), .flush, .save(picture: 0, after: 0, to: .gone), .undo, .saveNothing(to: .section(1)),
        ])),
    ]
  }

  static var states: [DeclaredState<NoteDesk, DrawingSave>] {
    [
      "a save lands in the untitled first section", "a save lands in a titled section", "a save aimed at a section other than the last",
      "a save aimed at a gone section lands in the last one", "a second save in the same second gets -2", "a third save in the same second gets -3",
      "a save in a later second gets a new stamp", "a stamp rolls over into the next day", "a stamp rolls over into the next year", "a stamp on a leap day",
      "undo takes a saved note out and keeps its file", "redo puts a saved note back", "a save after undo ends the redo history",
      "nothing to reference adds no note", "the notes file is written after a save",
    ].map { name in DeclaredState(name: name) { replay($0).tags.contains(name) } }
  }

  static var calibrations: [Calibration<DrawingNoteOracle>] {
    func wrong(_ change: (inout Save) -> Void) -> Calibration<DrawingNoteOracle>.Wrong {
      var save = Save()
      change(&save)
      let fixedSave = save
      return .driver { history, _, observe in drive(history, as: fixedSave, observe) }
    }
    return [
      Calibration(law: .named, wrong: "a drawing stamped a second late", answer: wrong { $0.date = { $0.addingTimeInterval(1) } }),
      Calibration(law: .placed, wrong: "every drawing sent to the last section", answer: wrong { $0.aim = { _ in .gone } }),
      Calibration(law: .history, wrong: "an undo that does nothing", answer: wrong { $0.skipUndo = true }),
      Calibration(law: .nothing, wrong: "a save with nothing to reference that saves a picture anyway", answer: wrong { $0.nothingSaves = true }),
      Calibration(law: .written, wrong: "a flush that writes nothing", answer: wrong { $0.skipFlush = true }),
    ]
  }

  static func describe(_ desk: NoteDesk) -> String {
    let m = desk.moment
    return "at \(m.stem), sections " + desk.shelves.map { "\($0.title ?? "(untitled)") \($0.notes)" }.joined(separator: ", ")
  }

  static func show(_ view: DeskView) -> String {
    let folder = view.folder.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    return "sections \(view.shelves.map { "\($0.title ?? "(untitled)") \($0.notes)" }), folder \(folder), answer \(view.answer)"
  }
}
