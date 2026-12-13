import Foundation
import MemoCore

/// A note or section as a user sees it. `key` names it across actions: the oracle's stand-in for its id, nil when the
/// board holds an id no action ever handed out.
struct NoteSight: Equatable {
  var key: Int?
  var text: String
  var done: Bool
}

struct SectionSight: Equatable {
  var key: Int?
  var title: String?
  var notes: [NoteSight]
}

struct BoardSight: Equatable {
  var sections: [SectionSight]
  /// What a read returns; nil for an edit.
  var answer: String?
}

func render(_ sections: [SectionSight]) -> String {
  func key(_ key: Int?) -> String { key.map(String.init) ?? "?" }
  return sections.map { section in
    let notes = section.notes.map { " \($0.text.debugDescription)#\(key($0.key))\($0.done ? "✓" : "")" }
    return (section.title.map { "## \($0.debugDescription)" } ?? "·") + "#\(key(section.key)):" + notes.joined()
  }.joined(separator: " / ")
}

/// Where moved notes land, by key: before a note, at the end of a section, or in the slot just below a note.
enum Slot: Equatable {
  case before(Int)
  case end(Int)
  case below(Int)
}

/// Note keys and section keys are separate. A note or section an action creates gets the key the action names.
enum BoardAction {
  case add(String, to: Int?, key: Int)
  case setText(String, of: Int)
  case saveEdit(String, of: Int, from: String, at: Slot?, key: Int)
  case toggleDone([Int])
  case delete([Int])
  case merge([Int])
  case moveToSection([Int], Int)
  case move([Int], Slot)
  case reorder(Int, to: Int)
  case addSection(String, key: Int)
  case renameSection(Int, String)
  case deleteSection(Int)
  case filter(String)
  case copy([Int], asList: Bool)
  case find(Int)
  case slotBelow(Int, hidingDone: Bool)
  case carry([Int])
  case composer(String)
}

enum BoardLaw: OracleLaw {
  case invariant, adds, edits, toggles, deletes, merges, moves, reorders, sections, filters, copies, finds, composer

  var text: LawText {
    switch self {
    case .invariant:
      LawText(
        statement: "A board always has an untitled first section and only that one is untitled: Board(sections:) adds an empty one when the first given is titled or none is given.",
        authority: "Board's doc comment ('sections is never empty, and only sections[0] may be untitled'); 'an empty board has one untitled section', '2000 random edits never break the board invariant'.",
        limits: "Setups never give an untitled section after the first; the invariant says nothing of them.")
    case .adds:
      LawText(
        statement: "add appends a new open note at the end of the named section, or of the last section when none is named or the name is unknown, and returns its id.",
        authority: "Board.add's doc comment; 'add without a section appends to the last section', 'add to an unknown section falls back to the last section', 'a new note is not done'.",
        limits: "Texts are never empty and carry no attachments.")
    case .edits:
      LawText(
        statement: "setText replaces a note's text in place. saveEdit writes through to a note that still exists; for one that is gone, changed text comes back as a new note at the slot taken when the edit began, or at the end of the last section when that slot is gone too, and unchanged text adds nothing.",
        authority: "Board.saveEdit's doc comment; 'setText replaces the text in place', 'setText on an unknown id changes nothing'.",
        limits: "The slot is taken from the board as the action starts, as the editor does when it opens.")
    case .toggles:
      LawText(
        statement: "toggleDone marks every selected note done, or every one undone when all of them already are; unknown ids are ignored.",
        authority: "Board.toggleDone's doc comment; 'toggleDone on a mixed selection checks every note', 'toggleDone on a fully done selection unchecks every note'.",
        limits: "None.")
    case .deletes:
      LawText(
        statement: "delete removes the selected notes from every section and keeps everything else, sections included, in order.",
        authority: "'delete removes notes across sections and keeps the sections', 'deleting every note leaves empty sections', 'delete of an unknown id changes nothing'.",
        limits: "None.")
    case .merges:
      LawText(
        statement: "merge joins the selected texts, in display order, with a blank line into the first one, closing a code fence a text leaves open, removes the rest, and returns the survivor, which keeps its section, place and done mark; nil when no selected note exists.",
        authority: "Board.merge's doc comment; 'merge returns the first note in display order, not set order', 'the survivor keeps its own done mark', 'merging after an unclosed code fence keeps the next note's picture an attachment'.",
        limits: "Fences are judged only as lines of three or more backticks or tildes at the line start, the CommonMark subset the histories use.")
    case .moves:
      LawText(
        statement: "move pulls the selected notes out of every section and drops them together, in display order, before the anchor or at the end of a section; placed before a moving note they land before the next note that stays. Moving to a section skips notes already in it. An unknown target changes nothing.",
        authority: "Board.move's doc comments and Placement.after's; 'notes already in the target keep their place and the rest follow in display order', 'dropping a selection before one of its own notes lands it before the next note that stays', 'dropping on the lower half of a note puts the dragged note right after it'.",
        limits: "The slot below a note is taken from the whole board, done notes included; finds judges Placement.after over shown notes.")
    case .reorders:
      LawText(
        statement: "reorder moves one note to an index within its own section, clamped to the section.",
        authority: "Board.reorder's doc comment; 'reorder to a middle index is the note's final index', 'reorder past the end clamps to the end', 'reorder below zero clamps to the front'.",
        limits: "None.")
    case .sections:
      LawText(
        statement: "addSection appends a titled section and returns it; renameSection retitles any section but the untitled one; deleteSection removes any section but the untitled one and appends its notes to the section before it. Titles are kept on one line: lines trimmed, blank ones dropped, the rest joined by a space.",
        authority: "Board.deleteSection's doc comment; 'a section title is trimmed and kept on one line', 'the untitled section and unknown ids cannot be renamed', 'deleting a middle section appends its notes to the section before it'.",
        limits: "None.")
    case .filters:
      LawText(
        statement: "filtered(by:) keeps, in display order, the notes whose text contains the query ignoring case, diacritics and width, drops titled sections left empty, keeps the untitled one, and keeps everything for a blank query; the board itself is unchanged.",
        authority: "Board.filtered's doc comment; 'search does not fold voiced kana into plain kana', 'surrounding spaces in the query are ignored', 'sections without matches disappear, the untitled one stays'.",
        limits: "Folding is judged on ASCII, full-width ASCII, Latin-1 accents and kana; other scripts are not generated.")
    case .copies:
      LawText(
        statement: "A plain copy joins the selected texts with a blank line in display order. A list copy makes each a '- ' item, continuation lines indented two spaces, blank lines empty, trailing blank lines dropped.",
        authority: "Board.copyContent's and markdownItem's doc comments; 'list copy indents continuation lines and leaves blank lines empty', 'list copy has no checkbox for done notes'.",
        limits: "Texts carry no attachments; the attachment oracle's suites cover which files travel.")
    case .finds:
      LawText(
        statement: "note(id) and section(of:) find a note and its section, doneIDs holds every done note, Placement.after names the slot below a shown note, and note ids survive a JSON round trip for a drag.",
        authority: "Board.doneIDs' and Placement.after's doc comments; 'note(id) is nil for an unknown id', 'a hidden note is skipped when finding the slot below', 'note ids survive being encoded for a drag and decoded on drop'.",
        limits: "Hidden means done; a search's hiding is VisibleBoard's business.")
    case .composer:
      LawText(
        statement: "A composer text of one line starting with '## ' names a section, trimmed; anything else, or a blank title, is a note.",
        authority: "Board.sectionTitle's doc comment; 'the section title is trimmed', 'not a section title, so a note'.",
        limits: "None.")
    }
  }
}

