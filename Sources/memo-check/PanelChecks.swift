import Foundation
import MemoCore

private func shown(_ visible: VisibleBoard) -> String {
  visible.sections.map { section in
    (section.title ?? "·") + ":" + section.notes.map { " " + $0.text + ($0.isDone ? "✓" : "") }.joined()
  }.joined(separator: " / ")
}

private func panelSample() -> Board {
  var board = Board()
  let work = board.addSection("Work")
  for text in ["w1", "w2", "w3"] { board.add(text, to: work) }
  let home = board.addSection("Home")
  for text in ["h1", "h2"] { board.add(text, to: home) }
  board.addSection("Empty")
  board.toggleDone(Set(board.allNotes.filter { ["w2", "h1"].contains($0.text) }.map(\.id)))
  return board
}

private func noteID(_ board: Board, _ text: String) -> NoteID {
  guard let found = board.allNotes.first(where: { $0.text == text }) else { preconditionFailure("no note \(text)") }
  return found.id
}

func checkPanel() {
  checkVisibleBoard()
  checkSelectionPruning()
  checkRangeExtension()
  checkPanelScale()
  checkFocusAfterClick()
  checkHandBack()
  checkForwardRetry()
}

/// Hiding gives the keyboard back to app A. Until A's activation lands, MEMO is in front and A is the app to return to.
private func checkHandBack() {
  let (me, a, b): (HandBack.PID, HandBack.PID, HandBack.PID) = (10, 20, 30)
  var handBack = HandBack()
  handBack.handedBack(to: a, at: 100)
  expectEqual(handBack.pending(now: 100.2, front: me, me: me), a, "a hand-back not landed yet is pending while MEMO is in front")
  expectEqual(handBack.previous(now: 100.2, front: me, me: me), a, "a quick show then returns the keyboard to that app")
  expectEqual(handBack.pending(now: 101.1, front: me, me: me), nil, "a second later it is no longer pending")
  expectEqual(handBack.previous(now: 100.2, front: b, me: me), b, "with another app in front, that app is the one to return to")
  // A lands, the user picks B, and MEMO comes forward again within the second: A is not on its way any more.
  handBack.appCameForward(a, me: me)
  handBack.appCameForward(b, me: me)
  expectEqual(handBack.pending(now: 100.5, front: me, me: me), nil, "once another app came forward, MEMO in front again does not bring back the old hand-back")
  expectEqual(handBack.previous(now: 100.5, front: me, me: me), nil, "and a show then has no app to return to but the one in front")
  handBack.handedBack(to: a, at: 200)
  handBack.appCameForward(me, me: me)
  expectEqual(handBack.pending(now: 200.3, front: me, me: me), a, "MEMO itself coming forward keeps the hand-back")
}

/// A request for the keyboard repeats only while nobody else has been chosen.
private func checkForwardRetry() {
  let (me, a, b): (Int32, Int32, Int32) = (10, 20, 30)
  func again(visible: Bool = true, isKey: Bool = false, other: Bool = false, front: Int32?) -> Bool {
    ForwardRetry.again(visible: visible, isKey: isKey, otherWindowIsKey: other, front: front, me: me, rivals: [a])
  }
  check(again(front: a), "the app in front at the start still has the keyboard: ask again")
  check(again(front: me), "MEMO is in front but the window is not key yet: ask again")
  check(!again(isKey: true, front: me), "the window has the keyboard: stop")
  check(!again(front: b), "another app came forward since: stop")
  check(!again(visible: false, front: a), "the window was hidden: stop")
  check(!again(other: true, front: me), "another of MEMO's windows took the keyboard since, such as the drawing window: stop")
}

