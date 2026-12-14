import Foundation
import MemoCore

extension MarkdownFileOracle {
  enum HandLine {
    case heading([String], padded: Bool)
    case bareHeading
    case item(box: String, [String])
    case bullet([String])
    case loose([String])
    case indented([String])
    case blank(String)

    var text: String {
      switch self {
      case .heading(let words, let padded): padded ? "##   " + words.joined(separator: " ") + "  " : "## " + words.joined(separator: " ")
      case .bareHeading: "##"
      case .item(let box, let words): words.isEmpty ? "- \(box)" : "- \(box) " + words.joined(separator: " ")
      case .bullet(let words): "- " + words.joined(separator: " ")
      case .loose(let words): words.joined(separator: " ")
      case .indented(let words): "  " + words.joined(separator: " ")
      case .blank(let spaces): spaces
      }
    }
  }

  struct HandFile {
    var lines: [HandLine]
    var newline: String
    var byteOrderMark: Bool
    var finalNewline: Bool

    var text: String {
      (byteOrderMark ? "\u{FEFF}" : "") + lines.map(\.text).joined(separator: newline) + (finalNewline && !lines.isEmpty ? newline : "")
    }
  }

  enum FileProbe {
    case serialize
    case roundTrip
    case reserialize
    case freshIDs
    case handWritten(HandFile)
  }

  struct HandReading: Equatable {
    var words: [String]
    var sections: Int, notes: Int, done: Int
  }

  enum FileReading: Equatable {
    case file(String)
    case board([SectionSketch])
    case ids(Int)
    case hand(HandReading)
  }

  enum MarkdownFileLaw: OracleLaw {
    case layout, roundTrip, freshIDs, losesNothing

    var text: LawText {
      switch self {
      case .layout:
        LawText(
          statement: "serialize writes each section that has a title or notes, a blank line between them: '## Title' ('##' for an empty one), then each note as '- [ ] ' or '- [x] ' and its first line, later lines indented two spaces, blank lines empty, trailing blank lines dropped; every line ends in a newline, and an empty board is an empty file.",
          authority: "MarkdownFile's doc comment; markdownItem's ('continuation lines are indented two spaces and blank lines stay empty'); 'serialize writes the documented layout with a trailing newline', 'an empty board serializes to an empty file'.",
          limits: "Section titles are single lines, as Board's operations keep them.")
      case .roundTrip:
        LawText(
          statement: "Parsing a serialized board gives it back as a user sees it, titles trimmed and each note's blank-only lines emptied and trailing blank lines dropped; serializing that again writes that board's layout, the same file when nothing needed trimming.",
          authority: "'round trip keeps ...', 'serializing the reparsed board reproduces the same file', 'blank lines at the end of a note are not kept', 'trailing spaces on a line are preserved'.",
          limits: "Ids are not compared; freshIDs covers them.")
      case .freshIDs:
        LawText(
          statement: "Every parse mints its own id for each note and section, so two parses share none.",
          authority: "'every parsed note gets its own id', 'ids are fresh on every parse'.",
          limits: "None.")
      case .losesNothing:
        LawText(
          statement: "A hand-written file loses no word: parse keeps every word of every line in order, one section per heading after the untitled one, a done note per '- [x]' or '- [X]' line, and a new note for each item or bullet, for an indented line with no note open, and for any other line that follows a blank line or no note.",
          authority: "MarkdownFile's doc comments ('Hand-edited files lose nothing: a plain - bullet becomes an open note, and any other line continues the previous note or starts a note of its own after a blank line'); 'CRLF files parse like LF files', 'a byte order mark does not hide the first heading', 'capital X and bare checkbox lines parse'.",
          limits: "Judges words, counts and note boundaries, not exact texts; MarkdownFileChecks keeps byte-level parse fixtures for those.")
      }
    }
  }

  private static let handWords = ["milk", "eggs", "卵", "Work", "a1", "買い物"]
}

enum MarkdownFileOracle: Oracle {
  typealias Setup = [SectionSketch]
  typealias Action = FileProbe
  typealias Value = FileReading
  typealias Law = MarkdownFileLaw

