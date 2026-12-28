import AppKit
import MemoCore
import MemoEvents
import Observation

@MainActor @Observable
final class PanelModel {
  var state = PanelState() {
    didSet {
      guard state.selection != oldValue.selection || state.query != oldValue.query || state.target != oldValue.target else { return }
      moveOn()
    }
  }
  /// Where notes dragged over the panel would go, which an insertion line shows. Kept out of `state`, which the list
  /// reads: a card drag sets this as it begins and on each card it crosses, and a write to `state` rebuilds the list
  /// while the drag image waits (features/drag-bench.md, "Responsiveness").
  private(set) var dropTarget: Placement?
  let store: BoardStore
  let prefs: Preferences
  let capturer: Capturer
  /// Showing the panel without focus still makes SwiftUI report its first text field as focused.
  @ObservationIgnored var panelIsKey: () -> Bool = { true }
  @ObservationIgnored var openEditor: (NoteID) -> Void = { _ in }
  @ObservationIgnored var openSettings: () -> Void = {}
  @ObservationIgnored var openDrawing: () -> Void = {}
  @ObservationIgnored var openPicture: (Attachment, NoteID, DrawingBackdrop) -> Void = { _, _, _ in }
  @ObservationIgnored var close: () -> Void = {}
  @ObservationIgnored var notify: (String) -> Void = { _ in }
  @ObservationIgnored var focusPanel: () -> Void = {}
  @ObservationIgnored var willOpenPicker: () -> Void = {}
  /// Where copies go and pastes come from. Tests give it a pasteboard of their own.
  @ObservationIgnored var pasteboard = NSPasteboard.general
  @ObservationIgnored private var cachedVisible: (board: Board, query: String, showDone: Bool, visible: VisibleBoard)?
  /// The note text an inline edit started from and where that note sat, so the draft survives an outside edit
  /// that replaces the note before the edit is committed.
  @ObservationIgnored private var editOrigin: (text: String, slot: Placement?) = ("", nil)
  /// The last `PanelState.fieldMoves` the view has applied. Until it catches up, SwiftUI's reports name the field AppKit
  /// held before, such as the composer the panel opened with when Command-F follows at once.
  @ObservationIgnored private var appliedFieldMoves = 0
  /// The note each draft the composer sent went to, in order (nil for a section heading), so a file still being copied
  /// for a draft that was sent meanwhile joins that draft's note.
  @ObservationIgnored private(set) var sentNotes: [NoteID?] = []
  /// Awaited after a copy is done and before its files are placed. Only the selfcheck sets it, to land a copy between
  /// two panel actions of its choosing.
  @ObservationIgnored var copyLanding: (() async -> Void)?

  init(store: BoardStore, prefs: Preferences, capturer: Capturer) {
    self.store = store
    self.prefs = prefs
    self.capturer = capturer
  }

  var board: Board { store.board }

  var query: String {
    get { state.query }
    set {
      state.query = newValue
      reconcile()
    }
  }

  func setShowDone(_ show: Bool) {
    prefs.showDone = show
    reconcile()
    Events.record(.showDone)
  }

  /// Rebuilt only when the board, the search, or the done filter changes. Comparing an unchanged board is O(1),
  /// since its arrays still share storage with the cached one.
  var visible: VisibleBoard {
    let (board, query, showDone) = (store.board, state.query, prefs.showDone)
    if let cachedVisible, cachedVisible.query == query, cachedVisible.showDone == showDone, cachedVisible.board == board {
      return cachedVisible.visible
    }
    let visible = VisibleBoard(board: board, query: query, showDone: showDone)
    cachedVisible = (board, query, showDone, visible)
    return visible
  }

  var targetSection: BoardSection {
    board.sections.first { $0.id == state.target } ?? board.sections[board.sections.count - 1]
  }

  func targets(for id: NoteID) -> Set<NoteID> {
    state.selection.contains(id) ? state.selection.ids : [id]
  }

  func perform(_ action: PanelAction) {
    reconcile()
    let before = board
    switch action {
    case .note(let command):
      if command == .edit || command == .editInWindow, let cursor = state.selection.cursor, state.selection.contains(cursor) {
        perform(command, on: [cursor])
      } else {
        perform(command, on: state.selection.ids)
      }
    case .moveCursor(let offset, let extend): moveCursor(offset, extend: extend)
    case .selectAll: state.selection.selectAll(in: visible)
    case .undo:
      store.undo()
      reconcile()
      if board != before { Events.record(.undo) }
    case .redo:
      store.redo()
      reconcile()
      if board != before { Events.record(.redo) }
    case .find: setFocus(.search)
    case .newDrawing: openDrawing()
    case .escape: escape()
    case .submit: submit()
    case .newline: break
    case .paste: _ = paste()
    }
  }

