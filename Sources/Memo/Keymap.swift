import AppKit
import MemoCore
import SwiftUI

enum NoteCommand: CaseIterable {
  case copy, copyAsList, toggleDone, expand, edit, editInWindow, merge, delete

  var chord: Chord? {
    switch self {
    case .copy: Chord("c", .command)
    case .copyAsList: Chord("c", [.shift, .command])
    case .toggleDone: Chord(.space)
    case .expand: nil
    case .edit: Chord(.enter)
    case .editInWindow: Chord(.enter, .command)
    case .merge: Chord("m", [.shift, .command])
    case .delete: Chord(.delete)
    }
  }
}

enum PanelAction: Hashable {
  case note(NoteCommand)
  case moveCursor(Int, extend: Bool)
  case selectAll, undo, redo, find, newDrawing, escape, submit, newline, paste, moveToNextDisplay
}

struct Chord: Hashable {
  enum Key: Hashable { case character(Character), up, down, space, enter, delete, escape }

  struct Modifiers: OptionSet, Hashable {
    let rawValue: Int
    static let command = Modifiers(rawValue: 1)
    static let shift = Modifiers(rawValue: 2)
    static let option = Modifiers(rawValue: 4)
    static let control = Modifiers(rawValue: 8)
  }

  var key: Key
  var modifiers: Modifiers

  init(_ key: Key, _ modifiers: Modifiers = []) {
    self.key = key
    self.modifiers = modifiers
  }

  init(_ character: Character, _ modifiers: Modifiers = []) {
    self.init(.character(character), modifiers)
  }

  private static let specialKeys: [UInt16: Key] = [
    126: .up, 125: .down, 49: .space, 36: .enter, 76: .enter, 51: .delete, 117: .delete, 53: .escape,
  ]

  init?(event: NSEvent) {
    if let special = Self.specialKeys[event.keyCode] {
      key = special
    } else if let character = event.charactersIgnoringModifiers?.lowercased().first {
      key = .character(character)
    } else {
      return nil
    }
    let flags = event.modifierFlags
    modifiers = []
    if flags.contains(.command) { modifiers.insert(.command) }
    if flags.contains(.shift) { modifiers.insert(.shift) }
    if flags.contains(.option) { modifiers.insert(.option) }
    if flags.contains(.control) { modifiers.insert(.control) }
  }

  var shortcut: KeyboardShortcut {
    let equivalent: KeyEquivalent =
      switch key {
      case .character(let c): KeyEquivalent(c)
      case .up: .upArrow
      case .down: .downArrow
      case .space: .space
      case .enter: .return
      case .delete: .delete
      case .escape: .escape
      }
    var eventModifiers: EventModifiers = []
    if modifiers.contains(.command) { eventModifiers.insert(.command) }
    if modifiers.contains(.shift) { eventModifiers.insert(.shift) }
    if modifiers.contains(.option) { eventModifiers.insert(.option) }
    if modifiers.contains(.control) { eventModifiers.insert(.control) }
    return KeyboardShortcut(equivalent, modifiers: eventModifiers)
  }
}

/// One table per focus mode. Text modes only claim the keys a text field must not see.
enum Keymap {
  static func action(for chord: Chord, in focus: Focus) -> PanelAction? {
    switch focus {
    case .list: list[chord]
    case .search: search[chord]
    case .composer, .editNote: multiline[chord]
    case .renameSection: singleLine[chord]
    }
  }

  private static let common: [Chord: PanelAction] = [
    Chord("f", .command): .find,
    Chord("d", .command): .newDrawing,
    Chord(.escape): .escape,
    Chord("m", [.control, .command]): .moveToNextDisplay,
  ]

  private static let list: [Chord: PanelAction] = common
    .merging(NoteCommand.allCases.compactMap { c in c.chord.map { ($0, .note(c)) } }) { a, _ in a }
    .merging([
      Chord(.up): .moveCursor(-1, extend: false),
      Chord(.down): .moveCursor(1, extend: false),
      Chord(.up, .shift): .moveCursor(-1, extend: true),
      Chord(.down, .shift): .moveCursor(1, extend: true),
      Chord("a", .command): .selectAll,
      Chord("z", .command): .undo,
      Chord("z", [.shift, .command]): .redo,
      Chord("v", .command): .paste,
    ]) { a, _ in a }

  private static let search = common.merging([
    Chord(.enter): .submit,
    Chord(.down): .moveCursor(1, extend: false),
  ]) { a, _ in a }

  private static let multiline = common.merging([
    Chord(.enter): .submit,
    Chord(.enter, .shift): .newline,
    Chord("v", .command): .paste,
  ]) { a, _ in a }

  private static let singleLine = common.merging([Chord(.enter): .submit]) { a, _ in a }
}
