import Foundation
import MemoCore

/// The panel as the requirement draws it: each shown section by its place in the board, with the places of the notes it
/// shows, counted across the whole board in board order.
struct PanelSketch {
  let sections: [(section: Int, notes: [Int])]
  let hiddenDone: Int
  var notes: [Int] { sections.flatMap(\.notes) }

  init(_ sketch: BoardSketch, query: String, showDone: Bool) {
    let searching = !query.isEmpty
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    let found = { (note: NoteSketch) in needle.isEmpty || note.text.lowercased().contains(needle) }
    var place = 0
    var shown: [(Int, [Int])] = []
    var hidden = 0
    for (index, section) in sketch.sections.enumerated() {
      var notes: [Int] = []
      for note in section.notes {
        if found(note) {
          if showDone || !note.done { notes.append(place) } else { hidden += 1 }
        }
        place += 1
      }
      let shows = searching ? !notes.isEmpty : section.title != nil || !section.notes.isEmpty
      if shows { shown.append((index, notes)) }
    }
    sections = shown
    hiddenDone = hidden
  }
}

enum VisibleBoardLaw: OracleLaw {
  case notes, sections, hiddenCount, lookup, ordered, neighbor

  var text: LawText {
    switch self {
    case .notes:
      LawText(
        statement: "A note shows when done notes show or it is open, and when the search, trimmed, is blank or found in its text in any case; shown notes run in board order.",
        authority: "'visible notes run in display order', 'hiding done notes keeps their sections', 'a search hides sections without matches', 'a blank search keeps every note but drops empty sections'.",
        limits: "Texts and searches are ASCII, so diacritic and width folding are left to Board.filtered's own checks.")
    case .sections:
      LawText(
        statement: "With no search every titled section shows, empty or not, and the untitled one shows only while it holds notes; with any search, a blank one too, a section shows only when one of its notes shows.",
        authority: "VisibleBoard.init's doc comment ('a search hides sections it leaves empty; without one, titled sections stay as drop targets'); 'the panel shows titled sections, empty ones too, and hides an empty untitled one', 'the untitled section shows first once it has notes', 'a search that only matches hidden done notes shows nothing'.",
        limits: "An untitled section whose only notes are hidden done notes counts as holding notes, as hiding done notes keeps every other section.")
    case .hiddenCount:
      LawText(
        statement: "With done notes hidden, the count of hidden notes is the done notes the search finds; with them shown it is zero.",
        authority: "hiddenDoneCount's doc comment; 'hiding done notes counts what it hides', 'showing done notes hides none', 'the hidden count covers only done notes the search matches'.",
        limits: "None beyond notes'.")
    case .lookup:
      LawText(
        statement: "A shown note is found by id, with its place among the shown notes and its section; a hidden one is not found at all.",
        authority: "'a note's index counts only visible notes', 'a visible note is found by id', 'a hidden note is not found by id', 'a visible note knows its section', 'a hidden done note is not visible'.",
        limits: "Ids come from the board the panel was built from.")
    case .ordered:
      LawText(
        statement: "Ordering a set of ids gives its shown notes in display order and drops the rest.",
        authority: "ordered's doc comment; 'ordered keeps visible ids in display order and drops hidden ones'.",
        limits: "None.")
    case .neighbor:
      LawText(
        statement: "Once a set of notes is gone the cursor goes to the first shown note after the last shown one of them that is not in the set, else to the nearest such note before it, else nowhere; a set with no shown note leaves no cursor.",
        authority: "neighbor's doc comment; 'after removing notes the cursor moves to the next visible one', 'removing the last notes moves the cursor to the one before', 'removing every note leaves no cursor', 'the next note skips hidden ones'.",
        limits: "None.")
    }
  }
}

enum VisibleBoardAction {
  case show(query: String, showDone: Bool)
  case lookup(Int)
  case ordered(Set<Int>)
  case neighbor(Set<Int>)
}

enum VisibleBoardView: Equatable {
  case shown([SectionSketch], notes: [String], hiddenDone: Int)
  case lookup(contains: Bool, index: Int?, text: String?, section: Int?)
  case ordered([String])
  case neighbor(String?)
}

private let panelWords = ["alpha", "Beta", "gamma", "Delta", "echo", "fox", "golf", "Hotel"]

