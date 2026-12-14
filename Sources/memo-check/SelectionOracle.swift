import Foundation
import MemoCore

extension SelectionOracle {
  enum SelectionLaw: OracleLaw {
    case click, extend, arrows, selectAll, prune

    var text: LawText {
      switch self {
      case .click:
        LawText(
          statement: "A click selects only that note and a Command-click adds it or takes it out, keeping the rest; both put the cursor and the anchor on it. Clearing leaves nothing selected and no cursor.",
          authority: "Selection's doc comment ('like Finder'); 'Shift+Up after a Command-click extends from the clicked note and keeps the rest'.",
          limits: "Clicks land only on notes the panel shows, as a pointer can reach no other.")
      case .extend:
        LawText(
          statement: "A Shift extension selects the shown notes from the anchor through its target on top of what was selected when the anchor was set, and moves the cursor to the target: moving back toward the anchor shrinks it and crossing the anchor flips it. With no shown anchor the cursor becomes the anchor, or the target itself when there is no cursor.",
          authority: "Selection's doc comment; 'Shift+Down grows the selection from the anchor', 'Shift+Up toward the anchor shrinks the selection', 'crossing the anchor flips the range to the other side', 'shrinking back keeps notes selected before the anchor was set', 'Shift-click selects from the anchor to the clicked note', 'Shift-click with nothing selected selects only that note', 'with its anchor hidden, Shift+Down extends from the cursor'.",
          limits: "Ranges run over the shown notes only, in display order.")
      case .arrows:
        LawText(
          statement: "An arrow moves the cursor to the next or previous shown note and stops at the ends; with no cursor, Down starts at the first shown note and Up at the last. A plain arrow selects that note alone; with no shown note an arrow does nothing.",
          authority: "moveCursor's doc comment; 'a plain arrow selects one note', 'the cursor stops at the last note', 'Down with no cursor starts at the first note', 'Up with no cursor starts at the last note'.",
          limits: "Only steps of one note, as the arrow keys make.")
      case .selectAll:
        LawText(
          statement: "Select All selects every shown note and no hidden one, and a Shift extension after it keeps them.",
          authority: "'Select All takes only the notes the panel shows'.",
          limits: "None beyond click's.")
      case .prune:
        LawText(
          statement: "When a search, the done filter, or marking a note done hides notes, they leave the selection and the range base, and a cursor or anchor on one is dropped.",
          authority: "prune's doc comment ('so no command reaches a note the user can't see'); 'hiding done notes drops them from the selection', 'a hidden note leaves the selection', 'a cursor on a hidden note is cleared', 'a search drops selected notes it doesn't match', 'a cursor on a matching note stays', 'marking the selected note done with done notes hidden empties the selection', 'pruning a hidden anchor keeps the rest of the range'.",
          limits: "The panel prunes after every change of what it shows; histories do the same.")
      }
    }
  }

  struct SelectionSetup {
    var board: BoardSketch
    var query: String
    var showDone: Bool
  }

  enum SelectionAction {
    case click(Int), commandClick(Int), shiftClick(Int)
    case arrow(Int, shift: Bool)
    case selectAll, clear
    case view(query: String, showDone: Bool)
    case markDone(Int)
  }

  enum SelectionView: Equatable {
    case selection(ids: [String], contained: [String], empty: Bool)
    case cursor(String?)
  }

  private struct SelectionModel {
    var selected: Set<Int> = []
    var cursor: Int?
    var anchor: Int?
    var base: Set<Int> = []

    mutating func extend(to target: Int, over shown: [Int]) {
      guard let to = shown.firstIndex(of: target) else { return }
      let from: Int
      if let anchor, let at = shown.firstIndex(of: anchor) {
        from = at
      } else {
        from = cursor.flatMap(shown.firstIndex(of:)) ?? to
        anchor = shown[from]
        base = selected
      }
      selected = base.union(shown[min(from, to)...max(from, to)])
      cursor = target
    }

