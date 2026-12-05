import MemoCore

private func merged(_ base: String, ours: String, theirs: String) -> (snapshot: String, conflicted: Bool) {
  let result = Board.merge(
    base: MarkdownFile.parse(base), ours: MarkdownFile.parse(ours), theirs: MarkdownFile.parse(theirs))
  return (snapshot(result.board), result.conflicted)
}

private func expectMerge(
  _ base: String, ours: String, theirs: String, gives expected: String, conflicted: Bool = false, _ label: String
) {
  let result = merged(base, ours: ours, theirs: theirs)
  expectEqual(result.snapshot, snapshot(MarkdownFile.parse(expected)), label)
  expectEqual(result.conflicted, conflicted, "\(label): conflict flag")
}

func checkMerge() {
  let base = "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n"

  expectMerge(
    base, ours: "## Work\n- [ ] a\n- [ ] b\n- [ ] mine\n\n## Home\n- [ ] c\n",
    theirs: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] theirs\n",
    gives: "## Work\n- [ ] a\n- [ ] b\n- [ ] mine\n\n## Home\n- [ ] c\n- [ ] theirs\n",
    "notes added to different sections both land where they were added")

  expectMerge(
    base, ours: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] mine\n",
    theirs: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] theirs\n",
    gives: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] mine\n- [ ] theirs\n",
    "notes both sides appended to the same section are both kept")

  expectMerge(
    base, ours: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] mine\n",
    theirs: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n\n## Later\n- [ ] theirs\n",
    gives: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] mine\n\n## Later\n- [ ] theirs\n",
    "a note appended to the last section stays there when the other side adds a section after it")

  expectMerge(
    base, ours: "## Work\n- [x] a\n- [ ] b\n\n## Home\n- [ ] c\n",
    theirs: "## Work\n- [ ] a\n- [ ] b, edited\n\n## Home\n- [ ] c\n",
    gives: "## Work\n- [x] a\n- [ ] b, edited\n\n## Home\n- [ ] c\n",
    "a done mark on one note and an edit to another both apply")

  expectMerge(
    base, ours: "## Work\n- [ ] b\n\n## Home\n- [ ] c\n",
    theirs: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] d\n",
    gives: "## Work\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] d\n",
    "a deletion on one side applies alongside an addition on the other")

  expectMerge(
    base, ours: "## Work\n- [ ] b\n\n## Home\n- [ ] c\n",
    theirs: "## Work\n- [ ] a, edited\n- [ ] b\n\n## Home\n- [ ] c\n",
    gives: "## Work\n- [ ] a, edited\n- [ ] b\n\n## Home\n- [ ] c\n", conflicted: true,
    "a note deleted on one side and edited on the other keeps the edit")

  expectMerge(
    base, ours: "## Work\n- [ ] a, mine\n- [ ] b\n\n## Home\n- [ ] c\n",
    theirs: "## Work\n- [ ] a, theirs\n- [ ] b\n\n## Home\n- [ ] c\n",
    gives: "## Work\n- [ ] a, mine\n- [ ] a, theirs\n- [ ] b\n\n## Home\n- [ ] c\n", conflicted: true,
    "a note edited differently on both sides keeps both versions")

  expectMerge(
    base, ours: "## Work\n- [ ] a, same\n- [ ] b\n\n## Home\n- [ ] c\n",
    theirs: "## Work\n- [ ] a, same\n- [ ] b\n\n## Home\n- [ ] c\n",
    gives: "## Work\n- [ ] a, same\n- [ ] b\n\n## Home\n- [ ] c\n",
    "the same edit on both sides appears once")

  expectMerge(
    base, ours: "## Work\n- [ ] a\n- [ ] b\n- [ ] mine\n\n## Home\n- [ ] c\n",
    theirs: "## Job\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n",
    gives: "## Job\n- [ ] a\n- [ ] b\n- [ ] mine\n\n## Home\n- [ ] c\n",
    "a note added to a section the other side renamed stays in that section")

  expectMerge(
    "", ours: "- [ ] captured while unreadable\n",
    theirs: base,
    gives: "- [ ] captured while unreadable\n\n" + base,
    "with nothing in common, both sides are kept whole")

  expectMerge(
    base, ours: base,
    theirs: "## Home\n- [ ] c\n\n## Work\n- [ ] b\n- [ ] a\n",
    gives: "## Home\n- [ ] c\n\n## Work\n- [ ] b\n- [ ] a\n",
    "without local changes the outside version wins as is")

  expectMerge(
    base, ours: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] mine\n",
    theirs: base,
    gives: "## Work\n- [ ] a\n- [ ] b\n\n## Home\n- [ ] c\n- [ ] mine\n",
    "without outside changes the local version wins as is")

  expectMerge(
    "- [ ] x\n- [ ] y\n- [ ] x\n", ours: "- [ ] y\n- [ ] x\n", theirs: "- [ ] x\n- [ ] y\n",
    gives: "- [ ] y\n- [ ] x\n",
    "each side deleting a different copy of a duplicated note keeps one copy")

  expectMerge(
    "- [ ] x\n- [ ] x\n", ours: "- [ ] x\n", theirs: "- [ ] x, edited\n- [ ] x\n",
    gives: "- [ ] x, edited\n- [ ] x\n", conflicted: true,
    "a copy of a duplicated note deleted on one side and edited on the other keeps the edit and the untouched copy")

  expectMerge(
    "- [ ] A\n- [ ] B\n- [ ] C\n- [ ] D\n", ours: "- [ ] B\n- [ ] C\n- [ ] D\n- [ ] A\n",
    theirs: "- [ ] B\n- [ ] A\n- [ ] C\n- [ ] D\n",
    gives: "- [ ] B\n- [ ] C\n- [ ] D\n- [ ] A\n",
    "a note both sides moved appears once, where ours moved it")

  expectMerge(
    "- [ ] a\n- [ ] b\n", ours: "- [ ] n\n- [ ] a\n- [ ] b\n", theirs: "- [ ] a\n- [ ] b\n- [ ] n\n",
    gives: "- [ ] n\n- [ ] a\n- [ ] b\n",
    "a note both sides added appears once, where ours added it")

  expectMerge(
    "- [ ] a\n- [ ] b\n", ours: "- [ ] a\n- [ ] b\n- [ ] a\n", theirs: "- [ ] b\n- [ ] a\n",
    gives: "- [ ] b\n- [ ] a\n- [ ] a\n",
    "a new copy of a note survives the other side moving the note to the same place")

  checkMergeFuzz()
}

