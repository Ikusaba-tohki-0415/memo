import MemoCore

typealias BoardSection = MemoCore.Section

extension BoardSection {
  var displayTitle: String { title ?? "Inbox" }
}

/// Where files that are dropped, pasted or picked go: the composer, which holds them until its note is saved, or a note.
enum AttachTarget: Equatable {
  case composer
  case note(NoteID)
}

struct Titling {
  let note: NoteID
  let pictures: [Attachment]
  /// `BoardStore.revision` right after the drop made the note.
  let revision: Int
}

struct PanelState {
  var selection = Selection()
  var focus: Focus = .list
  var query = ""
  var draft = ""
  var expanded: Set<NoteID> = []
  var target: SectionID?
  var dropTarget: Placement?
  /// Attachments added in the composer that its note does not hold yet.
  var pending: [Attachment] = []
  /// What a file being dragged over the panel would attach to.
  var attachDrop: AttachTarget?
  /// The note of pictures a drop just made from the empty composer. Text sent from the composer next becomes its title,
  /// while nothing else has happened (`PanelModel.titlingNote`, `PanelModel.moveOn`).
  var titling: Titling?
  /// Counts `PanelModel.moveOn`, which a new drop also calls, so a drop whose copy finishes after the panel moved on
  /// neither titles nor moves the keyboard.
  var dropGeneration = 0
  /// Counts the model's moves of the keyboard to another field, so the view applies each one, also a move away and back
  /// within one update.
  var fieldMoves = 0
  /// The "Delete N done notes?" dialog is up.
  var confirmingDeleteDone = false

  var editingNote: NoteID? {
    if case .editNote(let id, _) = focus { id } else { nil }
  }

  var renamingSection: SectionID? {
    if case .renameSection(let id, _) = focus { id } else { nil }
  }

  var editDraft: String {
    get {
      switch focus {
      case .editNote(_, let draft), .renameSection(_, let draft): draft
      default: ""
      }
    }
    set {
      switch focus {
      case .editNote(let id, _): focus = .editNote(id, draft: newValue)
      case .renameSection(let id, _): focus = .renameSection(id, draft: newValue)
      default: break
      }
    }
  }
}