/// The board as the requirement describes it, in the oracle's own terms.
struct BoardModel {
  var sections: [SectionSight]

  init(_ setup: [SectionSight]) {
    sections = setup.first.map { $0.title == nil } == true ? setup : [SectionSight(key: 0, title: nil, notes: [])] + setup
  }

  var notes: [NoteSight] { sections.flatMap(\.notes) }
  func has(_ key: Int) -> Bool { notes.contains { $0.key == key } }
  func section(_ key: Int) -> Int? { sections.firstIndex { $0.key == key } }
  func owner(of key: Int) -> Int? { sections.firstIndex { $0.notes.contains { $0.key == key } } }

  static func singleLine(_ title: String) -> String {
    title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
  }

  enum Target { case before(Int), end(Int) }

  func target(_ slot: Slot) -> Target? {
    switch slot {
    case .before(let anchor): return .before(anchor)
    case .end(let section): return .end(section)
    case .below(let note):
      guard let owner = owner(of: note), let index = sections[owner].notes.firstIndex(where: { $0.key == note }) else { return nil }
      let next = sections[owner].notes.dropFirst(index + 1).first
      return next.map { .before($0.key!) } ?? .end(sections[owner].key!)
    }
  }

  mutating func move(_ keys: Set<Int>, to target: Target) {
    let destination: Int
    var stays: Int?
    switch target {
    case .end(let section):
      guard let found = self.section(section) else { return }
      destination = found
    case .before(let anchor):
      guard let found = owner(of: anchor) else { return }
      destination = found
      let from = sections[found].notes.firstIndex { $0.key == anchor }!
      stays = sections[found].notes[from...].first { !keys.contains($0.key!) }?.key
    }
    let moving = notes.filter { keys.contains($0.key!) }
    for index in sections.indices { sections[index].notes.removeAll { keys.contains($0.key!) } }
    let at = stays.flatMap { key in sections[destination].notes.firstIndex { $0.key == key } } ?? sections[destination].notes.count
    sections[destination].notes.insert(contentsOf: moving, at: at)
  }

  mutating func add(_ text: String, to section: Int?, key: Int) {
    let target = section.flatMap(self.section) ?? sections.count - 1
    sections[target].notes.append(NoteSight(key: key, text: text, done: false))
  }

  mutating func setText(_ text: String, of key: Int) {
    for s in sections.indices {
      for n in sections[s].notes.indices where sections[s].notes[n].key == key { sections[s].notes[n].text = text }
    }
  }

  static func fence(_ line: Substring) -> (mark: Character, length: Int)? {
    guard let mark = line.first, mark == "`" || mark == "~" else { return nil }
    let length = line.prefix { $0 == mark }.count
    return length >= 3 ? (mark, length) : nil
  }

  static func join(_ texts: [String]) -> String {
    var joined = ""
    var open: (mark: Character, length: Int)?
    for (index, text) in texts.enumerated() {
      if index > 0 {
        if let fence = open { joined += "\n" + String(repeating: fence.mark, count: fence.length) }
        open = nil
        joined += "\n\n"
      }
      joined += text
      for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        if let fence = open {
          let run = line.prefix { $0 == fence.mark }.count
          if run >= fence.length, line.dropFirst(run).allSatisfy(\.isWhitespace) { open = nil }
        } else {
          open = Self.fence(line)
        }
      }
    }
    return joined
  }

  static func fold(_ text: String) -> String {
    let accents: [Character: Character] = [
      "à": "a", "á": "a", "â": "a", "ä": "a", "ã": "a", "å": "a", "è": "e", "é": "e", "ê": "e", "ë": "e", "ì": "i", "í": "i",
      "î": "i", "ï": "i", "ò": "o", "ó": "o", "ô": "o", "ö": "o", "õ": "o", "ù": "u", "ú": "u", "û": "u", "ü": "u", "ç": "c", "ñ": "n",
    ]
    return String(text.map { character -> Character in
      var character = character
      if let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1, (0xFF01...0xFF5E).contains(scalar.value) {
        character = Character(Unicode.Scalar(scalar.value - 0xFEE0)!)
      }
      let lower = Character(character.lowercased())
      return accents[lower] ?? lower
    })
  }

  func filtered(_ query: String) -> [SectionSight] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return sections }
    let needle = Self.fold(query)
    return sections.enumerated().compactMap { index, section in
      var section = section
      section.notes = section.notes.filter { Self.fold($0.text).contains(needle) }
      return index == 0 || !section.notes.isEmpty ? section : nil
    }
  }

  static func item(_ marker: String, _ text: String) -> String {
    var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isWhitespace) ? "" : String($0) }
    while lines.count > 1, lines.last == "" { lines.removeLast() }
    let head = lines[0].isEmpty ? String(marker.dropLast()) : marker + lines[0]
    return ([head] + lines.dropFirst().map { $0.isEmpty ? "" : "  " + $0 }).joined(separator: "\n")
  }

  func doneKeys() -> String { notes.filter(\.done).map { $0.key! }.sorted().map(String.init).joined(separator: ",") }

  mutating func apply(_ action: BoardAction) -> String? {
    switch action {
    case .add(let text, let section, let key):
      add(text, to: section, key: key)
    case .setText(let text, let key):
      setText(text, of: key)
    case .saveEdit(let text, let key, let original, let slot, let newKey):
      if has(key) {
        setText(text, of: key)
      } else if text != original {
        let landing = slot.flatMap(target)
        add(text, to: nil, key: newKey)
        if let landing { move([newKey], to: landing) }
      }
    case .toggleDone(let keys):
      let selected = notes.filter { keys.contains($0.key!) }
      guard !selected.isEmpty else { return nil }
      let done = !selected.allSatisfy(\.done)
      for s in sections.indices {
        for n in sections[s].notes.indices where keys.contains(sections[s].notes[n].key!) { sections[s].notes[n].done = done }
      }
    case .delete(let keys):
      for s in sections.indices { sections[s].notes.removeAll { keys.contains($0.key!) } }
    case .merge(let keys):
      let selected = notes.filter { keys.contains($0.key!) }
      guard let survivor = selected.first else { return "survivor none" }
      let others = Set(selected.dropFirst().map { $0.key! })
      for s in sections.indices { sections[s].notes.removeAll { others.contains($0.key!) } }
      setText(Self.join(selected.map(\.text)), of: survivor.key!)
      return "survivor \(survivor.key!)"
    case .moveToSection(let keys, let section):
      guard let index = self.section(section) else { return nil }
      let there = Set(sections[index].notes.map { $0.key! })
      move(Set(keys).subtracting(there), to: .end(section))
    case .move(let keys, let slot):
      if let landing = target(slot) { move(Set(keys), to: landing) }
    case .reorder(let key, let index):
      guard let owner = owner(of: key) else { return nil }
      let note = sections[owner].notes.remove(at: sections[owner].notes.firstIndex { $0.key == key }!)
      sections[owner].notes.insert(note, at: min(max(index, 0), sections[owner].notes.count))
    case .addSection(let title, let key):
      sections.append(SectionSight(key: key, title: Self.singleLine(title), notes: []))
    case .renameSection(let section, let title):
      if let index = self.section(section), index > 0 { sections[index].title = Self.singleLine(title) }
    case .deleteSection(let section):
      guard let index = self.section(section), index > 0 else { return nil }
      sections[index - 1].notes += sections[index].notes
      sections.remove(at: index)
    case .filter(let query):
      return render(filtered(query))
    case .copy(let keys, let asList):
      let texts = notes.filter { keys.contains($0.key!) }.map(\.text)
      return asList ? texts.map { Self.item("- ", $0) }.joined(separator: "\n") : texts.joined(separator: "\n\n")
    case .find(let key):
      let found = notes.first { $0.key == key }.map { "\($0.text.debugDescription) done \($0.done) in \(sections[owner(of: key)!].key!)" }
      return (found ?? "none") + "; done notes " + doneKeys()
    case .slotBelow(let key, let hidingDone):
      let shown = sections.map { section in
        SectionSight(key: section.key, title: section.title, notes: hidingDone ? section.notes.filter { !$0.done } : section.notes)
      }
      guard let owner = shown.firstIndex(where: { $0.notes.contains { $0.key == key } }) else { return "none" }
      let index = shown[owner].notes.firstIndex { $0.key == key }!
      return shown[owner].notes.dropFirst(index + 1).first.map { "before \($0.key!)" } ?? "end \(shown[owner].key!)"
    case .carry(let keys):
      return keys.map(String.init).joined(separator: ",")
    case .composer(let text):
      guard text.hasPrefix("## "), !text.contains(where: \.isNewline) else { return "note" }
      let title = text.dropFirst(3).trimmingCharacters(in: .whitespaces)
      return title.isEmpty ? "note" : "section \(title)"
    }
    return nil
  }
}