  static let id = "markdown-file"
  static let owns = ["Sources/MemoCore/MarkdownFile.swift", "Sources/MemoCore/MarkdownItem.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300

  static func layout(_ sections: [SectionSketch]) -> String {
    var lines: [String] = []
    for section in sections where section.title != nil || !section.notes.isEmpty {
      if !lines.isEmpty { lines.append("") }
      if let title = section.title { lines.append(title.isEmpty ? "##" : "## \(title)") }
      for note in section.notes { lines.append(BoardOracle.BoardModel.item(note.done ? "- [x] " : "- [ ] ", note.text)) }
    }
    return lines.map { $0 + "\n" }.joined()
  }

  static func canonical(_ text: String) -> String {
    var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n").map { $0.allSatisfy(\.isWhitespace) ? "" : $0 }
    while lines.count > 1, lines.last == "" { lines.removeLast() }
    return lines.joined(separator: "\n")
  }

  static func canonical(_ sections: [SectionSketch]) -> [SectionSketch] {
    let board = sections.first?.title == nil && !sections.isEmpty ? sections : [SectionSketch(title: nil)] + sections
    return board.map { section in
      SectionSketch(title: section.title?.trimmingCharacters(in: .whitespaces), notes: section.notes.map { NoteSketch(text: canonical($0.text), done: $0.done) })
    }
  }

  static func words(_ line: HandLine) -> [String] {
    switch line {
    case .heading(let words, _), .item(_, let words), .bullet(let words), .loose(let words), .indented(let words): words
    case .bareHeading, .blank: []
    }
  }

  static func hand(_ file: HandFile) -> HandReading {
    var sections = 1, notes = 0, done = 0
    var open = false, blankSince = false
    for line in file.lines {
      switch line {
      case .blank: blankSince = blankSince || open
      case .heading, .bareHeading: (sections, open) = (sections + 1, false)
      case .item(let box, _):
        (notes, open) = (notes + 1, true)
        if box != "[ ]" { done += 1 }
      case .bullet: (notes, open) = (notes + 1, true)
      case .indented: if !open { (notes, open) = (notes + 1, true) }
      case .loose: if !open || blankSince { (notes, open) = (notes + 1, true) }
      }
      if case .blank = line { continue }
      blankSince = false
    }
    return HandReading(words: file.lines.flatMap(words), sections: sections, notes: notes, done: done)
  }

  static func model(_ history: Run) -> [Expected<Self>] {
    let canonical = canonical(history.setup)
    return history.actions.enumerated().map { index, probe -> Expected<Self> in
      switch probe {
      case .serialize: Expected(checkpoint: .action(index), value: .file(layout(history.setup)), law: .layout)
      case .roundTrip: Expected(checkpoint: .action(index), value: .board(canonical), law: .roundTrip)
      case .reserialize: Expected(checkpoint: .action(index), value: .file(layout(canonical)), law: .roundTrip)
      case .freshIDs: Expected(checkpoint: .action(index), value: .ids(2 * canonical.reduce(0) { $0 + 1 + $1.notes.count }), law: .freshIDs)
      case .handWritten(let file): Expected(checkpoint: .action(index), value: .hand(hand(file)), law: .losesNothing)
      }
    }
  }

  static func board(_ setup: [SectionSketch]) -> Board {
    Board(sections: setup.map { Section(title: $0.title, notes: $0.notes.map { Note(text: $0.text, isDone: $0.done) }) })
  }

  static func sight(_ board: Board) -> [SectionSketch] { BoardSketch(board).sections }

  static func drive(_ history: Run, _ observe: (Step, FileReading) -> Void) { drive(history, reparse: sight, observe) }

  static func drive(_ history: Run, reparse: (Board) -> [SectionSketch], _ observe: (Step, FileReading) -> Void) {
    let file = MarkdownFile.serialize(board(history.setup))
    for (index, probe) in history.actions.enumerated() {
      switch probe {
      case .serialize: observe(.action(index), .file(file))
      case .roundTrip: observe(.action(index), .board(reparse(MarkdownFile.parse(file))))
      case .reserialize: observe(.action(index), .file(MarkdownFile.serialize(MarkdownFile.parse(file))))
      case .freshIDs:
        let parses = [MarkdownFile.parse(file), MarkdownFile.parse(file)]
        let ids = parses.flatMap { $0.sections.map(\.id.raw) + $0.allNotes.map(\.id.raw) }
        observe(.action(index), .ids(Set(ids).count))
      case .handWritten(let hand):
        let parsed = MarkdownFile.parse(hand.text)
        let words = parsed.sections.flatMap { section in
          (section.title.map { [$0] } ?? []) + section.notes.map(\.text)
        }.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        observe(.action(index), .hand(HandReading(words: words, sections: parsed.sections.count, notes: parsed.allNotes.count, done: parsed.doneIDs.count)))
      }
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    history.setup.dropFirst().allSatisfy { $0.title != nil } && history.setup.allSatisfy { $0.title?.contains(where: \.isNewline) != true }
  }

  static func text(_ random: inout Lcg) -> String {
    let fragments = [
      "a", "line one", "日本語のメモ", "", "  ", "\t", "  indented", "\ttabbed", "- [ ] looks like a note", "## looks like a heading", "- bullet",
      "# not a section", "#tag", "trailing   ", "\r\nafter a CRLF", "- [x]",
    ]
    var lines = (0...random.next(3)).map { _ in fragments[random.next(fragments.count)] }
    if random.next(6) == 0 { lines.append(contentsOf: Array(repeating: "", count: 1 + random.next(2))) }
    return lines.joined(separator: "\n")
  }

  static func handFile(_ random: inout Lcg) -> HandFile {
    func words() -> [String] { (0..<(1 + random.next(3))).map { _ in handWords[random.next(handWords.count)] } }
    let lines = (0..<random.next(9)).map { _ -> HandLine in
      switch random.next(14) {
      case 0, 1: .heading(words(), padded: random.next(2) == 0)
      case 2: .bareHeading
      case 3, 4: .item(box: ["[ ]", "[x]", "[X]"][random.next(3)], random.next(4) == 0 ? [] : words())
      case 5: .bullet(words())
      case 6, 7, 8: .loose(words())
      case 9, 10: .indented(words())
      default: .blank(["", "  "][random.next(2)])
      }
    }
    return HandFile(lines: lines, newline: ["\n", "\n", "\r\n", "\r"][random.next(4)], byteOrderMark: random.next(5) == 0, finalNewline: random.next(3) > 0)
  }

  static func generate(_ random: inout Lcg) -> Run {
    var setup: [SectionSketch] = []
    if random.next(6) > 0 { setup.append(SectionSketch(title: nil)) }
    for _ in 0..<random.next(4) {
      setup.append(SectionSketch(title: ["Work", "  Padded  ", "", "日本語", "#tag", "- [ ] not a note"][random.next(6)]))
    }
    for index in setup.indices {
      for _ in 0..<random.next(4) { setup[index].notes.append(NoteSketch(text: text(&random), done: random.next(3) == 0)) }
    }
    let hands = (0..<random.next(3)).map { _ in FileProbe.handWritten(handFile(&random)) }
    return History(setup: setup, actions: [.serialize, .roundTrip, .reserialize, .freshIDs] + hands)
  }

  static var fixed: [FixedHistory<[SectionSketch], FileProbe>] {
    func s(_ title: String?, _ notes: NoteSketch...) -> SectionSketch { SectionSketch(title: title, notes: notes) }
    func n(_ text: String, done: Bool = false) -> NoteSketch { NoteSketch(text: text, done: done) }
    func trip(_ label: String, _ setup: [SectionSketch]) -> FixedHistory<[SectionSketch], FileProbe> {
      FixedHistory(name: "round trip keeps \(label)", history: History(setup: setup, actions: [.roundTrip, .reserialize]))
    }
    func hand(_ name: String, _ lines: [HandLine], newline: String = "\n", finalNewline: Bool = true) -> FixedHistory<[SectionSketch], FileProbe> {
      let file = HandFile(lines: lines, newline: newline, byteOrderMark: false, finalNewline: finalNewline)
      return FixedHistory(name: name, history: History(setup: [], actions: [.handWritten(file)]))
    }
    let everything = [
      s(nil, n("a"), n("b", done: true)), s("Work", n("line one\nline two\n\nline four"), n("single")), s("Empty"), s("日本語", n("日本語のメモ\n二行目", done: true)),
    ]
    return [
      FixedHistory(name: "serialize writes the documented layout with a trailing newline", history: History(setup: everything, actions: [.serialize])),
      FixedHistory(name: "an empty board serializes to an empty file", history: History(setup: [], actions: [.serialize])),
      FixedHistory(name: "every parsed note gets its own id; ids are fresh on every parse", history: History(setup: everything, actions: [.freshIDs])),
      trip("a board with every feature", everything),
      trip("two blank lines inside a note", [s(nil, n("a\n\n\nb"))]),
      trip("indented continuation lines", [s(nil, n("a\n  indented\n\ttabbed"))]),
      trip("note text that looks like file syntax", [s(nil, n("intro\n- [ ] looks like a note\n## looks like a heading\n- bullet"))]),
      trip("an empty untitled section before a heading", [s(nil), s("Only heading")]),
      trip("empty notes", [s(nil, n("")), s("S", n("", done: true))]),
      trip("a leading blank line in a note", [s(nil, n("\nstarts with a blank line"))]),
      trip("hash lines inside a note", [s(nil, n("# not a section\n#tag"))]),
      trip("the empty board", []),
      FixedHistory(name: "blank lines at the end of a note are not kept", history: History(setup: [s(nil, n("trailing\n\n"))], actions: [.roundTrip])),
      hand("an empty file parses to one untitled empty section", []),
      hand("a blank file parses to one untitled empty section", [.blank(""), .blank(""), .blank("  ")]),
    ]
  }

  static var states: [DeclaredState<[SectionSketch], FileProbe>] {
    func note(_ name: String, _ test: @escaping (String) -> Bool) -> DeclaredState<[SectionSketch], FileProbe> {
      DeclaredState(name: name) { $0.setup.contains { $0.notes.contains { test($0.text) } } }
    }
    func board(_ name: String, _ test: @escaping ([SectionSketch]) -> Bool) -> DeclaredState<[SectionSketch], FileProbe> {
      DeclaredState(name: name) { test($0.setup) }
    }
    func file(_ name: String, _ test: @escaping (HandFile) -> Bool) -> DeclaredState<[SectionSketch], FileProbe> {
      DeclaredState(name: name) { history in
        history.actions.contains { if case .handWritten(let file) = $0 { test(file) } else { false } }
      }
    }
    func follows(_ file: HandFile, _ test: (HandLine, HandLine) -> Bool) -> Bool {
      zip(file.lines, file.lines.dropFirst()).contains(where: test)
    }
    return [
      note("a note has a blank-only line before more text") { $0.contains("\n  \n") || $0.contains("\n\t\n") },
      note("a note ends in blank lines") { $0.hasSuffix("\n") },
      note("a note holds a CRLF") { $0.contains("\r\n") },
      note("a note's later line looks like an item or a heading") { $0.contains("\n- [ ]") || $0.contains("\n## ") },
      note("a note's first line is blank") { $0.split(separator: "\n", omittingEmptySubsequences: false).first?.allSatisfy(\.isWhitespace) == true },
      note("a line keeps trailing spaces") { $0.contains("trailing   ") },
      board("the board is empty") { $0.isEmpty },
      board("an empty untitled section comes before a heading") { $0.first.map { $0.title == nil && $0.notes.isEmpty } == true && $0.count > 1 },
      board("a titled section is empty") { $0.contains { $0.title != nil && $0.notes.isEmpty } },
      board("a section's title is empty") { $0.contains { $0.title == "" } },
      board("a section's title is padded") { $0.contains { $0.title?.hasPrefix(" ") == true } },
      board("the first section given is titled") { $0.first?.title != nil },
      file("a loose line continues a note") { follows($0) { if case .item = $0, case .loose = $1 { true } else { false } } },
      file("a loose line after a blank starts a note") { file in
        zip(file.lines, zip(file.lines.dropFirst(), file.lines.dropFirst(2))).contains { first, rest in
          if case .item = first, case .blank = rest.0, case .loose = rest.1 { true } else { false }
        }
      },
      file("an indented line after a blank continues a note") { file in
        zip(file.lines, zip(file.lines.dropFirst(), file.lines.dropFirst(2))).contains { first, rest in
          if case .item = first, case .blank = rest.0, case .indented = rest.1 { true } else { false }
        }
      },
      file("an indented line opens a note") { follows($0) { if case .heading = $0, case .indented = $1 { true } else { false } } },
      file("a bare checkbox line") { $0.lines.contains { if case .item(_, let words) = $0 { words.isEmpty } else { false } } },
      file("a capital X item") { $0.lines.contains { if case .item("[X]", _) = $0 { true } else { false } } },
      file("a padded heading") { $0.lines.contains { if case .heading(_, true) = $0 { true } else { false } } },
      file("a bare ## heading") { $0.lines.contains { if case .bareHeading = $0 { true } else { false } } },
      file("a CRLF file") { $0.newline == "\r\n" && $0.lines.count > 2 },
      file("a CR file") { $0.newline == "\r" && $0.lines.count > 2 },
      file("a byte order mark before a heading") { file in
        file.byteOrderMark && { if case .heading = file.lines.first { true } else { false } }()
      },
      file("a file without a final newline") { !$0.finalNewline && !$0.lines.isEmpty },
    ]
  }

  static var calibrations: [Calibration<MarkdownFileOracle>] {
    func corrupt(_ law: MarkdownFileLaw, _ wrong: String, _ change: @escaping (FileProbe, FileReading) -> FileReading) -> Calibration<MarkdownFileOracle> {
      Calibration(law: law, wrong: wrong, answer: .trace { history, observed in
        observed.map { seen in
          guard case .action(let index) = seen.checkpoint else { return seen }
          return Observed(checkpoint: seen.checkpoint, value: change(history.actions[index], seen.value))
        }
      })
    }
    return [
      corrupt(.layout, "a file without its final newline") { probe, reading in
        guard case .serialize = probe, case .file(let file) = reading, file.hasSuffix("\n") else { return reading }
        return .file(String(file.dropLast()))
      },
      Calibration(law: .roundTrip, wrong: "a round trip that loses done marks", answer: .driver { history, _, observe in
        drive(history, reparse: { board in sight(board).map { SectionSketch(title: $0.title, notes: $0.notes.map { NoteSketch(text: $0.text) }) } }, observe)
      }),
      corrupt(.freshIDs, "a second parse that reuses the first one's ids") { _, reading in
        guard case .ids(let count) = reading else { return reading }
        return .ids(count / 2)
      },
      corrupt(.losesNothing, "a parse that drops the last word of a file") { _, reading in
        guard case .hand(var hand) = reading else { return reading }
        hand.words = Array(hand.words.dropLast())
        return .hand(hand)
      },
    ]
  }

  static func render(_ sections: [SectionSketch]) -> String {
    sections.map { section in
      (section.title.map { "## \($0.debugDescription)" } ?? "·") + ":" + section.notes.map { " \($0.text.debugDescription)\($0.done ? "✓" : "")" }.joined()
    }.joined(separator: " / ")
  }

  static func describe(_ setup: [SectionSketch]) -> String { render(setup) }

  static func describe(_ probe: FileProbe) -> String {
    if case .handWritten(let file) = probe { return "hand-written \(file.text.debugDescription)" }
    return "\(probe)"
  }

  static func show(_ value: FileReading) -> String {
    switch value {
    case .file(let file): file.debugDescription
    case .board(let sections): render(sections)
    case .ids(let count): "\(count) ids"
    case .hand(let hand): "words \(hand.words.joined(separator: " ")); sections \(hand.sections), notes \(hand.notes), done \(hand.done)"
    }
  }
}
