import Foundation
import MemoCore

func note(_ text: String, done: Bool = false) -> Note { Note(text: text, isDone: done) }

func section(_ title: String?, _ notes: Note...) -> Section { Section(title: title, notes: notes) }

/// Ids are random, so boards are compared by what a user sees: titles, texts, done marks, order.
func snapshot(_ board: Board) -> String {
  board.sections.map { section in
    let notes = section.notes.map { ($0.isDone ? "[x] " : "[ ] ") + $0.text.replacingOccurrences(of: "\n", with: "⏎") }
    return ([section.title.map { "## \($0)" } ?? "(untitled)"] + notes).joined(separator: "\n  ")
  }.joined(separator: "\n")
}

func invariantHolds(_ board: Board) -> Bool {
  guard let first = board.sections.first, first.title == nil else { return false }
  return board.sections.dropFirst().allSatisfy { $0.title != nil }
}

func texts(_ board: Board) -> [String] { board.allNotes.map(\.text) }

func repoFile(_ relativePath: String) -> String {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let url = root.appendingPathComponent(relativePath)
  guard let text = try? String(contentsOf: url, encoding: .utf8) else {
    print("cannot read \(url.path)")
    exit(2)
  }
  return text
}

struct Lcg: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    return state
  }
  mutating func next(_ bound: Int) -> Int { Int((next() >> 33) % UInt64(bound)) }
}

extension Lcg {
  mutating func near(_ limits: [TimeInterval]) -> Int {
    switch next(10) {
    case 0..<4: return 5 + next(120)
    case 4..<7:
      let limit = Int((limits[next(limits.count)] * 1000).rounded())
      return limit + [-1, 0, 0, 1, next(41) - 20][next(5)]
    case 7..<9: return 120 + next(220)
    default: return 400 + next(600)
    }
  }
}
