import Foundation
import OpenTelemetryApi
import OpenTelemetrySdk

#if canImport(os)
  import os
#endif

/// Writes log records as OpenTelemetry's file exporter format: JSON lines, each one OTLP `LogsData`
/// (https://opentelemetry.io/docs/specs/otel/protocol/file-exporter/). The Swift SDK has no exporter for it.
///
/// Each record opens the file, appends one line and closes it, before `export` returns. So the events before a crash are
/// on disk, and a log the user deletes comes back with the next event. When `events.jsonl` would pass `maxBytes` it
/// becomes `events.1.jsonl`, replacing the one before, which bounds the two together at twice `maxBytes`.
public final class OTLPLogFile: LogRecordExporter, @unchecked Sendable {
  public static let defaultMaxBytes = 5_000_000
  public static let name = "events.jsonl"
  public static let previousName = "events.1.jsonl"

  private let folder: URL
  private let maxBytes: Int
  private let lock = NSLock()
  private var isFailing = false

  public init(folder: URL, maxBytes: Int = OTLPLogFile.defaultMaxBytes) {
    self.folder = folder
    self.maxBytes = maxBytes
  }

  public func export(logRecords: [ReadableLogRecord], explicitTimeout: TimeInterval?) -> ExportResult {
    lock.withLock {
      do {
        for record in logRecords { try append(JSONEncoder.otlp.encode(LogsData(record)) + [UInt8(ascii: "\n")]) }
        isFailing = false
        return .success
      } catch {
        // Once per outage, to the system log: the file it is about cannot say so itself.
        if !isFailing { reportOutage(error) }
        isFailing = true
        return .failure
      }
    }
  }

  public func shutdown(explicitTimeout: TimeInterval?) {}
  public func forceFlush(explicitTimeout: TimeInterval?) -> ExportResult { .success }

  private func reportOutage(_ error: any Error) {
    #if canImport(os)
      let code = (error as? POSIXError)?.code.rawValue ?? 0
      os.Logger(subsystem: "io.github.ikusaba-tohki-0415.memo", category: "events")
        .error("event log not written, errno \(code, privacy: .public)")
    #endif
  }

  private func append(_ line: Data) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let path = folder.appending(path: Self.name).path
    var descriptor = try openLocked(path)
    defer { if descriptor >= 0 { close(descriptor) } }
    var size = try fileSize(descriptor)
    if size > 0, size + line.count > maxBytes {
      try check(rename(path, folder.appending(path: Self.previousName).path))
      close(descriptor)
      descriptor = -1
      descriptor = try openLocked(path)
      size = try fileSize(descriptor)
    }
    // A line a power cut left half written must not swallow this one.
    var last = UInt8(ascii: "\n")
    if size > 0 { _ = pread(descriptor, &last, 1, off_t(size - 1)) }
    let bytes = last == UInt8(ascii: "\n") ? line : [UInt8(ascii: "\n")] + line
    let written = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    if written != bytes.count {
      let error = written < 0 ? errno : ENOSPC
      ftruncate(descriptor, off_t(size))
      throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
    }
  }

  /// Only an ordinary file, never a link or a pipe, and held only for this write. Another MEMO on the same log holds it
  /// for microseconds, so after 5 ms the event is given up rather than the app kept waiting. That MEMO may also have
  /// moved the file aside meanwhile, and then the new one is opened.
  private func openLocked(_ path: String) throws -> Int32 {
    for attempt in 1... {
      let descriptor = open(path, O_RDWR | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
      try check(descriptor)
      var error = ESTALE
      if flock(descriptor, LOCK_EX | LOCK_NB) != 0 { error = errno } else if isStill(descriptor, at: path) { return descriptor }
      close(descriptor)
      if attempt == 5 { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
      usleep(1000)
    }
    preconditionFailure("unreachable")
  }

  private func isStill(_ descriptor: Int32, at path: String) -> Bool {
    var opened = stat(), named = stat()
    return fstat(descriptor, &opened) == 0 && lstat(path, &named) == 0 && opened.st_ino == named.st_ino && opened.st_dev == named.st_dev
  }

  private func fileSize(_ descriptor: Int32) throws -> Int {
    var status = stat()
    try check(fstat(descriptor, &status))
    guard status.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
    return Int(status.st_size)
  }

  private func check(_ result: Int32) throws {
    if result < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }
}

extension JSONEncoder {
  fileprivate static var otlp: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }
}

/// OTLP's JSON for one record. 64-bit integers are strings, as Protobuf's JSON mapping has them.
private struct LogsData: Encodable {
  struct Value: Encodable {
    var stringValue: String?
    var intValue: String?
    var doubleValue: Double?
  }
  struct Attribute: Encodable {
    var key: String
    var value: Value
  }
  struct Resource: Encodable { var attributes: [Attribute] }
  struct Scope: Encodable { var name: String }
  struct Record: Encodable {
    var timeUnixNano: String
    var observedTimeUnixNano: String
    var severityNumber: Int?
    var severityText: String?
    var eventName: String?
    var traceId: String?
    var spanId: String?
    var attributes: [Attribute]
  }
  struct ScopeLogs: Encodable {
    var scope: Scope
    var logRecords: [Record]
  }
  struct ResourceLogs: Encodable {
    var resource: Resource
    var scopeLogs: [ScopeLogs]
  }

  var resourceLogs: [ResourceLogs]

  init(_ record: ReadableLogRecord) {
    let entry = Record(
      timeUnixNano: Self.nanoseconds(record.timestamp), observedTimeUnixNano: Self.nanoseconds(record.observedTimestamp ?? record.timestamp),
      severityNumber: record.severity?.rawValue, severityText: record.severity?.description, eventName: record.eventName,
      traceId: record.spanContext?.traceId.hexString, spanId: record.spanContext?.spanId.hexString,
      attributes: Self.attributes(record.attributes))
    resourceLogs = [
      ResourceLogs(
        resource: Resource(attributes: Self.attributes(record.resource.attributes)),
        scopeLogs: [ScopeLogs(scope: Scope(name: record.instrumentationScopeInfo.name), logRecords: [entry])])
    ]
  }

  private static func nanoseconds(_ date: Date) -> String { String(UInt64(date.timeIntervalSince1970 * 1e6) * 1000) }

  /// `EventLog` sets strings, integers and doubles only.
  private static func attributes(_ values: [String: AttributeValue]) -> [Attribute] {
    values.sorted { $0.key < $1.key }.compactMap { key, value in
      switch value {
      case .string(let text): Attribute(key: key, value: Value(stringValue: text))
      case .int(let number): Attribute(key: key, value: Value(intValue: String(number)))
      case .double(let number): Attribute(key: key, value: Value(doubleValue: number))
      default: nil
      }
    }
  }
}