    func after(_ action: SelectionAction, shown: [Int], then: [Int]) -> SelectionModel {
      var state = self
      switch action {
      case .click(let place): state = SelectionModel(selected: [place], cursor: place, anchor: place)
      case .commandClick(let place):
        if state.selected.remove(place) == nil { state.selected.insert(place) }
        (state.cursor, state.anchor, state.base) = (place, place, state.selected)
      case .shiftClick(let place): state.extend(to: place, over: shown)
      case .arrow(let offset, let shift):
        guard !shown.isEmpty else { break }
        let at = cursor.flatMap(shown.firstIndex(of:)).map { min(max($0 + offset, 0), shown.count - 1) } ?? (offset > 0 ? 0 : shown.count - 1)
        if shift { state.extend(to: shown[at], over: shown) } else { state = SelectionModel(selected: [shown[at]], cursor: shown[at], anchor: shown[at]) }
      case .selectAll:
        state.selected = Set(shown)
        state.base = state.selected
      case .clear: state = SelectionModel()
      case .view, .markDone:
        let now = Set(then)
        state.selected.formIntersection(now)
        state.base.formIntersection(now)
        if let cursor, !now.contains(cursor) { state.cursor = nil }
        if let anchor, !now.contains(anchor) { state.anchor = nil }
      }
      return state
    }
  }

  enum SelectionCheckpoint: Hashable, CustomStringConvertible {
    case cursor(Int)
    case selection(Int)

    var description: String {
      switch self {
      case .cursor(let index): "action \(index) cursor"
      case .selection(let index): "action \(index) selection"
      }
    }
  }

  private static let panelWords = ["alpha", "Beta", "gamma", "Delta", "echo", "fox"]
}

enum SelectionOracle: Oracle {
  typealias Setup = SelectionSetup
  typealias Action = SelectionAction
  typealias Checkpoint = SelectionCheckpoint
  typealias Value = SelectionView
  typealias Law = SelectionLaw

