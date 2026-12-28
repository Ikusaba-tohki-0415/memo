import Foundation
import MemoCore
import MemoEvents
import Observation

/// What the driver was asked to do: driver FIRST COUNT WORKERS TURNS PORT SCHEME MODE, and HANDOFF_WINDOW.
struct Options {
  let first, count, workers, turns: Int
  let port, scheme, mode: String
  /// The microseconds after the first reply between which handoff mode starts over.
  let window: Range<Int>

  /// Nil when an argument is missing, is not a number where one belongs, or leaves nothing to do.
  init?(arguments: [String], window: String?) {
    let numbers = arguments.prefix(4).compactMap { Int($0) }
    guard arguments.count == 7, numbers.count == 4, numbers[0] >= 0, numbers[1] >= 0, numbers[2] > 0, numbers[3] > 0,
      (UInt16(arguments[4]) ?? 0) > 0, ["http", "https"].contains(arguments[5])
    else { return nil }
    let ends = (window ?? "900000 1050000").split(separator: " ", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
    guard ends.count == 2, ends[0] >= 0, ends[0] < ends[1], ends[1] <= 60_000_000 else { return nil }
    (first, count, workers, turns) = (numbers[0], numbers[1], numbers[2], numbers[3])
    (port, scheme, mode) = (arguments[4], arguments[5], arguments[6])
    self.window = ends[0]..<ends[1]
  }

  /// Whether every other question is given up on, and its handoffs to URLSession are timed.
  var givesUp: Bool { ["cancel", "handoff", "interrupted", "entered"].contains(mode) }
}

/// Asks questions the way the Ask panel does, through AskModel and GeminiClient, and prints what the conversation shows
/// for each.
@main
@MainActor
struct Driver {
  static let options: Options = {
    let environment = ProcessInfo.processInfo.environment
    guard let options = Options(arguments: Array(CommandLine.arguments.dropFirst()), window: environment["HANDOFF_WINDOW"]) else {
      FileHandle.standardError.write(
        Data("driver FIRST COUNT WORKERS TURNS PORT http|https MODE, with HANDOFF_WINDOW as two rising numbers of microseconds\n".utf8))
      exit(2)
    }
    return options
  }()
  static let (first, count, workers, turns) = (options.first, options.count, options.workers, options.turns)
  static let (port, scheme, mode) = (options.port, options.scheme, options.mode)
  static var next = first
  static var finished = 0
  static let started = ContinuousClock.now
  /// Longer than the late answer takes (2 s) and than the pause a cancelled question may still be in (2 s).
  static let timeForALateAnswer = Duration.seconds(4)

  nonisolated static func base(of conversation: Conversation, scheme: String, port: String, mode: String) -> URL {
    var address = URLComponents()
    (address.scheme, address.port) = (scheme, Int(port))
    guard scheme == "https", !mode.hasPrefix("only-") else {
      address.host = "127.0.0.1"
      return address.url ?? URL(filePath: "/")
    }
    let number = number(of: conversation)
    address.host = "\(number % 3 == 0 || mode == "stall" ? "c\(number)" : "api").memo.localhost"
    return address.url ?? URL(filePath: "/")
  }

  nonisolated static func number(of conversation: Conversation) -> Int {
    guard let asked = conversation.messages.last?.text, let number = Int(asked.dropFirst(5).prefix { $0.isNumber }) else {
      preconditionFailure("a question without its case number")
    }
    return number
  }

  static func main() async {
    _ = started
    if mode.hasPrefix("only-") {
      let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appending(path: "events")
      Events.start(EventLog(folder: folder, version: "reliability"))
    }
    if options.givesUp { Handoffs.shared.watch() }
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<workers { group.addTask { await work() } }
    }
    Events.end()
    fflush(nil)
    // Not exit(), whose cleanup of OpenSSL can crash a request that was given up on and is still under way.
    _exit(0)
  }

  static func work() async {
    let (scheme, port, mode) = (scheme, port, mode)
    while next < first + count {
      let opening = next
      next += turns
      let model = AskModel { conversation in
        let base = base(of: conversation, scheme: scheme, port: port, mode: mode)
        defer { Handoffs.shared.noteEnd(of: number(of: conversation)) }
        #if BASELINE
        setenv("MEMO_GEMINI_URL", base.absoluteString, 1)
        return await GeminiClient.send(conversation)
        #else
        return await GeminiClient.send(conversation, base: base)
        #endif
      }
      if options.givesUp {
        await giveUp(opening, model)
        continue
      }
      model.startOver(quote: opening / 4 % 3 == 0 ? Quote(text: "選択 \(opening): 限界効用は逓減する。", app: "Safari") : nil)
      for number in opening..<min(opening + turns, first + count) { await ask(number, model) }
    }
  }

