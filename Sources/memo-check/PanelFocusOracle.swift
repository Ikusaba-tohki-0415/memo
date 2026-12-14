import Foundation
import MemoCore

extension PanelFocusOracle {
  enum PanelFocusLaw: OracleLaw {
    case listClick, otherClick, movedFocus, field

    var text: LawText {
      switch self {
      case .listClick:
        LawText(
          statement: "A click on the list gives the list the keyboard when the focus is where it was at the press, whatever was typed into its draft between press and release; the search text and drafts are the panel's to keep.",
          authority: "afterClick's doc comment; 'a click on the list from <focus> gives the list the keyboard', 'a click on the list ends a note edit whose draft gained a file while the button was down', 'a click on the list ends a rename whose draft changed while the button was down'.",
          limits: "Judges the focus value only; saving the edit is the panel's business.")
      case .otherClick:
        LawText(
          statement: "A click on a text field, or outside the list, leaves the focus as it is.",
          authority: "'a click on a text field from <focus> leaves focus to the field', 'a click outside the list, or on its scroll bar, from <focus> changes nothing'.",
          limits: "None.")
      case .movedFocus:
        LawText(
          statement: "A click on the list after which the focus is somewhere else than at the press keeps what it moved to.",
          authority: "afterClick's doc comment ('a click that moved the focus itself keeps what it did'); 'the double click that starts an edit keeps the edit', 'a card click that already took the keyboard from search stays on the list'.",
          limits: "Another note or section counts as somewhere else, as do the other fields.")
      case .field:
        LawText(
          statement: "The list holds no text field; search, composer, a note edit and a rename each hold their own, and only the last two are edits.",
          authority: "Focus's doc comment; 'a click on the list ends a note edit, so no edit field holds the keys'.",
          limits: "None.")
      }
    }
  }

  enum FocusPlace: Equatable {
    case list, search, composer
    case note(Int, draft: String)
    case rename(Int, draft: String)

    var spot: FocusPlace {
      switch self {
      case .note(let note, _): .note(note, draft: "")
      case .rename(let section, _): .rename(section, draft: "")
      case .list, .search, .composer: self
      }
    }
  }

  enum PanelFocusAction {
    case press
    case type(String)
    case move(FocusPlace)
    case release(PanelClick)
  }

  struct PanelFocusView: Equatable {
    let focus: FocusPlace
    let field: FocusField?
    let isEditing: Bool
  }

  struct PanelFocusSetup {
    var start: FocusPlace
    let notes = [NoteID(), NoteID()]
    let sections = [SectionID(), SectionID()]
  }
}

enum PanelFocusOracle: Oracle {
  typealias Setup = PanelFocusSetup
  typealias Action = PanelFocusAction
  typealias Value = PanelFocusView
  typealias Law = PanelFocusLaw