  static let id = "selection"
  static let owns = ["Sources/MemoCore/Selection.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300

  static func views(_ history: Run) -> [[Int]] {
    var board = history.setup.board
    var (query, showDone) = (history.setup.query, history.setup.showDone)
    var shown = PanelSketch(board, query: query, showDone: showDone).notes
    var before: [[Int]] = []
    for action in history.actions {
      before.append(shown)
      switch action {
      case .view(let newQuery, let newShowDone): (query, showDone) = (newQuery, newShowDone)
      case .markDone(let place):
        let (section, index) = position(place, in: board)
        board.sections[section].notes[index].done.toggle()
      default: continue
      }
      shown = PanelSketch(board, query: query, showDone: showDone).notes
    }
    return before + [shown]
  }

  static func position(_ place: Int, in board: BoardSketch) -> (section: Int, index: Int) {
    var left = place
    for (section, notes) in board.sections.map(\.notes).enumerated() {
      if left < notes.count { return (section, left) }
      left -= notes.count
    }
    preconditionFailure("no note at \(place)")
  }

  static func laws(_ action: SelectionAction) -> (selection: SelectionLaw, cursor: SelectionLaw) {
    switch action {
    case .click, .commandClick, .clear: (.click, .click)
    case .shiftClick: (.extend, .extend)
    case .arrow(_, let shift): (shift ? .extend : .arrows, .arrows)
    case .selectAll: (.selectAll, .selectAll)
    case .view, .markDone: (.prune, .prune)
    }
  }

  static func model(_ history: Run) -> [Expected<Self>] {
    let texts = history.setup.board.notes.map(\.text)
    let views = views(history)
    var state = SelectionModel()
    var expected: [Expected<Self>] = []
    for (index, action) in history.actions.enumerated() {
      state = state.after(action, shown: views[index], then: views[index + 1])
      let laws = laws(action)
      let selected = state.selected.sorted().map { texts[$0] }
      expected.append(Expected(checkpoint: .cursor(index), value: .cursor(state.cursor.map { texts[$0] }), law: laws.cursor))
      expected.append(Expected(
        checkpoint: .selection(index), value: .selection(ids: selected, contained: selected, empty: selected.isEmpty), law: laws.selection))
    }
    return expected
  }

  struct Driver {
    var select: (inout Selection, NoteID) -> Void = { $0.select($1) }
    var toggle: (inout Selection, NoteID) -> Void = { $0.toggle($1) }
    var extend: (inout Selection, NoteID, VisibleBoard) -> Void = { $0.extend(to: $1, in: $2) }
    var move: (inout Selection, Int, Bool, VisibleBoard) -> Void = { $0.moveCursor(by: $1, extending: $2, in: $3) }
    var selectAll: (inout Selection, VisibleBoard, Board) -> Void = { selection, visible, _ in selection.selectAll(in: visible) }
    var prune: (inout Selection, VisibleBoard) -> Void = { $0.prune(to: $1) }
  }

  static func drive(_ history: Run, _ observe: (SelectionCheckpoint, SelectionView) -> Void) { drive(history, Driver(), observe) }

  static func drive(_ history: Run, _ driver: Driver, _ observe: (SelectionCheckpoint, SelectionView) -> Void) {
    var board = history.setup.board.board()
    let ids = board.allNotes.map(\.id)
    var (query, showDone) = (history.setup.query, history.setup.showDone)
    var visible = VisibleBoard(board: board, query: query, showDone: showDone)
    var selection = Selection()
    for (index, action) in history.actions.enumerated() {
      switch action {
      case .click(let place): driver.select(&selection, ids[place])
      case .commandClick(let place): driver.toggle(&selection, ids[place])
      case .shiftClick(let place): driver.extend(&selection, ids[place], visible)
      case .arrow(let offset, let shift): driver.move(&selection, offset, shift, visible)
      case .selectAll: driver.selectAll(&selection, visible, board)
      case .clear: selection.clear()
      case .view(let newQuery, let newShowDone):
        (query, showDone) = (newQuery, newShowDone)
        visible = VisibleBoard(board: board, query: query, showDone: showDone)
        driver.prune(&selection, visible)
      case .markDone(let place):
        board.toggleDone([ids[place]])
        visible = VisibleBoard(board: board, query: query, showDone: showDone)
        driver.prune(&selection, visible)
      }
      observe(.cursor(index), .cursor(selection.cursor.flatMap { board.note($0)?.text }))
      let inOrder = board.allNotes
      observe(.selection(index), .selection(
        ids: inOrder.filter { selection.ids.contains($0.id) }.map(\.text),
        contained: inOrder.filter { selection.contains($0.id) }.map(\.text),
        empty: selection.isEmpty))
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    let texts = history.setup.board.notes.map(\.text)
    guard Set(texts).count == texts.count, history.setup.board.sections.first?.title == nil else { return false }
    let views = views(history)
    return history.actions.enumerated().allSatisfy { index, action in
      switch action {
      case .click(let place), .commandClick(let place), .shiftClick(let place): views[index].contains(place)
      case .markDone(let place): place < texts.count
      case .arrow(let offset, _): abs(offset) == 1
      case .selectAll, .clear, .view: true
      }
    }
  }

  static func generate(_ random: inout Lcg) -> Run {
    let board = BoardSketch.random(&random, words: panelWords, maxNotes: 5)
    let count = board.notes.count
    let view = { (random: inout Lcg) in (VisibleBoardOracle.query(&random, board), random.next(3) > 0) }
    let (query, showDone) = random.next(3) == 0 ? view(&random) : ("", true)
    var history = History(setup: SelectionSetup(board: board, query: query, showDone: showDone), actions: [SelectionAction]())
    for _ in 0..<(2 + random.next(12)) {
      let shown = views(history).last ?? []
      let target = shown.randomElement(using: &random)
      switch random.next(20) {
      case 0..<3 where target != nil: history.actions.append(.click(target!))
      case 3..<5 where target != nil: history.actions.append(.commandClick(target!))
      case 5..<7 where target != nil: history.actions.append(.shiftClick(target!))
      case 0..<13: history.actions.append(.arrow(random.next(2) == 0 ? 1 : -1, shift: random.next(3) > 0))
      case 13: history.actions.append(.selectAll)
      case 14: history.actions.append(.clear)
      case 15..<18:
        let (query, showDone) = view(&random)
        history.actions.append(.view(query: random.next(2) == 0 ? "" : query, showDone: showDone))
      default:
        if count > 0 { history.actions.append(.markDone(random.next(count))) }
      }
    }
    return history
  }

  static var fixed: [FixedHistory<SelectionSetup, SelectionAction>] {
    let (w1, w2, w3, h1, h2) = (0, 1, 2, 3, 4)
    let board = VisibleBoardOracle.sample
    func named(_ name: String, _ actions: [SelectionAction], query: String = "", showDone: Bool = true) -> FixedHistory<SelectionSetup, SelectionAction> {
      FixedHistory(name: name, history: History(setup: SelectionSetup(board: board, query: query, showDone: showDone), actions: actions))
    }
    let down = SelectionAction.arrow(1, shift: true)
    let up = SelectionAction.arrow(-1, shift: true)
    let hideDone = SelectionAction.view(query: "", showDone: false)
    return [
      named("hiding done notes drops them from the selection", [.selectAll, hideDone]),
      named("a hidden note leaves the selection, and a cursor on a hidden note is cleared", [.click(w1), .commandClick(w2), hideDone]),
      named("a search drops selected notes it doesn't match, and a cursor on a matching note stays", [.click(w1), .commandClick(w2), hideDone, .commandClick(h2), .view(query: "h", showDone: true)]),
      named("Select All takes only the notes the panel shows", [.selectAll], showDone: false),
      named("marking the selected note done with done notes hidden empties the selection", [.click(w1), .markDone(w1)], showDone: false),
      named("Shift+Down grows the selection from the anchor, and Shift+Up toward the anchor shrinks it back to the anchor", [.click(w1), down, down, down, up, up, up]),
      named("Shift+Up grows the selection upward, and crossing the anchor flips the range to the other side", [.click(w3), up, up, down, down, down]),
      named("Shift+Up after a Command-click extends from the clicked note and keeps the rest; shrinking back keeps notes selected before", [.click(w1), .commandClick(h2), up, down]),
      named("Shift-click selects from the anchor to the clicked note, and a second Shift-click closer to the anchor shrinks the range", [.click(w1), .shiftClick(h1), .shiftClick(w2)]),
      named("a plain arrow selects one note, and the cursor stops at the last note", [.click(w1), .shiftClick(w2)] + [SelectionAction](repeating: .arrow(1, shift: false), count: 10)),
      named("Down with no cursor starts at the first note", [.arrow(1, shift: false)]),
      named("Up with no cursor starts at the last note", [.arrow(-1, shift: false)]),
      named("Shift-click with nothing selected selects only that note", [.shiftClick(w3)]),
      named("pruning a hidden anchor keeps the rest of the range; with its anchor hidden, Shift+Down extends from the cursor and shrinks back to it", [.click(w2), down, hideDone, down, up]),
    ]
  }

  static var states: [DeclaredState<SelectionSetup, SelectionAction>] {
    typealias Test = (_ state: SelectionModel, _ action: SelectionAction, _ shown: [Int], _ after: [Int]) -> Bool
    func some(_ name: String, _ test: @escaping Test) -> DeclaredState<SelectionSetup, SelectionAction> {
      DeclaredState(name: name) { history in
        let views = views(history)
        return zip(before(history), history.actions).enumerated().contains { index, pair in test(pair.0, pair.1, views[index], views[index + 1]) }
      }
    }
    let flips = DeclaredState<SelectionSetup, SelectionAction>(name: "a Shift extension flips across its anchor") { history in
      let states = before(history)
      return history.actions.indices.dropFirst().contains { index in
        guard case .arrow(let offset, true) = history.actions[index], case .arrow(let previous, true) = history.actions[index - 1],
          offset == previous, let anchor = states[index].anchor else { return false }
        return states[index - 1].cursor.map { $0 != anchor } == true && states[index].cursor == anchor
      }
    }
    return [
      flips,
      some("a Command-click takes a note out") { state, action, _, _ in if case .commandClick(let place) = action { state.selected.contains(place) } else { false } },
      some("a Shift extension keeps notes selected before its anchor was set") { state, action, shown, _ in
        guard case .arrow(_, true) = action, let anchor = state.anchor, shown.contains(anchor) else { return false }
        return state.base.contains { $0 != anchor }
      },
      some("a Shift extension shrinks toward its anchor") { state, action, shown, _ in
        guard case .arrow(let offset, true) = action, let anchor = state.anchor, let cursor = state.cursor,
          let a = shown.firstIndex(of: anchor), let c = shown.firstIndex(of: cursor) else { return false }
        return (c - a) * offset < 0
      },
      some("a Shift extension starts with no anchor but a cursor") { state, action, shown, _ in
        guard state.anchor.map(shown.contains) != true, let cursor = state.cursor, shown.contains(cursor) else { return false }
        if case .arrow(_, true) = action { return true }
        if case .shiftClick = action { return true }
        return false
      },
      some("a Shift-click lands with nothing to extend from") { state, action, _, _ in
        if case .shiftClick = action { state.anchor == nil && state.cursor == nil } else { false }
      },
      some("Shift-click shrinks a range") { state, action, shown, _ in
        guard case .shiftClick(let target) = action, let anchor = state.anchor, let cursor = state.cursor,
          let a = shown.firstIndex(of: anchor), let c = shown.firstIndex(of: cursor), let t = shown.firstIndex(of: target) else { return false }
        return abs(t - a) < abs(c - a) && (t - a) * (c - a) > 0
      },
      some("an arrow stops at the last shown note") { state, action, shown, _ in
        if case .arrow(1, _) = action { state.cursor != nil && state.cursor == shown.last } else { false }
      },
      some("an arrow stops at the first shown note") { state, action, shown, _ in
        if case .arrow(-1, _) = action { state.cursor != nil && state.cursor == shown.first } else { false }
      },
      some("Up with no cursor") { state, action, shown, _ in if case .arrow(-1, false) = action { state.cursor == nil && !shown.isEmpty } else { false } },
      some("Down with no cursor") { state, action, shown, _ in if case .arrow(1, false) = action { state.cursor == nil && !shown.isEmpty } else { false } },
      some("an arrow with no note shown") { _, action, shown, _ in if case .arrow = action { shown.isEmpty } else { false } },
      some("Select All with hidden notes") { _, action, shown, _ in if case .selectAll = action { !shown.isEmpty } else { false } },
      some("a Shift extension after Select All") { state, action, shown, _ in
        if case .arrow(_, true) = action { !shown.isEmpty && state.base == Set(shown) && state.selected == Set(shown) } else { false }
      },
      some("a view change drops a selected note") { state, action, _, after in
        if case .view = action { state.selected.contains { !after.contains($0) } } else { false }
      },
      some("a view change hides the cursor") { state, action, _, after in
        if case .view = action { state.cursor.map { !after.contains($0) } == true } else { false }
      },
      some("a view change hides the anchor but not the cursor") { state, action, _, after in
        guard case .view = action, let anchor = state.anchor, let cursor = state.cursor else { return false }
        return !after.contains(anchor) && after.contains(cursor)
      },
      some("marking a selected note done hides it") { state, action, _, after in
        if case .markDone(let place) = action { state.selected.contains(place) && !after.contains(place) } else { false }
      },
    ]
  }

  private static func before(_ history: Run) -> [SelectionModel] {
    let views = views(history)
    var state = SelectionModel()
    return history.actions.enumerated().map { index, action in
      defer { state = state.after(action, shown: views[index], then: views[index + 1]) }
      return state
    }
  }

  static var calibrations: [Calibration<SelectionOracle>] {
    func with(_ change: (inout Driver) -> Void) -> Calibration<SelectionOracle>.Wrong {
      var driver = Driver()
      change(&driver)
      return .driver { [driver] history, _, observe in drive(history, driver, observe) }
    }
    return [
      Calibration(law: .click, wrong: "a Command-click that selects only the clicked note", answer: with { $0.toggle = { $0.select($1) } }),
      Calibration(law: .extend, wrong: "Shift ignored, so every extension selects one note", answer: with { driver in
        driver.extend = { selection, id, _ in selection.select(id) }
        driver.move = { $0.moveCursor(by: $1, extending: false, in: $3) }
      }),
      Calibration(law: .arrows, wrong: "Up with no cursor starts at the first note", answer: with { driver in
        driver.move = { selection, offset, extending, visible in
          selection.moveCursor(by: selection.cursor == nil ? 1 : offset, extending: extending, in: visible)
        }
      }),
      Calibration(law: .selectAll, wrong: "Select All of hidden notes too", answer: with { driver in
        driver.selectAll = { selection, _, board in selection.selectAll(in: VisibleBoard(board: board, query: "", showDone: true)) }
      }),
      Calibration(law: .prune, wrong: "a panel that never prunes", answer: with { $0.prune = { _, _ in } }),
    ]
  }

  static func describe(_ setup: SelectionSetup) -> String {
    VisibleBoardOracle.describe(setup.board) + ", search '\(setup.query)', done notes \(setup.showDone ? "shown" : "hidden")"
  }
}
