import Foundation
import MemoEvents
import Observation

/// The board the UI edits, kept in step with the notes file. Local changes save after a short pause,
/// outside edits come in as they land, and a sync that fails retries with backoff until one succeeds.
@MainActor @Observable
public final class BoardStore {
  public private(set) var board: Board { didSet { revision += 1 } }
  /// Counts every change of the board, undo and redo included, so a value taken from it is stale once the board moves.
  public private(set) var revision = 0
  public private(set) var failure: SyncFailure?
  public private(set) var keptCopies: [URL] = []
  /// Set by a flush that could neither save unsaved notes nor keep a copy of them in any folder, so quitting
  /// now loses them. A copy kept elsewhere is the last of `keptCopies`.
  public private(set) var lostUnsavedNotes = false
  public let fileURL: URL
  public let isFirstRun: Bool
  @ObservationIgnored private var file: NotesFile
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var retryDelay = BoardStore.firstRetry
  @ObservationIgnored private var watcher: FileWatcher?
  @ObservationIgnored private var undoStack: [Board] = []
  @ObservationIgnored private var redoStack: [Board] = []
  /// The note being typed into and when its text last changed. Keystrokes closer together than `typingPause`
  /// extend one undo step and one save.
  @ObservationIgnored private var typing: (note: NoteID, at: ContinuousClock.Instant)?

  private static let firstRetry = Duration.seconds(1)
  private static let lastRetry = Duration.seconds(60)
  private static let typingPause = Duration.seconds(1)

  public init(fileURL: URL, fallbackFolders: [URL] = [.desktopDirectory, .temporaryDirectory]) {
    self.fileURL = fileURL
    file = NotesFile(url: fileURL, fallbackFolders: fallbackFolders)
    let loaded = file.load()
    board = loaded ?? Self.starter
    isFirstRun = loaded == nil
    sync()
    watcher = FileWatcher(url: file.target) { [weak self] in self?.scheduleSync(after: .milliseconds(80)) }
  }

  /// The folder attachments are copied into, beside the notes file.
  public var attachments: AttachmentFolder { AttachmentFolder(notesFile: fileURL) }

  /// Adds `sources` to the attachments folder and puts their references at the end of note `id`'s text, as one undo
  /// step. Sources that cannot be attached are reported in the result, and the note keeps the rest.
  @discardableResult
  public func attach(_ sources: [AttachmentSource], to id: NoteID) -> AttachResult {
    guard board.note(id) != nil else { return AttachResult() }
    let result = attachments.addAll(sources)
    reference(result.added, in: id)
    return result
  }

  /// Adds a note that holds nothing but references to files already in the attachments folder, at the end of `section`
  /// or of the last section when that is gone, as one undo step. Returns nil when there is nothing to reference.
  @discardableResult
  public func addNote(referencing attached: [Attachment], to section: SectionID?) -> NoteID? {
    guard !attached.isEmpty else { return nil }
    return update { $0.add(Attachments.append(attached, to: ""), to: section) }
  }

  /// Puts references to files that are already in the attachments folder at the end of note `id`'s text, as one undo step.
  /// Returns false when the note is gone.
  @discardableResult
  public func reference(_ attached: [Attachment], in id: NoteID) -> Bool {
    guard let note = board.note(id) else { return false }
    guard !attached.isEmpty else { return true }
    update { $0.setText(Attachments.append(attached, to: note.text), of: id) }
    return true
  }

  /// Points note `id`'s reference to `old` at `new` instead, as one undo step, so undo brings `old` back. Neither file is
  /// touched. Returns false when the note is gone or no longer references `old`.
  @discardableResult
  public func replaceReference(_ old: Attachment, with new: Attachment, in id: NoteID) -> Bool {
    guard let note = board.note(id), let text = Attachments.replacing(old, with: new, in: note.text) else { return false }
    update { $0.setText(text, of: id) }
    return true
  }

  public static func defaultURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["MEMO_NOTES_PATH"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }
    return URL.applicationSupportDirectory.appending(path: "MEMO/notes.md")
  }

  private static var starter: Board {
    Board(sections: [
      Section(title: "Notes", notes: [
        Note(text: "Select text in any app and **double-tap Shift** to keep it here."),
      ]),
    ])
  }

  @discardableResult
  public func update<T>(_ change: (inout Board) -> T) -> T {
    typing = nil
    let before = board
    let result = change(&board)
    if board != before {
      recordUndo(before)
      scheduleSync(after: .milliseconds(300))
    }
    return result
  }

  /// A keystroke in a note's own editor. A run of them is one undo step, saved once typing pauses.
  public func updateText(of id: NoteID, to text: String, at now: ContinuousClock.Instant = .now) {
    let continues = typing.map { $0.note == id && now - $0.at < Self.typingPause } ?? false
    let before = board
    board.setText(text, of: id)
    guard board != before else { return }
    if !continues {
      recordUndo(before)
      Events.record(.noteEdit, count: 1)
    }
    typing = (id, now)
    scheduleSync(after: Self.typingPause)
  }

  private func recordUndo(_ before: Board) {
    undoStack.append(before)
    if undoStack.count > 100 { undoStack.removeFirst() }
    redoStack.removeAll()
  }

  public func undo() {
    typing = nil
    guard let previous = undoStack.popLast() else { return }
    redoStack.append(board)
    board = previous
    scheduleSync(after: .milliseconds(300))
  }

  public func redo() {
    typing = nil
    guard let next = redoStack.popLast() else { return }
    undoStack.append(board)
    board = next
    scheduleSync(after: .milliseconds(300))
  }

  public func flush() {
    syncTask?.cancel()
    syncTask = nil
    apply(file.flush(board))
  }

  private func scheduleSync(after delay: Duration) {
    syncTask?.cancel()
    syncTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.sync()
    }
  }

  private func sync() {
    apply(file.sync(board))
    if file.holdingEmptyRead { return scheduleSync(after: .milliseconds(500)) }
    guard failure != nil else { return }
    scheduleSync(after: retryDelay)
    retryDelay = min(retryDelay * 2, Self.lastRetry)
  }

  /// Taking in an outside edit drops undo history, since undoing past it would quietly revert the edit.
  private func apply(_ synced: Board) {
    if synced != board {
      board = synced
      undoStack.removeAll()
      redoStack.removeAll()
      typing = nil
    }
    if failure != file.failure { failure = file.failure }
    if failure == nil { retryDelay = Self.firstRetry }
    if keptCopies != file.keptCopies { keptCopies = file.keptCopies }
    if lostUnsavedNotes != file.lostUnsavedNotes { lostUnsavedNotes = file.lostUnsavedNotes }
  }
}
