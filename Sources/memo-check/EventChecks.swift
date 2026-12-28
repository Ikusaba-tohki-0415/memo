import Foundation
import MemoEvents

func checkEvents() {
  let base = FileManager.default.temporaryDirectory.appending(path: "memo-events-check-\(getpid())")
  try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: base) }
  checkEventLines(base.appending(path: "lines"))
  checkEventsStart(base.appending(path: "start"))
  checkEventSequence(base.appending(path: "sequence"))
  checkEventTraces(base.appending(path: "traces"))
  checkEventRotation(base.appending(path: "rotation"))
  checkSharedRotation(base.appending(path: "shared"))
  checkEventOutages(base.appending(path: "outages"))
  checkSystemCode(base.appending(path: "codes"))
  checkEventFolder()
}

private func eventLog(_ folder: URL, maxBytes: Int = OTLPLogFile.defaultMaxBytes) -> EventLog {
  EventLog(folder: folder, version: "0.1.0", revision: "r1", maxBytes: maxBytes)
}

private func contents(_ folder: URL, _ name: String = OTLPLogFile.name) -> Data {
  (try? Data(contentsOf: folder.appending(path: name))) ?? Data()
}

/// Each line's record as OTLP names its parts, attributes by key as "stringValue ok". A line that is no such record is
/// ["invalid": line].
private func records(_ folder: URL, _ name: String = OTLPLogFile.name) -> [[String: String]] {
  String(decoding: contents(folder, name), as: UTF8.self).split(separator: "\n").map { line in
    guard let root = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
      let resourceLogs = (root["resourceLogs"] as? [[String: Any]])?.first, let resource = resourceLogs["resource"] as? [String: Any],
      let record = ((resourceLogs["scopeLogs"] as? [[String: Any]])?.first?["logRecords"] as? [[String: Any]])?.first
    else { return ["invalid": String(line)] }
    var fields = [
      "eventName": record["eventName"] as? String ?? "", "timeUnixNano": record["timeUnixNano"] as? String ?? "",
      "severity": "\((record["severityNumber"] as? NSNumber)?.intValue ?? 0) \(record["severityText"] as? String ?? "")",
    ]
    for id in ["traceId", "spanId"] where record[id] != nil { fields[id] = record[id] as? String ?? "not text" }
    for attribute in [resource, record].flatMap({ $0["attributes"] as? [[String: Any]] ?? [] }) {
      guard let key = attribute["key"] as? String, let value = (attribute["value"] as? [String: Any])?.first else { continue }
      fields[key] = "\(value.key) \(value.value as? String ?? "number \((value.value as? NSNumber)?.doubleValue ?? .nan)")"
    }
    return fields
  }
}

private func sequence(_ folder: URL, _ name: String = OTLPLogFile.name) -> [Int] {
  records(folder, name).map { $0["memo.seq"].flatMap { Int($0.replacingOccurrences(of: "intValue ", with: "")) } ?? -1 }
}

