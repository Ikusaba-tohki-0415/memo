import MemoCore
import MemoEvents

/// How the app's own results read in the event log. Each switch names every case, so a new one fails the build until
/// someone decides what it is recorded as. `AttachmentError.fault` is in MemoCore, whose attachments folder records it too.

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
