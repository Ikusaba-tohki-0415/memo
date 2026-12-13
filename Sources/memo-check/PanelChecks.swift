import Foundation
import MemoCore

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

/// Stays a plain example, not an oracle: a time bound has no model, and its counts only show the timed run did the work.
func checkPanel() {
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
