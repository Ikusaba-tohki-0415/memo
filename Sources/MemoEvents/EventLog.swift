import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

/// Where the app records what it does. Until `start` runs, which only the app itself calls, recording does nothing, so
/// memo-check and --selfcheck leave no events.
public enum Events {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var log: EventLog?
  @TaskLocal fileprivate static var trace: SpanContext?

  public static func start(_ log: EventLog) {
    lock.withLock { self.log = log }
    log.record(Event(.sessionStart))
  }

  /// `since` is when the operation began, for one worth timing.
  public static func record(
    _ operation: Operation, _ outcome: Outcome = .ok, since start: ContinuousClock.Instant? = nil, count: Int? = nil
  ) {
    guard let log = lock.withLock({ log }) else { return }
    log.record(Event(operation, outcome, duration: start.map { ContinuousClock.now - $0 }, count: count))
  }

  /// Gives every event recorded in `body`, and in the tasks it starts, one random trace and span id of its own, so that
  /// the tries for one question can be told from another's. A detached task leaves the trace. The ids go to the log only.
  public static func withTrace<T>(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async rethrows -> T {
    let trace = SpanContext.create(traceId: .random(), spanId: .random(), traceFlags: TraceFlags(), traceState: TraceState())
    return try await $trace.withValue(trace, operation: body)
  }

  /// Ends the session. A session without this event was ended by a crash, a kill or a power cut.
  public static func end() {
    guard let log = lock.withLock({ defer { log = nil }; return log }) else { return }
    log.record(Event(.sessionEnd))
  }
}

/// One run of the app: its events, numbered from 1 so that a missing number shows a lost event, through OpenTelemetry's
/// SDK into a file.
public final class EventLog: @unchecked Sendable {
  private let provider: LoggerProviderSdk
  private let logger: any OpenTelemetryApi.Logger
  private let session: String
  private let lock = NSLock()
  private var sequence = 0

  /// `revision` is the commit the app was built from, nil when the build does not know it.
  public init(folder: URL, version: String, revision: String? = nil, maxBytes: Int = OTLPLogFile.defaultMaxBytes, session: UUID = newSession()) {
    self.session = session.uuidString
    let system = ProcessInfo.processInfo.operatingSystemVersion
    var resource: [String: AttributeValue] = [
      "service.name": .string("MEMO"), "service.version": .string(version),
      "os.version": .string("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"),
      "process.pid": .int(Int(ProcessInfo.processInfo.processIdentifier)),
    ]
    if let revision { resource["vcs.ref.head.revision"] = .string(revision) }
    provider = LoggerProviderBuilder()
      .with(resource: Resource(attributes: resource))
      .with(processors: [SimpleLogRecordProcessor(logRecordExporter: OTLPLogFile(folder: folder, maxBytes: maxBytes))])
      .build()
    logger = provider.get(instrumentationScopeName: "memo.events")
  }

  /// A random id that begins with the time in milliseconds, as RFC 9562's version 7 has it. Rotation can drop a session's
  /// first lines, and only a session that began after the oldest line kept can be missing them for another reason.
  public static func newSession(at time: Date = Date()) -> UUID {
    let milliseconds = UInt64(time.timeIntervalSince1970 * 1000)
    var id = UUID().uuid
    withUnsafeMutableBytes(of: &id) { bytes in
      for index in 0..<6 { bytes[index] = UInt8(truncatingIfNeeded: milliseconds >> (40 - 8 * index)) }
      bytes[6] = bytes[6] & 0x0F | 0x70
    }
    return UUID(uuid: id)
  }

  public func record(_ event: Event) {
    lock.withLock {
      sequence += 1
      var attributes: [String: AttributeValue] = ["session.id": .string(session), "memo.seq": .int(sequence)]
      var severity = Severity.info
      switch event.outcome {
      case .ok:
        attributes["memo.outcome"] = .string("ok")
      case .skipped(let reason):
        attributes["memo.outcome"] = .string("skipped")
        attributes["memo.skip_reason"] = .string(reason.rawValue)
      case .failed(let fault, let code):
        severity = .error
        attributes["memo.outcome"] = .string("failed")
        attributes["error.type"] = .string(fault.rawValue)
        if let code {
          attributes["memo.error.domain"] = .string(code.domain.rawValue)
          attributes["memo.error.code"] = .int(code.number)
        }
      }
      if let duration = event.duration {
        let parts = duration.components
        attributes["memo.duration_ms"] = .double(Double(parts.seconds) * 1e3 + Double(parts.attoseconds) / 1e15)
      }
      if let count = event.count { attributes["memo.count"] = .int(count) }
      var builder = logger.logRecordBuilder().setEventName(event.operation.rawValue).setSeverity(severity).setAttributes(attributes)
      if let trace = Events.trace { builder = builder.setSpanContext(trace) }
      builder.emit()
    }
  }
}

extension EventLog {
  /// `MEMO_LOG_DIR`, or `logs` beside the notes file a test run names with `MEMO_NOTES_PATH`, so a test never writes
  /// into the owner's log, or the user's Logs folder.
  public static func folder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
    if let path = environment["MEMO_LOG_DIR"], !path.isEmpty {
      return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }
    if let notes = environment["MEMO_NOTES_PATH"], !notes.isEmpty {
      return URL(fileURLWithPath: (notes as NSString).expandingTildeInPath).deletingLastPathComponent().appending(path: "logs")
    }
    return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/MEMO")
  }
}
