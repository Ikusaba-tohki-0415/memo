import Foundation
import MemoCore

/// A clock that jumps to the end of every sleep, so a check reads how long MEMO waited without waiting itself. It can
/// wake later than asked, as after a Mac's sleep, and do something as it wakes.
private final class JumpingClock: Clock, @unchecked Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (left: Instant, right: Instant) -> Bool { left.offset < right.offset }
  }

  private(set) var now = Instant(offset: .zero)
  var oversleeps = Swift.Duration.zero
  var onWake: () -> Void = {}
  let minimumResolution = Swift.Duration.zero
  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    try Task.checkCancellation()
    now = max(now, deadline).advanced(by: oversleeps)
    onWake()
  }
  func pass(_ duration: Duration) { now = now.advanced(by: duration) }
}

private enum Exchange {
  case reply(Int, String, retryAfter: String? = nil)
  case lost(URLError.Code, after: Duration = .zero, because: [String: any Sendable] = [:])
}

private struct Asked: Equatable {
  var result: Result<String, ChatFailure>
  /// When each request started, counted from the first.
  var at: [Duration]
}

/// What asking comes to when the network and Gemini do `script`, the last of it for ever.
private func asked(_ script: [Exchange], oversleeping: Duration = .zero) -> Asked {
  waiting {
    let clock = JumpingClock()
    clock.oversleeps = oversleeping
    var at: [Duration] = []
    let result = await Gemini.answer(clock: clock) {
      at.append(clock.now.offset)
      switch script[min(at.count, script.count) - 1] {
      case .reply(let status, let body, let retryAfter): return (status, Data(body.utf8), retryAfter)
      case .lost(let code, let after, let reason):
        clock.pass(after)
        throw URLError(code, userInfo: reason.merging([NSLocalizedDescriptionKey: "lost"]) { $1 })
      }
    }
    return Asked(result: result, at: at)
  }.value
}

