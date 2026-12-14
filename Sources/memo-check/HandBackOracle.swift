import Foundation
import MemoCore

extension HandBackOracle {
  enum HandBackLaw: OracleLaw {
    case pending, landed, previous, retry

    var text: LawText {
      switch self {
      case .pending:
        LawText(
          statement: "The app MEMO last handed the keyboard back to is still on its way for less than a second after the hand-back, and only while MEMO is in front.",
          authority: "HandBack's doc comments ('within a second, and only while MEMO is in front'); 'a hand-back not landed yet is pending while MEMO is in front', 'a second later it is no longer pending'.",
          limits: "Clocks run forward, and no query lands exactly one second after a hand-back, where the doc's 'within a second' says nothing.")
      case .landed:
        LawText(
          statement: "Once any other app than MEMO comes forward the hand-back is no longer on its way; MEMO itself coming forward changes nothing.",
          authority: "appCameForward's doc comment; 'once another app came forward, MEMO in front again does not bring back the old hand-back', 'MEMO itself coming forward keeps the hand-back'.",
          limits: "None beyond pending's.")
      case .previous:
        LawText(
          statement: "The app to give the keyboard back to is the app in front, or, while MEMO is in front, the hand-back still on its way, else none.",
          authority: "previous's doc comment; 'a quick show then returns the keyboard to that app', 'with another app in front, that app is the one to return to', 'and a show then has no app to return to but the one in front'.",
          limits: "None beyond pending's.")
      case .retry:
        LawText(
          statement: "A request for the keyboard repeats only while the window shows, MEMO has not got the keyboard (MEMO in front with this or another of its windows key), and MEMO or an app that was in front when the request started is in front.",
          authority: "ForwardRetry.again's doc comment; 'the app in front at the start still has the keyboard: ask again', 'MEMO is in front but the window is not key yet: ask again', 'the window has the keyboard: stop', 'another app came forward since: stop', 'the window was hidden: stop', 'another of MEMO's windows took the keyboard since: stop'.",
          limits: "A window counts as key only while MEMO is in front, as AppKit routes keys to the active app; no app in front stops the request, as no rival holds the keyboard then.")
      }
    }
  }

  enum HandBackAction {
    case handedBack(to: Int32, atMs: Int)
    case cameForward(Int32)
    case pending(atMs: Int, front: Int32?)
    case previous(atMs: Int, front: Int32?)
    case retry(visible: Bool, isKey: Bool, otherWindowIsKey: Bool, front: Int32?)
  }

  enum HandBackAnswer: Equatable {
    case app(Int32?)
    case again(Bool)
  }

  struct HandBackSetup {
    let me: Int32 = 10
    var rivals: Set<Int32>
  }
}

enum HandBackOracle: Oracle {
  typealias Setup = HandBackSetup
  typealias Action = HandBackAction
  typealias Value = HandBackAnswer
  typealias Law = HandBackLaw