/// A click on the list takes the keyboard from every text field and keeps what was typed in them. Other clicks leave
/// focus alone, and a click that moved the focus itself keeps what it did.
private func checkFocusAfterClick() {
  let board = panelSample()
  let note = noteID(board, "w1")
  let section = board.sections[1].id
  let all: [Focus] = [.list, .search, .composer, .editNote(note, draft: "half"), .renameSection(section, draft: "Wo")]
  for focus in all {
    expectEqual(focus.afterClick(on: .list, pressedWhile: focus), .list, "a click on the list from \(focus) gives the list the keyboard")
    expectEqual(focus.afterClick(on: .textField, pressedWhile: focus), focus, "a click on a text field from \(focus) leaves focus to the field")
    expectEqual(focus.afterClick(on: .elsewhere, pressedWhile: focus), focus, "a click outside the list, or on its scroll bar, from \(focus) changes nothing")
  }
  check(Focus.editNote(note, draft: "half").afterClick(on: .list, pressedWhile: .editNote(note, draft: "half")).field == nil, "a click on the list ends a note edit, so no edit field holds the keys")
  let editing = Focus.editNote(note, draft: "w1")
  expectEqual(editing.afterClick(on: .list, pressedWhile: .list), editing, "the double click that starts an edit keeps the edit")
  expectEqual(Focus.list.afterClick(on: .list, pressedWhile: .search), .list, "a card click that already took the keyboard from search stays on the list")
  // A file copied into the open edit, or a rename typed, between press and release changes the draft, not the field.
  expectEqual(Focus.editNote(note, draft: "half ![](attachments/a.png)").afterClick(on: .list, pressedWhile: .editNote(note, draft: "half")), .list,
    "a click on the list ends a note edit whose draft gained a file while the button was down")
  expectEqual(Focus.renameSection(section, draft: "Work").afterClick(on: .list, pressedWhile: .renameSection(section, draft: "Wo")), .list,
    "a click on the list ends a rename whose draft changed while the button was down")
}

private func checkVisibleBoard() {
  let board = panelSample()
  let all = VisibleBoard(board: board, query: "", showDone: true)
  expectEqual(shown(all), "Work: w1 w2✓ w3 / Home: h1✓ h2 / Empty:", "the panel shows titled sections, empty ones too, and hides an empty untitled one")
  expectEqual(all.notes.map(\.text), ["w1", "w2", "w3", "h1", "h2"], "visible notes run in display order")

  let open = VisibleBoard(board: board, query: "", showDone: false)
  expectEqual(shown(open), "Work: w1 w3 / Home: h2 / Empty:", "hiding done notes keeps their sections")
  check(!open.contains(noteID(board, "w2")) && open.contains(noteID(board, "w3")), "a hidden done note is not visible")
  expectEqual(open.index(of: noteID(board, "h2")), 2, "a note's index counts only visible notes")
  expectEqual(open.note(noteID(board, "h2"))?.text, "h2", "a visible note is found by id")
  check(open.note(noteID(board, "h1")) == nil, "a hidden note is not found by id")
  expectEqual(open.section(of: noteID(board, "w3")), board.sections[1].id, "a visible note knows its section")

  expectEqual(open.hiddenDoneCount, 2, "hiding done notes counts what it hides")
  expectEqual(all.hiddenDoneCount, 0, "showing done notes hides none")
  expectEqual(VisibleBoard(board: board, query: "h", showDone: false).hiddenDoneCount, 1, "the hidden count covers only done notes the search matches")
  expectEqual(shown(VisibleBoard(board: board, query: "w", showDone: true)), "Work: w1 w2✓ w3", "a search hides sections without matches")
  expectEqual(shown(VisibleBoard(board: board, query: "h1", showDone: false)), "", "a search that only matches hidden done notes shows nothing")
  expectEqual(shown(VisibleBoard(board: board, query: "  ", showDone: true)), "Work: w1 w2✓ w3 / Home: h1✓ h2", "a blank search keeps every note but drops empty sections")

  var inbox = board
  inbox.add("loose", to: board.sections[0].id)
  check(shown(VisibleBoard(board: inbox, query: "", showDone: true)).hasPrefix("·: loose / Work:"), "the untitled section shows first once it has notes")

  let selected = Set(["h2", "w1", "h1"].map { noteID(board, $0) })
  expectEqual(open.ordered(selected).map { open.note($0)?.text }, ["w1", "h2"], "ordered keeps visible ids in display order and drops hidden ones")

  let ids = { (texts: [String]) in Set(texts.map { noteID(board, $0) }) }
  expectEqual(all.neighbor(after: ids(["w2", "w3"])).flatMap { all.note($0)?.text }, "h1", "after removing notes the cursor moves to the next visible one")
  expectEqual(all.neighbor(after: ids(["h1", "h2"])).flatMap { all.note($0)?.text }, "w3", "removing the last notes moves the cursor to the one before")
  check(all.neighbor(after: Set(all.notes.map(\.id))) == nil, "removing every note leaves no cursor")
  expectEqual(open.neighbor(after: ids(["w1"])).flatMap { open.note($0)?.text }, "w3", "the next note skips hidden ones")
}