enum VisibleBoardOracle: Oracle {
  typealias Setup = BoardSketch
  typealias Action = VisibleBoardAction
  typealias Value = VisibleBoardView
  typealias Law = VisibleBoardLaw

  static let id = "visible-board"
  static let owns = ["Sources/MemoCore/VisibleBoard.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300

  static func model(_ history: Run) -> [Expected<VisibleBoardView, VisibleBoardLaw>] {
    let sketch = history.setup
    let notes = sketch.notes
    var panel = PanelSketch(sketch, query: "", showDone: true)
    var expected: [Expected<VisibleBoardView, VisibleBoardLaw>] = []
    for (index, action) in history.actions.enumerated() {
      let checkpoint = "action \(index)"
      let shown = panel.notes
      switch action {
      case .show(let query, let showDone):
        panel = PanelSketch(sketch, query: query, showDone: showDone)
        let sections = panel.sections.map { SectionSketch(title: sketch.sections[$0.section].title, notes: $0.notes.map { notes[$0] }) }
        expected.append(Expected(checkpoint: checkpoint, value: .shown(sections, notes: panel.notes.map { notes[$0].text }, hiddenDone: panel.hiddenDone), law: .notes))
      case .lookup(let place):
        let index = shown.firstIndex(of: place)
        let section = panel.sections.first { $0.notes.contains(place) }?.section
        expected.append(Expected(
          checkpoint: checkpoint, value: .lookup(contains: index != nil, index: index, text: index.map { _ in notes[place].text }, section: section),
          law: .lookup))
      case .ordered(let places):
        expected.append(Expected(checkpoint: checkpoint, value: .ordered(shown.filter(places.contains).map { notes[$0].text }), law: .ordered))
      case .neighbor(let places):
        var next: Int?
        if let last = shown.lastIndex(where: places.contains) {
          next = shown[(last + 1)...].first { !places.contains($0) } ?? shown[..<last].last { !places.contains($0) }
        }
        expected.append(Expected(checkpoint: checkpoint, value: .neighbor(next.map { notes[$0].text }), law: .neighbor))
      }
    }
    return expected
  }

  static func broken(_ expected: Expected<VisibleBoardView, VisibleBoardLaw>, observed: VisibleBoardView) -> VisibleBoardLaw {
    guard case .shown(let want, let wantNotes, let wantHidden) = expected.value, case .shown(let got, let gotNotes, let gotHidden) = observed
    else { return expected.law }
    if want.map(\.title) != got.map(\.title) { return .sections }
    if want != got || wantNotes != gotNotes { return .notes }
    return wantHidden == gotHidden ? expected.law : .hiddenCount
  }

  static func drive(_ history: Run, _ observe: (String, VisibleBoardView) -> Void) {
    drive(history, hiddenDone: { visible, _, _ in visible.hiddenDoneCount }, neighbor: { $0.neighbor(after: $1) }, observe)
  }

  static func drive(
    _ history: Run, hiddenDone: (VisibleBoard, Board, Bool) -> Int, neighbor: (VisibleBoard, Set<NoteID>) -> NoteID?,
    _ observe: (String, VisibleBoardView) -> Void
  ) {
    let board = history.setup.board()
    let ids = board.allNotes.map(\.id)
    let text = { (id: NoteID) in board.note(id)?.text ?? "?" }
    var visible = VisibleBoard(board: board, query: "", showDone: true)
    for (index, action) in history.actions.enumerated() {
      let checkpoint = "action \(index)"
      switch action {
      case .show(let query, let showDone):
        visible = VisibleBoard(board: board, query: query, showDone: showDone)
        let sections = visible.sections.map { section in
          SectionSketch(title: section.title, notes: section.notes.map { NoteSketch(text: $0.text, done: $0.isDone) })
        }
        observe(checkpoint, .shown(sections, notes: visible.notes.map(\.text), hiddenDone: hiddenDone(visible, board, showDone)))
      case .lookup(let place):
        let id = ids[place]
        observe(checkpoint, .lookup(
          contains: visible.contains(id), index: visible.index(of: id), text: visible.note(id)?.text,
          section: visible.section(of: id).flatMap { section in board.sections.firstIndex { $0.id == section } }))
      case .ordered(let places):
        observe(checkpoint, .ordered(visible.ordered(Set(places.map { ids[$0] })).map(text)))
      case .neighbor(let places):
        observe(checkpoint, .neighbor(neighbor(visible, Set(places.map { ids[$0] })).map(text)))
      }
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    let count = history.setup.notes.count
    let texts = history.setup.notes.map(\.text)
    let titles = history.setup.sections.compactMap(\.title)
    guard Set(texts).count == texts.count, Set(titles).count == titles.count, history.setup.sections.first?.title == nil else { return false }
    return history.actions.allSatisfy { action in
      switch action {
      case .show: true
      case .lookup(let place): place < count
      case .ordered(let places), .neighbor(let places): places.allSatisfy { $0 < count }
      }
    }
  }

  static func query(_ random: inout Lcg, _ sketch: BoardSketch) -> String {
    let texts = sketch.notes.map(\.text)
    switch random.next(8) {
    case 0, 1: return ""
    case 2: return ["  ", " ", "\t"][random.next(3)]
    case 3: return ["zz", "q", "omega"][random.next(3)]
    default:
      guard let text = texts.randomElement(using: &random) else { return "a" }
      let word = Array(text.split(separator: " ")[0])
      let start = random.next(word.count)
      var piece = String(word[start..<min(word.count, start + 1 + random.next(3))])
      if random.next(2) == 0 { piece = random.next(2) == 0 ? piece.uppercased() : piece.capitalized }
      return random.next(4) == 0 ? " \(piece) " : piece
    }
  }

  static func generate(_ random: inout Lcg) -> Run {
    let sketch = BoardSketch.random(&random, words: panelWords, titles: ["Work", "Home", "Ideas", "Empty"])
    let count = sketch.notes.count
    let some = { (random: inout Lcg) in Set((0..<count).filter { _ in random.next(3) == 0 }) }
    var actions: [VisibleBoardAction] = []
    for _ in 0..<(1 + random.next(3)) {
      actions.append(.show(query: query(&random, sketch), showDone: random.next(2) == 0))
      guard count > 0 else { continue }
      for _ in 0..<random.next(5) {
        switch random.next(3) {
        case 0: actions.append(.lookup(random.next(count)))
        case 1: actions.append(.ordered(some(&random)))
        default: actions.append(.neighbor(random.next(5) == 0 ? Set(0..<count) : some(&random)))
        }
      }
    }
    return History(setup: sketch, actions: actions)
  }

  /// The old checks' board: Work w1 w2✓ w3, Home h1✓ h2, an empty Empty section, nothing untitled.
  static let sample = BoardSketch(sections: [
    SectionSketch(title: "Work", notes: [NoteSketch(text: "w1"), NoteSketch(text: "w2", done: true), NoteSketch(text: "w3")]),
    SectionSketch(title: "Home", notes: [NoteSketch(text: "h1", done: true), NoteSketch(text: "h2")]),
    SectionSketch(title: "Empty"),
  ])

  static var fixed: [FixedHistory<BoardSketch, VisibleBoardAction>] {
    let (w1, w2, w3, h1, h2) = (0, 1, 2, 3, 4)
    func named(_ name: String, _ actions: [VisibleBoardAction], _ setup: BoardSketch = sample) -> FixedHistory<BoardSketch, VisibleBoardAction> {
      FixedHistory(name: name, history: History(setup: setup, actions: actions))
    }
    var inbox = sample
    inbox.sections[0].notes = [NoteSketch(text: "loose")]
    return [
      named("the panel shows titled sections, empty ones too, and hides an empty untitled one", [.show(query: "", showDone: true)]),
      named("hiding done notes keeps their sections, and counts what it hides", [.show(query: "", showDone: false)]),
      named("a hidden done note is not visible", [.show(query: "", showDone: false), .lookup(w2), .lookup(w3)]),
      named("a note's index counts only visible notes; a visible note is found by id and knows its section", [.show(query: "", showDone: false), .lookup(h2), .lookup(w3)]),
      named("a hidden note is not found by id", [.show(query: "", showDone: false), .lookup(h1)]),
      named("showing done notes hides none", [.show(query: "", showDone: true)]),
      named("the hidden count covers only done notes the search matches", [.show(query: "h", showDone: false)]),
      named("a search hides sections without matches", [.show(query: "w", showDone: true)]),
      named("a search that only matches hidden done notes shows nothing", [.show(query: "h1", showDone: false)]),
      named("a blank search keeps every note but drops empty sections", [.show(query: "  ", showDone: true)]),
      named("the untitled section shows first once it has notes", [.show(query: "", showDone: true)], inbox),
      named("ordered keeps visible ids in display order and drops hidden ones", [.show(query: "", showDone: false), .ordered([h2, w1, h1])]),
      named("after removing notes the cursor moves to the next visible one", [.show(query: "", showDone: true), .neighbor([w2, w3])]),
      named("removing the last notes moves the cursor to the one before", [.show(query: "", showDone: true), .neighbor([h1, h2])]),
      named("removing every note leaves no cursor", [.show(query: "", showDone: true), .neighbor([w1, w2, w3, h1, h2])]),
      named("the next note skips hidden ones", [.show(query: "", showDone: false), .neighbor([w1])]),
    ]
  }

  static var states: [DeclaredState<BoardSketch, VisibleBoardAction>] {
    typealias Test = (_ sketch: BoardSketch, _ panel: PanelSketch, _ query: String, _ showDone: Bool) -> Bool
    func view(_ name: String, _ test: @escaping Test) -> DeclaredState<BoardSketch, VisibleBoardAction> {
      DeclaredState(name: name) { history in
        history.actions.contains { action in
          guard case .show(let query, let showDone) = action else { return false }
          return test(history.setup, PanelSketch(history.setup, query: query, showDone: showDone), query, showDone)
        }
      }
    }
    typealias After = (_ sketch: BoardSketch, _ shown: [Int], _ action: VisibleBoardAction) -> Bool
    func query(_ name: String, _ test: @escaping After) -> DeclaredState<BoardSketch, VisibleBoardAction> {
      DeclaredState(name: name) { history in
        var shown = PanelSketch(history.setup, query: "", showDone: true).notes
        for action in history.actions {
          if case .show(let query, let showDone) = action { shown = PanelSketch(history.setup, query: query, showDone: showDone).notes }
          if test(history.setup, shown, action) { return true }
        }
        return false
      }
    }
    let searching = { (query: String) in !query.isEmpty }
    let doneHere = { (sketch: BoardSketch, section: Int) in sketch.sections[section].notes.contains { $0.done } }
    return [
      view("an empty titled section shows") { sketch, panel, query, _ in
        !searching(query) && panel.sections.contains { sketch.sections[$0.section].title != nil && sketch.sections[$0.section].notes.isEmpty }
      },
      view("a titled section whose notes are all hidden done notes shows empty") { sketch, panel, query, showDone in
        !showDone && !searching(query) && panel.sections.contains { $0.notes.isEmpty && $0.section > 0 && !sketch.sections[$0.section].notes.isEmpty }
      },
      view("an untitled section with notes shows first") { _, panel, _, _ in panel.sections.first?.section == 0 && !(panel.sections.first?.notes.isEmpty ?? true) },
      view("an untitled section with only hidden done notes shows empty") { _, panel, _, _ in panel.sections.first.map { $0.section == 0 && $0.notes.isEmpty } == true },
      view("an empty untitled section is hidden") { sketch, panel, query, _ in
        !searching(query) && sketch.sections[0].notes.isEmpty && panel.sections.first?.section != 0
      },
      view("a search hides a titled section") { sketch, panel, query, _ in
        searching(query) && sketch.sections.indices.dropFirst().contains { index in !panel.sections.contains { $0.section == index } }
      },
      view("a blank search drops an empty titled section") { sketch, panel, query, _ in
        searching(query) && query.allSatisfy(\.isWhitespace) && sketch.sections.dropFirst().contains(where: \.notes.isEmpty)
      },
      view("a search padded with spaces finds notes") { _, panel, query, _ in query.first == " " && query.contains(where: \.isLetter) && !panel.notes.isEmpty },
      view("a search finds a note written in another case") { sketch, panel, query, _ in
        query.contains(where: \.isLetter) && panel.notes.contains { !sketch.notes[$0].text.contains(query.trimmingCharacters(in: .whitespaces)) }
      },
      view("a search's hidden count leaves out done notes it does not find") { sketch, panel, query, showDone in
        !showDone && searching(query) && panel.hiddenDone > 0 && panel.hiddenDone < sketch.notes.count { $0.done }
      },
      view("a search leaves a section with matches only among hidden done notes out") { sketch, panel, query, showDone in
        !showDone && searching(query) && sketch.sections.indices.contains { index in doneHere(sketch, index) && !panel.sections.contains { $0.section == index } }
          && panel.hiddenDone > 0
      },
      query("a hidden note is looked up") { _, shown, action in if case .lookup(let place) = action { !shown.contains(place) } else { false } },
      query("a shown note is looked up") { _, shown, action in if case .lookup(let place) = action { shown.contains(place) } else { false } },
      query("ordering drops a hidden id") { _, shown, action in
        if case .ordered(let places) = action { places.contains { !shown.contains($0) } && places.contains { shown.contains($0) } } else { false }
      },
      query("the cursor goes to the next shown note") { _, shown, action in
        guard case .neighbor(let places) = action, let last = shown.lastIndex(where: places.contains) else { return false }
        return shown[(last + 1)...].contains { !places.contains($0) }
      },
      query("the cursor goes back to an earlier note") { _, shown, action in
        guard case .neighbor(let places) = action, let last = shown.lastIndex(where: places.contains) else { return false }
        return !shown[(last + 1)...].contains { !places.contains($0) } && shown[..<last].contains { !places.contains($0) }
      },
      query("the cursor skips a gone note on its way back") { _, shown, action in
        guard case .neighbor(let places) = action, let last = shown.lastIndex(where: places.contains), last > 0 else { return false }
        return !shown[(last + 1)...].contains { !places.contains($0) } && places.contains(shown[last - 1]) && shown[..<last].contains { !places.contains($0) }
      },
      query("every shown note gone leaves no cursor") { _, shown, action in
        if case .neighbor(let places) = action { !shown.isEmpty && shown.allSatisfy(places.contains) } else { false }
      },
      query("a set of only hidden notes leaves no cursor") { _, shown, action in
        if case .neighbor(let places) = action { !places.isEmpty && !places.contains(where: shown.contains) } else { false }
      },
    ]
  }

  static var calibrations: [Calibration<VisibleBoardOracle>] {
    func each(_ change: @escaping (VisibleBoardView) -> VisibleBoardView) -> Calibration<VisibleBoardOracle>.Wrong {
      .trace { _, observed in observed.map { Observed(checkpoint: $0.checkpoint, value: change($0.value)) } }
    }
    return [
      Calibration(law: .sections, wrong: "a panel that drops empty sections", answer: each { view in
        guard case .shown(let sections, let notes, let hidden) = view else { return view }
        return .shown(sections.filter { !$0.notes.isEmpty }, notes: notes, hiddenDone: hidden)
      }),
      Calibration(law: .notes, wrong: "each section's notes listed bottom up", answer: each { view in
        guard case .shown(let sections, _, let hidden) = view else { return view }
        let flipped = sections.map { SectionSketch(title: $0.title, notes: $0.notes.reversed()) }
        return .shown(flipped, notes: flipped.flatMap(\.notes).map(\.text), hiddenDone: hidden)
      }),
      Calibration(law: .hiddenCount, wrong: "a hidden count of every done note, found by the search or not", answer: .driver { history, observe in
        drive(history, hiddenDone: { _, board, showDone in VisibleBoard(board: board, query: "", showDone: showDone).hiddenDoneCount }, neighbor: { $0.neighbor(after: $1) }, observe)
      }),
      Calibration(law: .lookup, wrong: "places counted from one", answer: each { view in
        guard case .lookup(let contains, let index, let text, let section) = view else { return view }
        return .lookup(contains: contains, index: index.map { $0 + 1 }, text: text, section: section)
      }),
      Calibration(law: .ordered, wrong: "ordered bottom up", answer: each { view in
        if case .ordered(let texts) = view { .ordered(texts.reversed()) } else { view }
      }),
      Calibration(law: .neighbor, wrong: "the cursor goes to the first note left", answer: .driver { history, observe in
        drive(history, hiddenDone: { visible, _, _ in visible.hiddenDoneCount }, neighbor: { visible, ids in
          visible.notes.contains { ids.contains($0.id) } ? visible.notes.first { !ids.contains($0.id) }?.id : nil
        }, observe)
      }),
    ]
  }

  static func describe(_ sketch: BoardSketch) -> String {
    sketch.sections.map { section in
      (section.title ?? "·") + ":" + section.notes.map { " " + $0.text + ($0.done ? "✓" : "") }.joined()
    }.joined(separator: " / ")
  }
}
