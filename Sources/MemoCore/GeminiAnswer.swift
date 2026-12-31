import Foundation

extension Gemini {
  /// What came back for one request.
  public typealias Received = (status: Int, body: Data, retryAfter: String?)

  /// The waits before the second to the fifth request for one answer, as long as those of Google's own SDKs.
  static let pauses: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
  /// No request for an answer starts later than this after the first. A per-minute quota is free again within it, and a
  /// third request after two that timed out is not.
  static let window: Duration = .seconds(62)

  /// The answer that `exchange`, one request and its reply, brings, or the last failure once asking again cannot help.
  /// Requests go one after another, and `exchange` is not called for a task found cancelled. The task can be cancelled
  /// between that and the request, so `exchange` starts it with `startedUnlessCancelled`.
  /// Gemini keeps nothing between requests, so one whose reply was lost can be sent again.
  public static func answer<C: Clock>(
    clock: C = ContinuousClock(), exchange: () async throws -> Received
  ) async -> Result<String, ChatFailure> where C.Duration == Duration {
    let start = clock.now
    var pauses = pauses[...]
    while true {
      let result: Result<String, ChatFailure>
      let wait: Duration?
      do {
        // Also ends a pause that cancelling cut short.
        try Task.checkCancellation()
        let received = try await exchange()
        (result, wait) = (parse(status: received.status, body: received.body), retryWait(received))
      } catch {
        (result, wait) = (.failure(.network(error.localizedDescription)), retryWait(after: error))
      }
      guard let wait, let pause = pauses.popFirst() else { return result }
      let next = clock.now.advanced(by: max(pause, wait))
      guard start.duration(to: next) <= window else { return result }
      try? await clock.sleep(until: next, tolerance: nil)
      // A Mac can sleep through the pause.
      guard start.duration(to: clock.now) <= window else { return result }
    }
  }

  /// The least time to wait before asking again after a reply that is not an answer, or nil when that cannot help.
  static func retryWait(_ received: Received) -> Duration? {
    let details = (try? JSONDecoder().decode(ErrorReply.self, from: received.body))?.error.details ?? []
    let inBody = details.lazy.compactMap(\.retryDelay).first.flatMap { $0.hasSuffix("s") ? seconds($0.dropLast()) : nil }
    let inHeader = received.retryAfter.flatMap { seconds($0) ?? time(until: $0) }
    let named = [inBody, inHeader].compactMap { $0 }.max()
    switch received.status {
    case 408, 500, 502, 503, 504: return named ?? .zero
    case 429:
      // Gemini can name a wait of under a minute even when the daily quota is used up.
      let isDaily = details.contains { $0.violations?.contains { $0.quotaId?.contains("PerDay") == true } == true }
      return isDaily ? nil : named
    default: return nil
    }
  }

  private static func seconds(_ text: some StringProtocol) -> Duration? {
    guard let value = Double(text), value.isFinite, value >= 0 else { return nil }
    return .seconds(min(value, 86_400))
  }

  /// The time until an HTTP date, the other form a Retry-After header takes.
  private static func time(until date: String) -> Duration? {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "GMT")
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return format.date(from: date).map { .seconds(min(max($0.timeIntervalSinceNow, 0), 86_400)) }
  }

  /// The same for a request that got no reply. A certificate that is refused stays so, and is not asked about again.
  static func retryWait(after error: any Error) -> Duration? {
    switch (error as? URLError)?.code {
    case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet:
      return .zero
    case .secureConnectionFailed: return isAboutCertificate(error as NSError) ? nil : .zero
    default: return nil
    }
  }

  /// Whether macOS gave a certificate as the reason for a failed TLS connection, by the errSSL codes of SecureTransport.h.
  private static func isAboutCertificate(_ error: NSError) -> Bool {
    let certificateCodes: Set = [-9807, -9808, -9812, -9813, -9814, -9815, -9825, -9826, -9827, -9828, -9829, -9831, -9843]
    if let code = error.userInfo["_kCFStreamErrorCodeKey"] as? Int, certificateCodes.contains(code) { return true }
    return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isAboutCertificate) ?? false
  }
}