private func checkEventLines(_ folder: URL) {
  // The modes checked below must come from the log, not from a strict umask in this shell.
  let mask = umask(0)
  defer { umask(mask) }
  let session = UUID()
  let log = EventLog(folder: folder, version: "0.1.0", revision: "r1", session: session)
  let before = Date().timeIntervalSince1970
  log.record(Event(.noteAdd))
  log.record(Event(.capture, .skipped(.secureInput)))
  log.record(Event(.notesSave, .failed(.unwritable, SystemCode(.posix, 28)), duration: .milliseconds(1500), count: 3))
  log.record(Event(.askAnswer, .failed(.noKey)))
  let after = Date().timeIntervalSince1970
  let system = ProcessInfo.processInfo.operatingSystemVersion
  func line(_ seq: Int, _ event: String, _ severity: String, _ outcome: String, _ more: [String: String] = [:]) -> [String: String] {
    [
      "eventName": event, "severity": severity, "session.id": "stringValue \(session.uuidString)", "memo.seq": "intValue \(seq)",
      "memo.outcome": "stringValue \(outcome)", "service.name": "stringValue MEMO", "service.version": "stringValue 0.1.0",
      "vcs.ref.head.revision": "stringValue r1", "process.pid": "intValue \(getpid())",
      "os.version": "stringValue \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
    ].merging(more) { $1 }
  }
  let expected = [
    line(1, "memo.note.add", "9 INFO", "ok"),
    line(2, "memo.capture", "9 INFO", "skipped", ["memo.skip_reason": "stringValue secure_input"]),
    line(3, "memo.notes.save", "17 ERROR", "failed", [
      "error.type": "stringValue unwritable", "memo.error.domain": "stringValue posix", "memo.error.code": "intValue 28",
      "memo.duration_ms": "doubleValue number 1500.0", "memo.count": "intValue 3",
    ]),
    line(4, "memo.ask.answer", "17 ERROR", "failed", ["error.type": "stringValue no_key"]),
  ]
  let written = records(folder)
  expectEqual(written.count, expected.count, "each event is one line")
  for (line, wanted) in zip(written, expected) {
    expectEqual(line.filter { $0.key != "timeUnixNano" }, wanted, "the line of \(wanted["eventName"] ?? "") says what happened and nothing else")
  }
  let times = written.map { (Double($0["timeUnixNano"] ?? "") ?? 0) / 1e9 }
  check(times.allSatisfy { $0 >= before - 0.001 && $0 <= after + 0.001 }, "an event's time is when it was recorded")
  func mode(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int }
  expectEqual(mode(folder.appending(path: OTLPLogFile.name)), 0o600, "only the user can read the log")
  expectEqual(mode(folder), 0o700, "only the user can open the log's folder")
}

private func checkEventsStart(_ folder: URL) {
  Events.record(.noteAdd)
  let log = eventLog(folder)
  check(contents(folder).isEmpty, "Events.record before start writes nothing")
  Events.start(log)
  Events.record(.noteCopy, since: ContinuousClock.now - .seconds(2), count: 2)
  Events.end()
  Events.record(.noteDelete)
  let written = records(folder)
  expectEqual(written.map { $0["eventName"] }, ["session.start", "memo.note.copy", "session.end"], "a session is recorded from start to end only")
  let duration = written.dropFirst().first?["memo.duration_ms"].flatMap { Double($0.replacingOccurrences(of: "doubleValue number ", with: "")) }
  check(duration.map { $0 >= 2000 && $0 < 60_000 } ?? false, "`since` records the milliseconds from then")
}

private func checkEventSequence(_ folder: URL) {
  let log = eventLog(folder)
  DispatchQueue.concurrentPerform(iterations: 8) { _ in
    for _ in 0..<250 { log.record(Event(.noteEdit)) }
  }
  let now = Date(), id = EventLog.newSession(at: now).uuidString.lowercased().replacingOccurrences(of: "-", with: "")
  expectEqual(UInt64(id.prefix(12), radix: 16), UInt64(now.timeIntervalSince1970 * 1000), "a session id begins with its time")
  check(id.dropFirst(12).first == "7" && "89ab".contains(id.dropFirst(16).first ?? "-") && Set((0..<100).map { _ in EventLog.newSession(at: now) }).count == 100, "as version 7 of RFC 9562, and is random after it")
  check(sequence(folder) == Array(1...2000), "2000 events from 8 threads at once are in the file as 1 to 2000, in order, none lost or doubled")
}

/// 40 questions at once, each with tries in tasks of their own, one in four cancelled midway, among events of no question.
/// `count` carries the question's number, so that the ids can be checked against it.
private func checkEventTraces(_ folder: URL) {
  Events.start(eventLog(folder))
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    await withTaskGroup(of: Void.self) { group in
      for question in 1...40 {
        group.addTask {
          let asking = Task {
            await Events.withTrace {
              for attempt in 1...3 {
                try? await Task.sleep(for: .milliseconds(Int.random(in: 0...4)))
                await Task { Events.record(.attachmentWrite, .failed(attempt == 1 ? .busy : .network), count: question) }.value
              }
              Events.record(.askAnswer, Task.isCancelled ? .skipped(.cancelled) : .ok, count: question)
            }
            Events.record(.noteAdd)
          }
          if question % 4 == 0 { asking.cancel() }
          await asking.value
        }
        group.addTask { Events.record(.noteEdit) }
      }
    }
    done.signal()
  }
  done.wait()
  Events.end()

  let all = records(folder)
  var ids: [String: Set<String>] = [:], events: [String: Int] = [:]
  for record in all {
    guard let question = record["memo.count"] else { continue }
    ids[question, default: []].insert("\(record["traceId"] ?? "none") \(record["spanId"] ?? "none")")
    events[question, default: 0] += 1
  }
  check(ids.count == 40 && events.values.allSatisfy { $0 == 4 }, "every try and answer of 40 questions is in the file (\(events.count))")
  check(ids.values.allSatisfy { $0.count == 1 }, "the tries and the answer of one question share one trace and span, cancelled or not")
  let pairs = ids.values.compactMap(\.first)
  check(Set(pairs.map { $0.prefix(32) }).count == 40 && Set(pairs.map { $0.suffix(16) }).count == 40, "and no other question has either id")
  check(pairs.allSatisfy { $0.wholeMatch(of: /[0-9a-f]{32} [0-9a-f]{16}/) != nil }, "the ids are OTLP's: 32 and 16 lowercase hex digits")
  let others = all.filter { $0["memo.count"] == nil }
  check(others.count == 82 && others.allSatisfy { $0["traceId"] == nil && $0["spanId"] == nil }, "an event outside a question has neither field, also right after one (\(others.count))")
}

