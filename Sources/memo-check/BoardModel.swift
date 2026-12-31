import Foundation
import MemoCore

extension BoardOracle {
  /// The key a board shows for an id: the one the history named it by, or none for an id production minted on its own.
  enum SightKey: Equatable, CustomStringConvertible {
    case named(Int)
    case unnamed

    init(_ key: Int?) { self = key.map(SightKey.named) ?? .unnamed }

    var description: String {
      switch self {
      case .named(let key): "\(key)"
      case .unnamed: "?"
      }
    }
  }

  struct NoteSight<Key: Equatable>: Equatable {
    var key: Key
    var text: String
    var done: Bool
  }

  struct SectionSight<Key: Equatable>: Equatable {
    var key: Key
    var title: String?
    var notes: [NoteSight<Key>]
  }

  struct BoardSight: Equatable {
    var sections: [SectionSight<SightKey>]
    var answer: String?
  }

  nonisolated static func render<Key>(_ sections: [SectionSight<Key>]) -> String {
    sections.map { section in
      let notes = section.notes.map { " \($0.text.debugDescription)#\($0.key)\($0.done ? "✓" : "")" }
      return (section.title.map { "## \($0.debugDescription)" } ?? "·") + "#\(section.key):" + notes.joined()
    }.joined(separator: " / ")
  }

  enum Slot: Equatable {
    case before(Int)
    case end(Int)
    case below(Int)
  }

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

  struct BoardModel {
    var sections: [SectionSight<Int>]

    init(_ setup: [SectionSight<Int>]) {
      sections = setup.first.map { $0.title == nil } == true ? setup : [SectionSight(key: 0, title: nil, notes: [])] + setup
    }

    var notes: [NoteSight<Int>] { sections.flatMap(\.notes) }
    var sighted: [SectionSight<SightKey>] { sections.map(\.sighted) }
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
        return next.map { .before($0.key) } ?? .end(sections[owner].key)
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
        stays = sections[found].notes[from...].first { !keys.contains($0.key) }?.key
      }
      let moving = notes.filter { keys.contains($0.key) }
      for index in sections.indices { sections[index].notes.removeAll { keys.contains($0.key) } }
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

    func filtered(_ query: String) -> [SectionSight<Int>] {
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

    func doneKeys() -> String { notes.filter(\.done).map { $0.key }.sorted().map(String.init).joined(separator: ",") }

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
        let selected = notes.filter { keys.contains($0.key) }
        guard !selected.isEmpty else { return nil }
        let done = !selected.allSatisfy(\.done)
        for s in sections.indices {
          for n in sections[s].notes.indices where keys.contains(sections[s].notes[n].key) { sections[s].notes[n].done = done }
        }
      case .delete(let keys):
        for s in sections.indices { sections[s].notes.removeAll { keys.contains($0.key) } }
      case .merge(let keys):
        let selected = notes.filter { keys.contains($0.key) }
        guard let survivor = selected.first else { return "survivor none" }
        let others = Set(selected.dropFirst().map { $0.key })
        for s in sections.indices { sections[s].notes.removeAll { others.contains($0.key) } }
        setText(Self.join(selected.map(\.text)), of: survivor.key)
        return "survivor \(survivor.key)"
      case .moveToSection(let keys, let section):
        guard let index = self.section(section) else { return nil }
        let there = Set(sections[index].notes.map { $0.key })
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
        let texts = notes.filter { keys.contains($0.key) }.map(\.text)
        return asList ? texts.map { Self.item("- ", $0) }.joined(separator: "\n") : texts.joined(separator: "\n\n")
      case .find(let key):
        let found = notes.first { $0.key == key }.map { "\($0.text.debugDescription) done \($0.done) in \(sections[owner(of: key)!].key)" }
        return (found ?? "none") + "; done notes " + doneKeys()
      case .slotBelow(let key, let hidingDone):
        let shown = sections.map { section in
          SectionSight(key: section.key, title: section.title, notes: hidingDone ? section.notes.filter { !$0.done } : section.notes)
        }
        guard let owner = shown.firstIndex(where: { $0.notes.contains { $0.key == key } }) else { return "none" }
        let index = shown[owner].notes.firstIndex { $0.key == key }!
        return shown[owner].notes.dropFirst(index + 1).first.map { "before \($0.key)" } ?? "end \(shown[owner].key)"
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

  struct BoardPlayer {
    var board: Board
    var notes: [Int: NoteID] = [:]
    var sections: [Int: SectionID] = [:]

    init(_ setup: [SectionSight<Int>], extraUntitled: Bool) {
      var given: [Section] = []
      for sight in setup {
        let made = Section(title: sight.title, notes: sight.notes.map { Note(text: $0.text, isDone: $0.done) })
        for (note, made) in zip(sight.notes, made.notes) { notes[note.key] = made.id }
        sections[sight.key] = made.id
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

    func sight(_ sections: [Section]) -> [SectionSight<SightKey>] {
      sections.map { section in
        SectionSight(
          key: SightKey(key(section.id)), title: section.title,
          notes: section.notes.map { NoteSight(key: SightKey(key($0.id)), text: $0.text, done: $0.isDone) })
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
}

extension BoardOracle.SectionSight where Key == Int {
  var sighted: BoardOracle.SectionSight<BoardOracle.SightKey> {
    BoardOracle.SectionSight<BoardOracle.SightKey>(key: .named(key), title: title, notes: notes.map { BoardOracle.NoteSight(key: .named($0.key), text: $0.text, done: $0.done) })
  }
}
