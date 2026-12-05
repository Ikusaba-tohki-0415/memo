import Foundation

/// The selected notes and the keyboard cursor. Like Finder, a Shift extension spans the anchor through the cursor
/// on top of `base`, the selection as it stood when the anchor was set, so moving back toward the anchor shrinks it.
public struct Selection: Equatable, Sendable {
  public private(set) var ids: Set<NoteID> = []
  public private(set) var cursor: NoteID?
  private var anchor: NoteID?
  private var base: Set<NoteID> = []

  public init() {}

  public var isEmpty: Bool { ids.isEmpty }
  public func contains(_ id: NoteID) -> Bool { ids.contains(id) }

  public mutating func select(_ id: NoteID) {
    self = Selection()
    ids = [id]
    cursor = id
    anchor = id
  }

  public mutating func clear() {
    self = Selection()
  }

  public mutating func toggle(_ id: NoteID) {
    if ids.remove(id) == nil { ids.insert(id) }
    cursor = id
    anchor = id
    base = ids
  }

  /// Selects the anchor through `id` over the base and moves the cursor there.
  public mutating func extend(to id: NoteID, in visible: VisibleBoard) {
    guard let to = visible.index(of: id) else { return }
    let from: Int
    if let anchor, let index = visible.index(of: anchor) {
      from = index
    } else {
      from = cursor.flatMap(visible.index(of:)) ?? to
      anchor = visible.notes[from].id
      base = ids
    }
    ids = base.union(visible.notes[min(from, to)...max(from, to)].lazy.map(\.id))
    cursor = id
  }

  /// Arrow keys: the next or previous visible note, or the first or last when there is no cursor.
  public mutating func moveCursor(by offset: Int, extending: Bool, in visible: VisibleBoard) {
    let notes = visible.notes
    guard !notes.isEmpty else { return }
    let index =
      cursor.flatMap(visible.index(of:)).map { min(max($0 + offset, 0), notes.count - 1) }
      ?? (offset > 0 ? 0 : notes.count - 1)
    if extending { extend(to: notes[index].id, in: visible) } else { select(notes[index].id) }
  }

  public mutating func selectAll(in visible: VisibleBoard) {
    ids = Set(visible.notes.map(\.id))
    base = ids
  }

  /// Drops notes the panel no longer shows, so no command reaches a note the user can't see.
  public mutating func prune(to visible: VisibleBoard) {
    ids = ids.filter(visible.contains)
    base = base.filter(visible.contains)
    if let cursor, !visible.contains(cursor) { self.cursor = nil }
    if let anchor, !visible.contains(anchor) { self.anchor = nil }
  }
}