private func checkEventRotation(_ folder: URL) {
  let maxBytes = 20_000
  let log = eventLog(folder, maxBytes: maxBytes)
  for _ in 0..<299 { log.record(Event(.noteEdit)) }
  log.record(Event(.sessionEnd))
  let sizes = [OTLPLogFile.previousName, OTLPLogFile.name].map { contents(folder, $0).count }
  check(sizes.allSatisfy { $0 > 0 && $0 <= maxBytes }, "neither log file passes its cap (\(sizes))")
  let kept = sequence(folder, OTLPLogFile.previousName) + sequence(folder)
  check(sizes[0] > maxBytes - 1000 && kept == Array((kept.first ?? 0)...300), "rotation keeps the newest events, a full file of them, in order")
}

/// Whether `work` returns within 2 s. Off this thread, so that a writer that waits for ever fails the check, not the run.
private func returnsSoon(_ work: @escaping @Sendable () -> Void) -> Bool {
  let done = DispatchSemaphore(value: 0)
  DispatchQueue.global().async {
    work()
    done.signal()
  }
  return done.wait(timeout: .now() + 2) == .success
}

/// Several MEMOs on one log. One that waited for the lock while another moved the full file aside must not move the new
/// file over it: on 2026-12-27 that lost a generation in 6 of 80 runs of four processes. Here the check is that other.
private func checkSharedRotation(_ base: URL) {
  let maxBytes = 4000
  var lost = 0
  for round in 0..<20 {
    let folder = base.appending(path: "\(round)"), log = eventLog(folder, maxBytes: maxBytes)
    let path = folder.appending(path: OTLPLogFile.name).path, previous = folder.appending(path: OTLPLogFile.previousName).path
    writeLog([String(repeating: "x", count: maxBytes - 100)], folder)
    let held = open(path, O_RDWR)
    flock(held, LOCK_EX)
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread { log.record(Event(.noteAdd)); done.signal() }
    usleep(1500)
    rename(path, previous)
    writeLog(["new"], folder)
    close(held)
    done.wait()
    if contents(folder, OTLPLogFile.previousName).count != maxBytes - 99 { lost += 1 }
  }
  expectEqual(lost, 0, "rotation by one MEMO never costs another's full file")
}

