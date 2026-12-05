import Foundation

/// The notes the panel shows for a search and the done filter, in display order, indexed by id.
public struct VisibleBoard: Sendable {
  public let sections: [Section]
  public let notes: [Note]
  /// Done notes that would show, search included, if done notes weren't hidden.
  public let hiddenDoneCount: Int
  private let entries: [NoteID: Entry]

  private struct Entry: Sendable {
    let index: Int
    let section: SectionID
  }

  /// A search hides sections it leaves empty. Without one, titled sections stay as drop targets even when empty.
  public init(board: Board, query: String, showDone: Bool) {
    let searching = !query.isEmpty
    let source = searching ? board.filtered(by: query) : board
    sections = source.sections.compactMap { section in
      let notes = showDone ? section.notes : section.notes.filter { !$0.isDone }
      if section.title == nil, section.notes.isEmpty { return nil }
      if searching, notes.isEmpty { return nil }
      return Section(id: section.id, title: section.title, notes: notes)
    }
    hiddenDoneCount = showDone ? 0 : source.sections.reduce(0) { $0 + $1.notes.count { $0.isDone } }
    var notes: [Note] = []
    var entries: [NoteID: Entry] = [:]
    for section in sections {
      for note in section.notes {
        entries[note.id] = Entry(index: notes.count, section: section.id)
        notes.append(note)
      }
    }
    self.notes = notes
    self.entries = entries
  }

  public func contains(_ id: NoteID) -> Bool { entries[id] != nil }
  public func index(of id: NoteID) -> Int? { entries[id]?.index }
  public func note(_ id: NoteID) -> Note? { entries[id].map { notes[$0.index] } }
  public func section(of id: NoteID) -> SectionID? { entries[id]?.section }

  /// The shown notes among `ids`, in display order.
  public func ordered(_ ids: Set<NoteID>) -> [NoteID] {
    ids.compactMap(index(of:)).sorted().map { notes[$0].id }
  }

  /// Where the cursor goes once `ids` are gone: the next shown note after the last of them, else the one before.
  public func neighbor(after ids: Set<NoteID>) -> NoteID? {
    guard let last = notes.lastIndex(where: { ids.contains($0.id) }) else { return nil }
    return notes[(last + 1)...].first { !ids.contains($0.id) }?.id ?? notes[..<last].last { !ids.contains($0.id) }?.id
  }
}
