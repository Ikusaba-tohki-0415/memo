import Foundation
import MemoCore

enum OwnerTiming {
  static let maxHold: TimeInterval = 0.25
  static let maxGap: TimeInterval = 0.35
  static let maxSkew: TimeInterval = 0.3
}

enum TapView {
  case press(at: TimeInterval, alone: Bool)
  case release(at: TimeInterval)
  case interruption
  case ignored
}

enum TapMiss: Hashable { case interrupted, notAlone, slowHold, lateSecond, tapUsed, noPair }

struct TapJudgement {
  let pair: (firstDown: Int, firstUp: Int, secondDown: Int)?
  let misses: Set<TapMiss>
  var fires: Bool { misses.isEmpty }
}

func judgeTaps(_ views: [TapView], maxHold: TimeInterval, maxGap: TimeInterval) -> [Int: TapJudgement] {
  func watchedBefore(_ index: Int) -> (index: Int, interrupted: Bool)? {
    var interrupted = false
    for earlier in stride(from: index - 1, through: 0, by: -1) {
      switch views[earlier] {
      case .press, .release: return (earlier, interrupted)
      case .interruption: interrupted = true
      case .ignored: continue
      }
    }
    return nil
  }
  var judged: [Int: TapJudgement] = [:]
  for (index, view) in views.enumerated() {
    guard case .release(let secondUp) = view else { continue }
    guard let p2 = watchedBefore(index), case .press(let secondDown, let secondAlone) = views[p2.index],
      let r1 = watchedBefore(p2.index), case .release(let firstUp) = views[r1.index],
      let p1 = watchedBefore(r1.index), case .press(let firstDown, let firstAlone) = views[p1.index]
    else {
      judged[index] = TapJudgement(pair: nil, misses: [.noPair])
      continue
    }
    var misses = Set<TapMiss>()
    if p1.interrupted || r1.interrupted || p2.interrupted { misses.insert(.interrupted) }
    if !firstAlone || !secondAlone { misses.insert(.notAlone) }
    if firstUp - firstDown > maxHold || secondUp - secondDown > maxHold { misses.insert(.slowHold) }
    if secondDown - firstUp > maxGap { misses.insert(.lateSecond) }
    if judged[r1.index]?.fires == true { misses.insert(.tapUsed) }
    judged[index] = TapJudgement(pair: (p1.index, r1.index, p2.index), misses: misses)
  }
  return judged
}

enum ChordView {
  case shifts(left: Bool, right: Bool, at: TimeInterval, others: Set<Modifier>)
  case interruption
  case ignored
}

enum ChordMiss: Hashable { case late, interrupted, otherModifier, again }

struct ChordJudgement {
  let firstPress: Int
  let misses: Set<ChordMiss>
  let withCommand: Bool
  var fires: Bool { misses.isEmpty }
}

func judgeChords(_ views: [ChordView], maxSkew: TimeInterval) -> [Int: ChordJudgement] {
  var first: (index: Int, time: TimeInterval)?
  var spoiled = Set<ChordMiss>()
  var bothSeen = false
  var judged: [Int: ChordJudgement] = [:]
  for (index, view) in views.enumerated() {
    switch view {
    case .ignored: continue
    case .interruption: if first != nil && !bothSeen { spoiled.insert(.interrupted) }
    case .shifts(let left, let right, let time, let others):
      guard left || right else {
        (first, spoiled, bothSeen) = (nil, [], false)
        continue
      }
      let start = first ?? (index, time)
      first = start
      if !bothSeen && !others.isSubset(of: [.command]) { spoiled.insert(.otherModifier) }
      guard left && right else { continue }
      var misses: Set<ChordMiss> = bothSeen ? [.again] : spoiled
      if !bothSeen && time - start.time > maxSkew { misses.insert(.late) }
      bothSeen = true
      judged[index] = ChordJudgement(firstPress: start.index, misses: misses, withCommand: others.contains(.command))
    }
  }
  return judged
}