  static let id = "hand-back"
  static let owns = ["Sources/MemoCore/HandBack.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 300
  static let apps: [Int32?] = [10, 20, 30, nil]

  static func model(_ history: Run) -> [Expected<Self>] {
    let me = history.setup.me
    var onItsWay: (app: Int32, atMs: Int)?
    var landed = false
    func pending(_ ms: Int, _ front: Int32?) -> (app: Int32?, law: HandBackLaw) {
      guard let way = onItsWay else { return (nil, landed ? .landed : .pending) }
      return front == me && ms - way.atMs < 1000 ? (way.app, .pending) : (nil, .pending)
    }
    var expected: [Expected<Self>] = []
    for (index, action) in history.actions.enumerated() {
      let checkpoint = Step.action(index)
      switch action {
      case .handedBack(let app, let ms): (onItsWay, landed) = ((app, ms), false)
      case .cameForward(let app):
        if app != me, onItsWay != nil { (onItsWay, landed) = (nil, true) }
      case .pending(let ms, let front):
        let answer = pending(ms, front)
        expected.append(Expected(checkpoint: checkpoint, value: .app(answer.app), law: answer.law))
      case .previous(let ms, let front):
        let answer = front == me ? pending(ms, front) : (front, .previous)
        expected.append(Expected(checkpoint: checkpoint, value: .app(answer.app), law: answer.law))
      case .retry(let visible, let isKey, let otherKey, let front):
        let memoHasKeys = front == me && (isKey || otherKey)
        let contender = front == me || history.setup.rivals.contains { $0 == front }
        expected.append(Expected(checkpoint: checkpoint, value: .again(visible && !memoHasKeys && contender), law: .retry))
      }
    }
    return expected
  }

  static func seconds(_ ms: Int) -> TimeInterval { 100 + Double(ms) / 1000 }

  static func drive(_ history: Run, _ observe: (Step, HandBackAnswer) -> Void) {
    drive(history, now: seconds, forward: { $0.appCameForward($1, me: $2) }, observe)
  }

  static func drive(
    _ history: Run, now: (Int) -> TimeInterval, forward: (inout HandBack, Int32, Int32) -> Void, rivals: Set<Int32>? = nil,
    previous: (HandBack, TimeInterval, Int32?, Int32) -> Int32? = { $0.previous(now: $1, front: $2, me: $3) },
    _ observe: (Step, HandBackAnswer) -> Void
  ) {
    let me = history.setup.me
    var handBack = HandBack()
    for (index, action) in history.actions.enumerated() {
      let checkpoint = Step.action(index)
      switch action {
      case .handedBack(let app, let ms): handBack.handedBack(to: app, at: seconds(ms))
      case .cameForward(let app): forward(&handBack, app, me)
      case .pending(let ms, let front): observe(checkpoint, .app(handBack.pending(now: now(ms), front: front, me: me)))
      case .previous(let ms, let front): observe(checkpoint, .app(previous(handBack, now(ms), front, me)))
      case .retry(let visible, let isKey, let otherKey, let front):
        observe(checkpoint, .again(ForwardRetry.again(
          visible: visible, isKey: isKey, otherWindowIsKey: otherKey, front: front, me: me, rivals: rivals ?? history.setup.rivals)))
      }
    }
  }

  static func wellFormed(_ history: Run) -> Bool {
    var clock = Int.min
    var last: Int?
    for action in history.actions {
      switch action {
      case .handedBack(_, let ms):
        if ms < clock { return false }
        (clock, last) = (ms, ms)
      case .pending(let ms, _), .previous(let ms, _):
        if ms < clock || last.map({ ms - $0 == 1000 }) == true { return false }
        clock = ms
      case .cameForward, .retry: continue
      }
    }
    return true
  }

  static func generate(_ random: inout Lcg) -> Run {
    let rivals = Set([Int32(20), Int32(30)].filter { _ in random.next(2) == 0 })
    var ms = 0
    var last: Int?
    var actions: [HandBackAction] = []
    for _ in 0..<(2 + random.next(10)) {
      ms += [0, 50, 200, 600, 950, 999, 1001, 1050, 1500][random.next(9)]
      if let last, ms - last == 1000 { ms += 1 }
      let front = apps[random.next(apps.count)]
      switch random.next(10) {
      case 0..<3:
        let app = [Int32(20), 30][random.next(2)]
        actions.append(.handedBack(to: app, atMs: ms))
        last = ms
      case 3, 4: actions.append(.cameForward([Int32(10), 20, 30][random.next(3)]))
      case 5, 6: actions.append(.pending(atMs: ms, front: random.next(3) == 0 ? front : 10))
      case 7, 8: actions.append(.previous(atMs: ms, front: random.next(3) == 0 ? front : 10))
      default:
        actions.append(.retry(visible: random.next(5) > 0, isKey: random.next(3) == 0, otherWindowIsKey: random.next(4) == 0, front: front))
      }
    }
    return History(setup: HandBackSetup(rivals: rivals), actions: actions)
  }

  static var fixed: [FixedHistory<HandBackSetup, HandBackAction>] {
    let (me, a, b): (Int32, Int32, Int32) = (10, 20, 30)
    func named(_ name: String, _ actions: [HandBackAction]) -> FixedHistory<HandBackSetup, HandBackAction> {
      FixedHistory(name: name, history: History(setup: HandBackSetup(rivals: [a]), actions: actions))
    }
    func retry(visible: Bool = true, isKey: Bool = false, other: Bool = false, front: Int32?) -> HandBackAction {
      .retry(visible: visible, isKey: isKey, otherWindowIsKey: other, front: front)
    }
    return [
      named("a hand-back not landed yet is pending while MEMO is in front", [.handedBack(to: a, atMs: 0), .pending(atMs: 200, front: me)]),
      named("a quick show then returns the keyboard to that app", [.handedBack(to: a, atMs: 0), .previous(atMs: 200, front: me)]),
      named("a second later it is no longer pending", [.handedBack(to: a, atMs: 0), .pending(atMs: 1100, front: me)]),
      named("with another app in front, that app is the one to return to", [.handedBack(to: a, atMs: 0), .previous(atMs: 200, front: b)]),
      named(
        "once another app came forward, MEMO in front again does not bring back the old hand-back, and a show then has no app to return to",
        [.handedBack(to: a, atMs: 0), .cameForward(a), .cameForward(b), .pending(atMs: 500, front: me), .previous(atMs: 500, front: me)]),
      named("MEMO itself coming forward keeps the hand-back", [.handedBack(to: a, atMs: 0), .cameForward(me), .pending(atMs: 300, front: me)]),
      named("the app in front at the start still has the keyboard: ask again", [retry(front: a)]),
      named("MEMO is in front but the window is not key yet: ask again", [retry(front: me)]),
      named("the window has the keyboard: stop", [retry(isKey: true, front: me)]),
      named("another app came forward since: stop", [retry(front: b)]),
      named("the window was hidden: stop", [retry(visible: false, front: a)]),
      named("another of MEMO's windows took the keyboard since, such as the drawing window: stop", [retry(other: true, front: me)]),
    ]
  }

  static var states: [DeclaredState<HandBackSetup, HandBackAction>] {
    func some(_ name: String, _ test: @escaping (_ wayMs: Int?, _ landed: Bool, _ action: HandBackAction) -> Bool) -> DeclaredState<HandBackSetup, HandBackAction> {
      DeclaredState(name: name) { history in
        var way: Int?
        var landed = false
        for action in history.actions {
          if test(way, landed, action) { return true }
          switch action {
          case .handedBack(_, let ms): (way, landed) = (ms, false)
          case .cameForward(let app): if app != history.setup.me, way != nil { (way, landed) = (nil, true) }
          default: continue
          }
        }
        return false
      }
    }
    func retry(_ name: String, _ test: @escaping (Bool, Bool, Bool, Int32?, Set<Int32>) -> Bool) -> DeclaredState<HandBackSetup, HandBackAction> {
      DeclaredState(name: name) { history in
        history.actions.contains { if case .retry(let v, let k, let o, let f) = $0 { test(v, k, o, f, history.setup.rivals) } else { false } }
      }
    }
    return [
      some("a hand-back is pending just under a second later") { way, _, action in
        if case .pending(let ms, 10) = action, let way { ms - way == 999 } else { false }
      },
      some("a hand-back has passed just over a second later") { way, _, action in
        if case .pending(let ms, 10) = action, let way { ms - way == 1001 } else { false }
      },
      some("a hand-back is asked for with another app in front") { way, _, action in
        if case .pending(_, let front) = action { way != nil && front != 10 } else { false }
      },
      some("MEMO in front again after the hand-back landed") { _, landed, action in
        if case .previous(_, 10) = action { landed } else { false }
      },
      some("a quick show returns to the hand-back") { way, _, action in
        if case .previous(let ms, 10) = action, let way { ms - way < 1000 } else { false }
      },
      some("a show with another app in front during a hand-back") { way, _, action in
        if case .previous(_, let front?) = action { way != nil && front != 10 } else { false }
      },
      some("a show with no app in front") { _, _, action in if case .previous(_, nil) = action { true } else { false } },
      some("MEMO comes forward during a hand-back") { way, _, action in if case .cameForward(10) = action { way != nil } else { false } },
      retry("the request repeats for a rival in front") { v, _, _, f, rivals in v && f.map(rivals.contains) == true },
      retry("the request stops for another app in front") { v, _, _, f, rivals in v && f != nil && f != 10 && !rivals.contains(f!) },
      retry("the request repeats with this window key but another app in front") { v, k, _, f, rivals in v && k && f.map(rivals.contains) == true },
      retry("the request stops once another of MEMO's windows is key") { v, k, o, f, _ in v && !k && o && f == 10 },
      retry("the request stops with no app in front") { v, _, _, f, _ in v && f == nil },
      retry("the request stops once the window hides") { v, _, _, f, _ in !v && f == 10 },
    ]
  }

  static var calibrations: [Calibration<HandBackOracle>] {
    let forward = { (handBack: inout HandBack, app: Int32, me: Int32) in handBack.appCameForward(app, me: me) }
    return [
      Calibration(law: .pending, wrong: "a hand-back pending for one and a half seconds", answer: .driver { history, _, observe in
        drive(history, now: { seconds($0) - 0.5 }, forward: forward, observe)
      }),
      Calibration(law: .landed, wrong: "a hand-back that never hears other apps come forward", answer: .driver { history, _, observe in
        drive(history, now: seconds, forward: { _, _, _ in }, observe)
      }),
      Calibration(law: .previous, wrong: "a show that returns to the hand-back whatever app is in front", answer: .driver { history, _, observe in
        drive(history, now: seconds, forward: forward, previous: { handBack, now, front, me in front == me ? handBack.pending(now: now, front: me, me: me) : handBack.pending(now: now, front: me, me: me) ?? front }, observe)
      }),
      Calibration(law: .retry, wrong: "a request that repeats for no rival", answer: .driver { history, _, observe in
        drive(history, now: seconds, forward: forward, rivals: [], observe)
      }),
    ]
  }
}
