import Foundation
import MemoCore

/// Entries as tokens: `#t` is a heading, `t` a note, `t✓` a done note.
struct MergeCase {
  var base: [String]
  var ours: [String]
  var theirs: [String]
}

enum MergeSide { case ours, theirs }

enum MergeProbe {
  case sameEdit(MergeSide)
  case alone(MergeSide)
  case merge
  case counts
  case swapped
}

struct MergeOutcome: Hashable {
  var tokens: [String]
  var conflicted: Bool
}

/// Expectations the requirement leaves open are judged as membership: `oneOf` accepts any outcome of an equally short
/// diff, and `within` any count the bounds allow.
enum MergeSight: Equatable {
  case outcome(MergeOutcome)
  case oneOf(Set<MergeOutcome>)
  case counts([String: Int])
  case within([String: ClosedRange<Int>])
  case swapGap(String)

  static func == (lhs: MergeSight, rhs: MergeSight) -> Bool {
    switch (lhs, rhs) {
    case (.outcome(let a), .outcome(let b)): a == b
    case (.oneOf(let set), .outcome(let one)), (.outcome(let one), .oneOf(let set)): set.contains(one)
    case (.oneOf(let a), .oneOf(let b)): a == b
    case (.counts(let a), .counts(let b)): a == b
    case (.within(let bounds), .counts(let counts)), (.counts(let counts), .within(let bounds)):
      Set(bounds.keys).union(counts.keys).allSatisfy { (bounds[$0] ?? 0...0).contains(counts[$0] ?? 0) }
    case (.within(let a), .within(let b)): a == b
    case (.swapGap(let a), .swapGap(let b)): a == b
    default: false
    }
  }
}

enum MergeLaw: OracleLaw {
  case identity, oneSided, merges, conflict, counts, commutes

  var text: LawText {
    switch self {
    case .identity:
      LawText(
        statement: "When both sides made the same edit, the merge is that edit, without a conflict.",
        authority: "Board.merge's doc comment ('an entry both sides added, or both moved, appears once'); 'the same edit on both sides appears once'; the old fuzz's 'random edits merge to themselves against an identical other side'.",
        limits: "None.")
    case .oneSided:
      LawText(
        statement: "When one side left the base unchanged, the merge is the other side as it is, without a conflict.",
        authority: "'without local changes the outside version wins as is', 'without outside changes the local version wins as is'.",
        limits: "None.")
    case .merges:
      LawText(
        statement: "Read as a shortest diff from the base, an entry stays unless a side removed it, every added entry is kept before the base entry it was added in front of (a replacement where the entry it replaced stood), ours before theirs, notes before new sections. Of a repeated entry as many copies go as the side that removed more removed, those it removed, ours on a tie; an entry both sides added, or both moved, appears once, where ours put it, and a new copy never pairs with a moved one.",
        authority: "Board.merge's and Edits' doc comments; 'notes added to different sections both land where they were added', 'a note appended to the last section stays there when the other side adds a section after it', 'each side deleting a different copy of a duplicated note keeps one copy', 'a new copy of a note survives the other side moving the note to the same place'.",
        limits: "Where several diffs are equally short, any of their merges is accepted; histories with more than \(MergeOracle.cap) such diffs per side are not generated.")
    case .conflict:
      LawText(
        statement: "conflicted is set exactly when both sides removed the same entry and put different things in its place, or removed different copies of a repeated entry and put different things in their places.",
        authority: "Board.merge's doc comment ('both sides changed the same entry in different ways, or may have'); 'a note deleted on one side and edited on the other keeps the edit', 'a copy of a duplicated note deleted on one side and edited on the other keeps the edit and the untouched copy'.",
        limits: "Judged on the same diffs as merges.")
    case .counts:
      LawText(
        statement: "The merge never loses an entry both sides kept or either side added, and never has more copies of an entry than the two sides together beyond what they share.",
        authority: "Board.merge's doc comment ('nothing is dropped'); the old fuzz's 'never lose an entry both sides kept or either side added' and 'never copy an entry more often than the sides have it'.",
        limits: "Counts only, independent of any diff.")
    case .commutes:
      LawText(
        statement: "Swapping ours and theirs changes where entries land but not which entries the merge holds or whether it conflicts.",
        authority: "Board.merge's doc comment: the only asymmetry it names is 'where ours put it'.",
        limits: "Order is not compared.")
    }
  }
}

