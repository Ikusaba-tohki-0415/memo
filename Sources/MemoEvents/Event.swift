import Foundation

/// Everything MEMO does that can succeed or fail, by the event name it is recorded under. An event says what happened
/// in these closed vocabularies and in numbers. There is no way to pass it text, so a note, a selection, a question, a
/// key, a file name or a path cannot reach the event log. `scripts/memo-events.py` reads this file for the vocabulary.
public enum Operation: String, CaseIterable, Sendable {
  case sessionStart = "session.start"
  case sessionEnd = "session.end"

  case instanceLock = "memo.app.lock"
  case capturePause = "memo.app.pause"
  case permission = "memo.input.permission"
  case accessibilityOpen = "memo.input.open_accessibility"
  case inputMonitoringOpen = "memo.input.open_input_monitoring"
  case keyTap = "memo.input.key_tap"
  case hotKey = "memo.input.hotkey"
  case windowFocus = "memo.window.focus"
  case panelShow = "memo.panel.show"
  case panelHide = "memo.panel.hide"
  case search = "memo.panel.search"
  case showDone = "memo.panel.show_done"

  case capture = "memo.capture"
  case selectionCopy = "memo.selection.copy"
  case clipboardRestore = "memo.clipboard.restore"
  case htmlConvert = "memo.selection.convert"
  case askOpen = "memo.ask.open"
  case askQuote = "memo.ask.quote"
  case askRequest = "memo.ask.request"
  case askAnswer = "memo.ask.answer"

  case notesSave = "memo.notes.save"
  case notesTakeIn = "memo.notes.take_in"
  case notesBackup = "memo.notes.backup"
  case notesKeepCopy = "memo.notes.keep_copy"
  case notesFlush = "memo.notes.flush"

  case noteAdd = "memo.note.add"
  case noteEdit = "memo.note.edit"
  case noteToggleDone = "memo.note.toggle_done"
  case noteDelete = "memo.note.delete"
  case noteDeleteDone = "memo.note.delete_done"
  case noteMerge = "memo.note.merge"
  case noteMove = "memo.note.move"
  case noteExpand = "memo.note.expand"
  case noteOpenWindow = "memo.note.open_window"
  case noteCopy = "memo.note.copy"
  case undo = "memo.note.undo"
  case redo = "memo.note.redo"
  case sectionAdd = "memo.section.add"
  case sectionRename = "memo.section.rename"
  case sectionDelete = "memo.section.delete"

  case attach = "memo.attachment.attach"
  case attachmentWrite = "memo.attachment.write"
  case attachmentRemove = "memo.attachment.remove"
  case attachmentOpen = "memo.attachment.open"
  case attachmentReveal = "memo.attachment.reveal"
  case attachmentCopyPath = "memo.attachment.copy_path"
  case textDrop = "memo.composer.drop_text"
  case cardDrag = "memo.card.drag"
  case dragCopy = "memo.card.drag_copy"

  case drawingOpen = "memo.drawing.open"
  case drawingSave = "memo.drawing.save"
  case drawingDiscard = "memo.drawing.discard"

  case settingsOpen = "memo.settings.open"
  case settingsChange = "memo.settings.change"
  case apiKeyChange = "memo.settings.api_key"
  case apiKeyRead = "memo.api_key.read"
  case loginItem = "memo.settings.login_item"
  case notesReveal = "memo.notes.reveal"
}

/// Why an operation failed. Recorded as OpenTelemetry's `error.type`.
public enum Fault: String, CaseIterable, Sendable {
  case lockUnavailable = "lock_unavailable"
  case accessibilityMissing = "accessibility_missing"
  case inputMonitoringMissing = "input_monitoring_missing"
  case tapCreateFailed = "tap_create_failed"
  case tapDisabledByTimeout = "tap_disabled_by_timeout"
  case tapDisabledByUserInput = "tap_disabled_by_user_input"
  case registrationFailed = "registration_failed"
  case keyboardNotTaken = "keyboard_not_taken"

  case copyTimedOut = "copy_timed_out"
  /// Something was copied, and it was not the selection the app reported.
  case copyMismatched = "copy_mismatched"
  case conversionTimedOut = "conversion_timed_out"
  case conversionFailed = "conversion_failed"

  case noKey = "no_key"
  case badKey = "bad_key"
  case busy = "busy"
  case rateLimited = "rate_limited"
  case blocked = "blocked"
  case httpStatus = "http_status"
  case network = "network"

  case unreadable = "unreadable"
  case undecodable = "undecodable"
  case unwritable = "unwritable"
  case notesLost = "notes_lost"
  case unsaved = "unsaved"

  case tooLarge = "too_large"
  case holdsAttachments = "holds_attachments"
  case notFound = "not_found"
  case nothingUsable = "nothing_usable"
  case promiseFailed = "promise_failed"
  case noteGone = "note_gone"
  case renderFailed = "render_failed"
  case clipboardRefused = "clipboard_refused"
  /// The clipboard took what it was given except for some of its types. `count` is how many.
  case clipboardIncomplete = "clipboard_incomplete"
  case openFailed = "open_failed"
  case dragNotStarted = "drag_not_started"

  case keychain = "keychain"
  case loginItemRefused = "login_item_refused"
}

/// Why an operation did nothing, when doing nothing is right.
public enum SkipReason: String, CaseIterable, Sendable {
  case paused, busy, editing, cancelled
  /// Another MEMO holds the notes file, so this one exits. Its log is this one event, with no session.
  case alreadyRunning = "already_running"
  /// There is no saved API key to read.
  case notSet = "not_set"
  case inMemo = "in_memo"
  case secureInput = "secure_input"
  case excludedApp = "excluded_app"
  case nothingSelected = "nothing_selected"
  case markedSecret = "marked_secret"
  case noReceiver = "no_receiver"
  case userMovedOn = "user_moved_on"
}

/// The number the system gave with an error, and which list it is from. Never the error's text, which can hold a path.
public struct SystemCode: Equatable, Sendable {
  public enum Domain: String, CaseIterable, Sendable { case posix, cocoa, url, http, osstatus, other }

  public let domain: Domain
  public let number: Int

  public init(_ domain: Domain, _ number: Int) {
    self.domain = domain
    self.number = number
  }

  /// The errno behind `error` when there is one, since it says more than Cocoa's code: 28 is a full disk.
  public init(_ error: any Error) {
    var current = error as NSError
    for _ in 0..<4 {
      if current.domain == NSPOSIXErrorDomain { break }
      guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? any Error else { break }
      current = underlying as NSError
    }
    let domain: Domain =
      switch current.domain {
      case NSPOSIXErrorDomain: .posix
      case NSCocoaErrorDomain: .cocoa
      case NSURLErrorDomain: .url
      case "NSOSStatusErrorDomain": .osstatus
      default: .other
      }
    self.init(domain, current.code)
  }
}

public enum Outcome: Equatable, Sendable {
  case ok
  case skipped(SkipReason)
  case failed(Fault, SystemCode? = nil)

  public static func failed(_ fault: Fault, _ error: any Error) -> Outcome { .failed(fault, SystemCode(error)) }
}

/// One operation and how it ended.
public struct Event: Equatable, Sendable {
  public var operation: Operation
  public var outcome: Outcome
  public var duration: Duration?
  /// How many notes, files or tries the operation covered, or clipboard types were refused.
  public var count: Int?

  public init(_ operation: Operation, _ outcome: Outcome = .ok, duration: Duration? = nil, count: Int? = nil) {
    self.operation = operation
    self.outcome = outcome
    self.duration = duration
    self.count = count
  }
}