  func perform(_ command: NoteCommand, on ids: Set<NoteID>) {
    let visible = visible
    let ids = ids.filter(visible.contains)
    guard !ids.isEmpty else { return }
    var outcome = Outcome.ok
    switch command {
    case .copy, .copyAsList:
      outcome = copyToClipboard(ids, asList: command == .copyAsList)
    case .toggleDone:
      store.update { $0.toggleDone(ids) }
      reconcile()
    case .expand:
      state.expanded = ids.isSubset(of: state.expanded) ? state.expanded.subtracting(ids) : state.expanded.union(ids)
    case .edit:
      guard let id = visible.ordered(ids).first, let note = visible.note(id) else { return }
      select(id)
      setFocus(.editNote(id, draft: note.text))
      editOrigin = (note.text, .after(id, in: board.sections))
      // An edit is recorded when it is saved (`commitEdit`).
      return
    case .editInWindow:
      visible.ordered(ids).first.map(openEditor)
    case .merge:
      guard ids.count > 1, let survivor = store.update({ $0.merge(ids) }) else { return }
      select(survivor)
    case .delete:
      let next = visible.neighbor(after: ids)
      store.update { $0.delete(ids) }
      state.expanded.subtract(ids)
      if let next { select(next) } else { state.selection.clear() }
    }
    Events.record(command.operation, outcome, count: ids.count)
  }

  func move(_ ids: Set<NoteID>, to section: SectionID) {
    let ids = ids.filter(visible.contains)
    let before = board
    store.update { $0.move(ids, to: section) }
    if board != before { Events.record(.noteMove, count: ids.count) }
  }

  /// Dragging a note outside the selection drags it alone. Dragging one inside takes the whole selection. The drag
  /// changes nothing the panel shows until it ends (`endDrag`): SwiftUI redraws what a change touches on the thread
  /// that starts AppKit's drag session and moves its image (features/drag-bench.md, "Responsiveness").
  func beginDrag(_ id: NoteID) -> [NoteID] {
    aim(nil)
    return state.selection.contains(id) ? visible.ordered(state.selection.ids) : [id]
  }

  /// A dragged card ends up selected alone, like a clicked one, with the keyboard on the list.
  func endDrag(_ id: NoteID) {
    setFocus(.list)
    if !state.selection.contains(id) { select(id) }
  }

  /// Written only when it changes: an unchanged write still redraws what reads it.
  func aim(_ target: Placement?) {
    if dropTarget != target { dropTarget = target }
  }

  func drop(_ ids: [NoteID], at placement: Placement) {
    let before = board
    store.update { $0.move(Set(ids), to: placement) }
    if board != before { Events.record(.noteMove, count: ids.count) }
  }

  func title(of command: NoteCommand, for ids: Set<NoteID>) -> String {
    switch command {
    case .copy: "Copy"
    case .copyAsList: "Copy as List"
    case .toggleDone: ids.allSatisfy { visible.note($0)?.isDone == true } ? "Mark as Not Done" : "Mark as Done"
    case .expand: ids.isSubset(of: state.expanded) ? "Collapse" : "Expand"
    case .edit: "Edit"
    case .editInWindow: "Edit in New Window"
    case .merge: "Merge Notes"
    case .delete: ids.count > 1 ? "Delete \(ids.count) Notes" : "Delete"
    }
  }

  func isEnabled(_ command: NoteCommand, for ids: Set<NoteID>) -> Bool {
    switch command {
    case .edit, .editInWindow: ids.count == 1
    case .merge: ids.count > 1
    default: !ids.isEmpty
    }
  }

  func click(_ id: NoteID, modifiers: NSEvent.ModifierFlags) {
    setFocus(.list)
    state.target = board.section(of: id)
    if modifiers.contains(.command) {
      state.selection.toggle(id)
    } else if modifiers.contains(.shift) {
      state.selection.extend(to: id, in: visible)
    } else {
      select(id)
    }
  }

  func chooseTarget(_ section: SectionID) {
    setFocus(.list)
    state.target = section
  }

  /// The drop's note to title, while the board has not changed since the drop, so an undo or redo, a capture or a
  /// drawing ends it.
  var titlingNote: Titling? {
    guard let titling = state.titling, titling.revision == store.revision else { return nil }
    return titling
  }

  func addFromComposer() {
    let draft = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !draft.isEmpty || !state.pending.isEmpty else { return }
    let titling = titlingNote
    state.titling = nil
    if state.pending.isEmpty, let title = Board.sectionTitle(inComposerText: draft) {
      query = ""
      state.target = store.update { $0.addSection(title) }
      state.draft = ""
      sentNotes.append(nil)
      Events.record(.sectionAdd)
      return
    }
    if let titling, state.pending.isEmpty {
      store.update { $0.setText(Attachments.append(titling.pictures, to: draft), of: titling.note) }
      state.draft = ""
      select(titling.note)
      sentNotes.append(titling.note)
      Events.record(.noteEdit, count: 1)
      return
    }
    let text = Attachments.append(state.pending, to: draft)
    let target = targetSection.id
    let id = store.update { $0.add(text, to: target) }
    state.draft = ""
    state.pending = []
    select(id)
    sentNotes.append(id)
    Events.record(.noteAdd, count: 1)
  }