/// One side's edits as an alignment with the base reads them: the base entries it removed, and what it added in front
/// of each base entry, with one more slot for the end.
struct Reading: Hashable {
  var removed: Set<Int>
  var added: [[String]]
}

private struct Pair: Hashable {
  let base: Int
  let side: Int
}

enum MergeOracle: Oracle {
  typealias Setup = MergeCase
  typealias Action = MergeProbe
  typealias Value = MergeSight
  typealias Law = MergeLaw

  static let id = "merge"
  static let owns = ["Sources/MemoCore/Board+Merge.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 400
  static let cap = 24

  static func readings(_ base: [String], _ side: [String]) -> [Reading]? {
    let (n, m) = (base.count, side.count)
    var length = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
      for j in stride(from: m - 1, through: 0, by: -1) {
        length[i][j] = max(length[i + 1][j], length[i][j + 1], base[i] == side[j] ? length[i + 1][j + 1] + 1 : 0)
      }
    }
    var memo: [Int: Set<[Pair]>] = [:]
    func matchings(_ i: Int, _ j: Int) -> Set<[Pair]> {
      if i == n || j == m { return [[]] }
      if let known = memo[i * (m + 1) + j] { return known }
      var found = Set<[Pair]>()
      if base[i] == side[j], length[i][j] == length[i + 1][j + 1] + 1 {
        for rest in matchings(i + 1, j + 1) { found.insert([Pair(base: i, side: j)] + rest) }
      }
      if length[i + 1][j] == length[i][j] { found.formUnion(matchings(i + 1, j)) }
      if length[i][j + 1] == length[i][j] { found.formUnion(matchings(i, j + 1)) }
      memo[i * (m + 1) + j] = found
      return found
    }
    let all = matchings(0, 0)
    guard all.count <= cap else { return nil }
    return all.map { pairs in
      let matched = Dictionary(uniqueKeysWithValues: pairs.map { ($0.side, $0.base) })
      var added = Array(repeating: [String](), count: n + 1)
      var slot = 0
      for (j, entry) in side.enumerated() {
        if let i = matched[j] { slot = i + 1 } else { added[slot].append(entry) }
      }
      return Reading(removed: Set(0..<n).subtracting(pairs.map(\.base)), added: added)
    }
  }

  static func isHeading(_ token: String) -> Bool { token.hasPrefix("#") }

  static func merge(_ base: [String], _ mine: Reading, _ yours: Reading) -> MergeOutcome {
    var goes = mine.removed.union(yours.removed)
    var conflicted = base.indices.contains { mine.removed.contains($0) && yours.removed.contains($0) && mine.added[$0] != yours.added[$0] }
    for copies in Dictionary(grouping: base.indices, by: { base[$0] }).values.map(Set.init) where copies.count > 1 {
      let (removed, theyRemoved) = (mine.removed.intersection(copies), yours.removed.intersection(copies))
      goes.subtract(copies)
      goes.formUnion(removed.count >= theyRemoved.count ? removed : theyRemoved)
      let disagree = !removed.isSubset(of: theyRemoved) && !theyRemoved.isSubset(of: removed)
      if disagree, removed.union(theyRemoved).contains(where: { mine.added[$0] != yours.added[$0] }) { conflicted = true }
    }
    func tally(_ reading: Reading) -> (moved: [String: Int], new: [String: Int]) {
      var removed: [String: Int] = [:]
      for index in reading.removed { removed[base[index], default: 0] += 1 }
      var added: [String: Int] = [:]
      for entry in reading.added.joined() { added[entry, default: 0] += 1 }
      var moved: [String: Int] = [:]
      var new: [String: Int] = [:]
      for (entry, count) in added {
        moved[entry] = min(count, removed[entry] ?? 0)
        new[entry] = count - moved[entry]!
      }
      return (moved, new)
    }
    let (mineTally, yoursTally) = (tally(mine), tally(yours))
    var shared = Set(mineTally.moved.keys).union(yoursTally.moved.keys).reduce(into: [String: Int]()) { shared, entry in
      shared[entry] = min(mineTally.moved[entry] ?? 0, yoursTally.moved[entry] ?? 0) + min(mineTally.new[entry] ?? 0, yoursTally.new[entry] ?? 0)
    }
    var tokens: [String] = []
    for slot in 0...base.count {
      let theirs = yours.added[slot].filter { entry in
        guard let left = shared[entry], left > 0 else { return true }
        shared[entry] = left - 1
        return false
      }
      let (ourNotes, ourSections) = split(mine.added[slot])
      let (theirNotes, theirSections) = split(theirs)
      tokens += ourNotes + theirNotes + ourSections + theirSections
      if slot < base.count, !goes.contains(slot) { tokens.append(base[slot]) }
    }
    return MergeOutcome(tokens: tokens, conflicted: conflicted)
  }