func checkGeminiAnswer() {
  func fixture(_ name: String, _ status: Int) -> Exchange { .reply(status, repoFile("tests/fixtures/gemini/\(name).json")) }
  func quota(_ id: String, _ delay: String) -> Exchange {
    .reply(
      429, #"{"error":{"code":429,"message":"quota","details":[{"violations":[{"quotaId":"\#(id)"}]},{"retryDelay":"\#(delay)"}]}}"#)
  }
  let minute = "GenerateRequestsPerMinutePerProjectPerModel-FreeTier"
  let day = "GenerateRequestsPerDayPerProjectPerModel-FreeTier"
  let busy = fixture("busy-503", 503)
  let answer = fixture("two-turn", 200)
  let answered = Result<String, ChatFailure>.success("「高齢化に伴い、生産年齢人口は逓減している。」")

  expectEqual(asked([answer]), Asked(result: answered, at: [.zero]), "an answer takes one request")
  expectEqual(asked([busy, answer]), Asked(result: answered, at: [.zero, .seconds(1)]), "a busy Gemini is asked again a second later")
  expectEqual(
    asked([busy, .lost(.secureConnectionFailed), .reply(502, "<html>"), .lost(.networkConnectionLost), answer]),
    Asked(result: answered, at: [0, 1, 3, 7, 15].map { .seconds($0) }), "failures of different kinds in a row are waited out, each longer")
  expectEqual(
    asked([busy]), Asked(result: .failure(.busy), at: [0, 1, 3, 7, 15].map { .seconds($0) }), "a Gemini that stays busy is asked five times, then shown busy")

  for status in [408, 500, 502, 503, 504] {
    expectEqual(asked([.reply(status, ""), answer]).result, answered, "an HTTP \(status) is asked again")
  }
  for status in [400, 401, 402, 403, 404, 501] {
    expectEqual(asked([.reply(status, ""), answer]).at.count, 1, "an HTTP \(status) is shown at once")
  }
  expectEqual(asked([fixture("bad-key-400", 400), answer]), Asked(result: .failure(.badKey), at: [.zero]), "a refused key is shown at once")
  expectEqual(
    asked([fixture("blocked-safety-constructed", 200), answer]), Asked(result: .failure(.blocked("SAFETY")), at: [.zero]),
    "a blocked answer is not asked for again")

  for code in [
    URLError.Code.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet,
    .secureConnectionFailed,
  ] {
    expectEqual(asked([.lost(code), answer]).result, answered, "a lost request (\(code.rawValue)) is sent again")
  }
  for code in [
    URLError.Code.serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
    .clientCertificateRejected, .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection, .badURL, .cancelled,
  ] {
    expectEqual(asked([.lost(code), answer]), Asked(result: .failure(.network("lost")), at: [.zero]), "a refused connection (\(code.rawValue)) is shown at once")
  }

  expectEqual(
    asked([quota(minute, "12.5s"), answer]), Asked(result: answered, at: [.zero, .seconds(12.5)]),
    "a per-minute quota is waited out for as long as Gemini says")
  expectEqual(asked([quota(minute, "0.2s"), answer]).at, [.zero, .seconds(1)], "and for no less than the usual pause")
  let spent = Asked(result: .failure(.rateLimited), at: [.zero])
  expectEqual(asked([fixture("rate-limited-429", 429), answer]), spent, "the real daily-limit 429 is shown at once")
  expectEqual(asked([quota(day, "34s"), answer]), spent, "a daily quota is shown at once even when it names a short wait")
  expectEqual(asked([quota(minute, "63s"), answer]), spent, "a quota that frees after more than a minute is shown at once")
  expectEqual(asked([.reply(429, #"{"error":{"message":"exhausted"}}"#), answer]), spent, "a 429 that names no wait is shown at once")
  for delay in ["infs", "nans", "1e400s", "-5s", "5", "5m", "soon", ""] {
    expectEqual(asked([quota(minute, delay), answer]), spent, "a 429 whose wait is \(delay.debugDescription) is shown at once")
  }

  let busyFor = { (delay: String) in Exchange.reply(503, #"{"error":{"message":"busy","details":[{"retryDelay":"\#(delay)"}]}}"#) }
  expectEqual(asked([busyFor("20s"), answer]), Asked(result: answered, at: [.zero, .seconds(20)]), "a busy Gemini that names a wait gets it")
  expectEqual(asked([busyFor("90s"), answer]), Asked(result: .failure(.busy), at: [.zero]), "one that names more than a minute shows busy at once")
  for status in [408, 500, 502, 503, 504, 429] {
    expectEqual(
      asked([.reply(status, "", retryAfter: "7"), answer]), Asked(result: answered, at: [.zero, .seconds(7)]), "an HTTP \(status)'s Retry-After is waited out")
  }
  expectEqual(asked([.reply(503, "", retryAfter: "0"), answer]).at, [.zero, .seconds(1)], "and is no shorter than the usual pause")
  expectEqual(asked([.reply(503, "", retryAfter: "3600"), answer]), Asked(result: .failure(.busy), at: [.zero]), "nor is an hour waited out")
  expectEqual(asked([.reply(503, "", retryAfter: "soon"), answer]).at, [.zero, .seconds(1)], "a Retry-After nobody can read is left aside")
  expectEqual(
    asked([.reply(503, #"{"error":{"message":"busy","details":[{"retryDelay":"5s"}]}}"#, retryAfter: "9"), answer]).at, [.zero, .seconds(9)],
    "of two waits the longer counts")
  let format = DateFormatter()
  format.locale = Locale(identifier: "en_US_POSIX")
  format.timeZone = TimeZone(identifier: "GMT")
  format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
  let dated = asked([.reply(503, "", retryAfter: format.string(from: Date(timeIntervalSinceNow: 30))), answer]).at
  check(dated.count == 2 && dated[1] > .seconds(27) && dated[1] <= .seconds(30), "a Retry-After that is a date is waited for (\(dated))")
  expectEqual(
    asked([.reply(429, #"{"error":{"message":"q","details":[{"violations":[{"quotaId":"\#(day)"}]}]}}"#, retryAfter: "5"), answer]), spent,
    "a daily quota is shown at once whatever its Retry-After")

  for (code, what) in [(-9807, "chain"), (-9813, "root"), (-9814, "date"), (-9843, "name")] {
    let refused = Asked(result: .failure(.network("lost")), at: [.zero])
    expectEqual(
      asked([.lost(.secureConnectionFailed, because: ["_kCFStreamErrorCodeKey": code]), answer]), refused,
      "a TLS failure over a certificate's \(what) is shown at once")
    let inner = NSError(domain: "kCFErrorDomainCFNetwork", code: -1200, userInfo: ["_kCFStreamErrorCodeKey": code])
    expectEqual(
      asked([.lost(.secureConnectionFailed, because: [NSUnderlyingErrorKey: inner]), answer]), refused, "and so is one that says so a layer down (\(what))")
  }
  expectEqual(
    asked([.lost(.secureConnectionFailed, because: ["_kCFStreamErrorCodeKey": -9806]), answer]).result, answered,
    "a TLS connection the other side dropped is asked for again")

  let slowMinute = [Exchange.lost(.networkConnectionLost, after: .milliseconds(500)), quota(minute, "60s"), answer]
  expectEqual(asked(slowMinute).at, [.zero, .seconds(1.5), .seconds(61.5)], "a wait of a whole minute is kept even when a second has gone by")
  expectEqual(
    asked([busy, answer], oversleeping: .seconds(20)), Asked(result: answered, at: [.zero, .seconds(21)]), "a pause slept through within the minute goes on")
  expectEqual(
    asked([busy, answer], oversleeping: .seconds(3600)), Asked(result: .failure(.busy), at: [.zero]),
    "a Mac that wakes after the minute shows the failure and sends nothing")
  expectEqual(
    asked([.lost(.networkConnectionLost, after: .seconds(3600)), answer]), Asked(result: .failure(.network("lost")), at: [.zero]),
    "nor does one that slept through the reply")

  expectEqual(
    asked([.lost(.timedOut, after: .seconds(30))]), Asked(result: .failure(.network("lost")), at: [.zero, .seconds(31)]),
    "requests that time out are not sent later than a minute after the first")
  expectEqual(asked([quota(minute, "40s")]).at, [.zero, .seconds(40)], "nor are those a quota holds back")

  func requests(cancelledBefore early: Bool) -> Int {
    waiting {
      await Task {
        var count = 0
        if early { withUnsafeCurrentTask { $0?.cancel() } }
        _ = await Gemini.answer(clock: JumpingClock()) {
          count += 1
          withUnsafeCurrentTask { $0?.cancel() }
          return (503, Data(), nil)
        }
        return count
      }.value
    }.value
  }
  let atTheBrink = waiting {
    await Task {
      let clock = JumpingClock()
      clock.onWake = { withUnsafeCurrentTask { $0?.cancel() } }
      var count = 0
      _ = await Gemini.answer(clock: clock) {
        count += 1
        return (503, Data(), nil)
      }
      return count
    }.value
  }.value
  let hopeless = waiting {
    let clock = JumpingClock()
    _ = await Gemini.answer(clock: clock) { (503, Data(), "3600") }
    return clock.now.offset
  }.value
  expectEqual(hopeless, .zero, "a wait past the minute is not begun, so its failure shows with no delay")
  expectEqual(atTheBrink, 1, "one whose conversation goes just as its pause ends is not sent again")
  expectEqual(requests(cancelledBefore: false), 1, "once its conversation is gone, a question is not asked again")
  expectEqual(requests(cancelledBefore: true), 0, "and one whose conversation went before it was sent is never sent")
}