  /// Asks `number`, starts over while it is still unanswered, and asks the next one in the new conversation. When it
  /// starts over depends on the mode: "cancel" goes by the time since the question, "handoff" by the time since its first
  /// reply, a 503 whose retry is due at 1000 ms, "interrupted" waits until the retry is held just before its handoff, and
  /// "entered" until it is held as it enters GeminiClient's closure, where it stays until startOver has returned.
  ///
  /// Once the old question's work is over it prints, in nanoseconds after startOver returned, when that call began and
  /// when each request was handed to URLSession, as "began/ended", the end left out when it was not seen, with "!" after
  /// one whose task was cancelled by then. The last number is the wall clock as startOver returned, for the server's log.
  static func giveUp(_ number: Int, _ model: AskModel) async {
    func fail(_ what: String) { print("\(number)\t0\t0\tnever \(what)\t") }
    model.send("case \(number): 逓減の意味は？")
    switch mode {
    case "cancel":
      // plan.py's requests_before_cancel says how many requests each wait allows.
      let brink = 990 + number / 8 % 21
      try? await Task.sleep(for: .milliseconds([500, 1500, brink, brink][number / 2 % 4]), tolerance: .zero)
    case "handoff":
      guard await Handoffs.shared.firstReply(to: number) else { return fail("replied to") }
      try? await Task.sleep(for: .microseconds(options.window.lowerBound + number / 2 * 7919 % options.window.count), tolerance: .zero)
    default:
      guard await Handoffs.shared.firstReply(to: number) else { return fail("replied to") }
      let place: Handoffs.Hold = mode == "entered" ? .atEntry : .atSession
      Handoffs.shared.holdNext(place)
      guard await Handoffs.shared.isHeld(place) else { return fail("held") }
    }
    let began = ContinuousClock.now
    model.startOver(quote: nil)
    let returned = ContinuousClock.now
    if mode == "interrupted" { Handoffs.shared.letGo() }
    if mode == "entered" { Handoffs.shared.letIn() }
    let wall = Int(Date().timeIntervalSince1970 * 1000)
    await ask(number + 1, model)
    if mode == "cancel" { try? await Task.sleep(for: timeForALateAnswer) }
    guard await Handoffs.shared.end(of: number) else { return fail("ended") }
    // What ask typed while the new question was waiting. Nothing of the old one may clear it.
    guard model.draft == "twice" else { return fail("left the new draft alone") }
    Handoffs.shared.reset()
    func after(_ instant: ContinuousClock.Instant) -> Int {
      let past = (instant - returned).components
      return Int(past.seconds) * 1_000_000_000 + Int(past.attoseconds / 1_000_000_000)
    }
    let handed = Handoffs.shared.take(number).map { "\(after($0.began))/\($0.ended.map { "\(after($0))" } ?? "")\($0.isCancelled ? "!" : "")" }.joined(separator: ",")
    print("\(number)\t0\t\(model.conversation.messages.count)\tgiven up\t\(after(began)) \(handed) \(wall)")
  }

  static func ask(_ number: Int, _ model: AskModel) async {
    let before = ContinuousClock.now
    model.draft = "case \(number): 逓減の意味は？"
    model.submit()
    // Pressed again while the answer is awaited. The server logs a question with no case number, and the judge fails it.
    model.draft = "twice"
    model.submit()
    model.send("twice")
    while model.isWaiting {
      await withCheckedContinuation { continuation in
        withObservationTracking { _ = model.isWaiting } onChange: { continuation.resume() }
      }
      await Task.yield()
    }
    let elapsed = ContinuousClock.now - before
    let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    let shown: String
    switch model.conversation.reply {
    case .idle: shown = "answer\t\(model.conversation.messages.last?.text ?? "")"
    case .waiting: shown = "waiting\t"
    case .failed(let failure): shown = "failed\t\(failure)"
    }
    print("\(number)\t\(ms)\t\(model.conversation.messages.count)\t\(shown.replacingOccurrences(of: "\n", with: " "))")
    finished += 1
    if finished % 100 == 0 { fflush(nil) }
    if finished % 10_000 == 0 {
      let seconds = (ContinuousClock.now - started).components.seconds
      FileHandle.standardError.write(Data("\(finished) of \(count) cases, \(seconds) s\n".utf8))
    }
  }
}