private func checkSelectionPruning() {
  let board = panelSample()
  let id = { (text: String) in noteID(board, text) }
  let texts = { (selection: Selection) in Set(selection.ids.compactMap { board.note($0)?.text }) }
  let all = VisibleBoard(board: board, query: "", showDone: true)
  let open = VisibleBoard(board: board, query: "", showDone: false)

  var selection = Selection()
  selection.selectAll(in: all)
  selection.prune(to: open)
  expectEqual(texts(selection), ["w1", "w3", "h2"], "hiding done notes drops them from the selection")

  selection = Selection()
  selection.select(id("w1"))
  selection.toggle(id("w2"))
  selection.prune(to: open)
  expectEqual(texts(selection), ["w1"], "a hidden note leaves the selection")
  check(selection.cursor == nil, "a cursor on a hidden note is cleared")

  selection.toggle(id("h2"))
  selection.prune(to: VisibleBoard(board: board, query: "h", showDone: true))
  expectEqual(texts(selection), ["h2"], "a search drops selected notes it doesn't match")
  expectEqual(selection.cursor, id("h2"), "a cursor on a matching note stays")

  selection = Selection()
  selection.selectAll(in: open)
  expectEqual(texts(selection), ["w1", "w3", "h2"], "Select All takes only the notes the panel shows")

  var done = board
  done.toggleDone([id("w1")])
  selection = Selection()
  selection.select(id("w1"))
  selection.prune(to: VisibleBoard(board: done, query: "", showDone: false))
  check(selection.isEmpty && selection.cursor == nil, "marking the selected note done with done notes hidden empties the selection")
}

private func checkRangeExtension() {
  let board = panelSample()
  let id = { (text: String) in noteID(board, text) }
  let all = VisibleBoard(board: board, query: "", showDone: true)
  let open = VisibleBoard(board: board, query: "", showDone: false)
  let texts = { (selection: Selection) in all.ordered(selection.ids).compactMap { all.note($0)?.text } }
  let cursor = { (selection: Selection) in selection.cursor.flatMap { all.note($0)?.text } }
  func press(_ selection: inout Selection, _ offset: Int, times: Int, shift: Bool = true, in visible: VisibleBoard? = nil) {
    for _ in 0..<times { selection.moveCursor(by: offset, extending: shift, in: visible ?? all) }
  }

  var selection = Selection()
  selection.select(id("w1"))
  press(&selection, 1, times: 3)
  expectEqual(texts(selection), ["w1", "w2", "w3", "h1"], "Shift+Down grows the selection from the anchor")
  expectEqual(cursor(selection), "h1", "Shift+Down moves the cursor")
  press(&selection, -1, times: 2)
  expectEqual(texts(selection), ["w1", "w2"], "Shift+Up toward the anchor shrinks the selection")
  press(&selection, -1, times: 1)
  expectEqual(texts(selection), ["w1"], "Shift+Up back to the anchor leaves only the anchor")

  selection.select(id("w3"))
  press(&selection, -1, times: 2)
  expectEqual(texts(selection), ["w1", "w2", "w3"], "Shift+Up grows the selection upward")
  press(&selection, 1, times: 3)
  expectEqual(texts(selection), ["w3", "h1"], "crossing the anchor flips the range to the other side")

  selection.select(id("w1"))
  selection.toggle(id("h2"))
  press(&selection, -1, times: 1)
  expectEqual(texts(selection), ["w1", "h1", "h2"], "Shift+Up after a Command-click extends from the clicked note and keeps the rest")
  press(&selection, 1, times: 1)
  expectEqual(texts(selection), ["w1", "h2"], "shrinking back keeps notes selected before the anchor was set")

  selection.select(id("w1"))
  selection.extend(to: id("h1"), in: all)
  expectEqual(texts(selection), ["w1", "w2", "w3", "h1"], "Shift-click selects from the anchor to the clicked note")
  selection.extend(to: id("w2"), in: all)
  expectEqual(texts(selection), ["w1", "w2"], "a second Shift-click closer to the anchor shrinks the range")

  press(&selection, 1, times: 1, shift: false)
  expectEqual(texts(selection), ["w3"], "a plain arrow selects one note")
  press(&selection, 1, times: 9, shift: false)
  expectEqual(cursor(selection), "h2", "the cursor stops at the last note")

  selection = Selection()
  press(&selection, 1, times: 1, shift: false)
  expectEqual(cursor(selection), "w1", "Down with no cursor starts at the first note")
  selection = Selection()
  press(&selection, -1, times: 1, shift: false)
  expectEqual(cursor(selection), "h2", "Up with no cursor starts at the last note")
  selection = Selection()
  selection.extend(to: id("w3"), in: all)
  expectEqual(texts(selection), ["w3"], "Shift-click with nothing selected selects only that note")

  selection.select(id("w2"))
  press(&selection, 1, times: 1)
  selection.prune(to: open)
  expectEqual(texts(selection), ["w3"], "pruning a hidden anchor keeps the rest of the range")
  press(&selection, 1, times: 1, in: open)
  expectEqual(texts(selection), ["w3", "h2"], "with its anchor hidden, Shift+Down extends from the cursor")
  press(&selection, -1, times: 1, in: open)
  expectEqual(texts(selection), ["w3"], "and shrinks back to it")
}