extension BoardAction {
  var law: BoardLaw {
    switch self {
    case .add: .adds
    case .setText, .saveEdit: .edits
    case .toggleDone: .toggles
    case .delete: .deletes
    case .merge: .merges
    case .moveToSection, .move: .moves
    case .reorder: .reorders
    case .addSection, .renameSection, .deleteSection: .sections
    case .filter: .filters
    case .copy: .copies
    case .find, .slotBelow, .carry: .finds
    case .composer: .composer
    }
  }

  /// The note keys this action hands out.
  var creates: Int? {
    switch self {
    case .add(_, _, let key), .saveEdit(_, _, _, _, let key): key
    default: nil
    }
  }
}

/// Plays actions on a real Board, mapping keys to the ids production hands out.
private struct BoardPlayer {
  var board: Board
  var notes: [Int: NoteID] = [:]
  var sections: [Int: SectionID] = [:]

  init(_ setup: [SectionSight], extraUntitled: Bool) {
    var given: [Section] = []
    for sight in setup {
      let made = Section(title: sight.title, notes: sight.notes.map { Note(text: $0.text, isDone: $0.done) })
      for (note, made) in zip(sight.notes, made.notes) { notes[note.key!] = made.id }
      sections[sight.key!] = made.id
      given.append(made)
    }
    board = Board(sections: extraUntitled ? [Section(title: nil)] + given : given)
    if sections[0] == nil, let first = board.sections.first { sections[0] = first.id }
  }

  func id(_ key: Int) -> NoteID { notes[key] ?? NoteID() }
  func ids(_ keys: [Int]) -> Set<NoteID> { Set(keys.map(id)) }
  func sid(_ key: Int) -> SectionID { sections[key] ?? SectionID() }
  func key(_ id: NoteID) -> Int? { notes.first { $0.value == id }?.key }
  func key(_ id: SectionID) -> Int? { sections.filter { $0.value == id }.map(\.key).min() }

  func sight(_ sections: [Section]) -> [SectionSight] {
    sections.map { section in
      SectionSight(key: key(section.id), title: section.title, notes: section.notes.map { NoteSight(key: key($0.id), text: $0.text, done: $0.isDone) })
    }
  }

  func placement(_ slot: Slot) -> Placement? {
    switch slot {
    case .before(let anchor): .before(id(anchor))
    case .end(let section): .end(of: sid(section))
    case .below(let note): Placement.after(id(note), in: board.sections)
    }
  }

  func show(_ placement: Placement?) -> String {
    switch placement {
    case .before(let id): "before \(key(id).map(String.init) ?? "?")"
    case .end(let section): "end \(key(section).map(String.init) ?? "?")"
    case nil: "none"
    }
  }

  mutating func apply(_ action: BoardAction) -> String? {
    switch action {
    case .add(let text, let section, let key):
      notes[key] = section.map { board.add(text, to: sid($0)) } ?? board.add(text)
    case .setText(let text, let key):
      board.setText(text, of: id(key))
    case .saveEdit(let text, let key, let original, let slot, let newKey):
      let before = Set(board.allNotes.map(\.id))
      board.saveEdit(text, of: id(key), from: original, at: slot.flatMap(placement))
      let made = board.allNotes.map(\.id).filter { !before.contains($0) }
      if made.count == 1 { notes[newKey] = made[0] }
    case .toggleDone(let keys):
      board.toggleDone(ids(keys))
    case .delete(let keys):
      board.delete(ids(keys))
    case .merge(let keys):
      return "survivor " + (board.merge(ids(keys)).map { key($0).map(String.init) ?? "?" } ?? "none")
    case .moveToSection(let keys, let section):
      board.move(ids(keys), to: sid(section))
    case .move(let keys, let slot):
      if let placement = placement(slot) { board.move(ids(keys), to: placement) }
    case .reorder(let key, let index):
      board.reorder(id(key), to: index)
    case .addSection(let title, let key):
      sections[key] = board.addSection(title)
    case .renameSection(let section, let title):
      board.renameSection(sid(section), to: title)
    case .deleteSection(let section):
      board.deleteSection(sid(section))
    case .filter(let query):
      return render(sight(board.filtered(by: query).sections))
    case .copy(let keys, let asList):
      return board.copyText(ids(keys), asList: asList)
    case .find(let key):
      let done = board.doneIDs.map { self.key($0) ?? -1 }.sorted().map(String.init).joined(separator: ",")
      let found = board.note(id(key)).map { note in
        "\(note.text.debugDescription) done \(note.isDone) in \(board.section(of: note.id).flatMap(self.key).map(String.init) ?? "?")"
      }
      return (found ?? "none") + "; done notes " + done
    case .slotBelow(let key, let hidingDone):
      var shown = board.sections
      if hidingDone { for index in shown.indices { shown[index].notes.removeAll(where: \.isDone) } }
      return show(Placement.after(id(key), in: shown))
    case .carry(let keys):
      let carried = (try? JSONDecoder().decode([NoteID].self, from: JSONEncoder().encode(keys.map(id)))) ?? []
      return carried.map { self.key($0).map(String.init) ?? "?" }.joined(separator: ",")
    case .composer(let text):
      return Board.sectionTitle(inComposerText: text).map { "section \($0)" } ?? "note"
    }
    return nil
  }
}

