import Foundation

public extension Board {
  var allNotes: [Note] { sections.flatMap(\.notes) }
  func note(_ id: NoteID) -> Note? { allNotes.first { $0.id == id } }
  /// Every done note in every section, shown or not.
  var doneIDs: Set<NoteID> { Set(allNotes.lazy.filter(\.isDone).map(\.id)) }
  func section(of id: NoteID) -> SectionID? { sections.first { $0.notes.contains { $0.id == id } }?.id }

  /// Notes in display order whose text contains `query`, case- and diacritic-insensitive. Empty query keeps all.
  func filtered(by query: String) -> Board {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return self }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    let matching = sections.enumerated().compactMap { index, section -> Section? in
      var section = section
      section.notes = section.notes.filter { $0.text.range(of: query, options: options) != nil }
      return index == 0 || !section.notes.isEmpty ? section : nil
    }
    return Board(sections: matching)
  }

  /// Appends to the end of `section`, or to the last section when nil. Returns the new note's id.
  @discardableResult mutating func add(_ text: String, to section: SectionID? = nil) -> NoteID {
    let note = Note(text: text)
    edit { sections in
      let target = section.flatMap { id in sections.firstIndex { $0.id == id } } ?? sections.count - 1
      sections[target].notes.append(note)
    }
    return note.id
  }

  mutating func setText(_ text: String, of id: NoteID) {
    editNotes { if $0.id == id { $0.text = text } }
  }

  /// Saves an edit of note `id` that started from `original`. If an outside edit replaced or removed the note
  /// meanwhile, changed text comes back as a new note at `slot`, or at the end when `slot` is gone too.
  mutating func saveEdit(_ text: String, of id: NoteID, from original: String, at slot: Placement?) {
    guard note(id) == nil else { return setText(text, of: id) }
    guard text != original else { return }
    let added = add(text)
    if let slot { move([added], to: slot) }
  }

  /// Marks every selected note done, or every one undone when all of them already are.
  mutating func toggleDone(_ ids: Set<NoteID>) {
    let selected = allNotes.filter { ids.contains($0.id) }
    guard !selected.isEmpty else { return }
    let isDone = !selected.allSatisfy(\.isDone)
    editNotes { if ids.contains($0.id) { $0.isDone = isDone } }
  }

  mutating func delete(_ ids: Set<NoteID>) {
    edit { sections in
      for index in sections.indices { sections[index].notes.removeAll { ids.contains($0.id) } }
    }
  }

  /// Joins the notes' texts with a blank line, in display order, into the first one. A code fence a note leaves open
  /// is closed at its end, so the notes after it stay text. Returns the survivor.
  @discardableResult mutating func merge(_ ids: Set<NoteID>) -> NoteID? {
    let selected = allNotes.filter { ids.contains($0.id) }
    guard let survivor = selected.first else { return nil }
    var joined = survivor.text
    var last = survivor.text
    for text in selected.dropFirst().map(\.text) {
      // Fences before `last` are closed already, so only `last` can leave one open.
      if let close = Attachments.closingFence(after: last) { joined += "\n" + close }
      joined += joined.isEmpty ? text : "\n\n" + text
      last = text
    }
    delete(Set(selected.dropFirst().map(\.id)))
    setText(joined, of: survivor.id)
    return survivor.id
  }

  /// Selected notes land at the end of `section` in display order. Notes already there keep their place.
  mutating func move(_ ids: Set<NoteID>, to section: SectionID) {
    let there = sections.first { $0.id == section }?.notes.map(\.id) ?? []
    move(ids.subtracting(there), to: .end(of: section))
  }

  /// Pulls the notes out of every section and drops them together, in display order, at `placement`.
  /// Placed before a note that is moving too, they land before the next note that stays.
  mutating func move(_ ids: Set<NoteID>, to placement: Placement) {
    edit { sections in
      var stays: NoteID?
      let target: Int?
      switch placement {
      case .end(let section):
        target = sections.firstIndex { $0.id == section }
      case .before(let anchor):
        target = sections.firstIndex { $0.notes.contains { $0.id == anchor } }
        stays = target.flatMap { sections[$0].notes.drop(while: { $0.id != anchor }).first { !ids.contains($0.id) }?.id }
      }
      guard let target else { return }
      var moved: [Note] = []
      for index in sections.indices {
        moved += sections[index].notes.filter { ids.contains($0.id) }
        sections[index].notes.removeAll { ids.contains($0.id) }
      }
      let index = stays.flatMap { id in sections[target].notes.firstIndex { $0.id == id } } ?? sections[target].notes.count
      sections[target].notes.insert(contentsOf: moved, at: index)
    }
  }

  /// Moves one note to `index` within its own section.
  mutating func reorder(_ id: NoteID, to index: Int) {
    edit { sections in
      guard let owner = sections.firstIndex(where: { $0.notes.contains { $0.id == id } }),
        let from = sections[owner].notes.firstIndex(where: { $0.id == id })
      else { return }
      let note = sections[owner].notes.remove(at: from)
      sections[owner].notes.insert(note, at: min(max(index, 0), sections[owner].notes.count))
    }
  }

  @discardableResult mutating func addSection(_ title: String) -> SectionID {
    let section = Section(title: Self.singleLine(title))
    edit { $0.append(section) }
    return section.id
  }

  mutating func renameSection(_ id: SectionID, to title: String) {
    edit { sections in
      guard let index = sections.firstIndex(where: { $0.id == id }), index > 0 else { return }
      sections[index].title = Self.singleLine(title)
    }
  }

  /// Notes of a deleted section move to the section before it.
  mutating func deleteSection(_ id: SectionID) {
    edit { sections in
      guard let index = sections.firstIndex(where: { $0.id == id }), index > 0 else { return }
      sections[index - 1].notes += sections[index].notes
      sections.remove(at: index)
    }
  }

  /// A composer line such as `## Docs Review` starts a section of that name instead of a note.
  static func sectionTitle(inComposerText text: String) -> String? {
    guard text.hasPrefix("## "), !text.contains(where: \.isNewline) else { return nil }
    let title = text.dropFirst(3).trimmingCharacters(in: .whitespaces)
    return title.isEmpty ? nil : title
  }

  /// What copying notes puts on the clipboard: their text, and the files they carry. Plain copy joins texts with a
  /// blank line. As a list, each note becomes a `- ` item with continuation lines indented. The lines of attachments
  /// whose files travel with the copy stay out of the text, and a note that is only such attachments adds no text.
  /// `hasFile` says whether an attachment's file can be copied. A reference to one that cannot stays in the text, since
  /// it is all the note holds of it, and is reported in `missing`.
  func copyContent(_ ids: Set<NoteID>, asList: Bool, hasFile: (Attachment) -> Bool = { _ in true }) -> CopyContent {
    let selected = allNotes.filter { ids.contains($0.id) }
    var attachments: [Attachment] = []
    var missing: [Attachment] = []
    for note in selected {
      for attachment in Attachments.split(note.text).attachments where !(attachments + missing).contains(where: { $0.name == attachment.name }) {
        if hasFile(attachment) { attachments.append(attachment) } else { missing.append(attachment) }
      }
    }
    let travelling = Set(attachments.map(\.name))
    let texts = selected.compactMap { note -> String? in
      let (body, carried) = Attachments.split(note.text) { travelling.contains($0.name) }
      return carried.isEmpty || !body.isEmpty ? body : nil
    }
    let text = asList ? texts.map { markdownItem(marker: "- ", text: $0) }.joined(separator: "\n") : texts.joined(separator: "\n\n")
    return CopyContent(text: text, attachments: attachments, missing: missing)
  }

  func copyText(_ ids: Set<NoteID>, asList: Bool) -> String { copyContent(ids, asList: asList).text }

  /// What a drag of `ids` hands to other apps: the text a copy would give, and every file the notes carry, in note
  /// order. A page in Chrome takes the text and all the files from one drag (tests/probes/drop-files-lab.sh, 2026-12-01).
  func dragContent(_ ids: [NoteID], hasFile: (Attachment) -> Bool = { _ in true }) -> DragContent {
    let content = copyContent(Set(ids), asList: false, hasFile: hasFile)
    return DragContent(text: content.text.isEmpty ? nil : content.text, files: content.attachments)
  }
}