private func checkEventOutages(_ base: URL) {
  let files = FileManager.default
  /// Breaks the log with `outage`, records one event, repairs it and records another: only the second is there.
  func survives(_ name: String, _ outage: (URL, String) -> () -> Void) {
    let folder = base.appending(path: name.replacingOccurrences(of: " ", with: "-"))
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    let log = eventLog(folder)
    let repair = outage(folder, folder.appending(path: OTLPLogFile.name).path)
    check(returnsSoon { log.record(Event(.noteAdd)) }, "\(name) does not stall MEMO")
    repair()
    check(returnsSoon { log.record(Event(.noteAdd)) }, "after \(name) recording does not stall")
    expectEqual(sequence(folder), [2], "\(name) loses its event, the number shows it, and recording resumes")
  }
  survives("a read-only folder") { folder, _ in
    chmod(folder.path, 0o500)
    return { chmod(folder.path, 0o700) }
  }
  survives("a pipe") { _, path in
    mkfifo(path, 0o600)
    let end = open(path, O_RDWR | O_NONBLOCK)
    return {
      var byte: UInt8 = 0
      check(read(end, &byte, 1) != 1, "nothing goes into a pipe in the log's place")
      close(end)
      unlink(path)
    }
  }
  survives("a symlink") { folder, path in
    let target = folder.appending(path: "elsewhere")
    try? Data("theirs".utf8).write(to: target)
    try? files.createSymbolicLink(atPath: path, withDestinationPath: target.path)
    return {
      expectEqual(try? String(contentsOf: target, encoding: .utf8), "theirs", "a file the log's name links to is left alone")
      unlink(path)
    }
  }
  survives("a held lock") { _, path in
    let holder = open(path, O_RDWR | O_CREAT, 0o600)
    flock(holder, LOCK_EX)
    return { close(holder) }
  }

  let folder = base.appending(path: "deleted")
  let log = eventLog(folder)
  log.record(Event(.noteAdd))
  try? files.removeItem(at: folder)
  log.record(Event(.noteAdd))
  expectEqual(sequence(folder), [2], "a deleted log folder comes back with the next event")

  let half = #"{"resourceLogs":[{"res"#
  try? Data(half.utf8).write(to: folder.appending(path: OTLPLogFile.name))
  log.record(Event(.noteAdd))
  let lines = records(folder)
  check(lines.count == 2 && lines[0] == ["invalid": half] && lines[1]["memo.seq"] == "intValue 3", "a line cut off by a power loss does not swallow the next one")
}

private func checkSystemCode(_ folder: URL) {
  let secret = "/Users/owner/secret plan.md"
  let full = NSError(domain: NSPOSIXErrorDomain, code: 28, userInfo: [NSLocalizedDescriptionKey: secret])
  let write = NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: full, NSFilePathErrorKey: secret])
  let outer = NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: [NSUnderlyingErrorKey: write])
  expectEqual(SystemCode(outer), SystemCode(.posix, 28), "SystemCode finds the errno under two Cocoa errors")
  expectEqual(SystemCode(NSError(domain: NSCocoaErrorDomain, code: 260)), SystemCode(.cocoa, 260), "SystemCode keeps Cocoa's code when there is no errno")
  expectEqual(SystemCode(URLError(.timedOut)), SystemCode(.url, -1001), "SystemCode knows a network error")
  expectEqual(SystemCode(NSError(domain: "NSOSStatusErrorDomain", code: -25300)), SystemCode(.osstatus, -25300), "SystemCode knows a keychain error")
  expectEqual(SystemCode(NSError(domain: secret, code: 7)), SystemCode(.other, 7), "SystemCode does not keep a domain it does not know")
  do {
    try Data().write(to: folder.appending(path: "missing/secret plan.md"))
    check(false, "a write into a missing folder fails")
  } catch {
    expectEqual(SystemCode(error), SystemCode(.posix, Int(ENOENT)), "SystemCode finds the errno in a real write error")
  }
  let log = eventLog(folder)
  for error in [outer, NSError(domain: secret, code: 7, userInfo: [NSLocalizedDescriptionKey: secret])] {
    log.record(Event(.notesSave, .failed(.unwritable, error)))
  }
  let text = String(decoding: contents(folder), as: UTF8.self)
  check(records(folder).count == 2 && !text.contains("secret") && !text.contains("owner"), "an error's text, path and unknown domain stay out of the log")
}

private func checkEventFolder() {
  let home = FileManager.default.homeDirectoryForCurrentUser.path
  func path(_ environment: [String: String]) -> String { EventLog.folder(environment: environment).path }
  expectEqual(path(["MEMO_LOG_DIR": "/tmp/named", "MEMO_NOTES_PATH": "/tmp/run/notes.md"]), "/tmp/named", "MEMO_LOG_DIR names the log's folder")
  expectEqual(path(["MEMO_LOG_DIR": "", "MEMO_NOTES_PATH": "/tmp/run/notes.md"]), "/tmp/run/logs", "a test run's log is beside its notes")
  expectEqual(path([:]), home + "/Library/Logs/MEMO", "the user's log is in ~/Library/Logs/MEMO")
}

private func writeLog(_ lines: [String], _ folder: URL, _ name: String = OTLPLogFile.name) {
  try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: name))
}