/// A board of `count` notes over five sections, every tenth one done.
func largeBoard(_ count: Int) -> Board {
  var board = Board()
  let sections = (1...5).map { board.addSection("Section \($0)") }
  var random = Lcg(state: UInt64(count))
  let words = ["alpha", "**beta**", "gamma", "`delta`", "epsilon", "zeta", "eta", "theta", "日本語", "[link](https://example.com)"]
  for index in 0..<count {
    let text = (0..<(4 + random.next(12))).map { _ in words[random.next(words.count)] }.joined(separator: " ")
    board.add("\(index) \(text)", to: sections[index * sections.count / count])
  }
  board.toggleDone(Set(board.allNotes.enumerated().filter { $0.offset % 10 == 0 }.map(\.element.id)))
  return board
}

/// What the panel computes for Select All followed by a command: the selection, the ids it acts on,
/// the store's change check, and the one rebuild of the visible notes that the next render needs.
enum PanelScale {
  static func selectAllThenDelete(_ board: Board) -> Int {
    var board = board
    let visible = VisibleBoard(board: board, query: "", showDone: true)
    var selection = Selection()
    selection.selectAll(in: visible)
    let ids = selection.ids.filter(visible.contains)
    let next = visible.neighbor(after: ids)
    let before = board
    board.delete(ids)
    let after = VisibleBoard(board: board, query: "", showDone: true)
    return after.notes.count + (board == before ? 1 : 0) + (next == nil ? 0 : 1)
  }

  static func selectAllThenMove(_ board: Board) -> Int {
    var board = board
    let visible = VisibleBoard(board: board, query: "", showDone: true)
    var selection = Selection()
    selection.selectAll(in: visible)
    board.move(selection.ids.filter(visible.contains), to: board.sections[1].id)
    return VisibleBoard(board: board, query: "", showDone: true).sections[0].notes.count
  }

  static func selectAllThenToggleDone(_ board: Board) -> Int {
    var board = board
    let visible = VisibleBoard(board: board, query: "", showDone: false)
    var selection = Selection()
    selection.selectAll(in: visible)
    board.toggleDone(selection.ids.filter(visible.contains))
    let after = VisibleBoard(board: board, query: "", showDone: false)
    selection.prune(to: after)
    return after.notes.count + selection.ids.count
  }

  static func search(_ board: Board) -> Int {
    VisibleBoard(board: board, query: "gamma", showDone: true).notes.count
  }
}

private func checkPanelScale() {
  let board = largeBoard(20_000)
  expectEqual(PanelScale.selectAllThenDelete(board), 0, "Select All then Delete at 20,000 notes empties the panel")
  expectEqual(PanelScale.selectAllThenMove(board), 20_000, "Select All then Move at 20,000 notes gathers every note in one section")
  expectEqual(PanelScale.selectAllThenToggleDone(board), 0, "Select All then Mark as Done with done notes hidden empties the panel")

  let clock = ContinuousClock()
  let elapsed = clock.measure { _ = PanelScale.selectAllThenDelete(board) }
  check(elapsed < .seconds(1), "Select All then Delete at 20,000 notes stays under a second even in a debug build (took \(elapsed))")
}

/// `memo-check --bench`: median of 7 runs per operation at 5,000 and 20,000 notes. Build with `-c release`.
func runPanelBench() -> Never {
  let clock = ContinuousClock()
  let operations: [(String, (Board) -> Int)] = [
    ("Select All, Delete", PanelScale.selectAllThenDelete),
    ("Select All, Move to section", PanelScale.selectAllThenMove),
    ("Select All, Mark as Done (done hidden)", PanelScale.selectAllThenToggleDone),
    ("Search rebuild", PanelScale.search),
  ]
  for count in [5_000, 20_000] {
    let board = largeBoard(count)
    for (name, operation) in operations {
      var times: [Duration] = []
      var sink = 0
      for _ in 0..<7 { times.append(clock.measure { sink &+= operation(board) }) }
      times.sort()
      let ms = { (d: Duration) in String(format: "%.2f", Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000) }
      print("\(count) notes  \(name): median \(ms(times[3])) ms, range \(ms(times[0]))–\(ms(times[6])) ms  [\(sink)]")
    }
  }
  exit(0)
}