  static func split(_ entries: [String]) -> (notes: ArraySlice<String>, sections: ArraySlice<String>) {
    let heading = entries.firstIndex(where: isHeading) ?? entries.endIndex
    return (entries[..<heading], entries[heading...])
  }

  static func outcomes(_ merge: MergeCase) -> Set<MergeOutcome> {
    let ours = readings(merge.base, merge.ours) ?? []
    if merge.ours == merge.theirs { return Set(ours.map { self.merge(merge.base, $0, $0) }) }
    let theirs = readings(merge.base, merge.theirs) ?? []
    return Set(ours.flatMap { mine in theirs.map { self.merge(merge.base, mine, $0) } })
  }

  static func bounds(_ merge: MergeCase) -> [String: ClosedRange<Int>] {
    func counts(_ tokens: [String]) -> [String: Int] { tokens.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
    let (n, o, t) = (counts(merge.base), counts(merge.ours), counts(merge.theirs))
    return Set(n.keys).union(o.keys).union(t.keys).reduce(into: [:]) { bounds, entry in
      let (n, o, t) = (n[entry, default: 0], o[entry, default: 0], t[entry, default: 0])
      bounds[entry] = (min(n, o, t) + max(0, max(o, t) - n))...(o + t - min(n, o, t))
    }
  }

  static func model(_ history: Run) -> [Expected<MergeSight, MergeLaw>] {
    let merge = history.setup
    return history.actions.enumerated().map { index, probe in
      switch probe {
      case .sameEdit(let side):
        Expected(checkpoint: "\(index) same edit by \(side)", value: .outcome(MergeOutcome(tokens: side == .ours ? merge.ours : merge.theirs, conflicted: false)), law: .identity)
      case .alone(let side):
        Expected(checkpoint: "\(index) only \(side) changed", value: .outcome(MergeOutcome(tokens: side == .ours ? merge.ours : merge.theirs, conflicted: false)), law: .oneSided)
      case .merge: Expected(checkpoint: "\(index) merge", value: .oneOf(outcomes(merge)), law: .merges)
      case .counts: Expected(checkpoint: "\(index) counts", value: .within(bounds(merge)), law: .counts)
      case .swapped: Expected(checkpoint: "\(index) swapped", value: .swapGap(""), law: .commutes)
      }
    }
  }

  static func broken(_ expected: Expected<MergeSight, MergeLaw>, observed: MergeSight) -> MergeLaw {
    guard case .oneOf(let allowed) = expected.value, case .outcome(let seen) = observed else { return expected.law }
    return allowed.contains { $0.tokens == seen.tokens } ? .conflict : .merges
  }

  static func board(_ tokens: [String]) -> Board {
    var sections = [Section(title: nil)]
    for token in tokens {
      if isHeading(token) {
        sections.append(Section(title: String(token.dropFirst())))
      } else {
        let done = token.hasSuffix("✓")
        sections[sections.count - 1].notes.append(Note(text: done ? String(token.dropLast()) : token, isDone: done))
      }
    }
    return Board(sections: sections)
  }

  static func tokens(_ board: Board) -> [String] {
    board.sections.flatMap { section in (section.title.map { ["#" + $0] } ?? []) + section.notes.map { $0.text + ($0.isDone ? "✓" : "") } }
  }

  static func merged(_ base: [String], _ ours: [String], _ theirs: [String]) -> MergeOutcome {
    let result = Board.merge(base: board(base), ours: board(ours), theirs: board(theirs))
    return MergeOutcome(tokens: tokens(result.board), conflicted: result.conflicted)
  }

  static func drive(_ history: Run, _ observe: (String, MergeSight) -> Void) {
    let (base, ours, theirs) = (history.setup.base, history.setup.ours, history.setup.theirs)
    for (index, probe) in history.actions.enumerated() {
      switch probe {
      case .sameEdit(let side):
        let edit = side == .ours ? ours : theirs
        observe("\(index) same edit by \(side)", .outcome(merged(base, edit, edit)))
      case .alone(.ours): observe("\(index) only ours changed", .outcome(merged(base, ours, base)))
      case .alone(.theirs): observe("\(index) only theirs changed", .outcome(merged(base, base, theirs)))
      case .merge: observe("\(index) merge", .outcome(merged(base, ours, theirs)))
      case .counts: observe("\(index) counts", .counts(merged(base, ours, theirs).tokens.reduce(into: [:]) { $0[$1, default: 0] += 1 }))
      case .swapped:
        let (first, second) = (merged(base, ours, theirs), merged(base, theirs, ours))
        let same = first.tokens.sorted() == second.tokens.sorted() && first.conflicted == second.conflicted
        observe("\(index) swapped", .swapGap(same ? "" : "ours first \(first), theirs first \(second)"))
      }
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    let merge = history.setup
    return readings(merge.base, merge.ours) != nil && readings(merge.base, merge.theirs) != nil
  }

  static func generate(_ random: inout Lcg) -> Run {
    while true {
      let unique = random.next(3) == 0
      let alphabet = unique ? ["n", "m", "#N", "n✓"] : ["x", "y", "z", "x✓", "#H", "#K"]
      let base = unique ? Array(["a", "b", "c", "d", "#H", "e", "#K"].prefix(random.next(8))) : (0..<random.next(8)).map { _ in alphabet[random.next(alphabet.count)] }
      func edit() -> [String] {
        var side = base
        for _ in 0..<random.next(4) {
          let at = random.next(side.count + 1)
          switch random.next(4) {
          case 0 where at < side.count: side.remove(at: at)
          case 1: side.insert(alphabet[random.next(alphabet.count)], at: at)
          case 2 where at < side.count: side[at] = alphabet[random.next(alphabet.count)]
          case 3 where at < side.count: side.insert(side.remove(at: at), at: random.next(side.count + 1))
          default: break
          }
        }
        return side
      }
      let ours = edit()
      let theirs = random.next(10) == 0 ? ours : edit()
      let history = History(setup: MergeCase(base: base, ours: ours, theirs: theirs), actions: everyProbe)
      if wellFormed(history) { return history }
    }
  }

  static let everyProbe: [MergeProbe] = [.sameEdit(.ours), .sameEdit(.theirs), .alone(.ours), .alone(.theirs), .merge, .counts, .swapped]

  static var fixed: [FixedHistory<MergeCase, MergeProbe>] {
    let base = "#Work a b #Home c"
    func named(_ name: String, _ base: String, ours: String, theirs: String) -> FixedHistory<MergeCase, MergeProbe> {
      let tokens = { (text: String) in text.split(separator: " ").map(String.init) }
      return FixedHistory(name: name, history: History(setup: MergeCase(base: tokens(base), ours: tokens(ours), theirs: tokens(theirs)), actions: everyProbe))
    }
    return [
      named("notes added to different sections both land where they were added", base, ours: "#Work a b mine #Home c", theirs: "#Work a b #Home c theirs"),
      named("notes both sides appended to the same section are both kept", base, ours: "#Work a b #Home c mine", theirs: "#Work a b #Home c theirs"),
      named(
        "a note appended to the last section stays there when the other side adds a section after it", base, ours: "#Work a b #Home c mine",
        theirs: "#Work a b #Home c #Later theirs"),
      named("a done mark on one note and an edit to another both apply", base, ours: "#Work a✓ b #Home c", theirs: "#Work a b,edited #Home c"),
      named("a deletion on one side applies alongside an addition on the other", base, ours: "#Work b #Home c", theirs: "#Work a b #Home c d"),
      named("a note deleted on one side and edited on the other keeps the edit", base, ours: "#Work b #Home c", theirs: "#Work a,edited b #Home c"),
      named("a note edited differently on both sides keeps both versions", base, ours: "#Work a,mine b #Home c", theirs: "#Work a,theirs b #Home c"),
      named("the same edit on both sides appears once", base, ours: "#Work a,same b #Home c", theirs: "#Work a,same b #Home c"),
      named("a note added to a section the other side renamed stays in that section", base, ours: "#Work a b mine #Home c", theirs: "#Job a b #Home c"),
      named("with nothing in common, both sides are kept whole", "", ours: "captured", theirs: base),
      named("without local changes the outside version wins as is", base, ours: base, theirs: "#Home c #Work b a"),
      named("without outside changes the local version wins as is", base, ours: "#Work a b #Home c mine", theirs: base),
      named("each side deleting a different copy of a duplicated note keeps one copy", "x y x", ours: "y x", theirs: "x y"),
      named("a copy of a duplicated note deleted on one side and edited on the other keeps the edit and the untouched copy", "x x", ours: "x", theirs: "x,edited x"),
      named("a note both sides moved appears once, where ours moved it", "A B C D", ours: "B C D A", theirs: "B A C D"),
      named("a note both sides added appears once, where ours added it", "a b", ours: "n a b", theirs: "a b n"),
      named("a new copy of a note survives the other side moving the note to the same place", "a b", ours: "a b a", theirs: "b a"),
    ]
  }

  static var states: [DeclaredState<MergeCase, MergeProbe>] {
    func some(_ name: String, _ test: @escaping ([String], Reading, Reading) -> Bool) -> DeclaredState<MergeCase, MergeProbe> {
      DeclaredState(name: name) { history in
        let merge = history.setup
        guard merge.ours != merge.theirs, let ours = readings(merge.base, merge.ours), let theirs = readings(merge.base, merge.theirs) else { return false }
        return ours.contains { mine in theirs.contains { test(merge.base, mine, $0) } }
      }
    }
    func moved(_ base: [String], _ reading: Reading) -> Set<String> {
      Set(reading.removed.map { base[$0] }).intersection(reading.added.joined())
    }
    return [
      DeclaredState(name: "the base is empty and both sides add") { $0.setup.base.isEmpty && !$0.setup.ours.isEmpty && !$0.setup.theirs.isEmpty },
      DeclaredState(name: "both sides made the same edit") { $0.setup.ours == $0.setup.theirs && $0.setup.ours != $0.setup.base },
      DeclaredState(name: "a side's edit reads as several equally short diffs") { history in
        (readings(history.setup.base, history.setup.ours)?.count ?? 0) > 1
      },
      some("the sides edit different places") { base, mine, yours in
        let touched = { (r: Reading) in Set(r.removed).union(r.added.indices.filter { !r.added[$0].isEmpty }) }
        return !touched(mine).isEmpty && !touched(yours).isEmpty && touched(mine).isDisjoint(with: touched(yours))
      },
      some("both sides add notes and sections at one place") { _, mine, yours in
        mine.added.indices.contains { slot in
          let all = mine.added[slot] + yours.added[slot]
          return !mine.added[slot].isEmpty && !yours.added[slot].isEmpty && all.contains(where: isHeading) && all.contains { !isHeading($0) }
        }
      },
      some("both sides add the same new entry") { base, mine, yours in
        !Set(mine.added.joined()).intersection(yours.added.joined()).subtracting(moved(base, mine)).subtracting(moved(base, yours)).isEmpty
      },
      some("both sides move the same entry") { base, mine, yours in !moved(base, mine).intersection(moved(base, yours)).isEmpty },
      some("one side moves an entry the other adds a new copy of") { base, mine, yours in
        !moved(base, mine).intersection(yours.added.joined()).subtracting(moved(base, yours)).isEmpty
      },
      some("both sides replace one entry differently") { base, mine, yours in
        base.indices.contains { mine.removed.contains($0) && yours.removed.contains($0) && !mine.added[$0].isEmpty && !yours.added[$0].isEmpty && mine.added[$0] != yours.added[$0] }
      },
      some("one side removes an entry the other replaces") { base, mine, yours in
        base.indices.contains { mine.removed.contains($0) && yours.removed.contains($0) && mine.added[$0].isEmpty != yours.added[$0].isEmpty }
      },
      some("both sides remove one entry and add nothing there") { base, mine, yours in
        base.indices.contains { mine.removed.contains($0) && yours.removed.contains($0) && mine.added[$0].isEmpty && yours.added[$0].isEmpty }
      },
      some("the sides remove different copies of a repeated entry") { base, mine, yours in
        Dictionary(grouping: base.indices, by: { base[$0] }).values.contains { copies in
          let (a, b) = (mine.removed.intersection(copies), yours.removed.intersection(copies))
          return copies.count > 1 && !a.isSubset(of: b) && !b.isSubset(of: a)
        }
      },
      some("the sides remove different copies of a repeated entry and replace them differently") { base, mine, yours in
        Dictionary(grouping: base.indices, by: { base[$0] }).values.contains { copies in
          let (a, b) = (mine.removed.intersection(copies), yours.removed.intersection(copies))
          return copies.count > 1 && !a.isSubset(of: b) && !b.isSubset(of: a) && a.union(b).contains { mine.added[$0] != yours.added[$0] }
        }
      },
      some("one side removed more copies of a repeated entry than the other") { base, mine, yours in
        Dictionary(grouping: base.indices, by: { base[$0] }).values.contains { copies in
          mine.removed.intersection(copies).count != yours.removed.intersection(copies).count && !mine.removed.intersection(copies).isEmpty
            && !yours.removed.intersection(copies).isEmpty
        }
      },
    ]
  }

  static var calibrations: [Calibration<MergeOracle>] {
    func corrupt(_ law: MergeLaw, _ wrong: String, _ prefix: String, _ change: @escaping (MergeCase, MergeSight) -> MergeSight) -> Calibration<MergeOracle> {
      Calibration(law: law, wrong: wrong, answer: .trace { history, observed in
        observed.map { $0.checkpoint.contains(prefix) ? Observed(checkpoint: $0.checkpoint, value: change(history.setup, $0.value)) : $0 }
      })
    }
    let base = { (merge: MergeCase, _: MergeSight) in MergeSight.outcome(MergeOutcome(tokens: merge.base, conflicted: false)) }
    return [
      corrupt(.identity, "the base, for an edit both sides made", "same edit", base),
      corrupt(.oneSided, "the base, when only one side changed", "changed", base),
      Calibration(law: .merges, wrong: "theirs taken as ours", answer: .trace { history, observed in
        let swapped = merged(history.setup.base, history.setup.theirs, history.setup.ours)
        return observed.map { $0.checkpoint.hasSuffix(" merge") ? Observed(checkpoint: $0.checkpoint, value: .outcome(swapped)) : $0 }
      }),
      corrupt(.conflict, "a merge that never reports a conflict", " merge") { _, seen in
        guard case .outcome(let outcome) = seen else { return seen }
        return .outcome(MergeOutcome(tokens: outcome.tokens, conflicted: false))
      },
      corrupt(.counts, "a merge that loses every entry", "counts") { _, _ in .counts([:]) },
      corrupt(.commutes, "a merge whose sides do not commute", "swapped") { _, _ in .swapGap("differs") },
    ]
  }

  static func describe(_ merge: MergeCase) -> String {
    "base [\(merge.base.joined(separator: " "))], ours [\(merge.ours.joined(separator: " "))], theirs [\(merge.theirs.joined(separator: " "))]"
  }

  static func show(_ value: MergeSight) -> String {
    switch value {
    case .outcome(let outcome): "[\(outcome.tokens.joined(separator: " "))]\(outcome.conflicted ? " conflicted" : "")"
    case .oneOf(let set): set.map { show(.outcome($0)) }.sorted().joined(separator: " or ")
    case .counts(let counts): counts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " ")
    case .within(let bounds): bounds.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value.lowerBound)...\($0.value.upperBound)" }.joined(separator: " ")
    case .swapGap(let gap): gap.isEmpty ? "the same" : gap
    }
  }
}
