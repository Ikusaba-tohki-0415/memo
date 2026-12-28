import MemoCore
import MemoEvents

/// How the app's own results read in the event log. Each switch names every case, so a new one fails the build until
/// someone decides what it is recorded as. `AttachmentError.fault` is in MemoCore, whose attachments folder records it too.

extension CaptureState {
  /// The end of a capture. `saved` is whether the notes file is taking saves, which a new note still waits for.
  func outcome(saved: Bool) -> Outcome {
    switch self {
    case .added: saved ? .ok : .failed(.unsaved)
    case .nothingSelected: .skipped(.nothingSelected)
    case .concealed: .skipped(.markedSecret)
    // `Capturer.run` answers idle when another read of the selection is under way.
    case .idle, .reading: .skipped(.busy)
    }
  }
}

extension ChatFailure {
  var fault: Fault {
    switch self {
    case .noKey: .noKey
    case .badKey: .badKey
    case .busy: .busy
    case .rateLimited: .rateLimited
    case .blocked: .blocked
    case .network: .network
    }
  }
}

extension AttachResult {
  /// A failure among files that did attach is a failure. `lost` is one from before the files reached the folder.
  func outcome(lost: Fault? = nil) -> Outcome {
    if let fault = failures.first?.fault ?? lost { return .failed(fault) }
    return added.isEmpty ? .failed(.nothingUsable) : .ok
  }
}

extension NoteCommand {
  var operation: MemoEvents.Operation {
    switch self {
    case .copy, .copyAsList: .noteCopy
    case .toggleDone: .noteToggleDone
    case .expand: .noteExpand
    case .edit: .noteEdit
    case .editInWindow: .noteOpenWindow
    case .merge: .noteMerge
    case .delete: .noteDelete
    }
  }
}
