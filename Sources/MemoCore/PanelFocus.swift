import Foundation

/// Where keyboard input goes in the panel. The edit cases carry their drafts, so at most one thing is ever being edited.
public enum Focus: Equatable, Sendable {
  case list
  case search
  case composer
  case editNote(NoteID, draft: String)
  case renameSection(SectionID, draft: String)

  public var isEditing: Bool {
    switch self {
    case .editNote, .renameSection: true
    case .list, .search, .composer: false
    }
  }

  public var field: FocusField? {
    switch self {
    case .list: nil
    case .search: .search
    case .composer: .composer
    case .editNote: .noteEditor
    case .renameSection: .sectionTitle
    }
  }

  /// What a click leaves the focus as, worked out when the button comes up. A click on the notes list outside any text
  /// field takes the keyboard to the list, as a click on a list does in AppKit: the search text and the composer's draft
  /// stay, and an edit in progress is saved. A click that moved the focus itself, such as the double click that starts
  /// an edit, keeps what it did. Waiting for the release lets the click land on the layout it was aimed at, since saving
  /// an edit changes the height of its card.
  /// A draft that changed between press and release, such as a file's copy landing in it, is the same field.
  public func afterClick(on click: PanelClick, pressedWhile pressed: Focus) -> Focus {
    click == .list && place == pressed.place ? .list : self
  }

  /// Where the keyboard is, without what has been typed there.
  private var place: Focus {
    switch self {
    case .editNote(let id, _): .editNote(id, draft: "")
    case .renameSection(let id, _): .renameSection(id, draft: "")
    case .list, .search, .composer: self
    }
  }
}

public enum FocusField: Hashable, Sendable { case search, composer, noteEditor, sectionTitle }

/// What the mouse went down on in the panel.
public enum PanelClick: Sendable {
  /// The search box, the composer, or an edit field, which take the keyboard themselves.
  case textField
  /// The notes list anywhere else: cards, their buttons, section headers and the empty space below them.
  case list
  /// The rest of the panel, such as the space around the search box and the composer, and the list's scroll bar.
  case elsewhere
}