  static let id = "panel-focus"
  static let owns = ["Sources/MemoCore/PanelFocus.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300

  static func view(_ place: FocusPlace) -> PanelFocusView {
    switch place {
    case .list: PanelFocusView(focus: place, field: nil, isEditing: false)
    case .search: PanelFocusView(focus: place, field: .search, isEditing: false)
    case .composer: PanelFocusView(focus: place, field: .composer, isEditing: false)
    case .note: PanelFocusView(focus: place, field: .noteEditor, isEditing: true)
    case .rename: PanelFocusView(focus: place, field: .sectionTitle, isEditing: true)
    }
  }

  static func typed(_ text: String, into place: FocusPlace) -> FocusPlace {
    switch place {
    case .note(let note, let draft): .note(note, draft: draft + text)
    case .rename(let section, let draft): .rename(section, draft: draft + text)
    case .list, .search, .composer: place
    }
  }

  static func model(_ history: Run) -> [Expected<Self>] {
    var place = history.setup.start
    var pressed: FocusPlace?
    return history.actions.enumerated().map { index, action in
      var law = PanelFocusLaw.field
      switch action {
      case .press: pressed = place
      case .type(let text): place = typed(text, into: place)
      case .move(let next): place = next
      case .release(let click):
        let stayed = pressed.map { $0.spot == place.spot } ?? false
        switch click {
        case .list where stayed:
          place = .list
          law = .listClick
        case .list: law = .movedFocus
        case .textField, .elsewhere: law = .otherClick
        }
        pressed = nil
      }
      return Expected(checkpoint: .action(index), value: view(place), law: law)
    }
  }

  static func verdict(_ expected: Expected<Self>, _ observed: PanelFocusView) -> PanelFocusLaw? {
    guard expected.value != observed else { return nil }
    return expected.value.focus == observed.focus ? .field : expected.law
  }

  static func focus(_ place: FocusPlace, _ setup: PanelFocusSetup) -> Focus {
    switch place {
    case .list: .list
    case .search: .search
    case .composer: .composer
    case .note(let note, let draft): .editNote(setup.notes[note], draft: draft)
    case .rename(let section, let draft): .renameSection(setup.sections[section], draft: draft)
    }
  }

  static func place(_ focus: Focus, _ setup: PanelFocusSetup) -> FocusPlace {
    switch focus {
    case .list: .list
    case .search: .search
    case .composer: .composer
    case .editNote(let id, let draft): .note(setup.notes.firstIndex(of: id) ?? -1, draft: draft)
    case .renameSection(let id, let draft): .rename(setup.sections.firstIndex(of: id) ?? -1, draft: draft)
    }
  }

  static func drive(_ history: Run, _ observe: (Step, PanelFocusView) -> Void) {
    drive(history, afterClick: { $0.afterClick(on: $1, pressedWhile: $2) }, observe)
  }

  static func drive(_ history: Run, afterClick: (Focus, PanelClick, Focus) -> Focus, _ observe: (Step, PanelFocusView) -> Void) {
    let setup = history.setup
    var focus = focus(setup.start, setup)
    var pressed: Focus?
    for (index, action) in history.actions.enumerated() {
      switch action {
      case .press: pressed = focus
      case .type(let text): focus = Self.focus(typed(text, into: place(focus, setup)), setup)
      case .move(let next): focus = Self.focus(next, setup)
      case .release(let click):
        focus = afterClick(focus, click, pressed ?? focus)
        pressed = nil
      }
      observe(.action(index), PanelFocusView(focus: place(focus, setup), field: focus.field, isEditing: focus.isEditing))
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    var down = false
    for action in history.actions {
      switch action {
      case .press:
        if down { return false }
        down = true
      case .release:
        if !down { return false }
        down = false
      case .type, .move: continue
      }
    }
    return true
  }

  static func randomPlace(_ random: inout Lcg) -> FocusPlace {
    let draft = ["", "half", "Wo"][random.next(3)]
    return [.list, .search, .composer, .note(random.next(2), draft: draft), .rename(random.next(2), draft: draft)][random.next(5)]
  }

  static func generate(_ random: inout Lcg) -> Run {
    var actions: [PanelFocusAction] = []
    for _ in 0..<(1 + random.next(5)) {
      actions.append(.press)
      for _ in 0..<random.next(3) {
        actions.append(random.next(3) == 0 ? .move(randomPlace(&random)) : .type([" ![](attachments/a.png)", "r", "k"][random.next(3)]))
      }
      actions.append(.release([PanelClick.list, .list, .textField, .elsewhere][random.next(4)]))
      if random.next(3) == 0 { actions.append(.move(randomPlace(&random))) }
    }
    return History(setup: PanelFocusSetup(start: randomPlace(&random)), actions: actions)
  }

  static var fixed: [FixedHistory<PanelFocusSetup, PanelFocusAction>] {
    let all: [FocusPlace] = [.list, .search, .composer, .note(0, draft: "half"), .rename(1, draft: "Wo")]
    func named(_ name: String, _ start: FocusPlace, _ actions: [PanelFocusAction]) -> FixedHistory<PanelFocusSetup, PanelFocusAction> {
      FixedHistory(name: name, history: History(setup: PanelFocusSetup(start: start), actions: actions))
    }
    return all.flatMap { place in
      [
        named("a click on the list from \(place) gives the list the keyboard", place, [.press, .release(.list)]),
        named("a click on a text field from \(place) leaves focus to the field", place, [.press, .release(.textField)]),
        named("a click outside the list, or on its scroll bar, from \(place) changes nothing", place, [.press, .release(.elsewhere)]),
      ]
    } + [
      named("a click on the list ends a note edit, so no edit field holds the keys", .note(0, draft: "half"), [.press, .release(.list)]),
      named("the double click that starts an edit keeps the edit", .list, [.press, .move(.note(0, draft: "w1")), .release(.list)]),
      named("a card click that already took the keyboard from search stays on the list", .search, [.press, .move(.list), .release(.list)]),
      named("a click on the list ends a note edit whose draft gained a file while the button was down", .note(0, draft: "half"), [.press, .type(" ![](attachments/a.png)"), .release(.list)]),
      named("a click on the list ends a rename whose draft changed while the button was down", .rename(1, draft: "Wo"), [.press, .type("rk"), .release(.list)]),
    ]
  }

  static var states: [DeclaredState<PanelFocusSetup, PanelFocusAction>] {
    typealias Test = (_ pressed: FocusPlace, _ released: FocusPlace, _ click: PanelClick) -> Bool
    func click(_ name: String, _ test: @escaping Test) -> DeclaredState<PanelFocusSetup, PanelFocusAction> {
      DeclaredState(name: name) { history in
        var place = history.setup.start
        var pressed = place
        for action in history.actions {
          switch action {
          case .press: pressed = place
          case .type(let text): place = typed(text, into: place)
          case .move(let next): place = next
          case .release(let click):
            if test(pressed, place, click) { return true }
            if click == .list && pressed.spot == place.spot { place = .list }
          }
        }
        return false
      }
    }
    let editing = { (place: FocusPlace) in view(place).isEditing }
    return [
      click("a list click ends an edit whose draft changed meanwhile") { pressed, released, click in click == .list && editing(released) && pressed.spot == released.spot && pressed != released },
      click("a list click from search") { pressed, released, click in click == .list && pressed == .search && released == .search },
      click("a list click from the composer") { pressed, released, click in click == .list && pressed == .composer && released == .composer },
      click("a list click after the press moved into an edit") { pressed, released, click in click == .list && editing(released) && pressed.spot != released.spot },
      click("a list click after the press moved to another note") { pressed, released, click in
        if case .note(let a, _) = pressed, case .note(let b, _) = released { click == .list && a != b } else { false }
      },
      click("a list click after the press moved to another section's rename") { pressed, released, click in
        if case .rename(let a, _) = pressed, case .rename(let b, _) = released { click == .list && a != b } else { false }
      },
      click("a text field click during an edit") { _, released, click in click == .textField && editing(released) },
      click("a click elsewhere during a rename") { _, released, click in
        if case .rename = released { click == .elsewhere } else { false }
      },
    ]
  }

  static var calibrations: [Calibration<PanelFocusOracle>] {
    [
      Calibration(law: .listClick, wrong: "a list click that keeps an edit whose draft changed", answer: .driver { history, _, observe in
        drive(history, afterClick: { focus, click, pressed in click == .list && focus == pressed ? .list : focus }, observe)
      }),
      Calibration(law: .otherClick, wrong: "a text field click that takes the keyboard to the list", answer: .driver { history, _, observe in
        drive(history, afterClick: { focus, click, pressed in focus.afterClick(on: click == .textField ? .list : click, pressedWhile: pressed) }, observe)
      }),
      Calibration(law: .movedFocus, wrong: "every list click takes the keyboard to the list", answer: .driver { history, _, observe in
        drive(history, afterClick: { focus, click, _ in click == .list ? .list : focus }, observe)
      }),
      Calibration(law: .field, wrong: "a rename reported as the note editor", answer: .trace { _, observed in
        observed.map { point in
          guard case .rename = point.value.focus else { return point }
          return Observed(checkpoint: point.checkpoint, value: PanelFocusView(focus: point.value.focus, field: .noteEditor, isEditing: true))
        }
      }),
    ]
  }

  static func describe(_ setup: PanelFocusSetup) -> String { "focus starts at \(setup.start)" }
}
