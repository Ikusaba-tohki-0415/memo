import Foundation

extension Board {
  /// Three-way merge of two edits of `base`. An entry stays unless a side removed it, and every entry a
  /// side added is kept, so a note both sides changed shows up in both versions and nothing is dropped.
  /// Copies of a repeated entry cannot be told apart, so they are counted instead: as many go as the side
  /// that removed more of them removed, and an entry both sides added, or both moved, appears once, where
  /// ours put it. `conflicted` reports that both sides changed the same entry in different ways, or may have.
  public static func merge(base: Board, ours: Board, theirs: Board) -> (board: Board, conflicted: Bool) {
    let base = base.entries
    let mine = Edits(base, ours.entries)
    let yours = Edits(base, theirs.entries)
    var dropped = mine.removed.union(yours.removed)
    var conflicted = false
    for copies in Dictionary(grouping: base.indices, by: { base[$0] }).values where copies.count > 1 {
      let (removed, theyRemoved) = (mine.removed.intersection(copies), yours.removed.intersection(copies))
      let either = removed.union(theyRemoved)
      guard either.count > max(removed.count, theyRemoved.count) else { continue }
      dropped.subtract(either)
      dropped.formUnion(removed.count >= theyRemoved.count ? removed : theyRemoved)
      if either.contains(where: { mine.added[$0] != yours.added[$0] }) { conflicted = true }
    }
    var addedByBoth = mine.pairs(with: yours, in: base)
    let theirAddedAlone = yours.added.map { added in
      added.filter { entry in
        guard let count = addedByBoth[entry], count > 0 else { return true }
        addedByBoth[entry] = count - 1
        return false
      }
    }
    var merged: [Entry] = []
    for slot in base.indices + [base.count] {
      let (added, theirAdded) = (mine.added[slot], yours.added[slot])
      merged += interleave(added, theirAddedAlone[slot])
      guard slot < base.count else { continue }
      if mine.removed.contains(slot), yours.removed.contains(slot), added != theirAdded { conflicted = true }
      if !dropped.contains(slot) { merged.append(base[slot]) }
    }
    return (Board(entries: merged), conflicted)
  }

  /// Both sides added entries at the same place. Notes that continue the section before it come first,
  /// then each side's new sections, so no note lands in a section its side did not put it in.
  private static func interleave(_ ours: [Entry], _ theirs: [Entry]) -> [Entry] {
    func split(_ entries: [Entry]) -> (notes: ArraySlice<Entry>, sections: ArraySlice<Entry>) {
      let heading = entries.firstIndex { if case .heading = $0 { true } else { false } } ?? entries.endIndex
      return (entries[..<heading], entries[heading...])
    }
    let (a, b) = (split(ours), split(theirs))
    return Array(a.notes + b.notes + a.sections + b.sections)
  }

  /// The unit the merge compares. Notes compare by text and done mark, since ids do not survive the file.
  enum Entry: Hashable {
    case heading(String)
    case note(String, isDone: Bool)
  }

  var entries: [Entry] {
    sections.flatMap { section in
      (section.title.map { [Entry.heading($0)] } ?? []) + section.notes.map { .note($0.text, isDone: $0.isDone) }
    }
  }

  init(entries: [Entry]) {
    var sections = [Section(title: nil)]
    for entry in entries {
      switch entry {
      case .heading(let title): sections.append(Section(title: title))
      case .note(let text, let isDone): sections[sections.count - 1].notes.append(Note(text: text, isDone: isDone))
      }
    }
    self.init(sections: sections)
  }
}

extension Board {
  /// Parsing mints fresh IDs. Reusing the old ones for unchanged notes and same-titled sections
  /// keeps selection, the target section, and open editor windows attached across external edits.
  func keepingIDs(from old: Board) -> Board {
    var noteIDs = Dictionary(grouping: old.allNotes, by: \.text).mapValues { $0.map(\.id) }
    var sectionIDs = Dictionary(grouping: old.sections, by: \.title).mapValues { $0.map(\.id) }
    func take<K: Hashable, V>(_ key: K, from pool: inout [K: [V]]) -> V? {
      guard var values = pool[key], !values.isEmpty else { return nil }
      let first = values.removeFirst()
      pool[key] = values
      return first
    }
    return Board(sections: sections.map { section in
      Section(
        id: take(section.title, from: &sectionIDs) ?? section.id,
        title: section.title,
        notes: section.notes.map { note in
          Note(id: take(note.text, from: &noteIDs) ?? note.id, text: note.text, isDone: note.isDone)
        })
    })
  }
}

/// One side's changes to the base entries: which it removed, and what it added before each base entry,
/// with one more slot for additions at the end. A replacement lands in the slot of the entry it replaced.
private struct Edits {
  var removed = Set<Int>()
  var added: [[Board.Entry]]

  init(_ base: [Board.Entry], _ side: [Board.Entry]) {
    added = Array(repeating: [], count: base.count + 1)
    var inserted = Set<Int>()
    for change in side.difference(from: base) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    var slot = 0
    for (offset, entry) in side.enumerated() {
      if inserted.contains(offset) {
        added[slot].append(entry)
      } else {
        while removed.contains(slot) { slot += 1 }
        slot += 1
      }
    }
  }

  /// How many copies of each entry both sides added. A copy a side removed and added back is a move, and pairs
  /// only with a move on the other side, so a new copy is never taken for the other side's moved one.
  func pairs(with other: Edits, in base: [Board.Entry]) -> [Board.Entry: Int] {
    func tally(_ edits: Edits) -> [Board.Entry: (moved: Int, new: Int)] {
      let removed = edits.removed.reduce(into: [Board.Entry: Int]()) { $0[base[$1], default: 0] += 1 }
      let added = edits.added.joined().reduce(into: [Board.Entry: Int]()) { $0[$1, default: 0] += 1 }
      return added.reduce(into: [:]) { tally, entry in
        let moved = min(entry.value, removed[entry.key, default: 0])
        tally[entry.key] = (moved, entry.value - moved)
      }
    }
    let theirs = tally(other)
    return tally(self).reduce(into: [:]) { pairs, entry in
      let other = theirs[entry.key] ?? (0, 0)
      pairs[entry.key] = min(entry.value.moved, other.moved) + min(entry.value.new, other.new)
    }
  }
}