  /// A search hides empty sections, so it is cleared to show the new one.
  func newSection() {
    query = ""
    let id = store.update { $0.addSection("New Section") }
    state.target = id
    setFocus(.renameSection(id, draft: "New Section"))
    Events.record(.sectionAdd)
  }

  func beginRename(_ section: SectionID) {
    guard let current = board.sections.first(where: { $0.id == section }), let title = current.title else { return }
    setFocus(.renameSection(section, draft: title))
  }

  /// Done notes in every section, the ones Hide Done or a search keeps out of sight too.
  var doneCount: Int { board.allNotes.count(where: \.isDone) }

  /// The trash button asks first; `deleteDone` runs once the owner confirms.
  func askToDeleteDone() { state.confirmingDeleteDone = doneCount > 0 }

  /// One undo step. The list takes the keyboard so Command-Z can bring the notes back at once.
  func deleteDone() {
    state.confirmingDeleteDone = false
    setFocus(.list)
    let deleted = store.update { board in
      let ids = board.doneIDs
      board.delete(ids)
      return ids
    }
    state.expanded.subtract(deleted)
    reconcile()
    if !deleted.isEmpty { Events.record(.noteDeleteDone, count: deleted.count) }
  }

  func deleteSection(_ section: SectionID) {
    setFocus(.list)
    let before = board
    store.update { $0.deleteSection(section) }
    if state.target == section { state.target = nil }
    if board != before { Events.record(.sectionDelete) }
  }


  func setFocus(_ focus: Focus) {
    guard focus != state.focus else { return }
    commitEdit()
    if focus.field != state.focus.field { state.fieldMoves += 1 }
    state.focus = focus
    if focus == .search { Events.record(.search) }
  }

  /// The view has given the keyboard to the field the model named at move `moves`.
  func viewApplied(_ moves: Int) { appliedFieldMoves = moves }

  /// The mouse went down on a text field. AppKit gives it the keyboard, and that report wins over a move of the model's
  /// the view has not applied yet.
  func clickedField() { appliedFieldMoves = state.fieldMoves }

  /// A move the view itself reported is already applied.
  private func follow(_ focus: Focus) {
    setFocus(focus)
    appliedFieldMoves = state.fieldMoves
  }

  /// SwiftUI reports what actually holds focus. Only the fields the user can click into move the model.
  func fieldDidChange(_ field: FocusField?) {
    guard appliedFieldMoves == state.fieldMoves, field != state.focus.field, field == nil || panelIsKey() else { return }
    switch field {
    case .search: follow(.search)
    case .composer: follow(.composer)
    case nil where !state.focus.isEditing: follow(.list)
    case nil, .noteEditor, .sectionTitle: break
    }
  }

  /// Keeps the selection and the focus on what the panel shows. An edit field for a hidden note or section is never
  /// built, so a focus naming one would hold keys for a field that can't take them.
  func reconcile() {
    let visible = visible
    var selection = state.selection
    selection.prune(to: visible)
    if selection != state.selection { state.selection = selection }
    switch state.focus {
    case .editNote(let id, _) where !visible.contains(id): setFocus(.list)
    case .renameSection(let id, _) where !visible.sections.contains(where: { $0.id == id }): setFocus(.list)
    default: break
    }
  }

  /// The edit fields report their own focus, so a click elsewhere ends the edit.
  func editorDidLoseFocus() {
    if state.focus.isEditing { follow(.list) }
  }

  private func commitEdit() {
    let before = board
    switch state.focus {
    case .editNote(let id, let draft):
      let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty, board.note(id)?.text != text {
        store.update { $0.saveEdit(text, of: id, from: editOrigin.text, at: editOrigin.slot) }
        if board != before { Events.record(.noteEdit, count: 1) }
      }
    case .renameSection(let id, let draft):
      let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      if !title.isEmpty { store.update { $0.renameSection(id, to: title) } }
      if board != before { Events.record(.sectionRename) }
    case .list, .search, .composer:
      break
    }
  }

  /// The panel moved on from what a drop just did: a new selection, a search, another section aimed at, Escape or
  /// hiding. Titling ends, and a drop still being copied neither starts it nor moves the keyboard.
  func moveOn() {
    state.titling = nil
    state.dropGeneration += 1
  }

  private func escape() {
    moveOn()
    switch state.focus {
    case .editNote, .renameSection, .composer: setFocus(.list)
    case .search:
      query = ""
      setFocus(.list)
    case .list: close()
    }
  }

  private func submit() {
    switch state.focus {
    case .composer: addFromComposer()
    case .editNote, .renameSection: setFocus(.list)
    case .search:
      setFocus(.list)
      if state.selection.isEmpty, let first = visible.notes.first { select(first.id) }
    case .list: break
    }
  }

  private func select(_ id: NoteID) {
    state.selection.select(id)
  }

  private func moveCursor(_ offset: Int, extend: Bool) {
    if state.focus == .search { setFocus(.list) }
    state.selection.moveCursor(by: offset, extending: extend, in: visible)
  }
}
