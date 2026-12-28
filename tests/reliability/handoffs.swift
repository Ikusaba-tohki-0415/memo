import Foundation

/// When MEMO handed each question to URLSession, and when its first reply came, by this process's own monotonic clock.
/// The stand-ins for URLSession report here, so MEMO's files are timed as they are. It keeps nothing until `watch`, so a
/// run that times no handoffs does not pay for them.
final class Handoffs: @unchecked Sendable {
  struct Handoff {
    /// As MEMO called URLSession, before the request went any further.
    let began: ContinuousClock.Instant
    /// As the request's resume() returned. Nil when it never did, or for the async calls, which hide it.
    var ended: ContinuousClock.Instant?
    /// Whether the task that handed it over was cancelled at either moment.
    var isCancelled: Bool
  }

  /// Where the driver can hold a retry that is on its way to URLSession.
  enum Hold { case atEntry, atSession }

  static let shared = Handoffs()
  private let lock = NSLock()
  private var isWatching = false
  private var handed: [Int: [Handoff]] = [:]
  private var replied: Set<Int> = []
  private var ended: Set<Int> = []

  func watch() { lock.withLock { isWatching = true } }

  /// Notes that a handoff has begun, and returns what to call once its resume() has returned.
  func note(_ request: URLRequest) -> @Sendable () -> Void {
    let handoff = Handoff(began: .now, isCancelled: Task.isCancelled)
    guard lock.withLock({ isWatching }), let number = Self.number(in: request) else { return {} }
    let index = lock.withLock {
      handed[number, default: []].append(handoff)
      return handed[number, default: []].count - 1
    }
    return {
      let (now, isCancelled) = (ContinuousClock.now, Task.isCancelled)
      self.lock.withLock {
        guard var handoffs = self.handed[number], handoffs.indices.contains(index) else { return }
        handoffs[index].ended = now
        handoffs[index].isCancelled = handoffs[index].isCancelled || isCancelled
        self.handed[number] = handoffs
      }
    }
  }

  func noteReply(to request: URLRequest) {
    guard lock.withLock({ isWatching }), let number = Self.number(in: request) else { return }
    lock.withLock { _ = replied.insert(number) }
  }

  /// Called when all MEMO's work for a question is over, whether it was given up on or not.
  func noteEnd(of number: Int) { lock.withLock { if isWatching { ended.insert(number) } } }

  /// Waits for the first reply to `number`, and false when none comes in ten seconds.
  func firstReply(to number: Int) async -> Bool { await soon { self.replied.contains(number) } }
  func end(of number: Int) async -> Bool { await soon { self.ended.contains(number) } }

  private func soon(_ isSo: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !lock.withLock(isSo) {
      guard ContinuousClock.now < deadline else { return false }
      try? await Task.sleep(for: .microseconds(200))
    }
    return true
  }

  private var next: Hold?
  private var held: Hold?
  private var entering: CheckedContinuation<Void, Never>?
  private let goOn = DispatchSemaphore(value: 0)

  /// Holds MEMO the next time it gets to `place`, as if the system had put it aside there. Only one worker may ask.
  func holdNext(_ place: Hold) { lock.withLock { (next, held) = (place, nil) } }
  func isHeld(_ place: Hold) async -> Bool { await soon { self.held == place } }

  /// Called first thing in the closure GeminiClient gives Gemini.answer, by the copy that run.sh makes for the entered
  /// mode. It keeps the retry there, past Gemini.answer's own look at the cancellation, until `letIn`.
  func enter() async {
    await withCheckedContinuation { continuation in
      let holds = lock.withLock {
        guard next == .atEntry else { return false }
        (next, held, entering) = (nil, .atEntry, continuation)
        return true
      }
      if !holds { continuation.resume() }
    }
  }

  func letIn() {
    lock.withLock {
      defer { entering = nil }
      return entering
    }?.resume()
  }

  /// Called for each use of `URLSession.shared`, the last thing MEMO does before a handoff. It goes on after `letGo`, or
  /// by itself after 200 ms, since `startOver` cannot run, or does not return, while a MEMO that serializes the two
  /// starts a request.
  func passSession() {
    let holds = lock.withLock {
      guard next == .atSession else { return false }
      (next, held) = (nil, .atSession)
      return true
    }
    if holds { _ = goOn.wait(timeout: .now() + 0.2) }
  }

  func letGo() { goOn.signal() }
  /// Takes back a `letGo` that nobody waited for.
  func reset() { _ = goOn.wait(timeout: .now()) }

  /// The handoffs of a question that is over, which it then forgets, with those of the question asked in its place.
  func take(_ number: Int) -> [Handoff] {
    lock.withLock {
      for number in [number, number + 1] { (_, _) = (replied.remove(number), ended.remove(number)) }
      handed[number + 1] = nil
      return handed.removeValue(forKey: number) ?? []
    }
  }

  private static func number(in request: URLRequest) -> Int? {
    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    guard let start = body.range(of: "case ", options: .backwards) else { return nil }
    return Int(body[start.upperBound...].prefix { $0.isNumber })
  }
}
