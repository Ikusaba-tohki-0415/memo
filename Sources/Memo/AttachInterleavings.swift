import AppKit
import MemoCore

/// Every order of a few panel actions around the moment a file copied for the composer's draft lands, run against the
/// real panel model. Each earlier check covered one order a reviewer thought of; this runs every order up to `depth`
/// actions, with the landing at every position, and holds the copy until its turn instead of betting on disk speed.
@MainActor
enum AttachInterleavings {
  enum Action: CaseIterable { case send, sendHeading, edit, editOther, commitEdit, delete, search }

  /// What the draft the file was asked for became, read off the board around its send, not from the model's own record.
  private enum Draft { case unsent, heading, note(NoteID) }

  /// Where the file must be the moment its copy lands.
  private enum Place { case pending, note(NoteID), edit(NoteID), discarded }

  private static let marker = "](attachments/probe"

  /// How many runs there were, and one line for each run that went wrong.
  static func run(in dir: URL, depth: Int = 3) -> (runs: Int, failures: [String]) {
    var sequences: [[Action]] = [[]], frontier: [[Action]] = [[]]
    for _ in 0..<depth {
      frontier = frontier.flatMap { sequence in Action.allCases.map { sequence + [$0] } }
      sequences += frontier
    }
    var runs = 0, failures: [String] = []
    for actions in sequences {
      for landing in 0...actions.count {
        runs += 1
        if let wrong = play(actions, landingAt: landing, in: dir.appendingPathComponent("run-\(runs)")) {
          failures.append("[\(actions.map { "\($0)" }.joined(separator: ", "))] with the copy landing after \(landing): \(wrong)")
        }
      }
    }
    return (runs, failures)
  }

  private static func play(_ actions: [Action], landingAt landing: Int, in dir: URL) -> String? {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let notes = dir.appendingPathComponent("notes.md")
    try? "## Work\n- [ ] first\n".write(to: notes, atomically: true, encoding: .utf8)
    let store = BoardStore(fileURL: notes)
    defer { store.flush() }
    let model = PanelModel(store: store, prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    let first = store.board.allNotes[0].id
    var notices: [String] = []
    model.notify = { notices.append($0) }
    var held: CheckedContinuation<Void, Never>?
    model.copyLanding = { await withCheckedContinuation { held = $0 } }

    model.setFocus(.composer)
    model.state.draft = "the draft"
    var landed: AttachResult?
    Task { landed = await model.attach([.data(Data("probe".utf8), name: "probe.txt")], to: .composer) }
    guard spin(until: { held != nil }) else { return "the copy never finished" }

    var draft = Draft.unsent
    var discarded = false, holderDeleted = false
    for (index, action) in actions.enumerated() {
      if index == landing, let wrong = land() { return wrong }
      act(action)
    }
    if landing == actions.count, let wrong = land() { return wrong }
    let copies = placed()
    if copies > 1 { return "the file is in \(copies) places after the last action" }
    if copies == 0, !discarded, !holderDeleted { return "the file is gone after the last action" }
    return nil

    func land() -> String? {
      let expected = expectation(), focus = model.state.focus, editing = model.state.editingNote, query = model.query
      held?.resume()
      held = nil
      guard spin(until: { landed != nil }) else { return "the copy never landed" }
      if model.query != query { return "the landing changed the search to \(model.query.debugDescription)" }
      if case .edit = expected {
        if model.state.editingNote != editing { return "the landing ended the edit" }
      } else if model.state.focus != focus {
        return "the landing moved the keyboard to \(model.state.focus)"
      }
      // Nothing held the file before it landed, so every note's saved text counts, the edited one's too.
      let inNotes = store.board.allNotes.map { count($0.text) }.reduce(0, +)
      let inPending = model.state.pending.count, inEdit = count(model.state.editDraft)
      let found = "notes \(inNotes), composer \(inPending), edit \(inEdit)"
      let kept = (try? FileManager.default.contentsOfDirectory(atPath: store.attachments.url.path))?
        .contains { $0.hasPrefix("probe") } ?? false
      switch expected {
      case .pending:
        if !(inPending == 1 && inNotes == 0 && inEdit == 0) { return "expected in the composer, found \(found)" }
      case .note(let id):
        let inThatNote = store.board.note(id).map { count($0.text) } ?? 0
        if !(inThatNote == 1 && inNotes == 1 && inPending == 0 && inEdit == 0) { return "expected in the sent note, found \(found)" }
      case .edit:
        if !(inEdit == 1 && inNotes == 0 && inPending == 0) { return "expected in the open edit, found \(found)" }
      case .discarded:
        discarded = true
        if inNotes + inPending + inEdit != 0 { return "expected discarded, found \(found)" }
        if kept { return "the copy for a deleted note stays in the folder" }
        if landed?.added.isEmpty != true || notices.contains(where: { $0.hasPrefix("Attached") }) {
          return "a file for a deleted note was reported as attached"
        }
        return notices.contains(where: { $0.contains("deleted") }) ? nil : "nothing said the note was deleted"
      }
      return kept ? nil : "the copy is not in the attachments folder"
    }

    /// The spec: the file belongs to the draft it was asked for. Until that draft is sent it waits in the composer; a
    /// draft that became a section heading leaves it waiting there; a note deleted meanwhile drops it; otherwise it
    /// goes into the note the draft became, into its open edit if that note is being edited.
    func expectation() -> Place {
      guard case .note(let note) = draft else { return .pending }
      if store.board.note(note) == nil { return .discarded }
      return model.state.editingNote == note ? .edit(note) : .note(note)
    }

    func act(_ action: Action) {
      let sent: NoteID? = if case .note(let id) = draft, store.board.note(id) != nil { id } else { nil }
      switch action {
      case .send, .sendHeading:
        if action == .sendHeading { model.state.draft = "## Heading" }
        if model.state.draft.isEmpty { model.state.draft = "another" }
        let notesBefore = Set(store.board.allNotes.map(\.id)), sectionsBefore = store.board.sections.count
        model.addFromComposer()
        guard case .unsent = draft else { return }
        if let made = store.board.allNotes.first(where: { !notesBefore.contains($0.id) }) {
          draft = .note(made.id)
        } else if store.board.sections.count > sectionsBefore {
          draft = .heading
        }
      case .edit:
        // The card being edited shows its editor, so Edit is not offered on it again.
        if let sent, model.state.editingNote != sent { model.perform(.edit, on: [sent]) }
      case .editOther:
        model.perform(.edit, on: [first])
      case .commitEdit:
        if model.state.editingNote != nil { model.setFocus(.list) }
      case .delete:
        guard let sent else { return }
        let held = count(store.board.note(sent)?.text ?? "") + (model.state.editingNote == sent ? count(model.state.editDraft) : 0)
        model.perform(.delete, on: [sent])
        if held > 0, store.board.note(sent) == nil { holderDeleted = true }
      case .search:
        model.perform(.find)
        model.query = "zz"
      }
    }

    /// An open edit's draft stands in for its note's text, which it started as a copy of.
    func placed() -> Int {
      let editing = model.state.editingNote
      let inNotes = store.board.allNotes.filter { $0.id != editing }.map { count($0.text) }.reduce(0, +)
      return inNotes + model.state.pending.count + count(model.state.editDraft)
    }
  }

  private static func count(_ text: String) -> Int { text.components(separatedBy: marker).count - 1 }

  private static func spin(timeout: Double = 3, until done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !done(), Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
    return done()
  }
}