public extension Placement {
  /// The slot just below `id` among the notes `sections` show: before the next one, or at the end of its section.
  static func after(_ id: NoteID, in sections: [Section]) -> Placement? {
    guard let section = sections.first(where: { $0.notes.contains { $0.id == id } }),
      let index = section.notes.firstIndex(where: { $0.id == id })
    else { return nil }
    return section.notes.dropFirst(index + 1).first.map { .before($0.id) } ?? .end(of: section.id)
  }
}

private extension Board {
  mutating func edit(_ change: (inout [Section]) -> Void) {
    var sections = sections
    change(&sections)
    self = Board(sections: sections)
  }

  mutating func editNotes(_ change: (inout Note) -> Void) {
    edit { sections in
      for section in sections.indices {
        for note in sections[section].notes.indices { change(&sections[section].notes[note]) }
      }
    }
  }

  static func singleLine(_ title: String) -> String {
    title.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}

/// What a drag of notes hands to other apps besides the notes themselves.
public struct DragContent: Equatable, Sendable {
  public var text: String?
  public var files: [Attachment]
  public init(text: String? = nil, files: [Attachment] = []) { self.text = text; self.files = files }
}

public struct CopyContent: Equatable, Sendable {
  public var text: String
  /// The distinct files the notes carry, in the order the notes list them, and that can be copied.
  public var attachments: [Attachment]
  /// Referenced attachments whose files are not there.
  public var missing: [Attachment]

  public init(text: String, attachments: [Attachment], missing: [Attachment] = []) {
    self.text = text
    self.attachments = attachments
    self.missing = missing
  }
}