/// Entries as tokens: `#t` is a heading, `t` a note, `t✓` a done note.
private func board(_ tokens: [String]) -> Board {
  var sections = [Section(title: nil)]
  for token in tokens {
    if token.hasPrefix("#") {
      sections.append(Section(title: String(token.dropFirst())))
    } else {
      let done = token.hasSuffix("✓")
      sections[sections.count - 1].notes.append(Note(text: done ? String(token.dropLast()) : token, isDone: done))
    }
  }
  return Board(sections: sections)
}

private func tokens(_ board: Board) -> [String] {
  board.sections.flatMap { section in
    (section.title.map { ["#" + $0] } ?? []) + section.notes.map { $0.text + ($0.isDone ? "✓" : "") }
  }
}

private func checkMergeFuzz() {
  var random = Lcg(state: 3)
  let alphabet = ["x", "y", "z", "x✓", "#H", "#K"]
  func pick() -> String { alphabet[random.next(alphabet.count)] }
  func edit(_ base: [String]) -> [String] {
    var side = base
    for _ in 0..<random.next(4) {
      let at = random.next(side.count + 1)
      switch random.next(4) {
      case 0 where at < side.count: side.remove(at: at)
      case 1: side.insert(pick(), at: at)
      case 2 where at < side.count: side[at] = pick()
      case 3 where at < side.count: side.insert(side.remove(at: at), at: random.next(side.count + 1))
      default: break
      }
    }
    return side
  }
  func counts(_ tokens: [String]) -> [String: Int] { tokens.reduce(into: [:]) { $0[$1, default: 0] += 1 } }

  let runs = 20000
  var (lost, duplicated, unstable) = (0, 0, 0)
  for _ in 0..<runs {
    let base = (0..<random.next(8)).map { _ in pick() }
    let (ours, theirs) = (edit(base), edit(base))
    let merged = counts(tokens(Board.merge(base: board(base), ours: board(ours), theirs: board(theirs)).board))
    let (n, o, t) = (counts(base), counts(ours), counts(theirs))
    for entry in Set(n.keys).union(o.keys).union(t.keys) {
      let (n, o, t, m) = (n[entry, default: 0], o[entry, default: 0], t[entry, default: 0], merged[entry, default: 0])
      if m < min(n, o, t) + max(0, max(o, t) - n) { lost += 1 }
      if m > o + t - min(n, o, t) { duplicated += 1 }
    }
    for side in [ours, theirs] {
      let same = tokens(Board.merge(base: board(base), ours: board(side), theirs: board(side)).board)
      let onlyOurs = tokens(Board.merge(base: board(base), ours: board(side), theirs: board(base)).board)
      let onlyTheirs = tokens(Board.merge(base: board(base), ours: board(base), theirs: board(side)).board)
      if same != side || onlyOurs != side || onlyTheirs != side { unstable += 1 }
    }
  }
  print("merge fuzz: \(runs) runs, \(lost) lost, \(duplicated) duplicated, \(unstable) unstable")
  expectEqual(lost, 0, "\(runs) random two-sided edits never lose an entry both sides kept or either side added")
  expectEqual(duplicated, 0, "\(runs) random two-sided edits never copy an entry more often than the sides have it")
  expectEqual(unstable, 0, "\(runs) random edits merge to themselves against an unchanged or identical other side")
}