private let sampleNames = ["u1", "u2", "w1", "w2", "w3", "h1", "h2"]

/// The old checks' sample: untitled u1, u2 (done); Work w1 w2 w3; Home h1 h2; Archive empty.
private var sample: [SectionSight] {
  func notes(_ names: String...) -> [NoteSight] {
    names.map { NoteSight(key: sampleNames.firstIndex(of: $0)!, text: $0, done: $0 == "u2") }
  }
  return [
    SectionSight(key: 0, title: nil, notes: notes("u1", "u2")), SectionSight(key: 1, title: "Work", notes: notes("w1", "w2", "w3")),
    SectionSight(key: 2, title: "Home", notes: notes("h1", "h2")), SectionSight(key: 3, title: "Archive", notes: []),
  ]
}

private func k(_ name: String) -> Int { sampleNames.firstIndex(of: name)! }
private func ks(_ names: String...) -> [Int] { names.map(k) }
private let untitled = 0, work = 1, home = 2, archive = 3
private let unknownNote = 999, unknownSection = 999

private let letters: [String] = ["a", "b", "e", "A", "É", "é", "á", "ａ", "Ｂ", "か", "が", "メ", "1"]

enum BoardOracle: Oracle {
  typealias Setup = [SectionSight]
  typealias Action = BoardAction
  typealias Value = BoardSight
  typealias Law = BoardLaw

  static let id = "board"
  static let owns = ["Sources/MemoCore/Board+Operations.swift", "Sources/MemoCore/Model.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300

  static func model(_ history: Run) -> [Expected<BoardSight, BoardLaw>] {
    var board = BoardModel(history.setup)
    var expected = [Expected(checkpoint: "setup", value: BoardSight(sections: board.sections, answer: nil), law: BoardLaw.invariant)]
    for (index, action) in history.actions.enumerated() {
      let answer = board.apply(action)
      expected.append(Expected(checkpoint: "action \(index)", value: BoardSight(sections: board.sections, answer: answer), law: action.law))
    }
    return expected
  }

  static func drive(_ history: Run, _ observe: (String, BoardSight) -> Void) { drive(history, observe: observe) }

  static func drive(
    _ history: Run, extraUntitled: Bool = false, rewrite: (BoardAction) -> BoardAction? = { $0 }, observe: (String, BoardSight) -> Void
  ) {
    var player = BoardPlayer(history.setup, extraUntitled: extraUntitled)
    observe("setup", BoardSight(sections: player.sight(player.board.sections), answer: nil))
    for (index, action) in history.actions.enumerated() {
      let answer = rewrite(action).flatMap { player.apply($0) }
      observe("action \(index)", BoardSight(sections: player.sight(player.board.sections), answer: answer))
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    let setup = history.setup
    guard setup.dropFirst().allSatisfy({ $0.title != nil }), setup.allSatisfy({ $0.key != nil && $0.notes.allSatisfy { $0.key != nil } }) else { return false }
    var board = BoardModel(setup)
    var named = Set(board.notes.map { $0.key! })
    var present = named
    var sectionKeys = Set(board.sections.map { $0.key! })
    for action in history.actions {
      if let key = action.creates {
        guard !named.contains(key) else { return false }
        named.insert(key)
      }
      switch action {
      case .add(let text, _, _), .saveEdit(let text, _, _, _, _), .setText(let text, _): if text.isEmpty { return false }
      case .addSection(_, let key):
        guard !sectionKeys.contains(key), key != 0 else { return false }
        sectionKeys.insert(key)
      case .carry(let keys): if !keys.allSatisfy(present.contains) { return false }
      default: break
      }
      _ = board.apply(action)
      present.formUnion(board.notes.map { $0.key! })
    }
    return true
  }

  static func text(_ random: inout Lcg) -> String {
    func word() -> String { (0...random.next(3)).map { _ in letters[random.next(letters.count)] }.joined() }
    func line() -> String { (0...random.next(2)).map { _ in word() }.joined(separator: " ") }
    var lines = [line()]
    for _ in 0..<[0, 0, 0, 1, 2][random.next(5)] {
      lines.append(["", "  ", "```", "```swift", "~~~~", line(), line()][random.next(7)])
    }
    if random.next(8) == 0 { lines.append("") }
    return lines.joined(separator: "\n")
  }

  static func generate(_ random: inout Lcg) -> Run {
    var setup: [SectionSight] = []
    var nextNote = 0
    var nextSection = 1
    let titles = ["Work", "Home", "Archive", "日本語"]
    if random.next(10) > 0 {
      if random.next(8) > 0 { setup.append(SectionSight(key: 0, title: nil, notes: [])) }
      for _ in 0..<random.next(4) {
        setup.append(SectionSight(key: nextSection, title: titles[random.next(titles.count)], notes: []))
        nextSection += 1
      }
      if setup.isEmpty { setup.append(SectionSight(key: 0, title: nil, notes: [])) }
      for index in setup.indices {
        for _ in 0..<random.next(4) {
          setup[index].notes.append(NoteSight(key: nextNote, text: text(&random), done: random.next(3) == 0))
          nextNote += 1
        }
      }
    }
    var board = BoardModel(setup)
    var actions: [BoardAction] = []
    var created = Array(0..<nextNote)

    func note() -> Int {
      let live = board.notes.map { $0.key! }
      switch random.next(10) {
      case 0: return unknownNote
      case 1 where !created.isEmpty: return created[random.next(created.count)]
      default: return live.isEmpty ? unknownNote : live[random.next(live.count)]
      }
    }
    func selection() -> [Int] {
      let live = board.notes.map { $0.key! }
      if random.next(8) == 0 || live.isEmpty { return random.next(2) == 0 ? [] : [note()] }
      var picked = live.filter { _ in random.next(3) == 0 }
      if picked.isEmpty { picked = [live[random.next(live.count)]] }
      if random.next(5) == 0 { picked.append(note()) }
      return Array(Set(picked)).sorted()
    }
    func section() -> Int {
      let live = board.sections.map { $0.key! }
      return random.next(8) == 0 ? unknownSection : live[random.next(live.count)]
    }
    func slot() -> Slot {
      switch random.next(3) {
      case 0: .before(note())
      case 1: .end(section())
      default: .below(note())
      }
    }
    func title() -> String {
      ["Later", "  Two\nLines  ", "\n", "Docs Review", "日本語"][random.next(5)]
    }
    func query() -> String {
      let pool = board.notes.map(\.text)
      if pool.isEmpty || random.next(6) == 0 { return ["", "  \n", "zzz", "か", "が"][random.next(5)] }
      let source = Array(pool[random.next(pool.count)].filter { !$0.isNewline })
      guard !source.isEmpty else { return "a" }
      let start = random.next(source.count)
      var found = String(source[start..<min(source.count, start + 1 + random.next(3))])
      if random.next(3) == 0 { found = String(found.map { Character($0.uppercased()) }) }
      return random.next(4) == 0 ? "  \(found) " : found
    }

    for _ in 0..<(1 + random.next(10)) {
      let action: BoardAction
      switch random.next(36) {
      case 0..<4:
        action = .add(text(&random), to: random.next(3) == 0 ? nil : section(), key: nextNote)
        nextNote += 1
      case 4..<6: action = .setText(text(&random), of: note())
      case 6..<9:
        let edited = note()
        let original = board.notes.first { $0.key == edited }?.text ?? text(&random)
        action = .saveEdit(random.next(4) == 0 ? original : text(&random), of: edited, from: original, at: random.next(4) == 0 ? nil : slot(), key: nextNote)
        nextNote += 1
      case 9..<11: action = .toggleDone(selection())
      case 11..<13: action = .delete(selection())
      case 13..<16: action = .merge(selection())
      case 16..<18: action = .moveToSection(selection(), section())
      case 18..<22: action = .move(selection(), slot())
      case 22..<24: action = .reorder(note(), to: random.next(6) - 1)
      case 24:
        action = .addSection(title(), key: nextSection)
        nextSection += 1
      case 25: action = .renameSection(section(), title())
      case 26..<28: action = .deleteSection(section())
      case 28..<30: action = .filter(query())
      case 30..<32: action = .copy(selection(), asList: random.next(2) == 0)
      case 32: action = .find(note())
      case 33: action = .slotBelow(note(), hidingDone: random.next(2) == 0)
      case 34: action = .carry(created.isEmpty ? [] : [created[random.next(created.count)]])
      default:
        action = .composer(["## Docs Review", "##   Spaced   ", "## 日本語の見出し", "Docs Review", "# Docs", "### Deep", "##Docs", "## ", "##", "## one\ntwo", "see ## here"][random.next(11)])
      }
      _ = board.apply(action)
      for key in board.notes.map({ $0.key! }) where !created.contains(key) { created.append(key) }
      actions.append(action)
    }
    return History(setup: setup, actions: actions)
  }

  static var fixed: [FixedHistory<[SectionSight], BoardAction>] {
    func named(_ name: String, _ actions: [BoardAction], from setup: [SectionSight] = sample) -> FixedHistory<[SectionSight], BoardAction> {
      FixedHistory(name: name, history: History(setup: setup, actions: actions))
    }
    var fenced: [SectionSight] { [SectionSight(key: 1, title: "Work", notes: [])] }
    let searchable: [SectionSight] = [
      SectionSight(key: 0, title: nil, notes: [NoteSight(key: 0, text: "Café au lait", done: false)]),
      SectionSight(key: 1, title: "Work", notes: [
        NoteSight(key: 1, text: "Résumé draft\nsecond line about Budget", done: false), NoteSight(key: 2, text: "日本語のメモ", done: false),
        NoteSight(key: 3, text: "がんばる", done: false),
      ]),
      SectionSight(key: 2, title: "Home", notes: [NoteSight(key: 4, text: "ＡＢＣ 123", done: false), NoteSight(key: 5, text: "plain note", done: false)]),
      SectionSight(key: 3, title: "Empty", notes: []),
    ]
    let below = { (note: String) in Slot.below(k(note)) }
    return [
      named("sample board is built through the public operations", [
        .add("u1", to: nil, key: 0), .add("u2", to: nil, key: 1), .toggleDone([1]), .addSection("Work", key: 1), .add("w1", to: 1, key: 2),
        .add("w2", to: 1, key: 3), .add("w3", to: 1, key: 4), .addSection("Home", key: 2), .add("h1", to: 2, key: 5), .add("h2", to: 2, key: 6),
        .addSection("Archive", key: 3),
      ], from: []),
      named("an empty board has exactly one untitled section", [], from: []),
      named("a board given only titled sections gains an untitled first one", [], from: Array(sample.dropFirst())),
      named("note(id) finds a note; section(of:) names the owning section", [.find(k("w2")), .find(k("h1"))]),
      named("note(id) and section(of:) are nil for an unknown id", [.find(unknownNote)]),
      named("add without a section appends to the last section; add returns the id of the new note; a new note is not done", [.add("tail", to: nil, key: 7), .find(7)]),
      named("add to a section appends to its end", [.add("mid", to: work, key: 7)]),
      named("add to the untitled section works", [.add("front", to: untitled, key: 7)]),
      named("add to an unknown section falls back to the last section", [.add("lost", to: unknownSection, key: 7)]),
      named("add on an empty board fills the untitled section", [.add("only", to: nil, key: 0)], from: []),
      named("setText replaces the text in place", [.setText("W2\nsecond line", of: k("w2"))]),
      named("setText on an unknown id changes nothing", [.setText("x", of: unknownNote)]),
      named("toggleDone checks off one note; toggleDone twice restores the note", [.toggleDone(ks("w1")), .toggleDone(ks("w1"))]),
      named(
        "toggleDone on a mixed selection checks every note; on a fully done selection unchecks every note",
        [.toggleDone(ks("u1", "u2", "h2")), .toggleDone(ks("u1", "u2", "h2"))]),
      named("toggleDone with no or unknown ids changes nothing", [.toggleDone([]), .toggleDone([unknownNote])]),
      named(
        "doneIDs holds the done notes of every section; deleting doneIDs removes every done note and keeps the rest in order",
        [.toggleDone(ks("w1", "h2")), .find(k("w1")), .delete(ks("u2", "w1", "h2")), .find(k("u1"))]),
      named(
        "delete removes notes across sections and keeps the sections; deleting every note leaves empty sections",
        [.delete(ks("u2", "w3", "h1")), .delete(ks("u1", "w1", "w2", "h2"))]),
      named("delete of an unknown id changes nothing", [.delete([unknownNote])]),
      named(
        "merge returns the first note in display order, not set order; merge joins texts in display order across sections with blank lines; the survivor keeps its own done mark and section",
        [.merge(ks("h1", "w1", "u2")), .find(k("u2"))]),
      named("merge inside one section keeps the survivor's position", [.merge(ks("w3", "w1"))]),
      named("merging one note returns it and changes nothing", [.merge(ks("h2"))]),
      named("merging nothing, or only unknown ids, returns nil and changes nothing", [.merge([]), .merge([unknownNote])]),
      named("merge ignores unknown ids", [.merge(ks("w1", "w2") + [unknownNote])]),
      named(
        "merging after an unclosed code fence keeps the next note's picture an attachment, and keeps the code as it was",
        [.add("a snippet\n\n```\nlet x = 1", to: 1, key: 0), .add("![](attachments/shot.png)", to: 1, key: 1), .merge([0, 1])], from: fenced),
      named("move appends to the target in display order, not set order; a moved note keeps its id", [.moveToSection(ks("h2", "w1"), archive)]),
      named(
        "notes already in the target keep their place and the rest follow in display order", [.moveToSection(ks("h1", "w3", "u2"), work)]),
      named("moving notes into the section they are already in changes nothing", [.moveToSection(ks("w3", "w1"), work)]),
      named("move into the untitled section works", [.moveToSection(ks("w2", "h1"), untitled)]),
      named(
        "move to an unknown section, or of nothing, changes nothing",
        [.moveToSection(ks("w1"), unknownSection), .moveToSection([], home), .moveToSection([unknownNote], home)]),
      named("reorder to the front", [.reorder(k("w3"), to: 0)]),
      named("reorder to the last index", [.reorder(k("w1"), to: 2)]),
      named(
        "reorder to a middle index is the note's final index; past the end clamps to the end; below zero clamps to the front; to the current index changes nothing",
        [.reorder(k("w1"), to: 1), .reorder(k("w1"), to: 99), .reorder(k("w1"), to: -4), .reorder(k("w2"), to: 1)]),
      named("reorder of an unknown id changes nothing; reorder only touches the note's own section", [.reorder(unknownNote, to: 0), .reorder(k("h2"), to: 0)]),
      named("dropping a note before an earlier one in its section moves it up", [.move(ks("w3"), .before(k("w1")))]),
      named("dropping a note before a later one in its section moves it down to just above that note", [.move(ks("w1"), .before(k("w3")))]),
      named("dropping a note before the one that follows it changes nothing", [.move(ks("w1"), .before(k("w2")))]),
      named("dropping a note before itself changes nothing", [.move(ks("w2"), .before(k("w2")))]),
      named("dropping a note at the end of its own section moves it to the end", [.move(ks("w1"), .end(work))]),
      named("dropping the last note at the end of its section changes nothing", [.move(ks("w3"), .end(work))]),
      named("dropping before a note in another section moves the note into that section", [.move(ks("w2"), .before(k("h1")))]),
      named("dropping before a middle note slots the note in between", [.move(ks("w2"), .before(k("h2")))]),
      named("dropping before the first note puts the note first in the untitled section", [.move(ks("w2"), .before(k("u1")))]),
      named("dropping at the end of an empty section fills it", [.move(ks("u1"), .end(archive))]),
      named("dropping at the end of the untitled section appends there", [.move(ks("h1"), .end(untitled))]),
      named("several notes from different sections land together, in display order, before the anchor", [.move(ks("h2", "w1"), .before(k("u2")))]),
      named("a selection straddling the anchor gathers on its near side in display order", [.move(ks("w3", "w1"), .before(k("w2")))]),
      named("several notes dropped at the end of a section follow its last note, including ones already in it", [.move(ks("w1", "h2"), .end(work))]),
      named("dropping a selection before its own first note changes nothing", [.move(ks("w2", "w3"), .before(k("w2")))]),
      named("dropping a selection before one of its own notes changes nothing", [.move(ks("w1", "w2"), .before(k("w2")))]),
      named("dropping a selection before one of its own notes lands it before the next note that stays", [.move(ks("w2", "h1"), .before(k("w2")))]),
      named("dropping a selection before its own last note changes nothing", [.move(ks("w2", "w3"), .before(k("w3")))]),
      named("dropping a whole section's notes before its first note changes nothing", [.move(ks("w1", "w2", "w3"), .before(k("w1")))]),
      named("a moved note keeps its done mark, id and text, and belongs to the anchor's section", [.move(ks("u2"), .before(k("w1"))), .find(k("u2"))]),
      named(
        "moving nothing, to an unknown note, or to an unknown section changes nothing; unknown ids in a moved set are ignored",
        [
          .move([], .before(k("w1"))), .move([], .end(work)), .move([unknownNote], .before(k("w1"))), .move(ks("w1"), .before(unknownNote)),
          .move(ks("w1"), .end(unknownSection)), .move(ks("w1") + [unknownNote], .end(archive)),
        ]),
      named(
        "the slot below a note is before the next note in its section; below a section's last note is the section's end",
        [.slotBelow(k("w1"), hidingDone: false), .slotBelow(k("w3"), hidingDone: false), .slotBelow(k("h2"), hidingDone: false)]),
      named(
        "a hidden note is skipped when finding the slot below; a note that is not shown has no slot below it; an unknown note has none",
        [.slotBelow(k("u1"), hidingDone: true), .slotBelow(k("u2"), hidingDone: true), .slotBelow(unknownNote, hidingDone: false)]),
      named("dropping on the lower half of a note puts the dragged note right after it", [.move(ks("w3"), below("w1"))]),
      named("dropping on the lower half of a section's last note puts the dragged note last", [.move(ks("w1"), below("w3"))]),
      named("dropping a note on the lower half of the note above it changes nothing", [.move(ks("w2"), below("w1"))]),
      named("note ids survive being encoded for a drag and decoded on drop", [.carry(ks("w2", "h1"))]),
      named(
        "addSection appends a titled section and returns its id, which accepts notes; a section title is trimmed and kept on one line",
        [.addSection("Later", key: 4), .add("into later", to: 4, key: 7), .addSection("  Two\nLines  ", key: 5)]),
      named(
        "renameSection changes the title and keeps the notes; the untitled section and unknown ids cannot be renamed",
        [.renameSection(home, "House\nwork "), .renameSection(untitled, "Nope"), .renameSection(unknownSection, "Nope")]),
      named("deleting the first titled section moves its notes into the untitled section", [.deleteSection(work)]),
      named("deleting a middle section appends its notes to the section before it", [.deleteSection(home)]),
      named("deleting an empty last section just removes it", [.deleteSection(archive)]),
      named("the untitled section and unknown ids cannot be deleted", [.deleteSection(untitled), .deleteSection(unknownSection)]),
      named(
        "deleting every titled section leaves one untitled section holding every note in order; notes keep their ids across section deletes",
        [.deleteSection(archive), .deleteSection(home), .deleteSection(work), .find(k("h2"))]),
      named(
        "search ignores diacritics, case and full-width forms, looks at every line, finds Japanese text and voiced kana but does not fold voiced kana into plain kana",
        ["cafe", "CAFÉ", "resume", "budget", "メモ", "か", "が", "abc"].map { .filter($0) }, from: searchable),
      named("search matches substrings in display order; results stay in display order; no match gives no notes", ["NOTE", "a", "zzz"].map { .filter($0) }, from: searchable),
      named(
        "an empty or blank query keeps everything; surrounding spaces in the query are ignored", ["", "  \n", "  cafe "].map { .filter($0) }, from: searchable),
      named(
        "sections without matches disappear, the untitled one stays; a query with no match leaves only the empty untitled section; filtered notes keep their ids; filtering does not change the original board",
        ["note", "zzz", "メモ", "resume"].map { .filter($0) }, from: searchable),
      named(
        "plain copy joins with a blank line in display order; list copy makes one dash item per note; plain copy of one note is its text",
        [.copy(ks("h1", "u1", "w2"), asList: false), .copy(ks("h1", "u1", "w2"), asList: true), .copy(ks("w1"), asList: false)]),
      named(
        "plain copy keeps a note's own line breaks; list copy indents continuation lines and leaves blank lines empty, and mixes single and multi-line notes",
        [
          .add("first\nsecond\n\nfourth", to: archive, key: 7), .copy([7], asList: false), .copy([7], asList: true), .copy([7, k("u1")], asList: true),
        ]),
      named(
        "list copy has no checkbox for done notes; copy of nothing or of unknown ids is empty",
        [.copy(ks("u2"), asList: true), .copy([], asList: false), .copy([unknownNote], asList: true)]),
      named(
        "list and plain copy handle Japanese text", [.add("一行目\n二行目", to: nil, key: 0), .add("別のメモ", to: nil, key: 1), .copy([1, 0], asList: true), .copy([1, 0], asList: false)],
        from: []),
      named("a composer line that starts with ## names a section; the title is trimmed; a Japanese title works", ["## Docs Review", "##   Spaced   ", "## 日本語の見出し"].map { .composer($0) }),
      named(
        "not a section title, so a note", ["Docs Review", "# Docs Review", "### Deep", "##Docs", "## ", "##", "## one\ntwo", "see ## here", "- ## item"].map { .composer($0) }),
    ]
  }

  typealias Step = (before: BoardModel, action: BoardAction, after: BoardModel)

  static func steps(_ history: Run) -> [Step] {
    var board = BoardModel(history.setup)
    return history.actions.map { action in
      let before = board
      _ = board.apply(action)
      return (before, action, board)
    }
  }

  static var states: [DeclaredState<[SectionSight], BoardAction>] {
    func some(_ name: String, _ test: @escaping (Step) -> Bool) -> DeclaredState<[SectionSight], BoardAction> {
      DeclaredState(name: name) { steps($0).contains(where: test) }
    }
    func setup(_ name: String, _ test: @escaping ([SectionSight]) -> Bool) -> DeclaredState<[SectionSight], BoardAction> {
      DeclaredState(name: name) { test($0.setup) }
    }
    return [
      setup("the setup starts with a titled section") { $0.first?.title != nil },
      setup("the setup is empty") { $0.isEmpty },
      some("a note is added to a section that is not the last") { step in
        if case .add(_, .some(let s), _) = step.action { step.before.section(s).map { $0 < step.before.sections.count - 1 } == true } else { false }
      },
      some("a note is added to an unknown section") { step in
        if case .add(_, .some(let s), _) = step.action { step.before.section(s) == nil } else { false }
      },
      some("a note is added with no section named") { if case .add(_, nil, _) = $0.action { true } else { false } },
      some("a note is added to the untitled section while titled ones follow") { step in
        if case .add(_, .some(0), _) = step.action { step.before.sections.count > 1 } else { false }
      },
      some("setText changes a note") { if case .setText(_, let key) = $0.action { $0.before.has(key) } else { false } },
      some("setText names an unknown note") { if case .setText(_, let key) = $0.action { !$0.before.has(key) } else { false } },
      some("saveEdit writes through to a live note") { if case .saveEdit(_, let key, _, _, _) = $0.action { $0.before.has(key) } else { false } },
      some("saveEdit of a gone note with unchanged text adds nothing") { step in
        if case .saveEdit(let text, let key, let original, _, _) = step.action { !step.before.has(key) && text == original } else { false }
      },
      some("saveEdit of a gone note lands at a slot that is not the end") { step in
        guard case .saveEdit(_, _, _, _, let new) = step.action, step.after.has(new), let owner = step.after.owner(of: new) else { return false }
        return owner != step.after.sections.count - 1 || step.after.sections[owner].notes.last?.key != new
      },
      some("saveEdit of a gone note whose slot is gone too lands at the end") { step in
        guard case .saveEdit(_, _, _, .some(let slot), let new) = step.action, step.after.has(new) else { return false }
        return step.before.target(slot).map { target in if case .before(let a) = target { !step.before.has(a) } else { false } } ?? true
      },
      some("toggleDone marks a mixed selection done") { step in
        guard case .toggleDone(let keys) = step.action else { return false }
        let picked = step.before.notes.filter { keys.contains($0.key!) }
        return picked.contains(where: \.done) && picked.contains { !$0.done }
      },
      some("toggleDone unmarks an all-done selection of several") { step in
        guard case .toggleDone(let keys) = step.action else { return false }
        let picked = step.before.notes.filter { keys.contains($0.key!) }
        return picked.count > 1 && picked.allSatisfy(\.done)
      },
      some("delete removes notes from two sections") { step in
        guard case .delete(let keys) = step.action else { return false }
        return Set(keys.compactMap(step.before.owner)).count > 1
      },
      some("merge joins notes from two sections") { step in
        guard case .merge(let keys) = step.action else { return false }
        return Set(keys.compactMap(step.before.owner)).count > 1
      },
      some("merge closes a fence a text left open") { step in
        guard case .merge(let keys) = step.action else { return false }
        let texts = step.before.notes.filter { keys.contains($0.key!) }.map(\.text)
        return texts.count > 1 && BoardModel.join(texts) != texts.joined(separator: "\n\n")
      },
      some("merge keeps a done survivor") { step in
        guard case .merge(let keys) = step.action else { return false }
        let picked = step.before.notes.filter { keys.contains($0.key!) }
        return picked.count > 1 && picked[0].done
      },
      some("merge selects no live note") { step in
        if case .merge(let keys) = step.action { !keys.contains(where: step.before.has) } else { false }
      },
      some("move to a section skips notes already in it while moving others") { step in
        guard case .moveToSection(let keys, let s) = step.action, let index = step.before.section(s) else { return false }
        let there = keys.filter { step.before.owner(of: $0) == index }
        return !there.isEmpty && keys.contains { step.before.has($0) && step.before.owner(of: $0) != index }
      },
      some("a move lands before the next note that stays when the anchor moves too") { step in
        guard case .move(let keys, .before(let a)) = step.action, keys.contains(a), let owner = step.before.owner(of: a) else { return false }
        let notes = step.before.sections[owner].notes
        let from = notes.firstIndex { $0.key == a }!
        return notes[from...].contains { !keys.contains($0.key!) } && keys.contains { step.before.has($0) && step.before.owner(of: $0) != owner }
      },
      some("a move before a moving anchor with no staying note after it lands at the section's end") { step in
        guard case .move(let keys, .before(let a)) = step.action, keys.contains(a), let owner = step.before.owner(of: a) else { return false }
        let notes = step.before.sections[owner].notes
        let from = notes.firstIndex { $0.key == a }!
        return notes[from...].allSatisfy { keys.contains($0.key!) } && step.before.sections != step.after.sections
      },
      some("a move to the slot below a note changes the board") { step in
        if case .move(_, .below) = step.action { step.before.sections != step.after.sections } else { false }
      },
      some("a move fills an empty section") { step in
        guard case .move(let keys, .end(let s)) = step.action, let index = step.before.section(s) else { return false }
        return step.before.sections[index].notes.isEmpty && keys.contains(where: step.before.has)
      },
      some("a move names an unknown target") { step in
        guard case .move(let keys, let slot) = step.action, keys.contains(where: step.before.has) else { return false }
        switch slot {
        case .before(let a), .below(let a): return !step.before.has(a)
        case .end(let s): return step.before.section(s) == nil
        }
      },
      some("reorder clamps past the end") { step in
        guard case .reorder(let key, let index) = step.action, let owner = step.before.owner(of: key) else { return false }
        return index >= step.before.sections[owner].notes.count
      },
      some("reorder clamps below zero") { step in
        if case .reorder(let key, let index) = step.action { index < 0 && step.before.has(key) } else { false }
      },
      some("addSection keeps a title of several lines on one") { if case .addSection(let t, _) = $0.action { t.contains("\n") && t.contains("T") } else { false } },
      some("a titled section is renamed") { step in
        if case .renameSection(let s, _) = step.action { step.before.section(s).map { $0 > 0 } == true } else { false }
      },
      some("renaming the untitled section is refused") { if case .renameSection(0, _) = $0.action { true } else { false } },
      some("deleting the first titled section moves its notes into the untitled one") { step in
        guard case .deleteSection(let s) = step.action, step.before.section(s) == 1 else { return false }
        return !step.before.sections[1].notes.isEmpty
      },
      some("deleting a later section moves its notes into the one before") { step in
        guard case .deleteSection(let s) = step.action, let index = step.before.section(s), index > 1 else { return false }
        return !step.before.sections[index].notes.isEmpty
      },
      some("deleting the untitled section is refused") { if case .deleteSection(0) = $0.action { true } else { false } },
      some("every titled section is gone after holding notes") { step in
        if case .deleteSection = step.action { step.after.sections.count == 1 && step.before.sections.count == 2 && !step.before.sections[1].notes.isEmpty } else { false }
      },
      some("a filter matches only by folding case, diacritics or width") { step in
        guard case .filter(let query) = step.action else { return false }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !needle.isEmpty && step.before.notes.contains { BoardModel.fold($0.text).contains(BoardModel.fold(needle)) && !$0.text.contains(needle) }
      },
      some("a filter drops a titled section and keeps an empty untitled one") { step in
        guard case .filter(let query) = step.action else { return false }
        let shown = step.before.filtered(query)
        return shown.count < step.before.sections.count && shown[0].notes.isEmpty
      },
      some("a filter query has surrounding whitespace and matches") { step in
        guard case .filter(let query) = step.action, query.first == " " else { return false }
        return step.before.filtered(query).contains { !$0.notes.isEmpty }
      },
      some("a blank filter keeps the whole board") { if case .filter(let q) = $0.action { q.allSatisfy(\.isWhitespace) && !$0.before.notes.isEmpty } else { false } },
      some("a voiced kana query meets a plain kana text") { step in
        if case .filter("が") = step.action { step.before.notes.contains { $0.text.contains("か") } } else { false }
      },
      some("a list copy of a note with a blank line and a continuation") { step in
        guard case .copy(let keys, true) = step.action else { return false }
        return step.before.notes.contains { keys.contains($0.key!) && $0.text.contains("\n\n") && $0.text.split(separator: "\n").count > 1 }
      },
      some("a plain copy of notes from two sections") { step in
        guard case .copy(let keys, false) = step.action else { return false }
        return Set(keys.compactMap(step.before.owner)).count > 1
      },
      some("a list copy of a note with trailing blank lines") { step in
        guard case .copy(let keys, true) = step.action else { return false }
        return step.before.notes.contains { keys.contains($0.key!) && $0.text.hasSuffix("\n") }
      },
      some("the slot below a hidden note is none") { step in
        if case .slotBelow(let key, true) = step.action { step.before.notes.first { $0.key == key }?.done == true } else { false }
      },
      some("the slot below skips a hidden done note") { step in
        guard case .slotBelow(let key, true) = step.action, let owner = step.before.owner(of: key) else { return false }
        let notes = step.before.sections[owner].notes
        let index = notes.firstIndex { $0.key == key }!
        return !notes[index].done && notes.dropFirst(index + 1).first?.done == true
      },
      some("find names a live note while some note is done") { step in
        if case .find(let key) = step.action { step.before.has(key) && step.before.notes.contains(where: \.done) } else { false }
      },
      some("a composer text names a section") { if case .composer(let t) = $0.action { t.hasPrefix("## ") && t.count > 3 && !t.contains("\n") } else { false } },
      some("a composer text is a note") { if case .composer(let t) = $0.action { !t.hasPrefix("## ") } else { false } },
    ]
  }

  static var calibrations: [Calibration<BoardOracle>] {
    func rewriting(_ law: BoardLaw, _ wrong: String, _ rewrite: @escaping (BoardAction) -> BoardAction?) -> Calibration<BoardOracle> {
      Calibration(law: law, wrong: wrong, answer: .driver { history, observe in drive(history, rewrite: rewrite, observe: observe) })
    }
    return [
      Calibration(law: .invariant, wrong: "a board given an untitled section first gains another", answer: .driver { history, observe in
        drive(history, extraUntitled: true, observe: observe)
      }),
      rewriting(.adds, "add always appends to the last section") { if case .add(let t, _, let key) = $0 { .add(t, to: nil, key: key) } else { $0 } },
      rewriting(.edits, "setText that does nothing") { if case .setText = $0 { nil } else { $0 } },
      rewriting(.toggles, "toggleDone that marks only the first selected note") { if case .toggleDone(let keys) = $0 { .toggleDone(Array(keys.prefix(1))) } else { $0 } },
      rewriting(.deletes, "delete that spares the last selected note") { if case .delete(let keys) = $0 { .delete(Array(keys.dropLast())) } else { $0 } },
      rewriting(.merges, "merge that takes only the first selected note") { if case .merge(let keys) = $0 { .merge(Array(keys.prefix(1))) } else { $0 } },
      rewriting(.moves, "moves that do nothing") { if case .move = $0 { nil } else if case .moveToSection = $0 { nil } else { $0 } },
      rewriting(.reorders, "reorder one index too far") { if case .reorder(let key, let index) = $0 { .reorder(key, to: index + 1) } else { $0 } },
      rewriting(.sections, "deleteSection that does nothing") { if case .deleteSection = $0 { nil } else { $0 } },
      Calibration(law: .filters, wrong: "a filter that answers the whole board", answer: .trace { history, observed in
        observed.enumerated().map { index, seen in
          guard index > 0, case .filter = history.actions[index - 1] else { return seen }
          return Observed(checkpoint: seen.checkpoint, value: BoardSight(sections: seen.value.sections, answer: render(seen.value.sections)))
        }
      }),
      rewriting(.copies, "copy as a list for plain and plain for a list") { if case .copy(let keys, let list) = $0 { .copy(keys, asList: !list) } else { $0 } },
      rewriting(.finds, "the slot below ignores whether done notes are hidden") {
        if case .slotBelow(let key, let hiding) = $0 { .slotBelow(key, hidingDone: !hiding) } else { $0 }
      },
      rewriting(.composer, "composer text judged with '## ' put in front") { if case .composer(let t) = $0 { .composer("## " + t) } else { $0 } },
    ]
  }

  static func describe(_ setup: [SectionSight]) -> String { render(setup) }

  static func show(_ value: BoardSight) -> String {
    render(value.sections) + (value.answer.map { " answering \($0.debugDescription)" } ?? "")
  }
}
