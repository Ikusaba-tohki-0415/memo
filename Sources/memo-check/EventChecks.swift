import Foundation
import MemoEvents

/// The event log, through the file it writes and `scripts/memo-events.py`, which reads it. Runs before the other checks:
/// it counts what `Events` records, and theirs run the code that records.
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
  checkEventReader(base.appending(path: "reader"))
  checkDamagedLogs(base.appending(path: "damaged"))
  checkQuestionQuery(base.appending(path: "questions"))
  checkSessionStates(base.appending(path: "sessions"))
  checkCrashReports(base.appending(path: "crashes"))
  checkEventVocabulary()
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
  let (status, answer, _) = reader(["check"], folder)
  check(status == 0 && answer["ok"] as? Bool == true, "memo-events.py does not call events dropped by rotation lost")
  let session = (reader(["sessions"], folder).answer["sessions"] as? [[String: Any]])?.first
  check(session?["truncated"] as? Bool == true, "and marks their session truncated")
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

// memo-events.py

/// Runs `scripts/memo-events.py` on the log in `folder`.
private func reader(_ arguments: [String], _ folder: URL) -> (status: Int32, answer: [String: Any], text: String) {
  let python = Process()
  let out = Pipe()
  python.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  python.arguments = ["python3", "-I", repoRoot.appending(path: "scripts/memo-events.py").path] + arguments
  python.environment = ["PATH": "/usr/bin:/bin", "MEMO_LOG_DIR": folder.path]
  python.standardOutput = out
  python.standardError = FileHandle.nullDevice
  guard (try? python.run()) != nil else { return (-1, [:], "") }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  python.waitUntilExit()
  return (python.terminationStatus, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:], String(decoding: data, as: UTF8.self))
}

/// JSON with its keys in order, to compare an answer with the one written in a check.
private func canonical(_ value: Any?) -> String {
  let data = value.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
  return data.map { String(decoding: $0, as: UTF8.self) } ?? "nothing"
}

private func expectAnswer(_ actual: Any?, _ json: String, _ label: String) {
  expectEqual(canonical(actual), canonical(try? JSONSerialization.jsonObject(with: Data(json.utf8))), label)
}

/// One OTLP line, `second` seconds after 2027-01-15 08:00 UTC. Written here and not by EventLog, so that its times and
/// durations are known.
private func otlp(_ session: String, _ seq: Int, _ event: String, at second: Double, pid: Int = 99_999_999, _ more: [String: Any] = [:], trace: String? = nil) -> String {
  func attributes(_ values: [String: Any]) -> [[String: Any]] {
    values.map { key, value in
      let typed: [String: Any] = value is Int ? ["intValue": "\(value)"] : value is Double ? ["doubleValue": value] : ["stringValue": value]
      return ["key": key, "value": typed]
    }
  }
  let own = ["session.id": session, "memo.seq": seq, "memo.outcome": "ok"].merging(more) { $1 }
  var record: [String: Any] = ["timeUnixNano": "\(Int((1_800_000_000 + second) * 1000))000000", "eventName": event, "attributes": attributes(own)]
  if let trace { (record["traceId"], record["spanId"]) = (trace, String(trace.prefix(16))) }
  let app: [String: Any] = ["service.version": "0.1.0", "vcs.ref.head.revision": "r1", "os.version": "14.7.0", "process.pid": pid]
  let scopeLogs: [String: Any] = ["scope": ["name": "memo.events"], "logRecords": [record]]
  let resourceLogs: [String: Any] = ["resource": ["attributes": attributes(app)], "scopeLogs": [scopeLogs]]
  return canonical(["resourceLogs": [resourceLogs]])
}

private func writeLog(_ lines: [String], _ folder: URL, _ name: String = OTLPLogFile.name) {
  try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: folder.appending(path: name))
}

private func checkEventReader(_ folder: URL) {
  let failed: [String: Any] = [
    "memo.outcome": "failed", "error.type": "unwritable", "memo.error.domain": "posix", "memo.error.code": 28, "memo.duration_ms": 100.5,
  ]
  // A ends but lost event 6. B, on the same pid, never ends. The files are read older first.
  writeLog([
    otlp("A", 1, "session.start", at: 0), otlp("A", 2, "memo.notes.save", at: 1, ["memo.duration_ms": 10.5]),
    otlp("A", 3, "memo.notes.save", at: 2, ["memo.duration_ms": 30.5]),
  ], folder, OTLPLogFile.previousName)
  writeLog([
    otlp("A", 4, "memo.notes.save", at: 3, ["memo.duration_ms": 20.5]), otlp("A", 5, "memo.notes.save", at: 4, failed), "{\"resourceLogs\":",
    otlp("A", 7, "memo.capture", at: 5, ["memo.outcome": "skipped", "memo.skip_reason": "paused"]), otlp("A", 8, "session.end", at: 6),
    otlp("B", 1, "session.start", at: 3600), otlp("B", 2, "memo.capture", at: 3601), otlp("B", 3, "memo.surprise", at: 3602),
  ], folder)

  let summary = reader(["summary"], folder)
  let save = (summary.answer["events"] as? [[String: Any]])?.first { $0["event"] as? String == "memo.notes.save" }
  expectAnswer(save, """
    {"event": "memo.notes.save", "total": 4, "ok": 3, "skipped": 0, "failed": 1, "failure_rate": 0.25, "timed": 4, "p50_ms": 20.5,
     "p95_ms": 100.5, "max_ms": 100.5, "first": "2027-01-15T08:00:01.000Z", "last": "2027-01-15T08:00:04.000Z"}
    """, "summary counts outcomes and ranks durations")
  check(summary.status == 0 && summary.answer["invalid_lines"] as? Int == 1, "a line that is not JSON is counted and does not stop the tool")
  expectAnswer(reader(["errors"], folder).answer["errors"], """
    [{"event": "memo.notes.save", "error_type": "unwritable", "error_domain": "posix", "error_code": 28, "count": 1,
      "first": "2027-01-15T08:00:04.000Z", "last": "2027-01-15T08:00:04.000Z", "sessions": ["A"], "revisions": ["r1"]}]
    """, "errors groups failures with their sessions and revisions")
  expectAnswer(reader(["sessions"], folder).answer["sessions"], """
    [{"session": "A", "state": "ended", "start": "2027-01-15T08:00:00.000Z", "end": "2027-01-15T08:00:06.000Z", "pid": 99999999,
      "version": "0.1.0", "revision": "r1", "events": 7, "failures": 1, "last_event": "session.end", "truncated": false, "expected": 8,
      "missing": 1, "missing_ranges": [[6, 6]], "duplicates": 0, "out_of_order": 0},
     {"session": "B", "state": "unclean", "start": "2027-01-15T09:00:00.000Z", "end": "2027-01-15T09:00:02.000Z", "pid": 99999999,
      "version": "0.1.0", "revision": "r1", "events": 3, "failures": 0, "last_event": "memo.surprise", "truncated": false, "expected": 3,
      "missing": 0, "missing_ranges": [], "duplicates": 0, "out_of_order": 0}]
    """, "sessions finds the lost event and the session that never ended")

  func problems(_ arguments: [String]) -> (Int32, [String]) {
    let (status, answer, _) = reader(["check"] + arguments, folder)
    return (status, (answer["problems"] as? [[String: Any]] ?? []).compactMap { $0["problem"] as? String }.sorted())
  }
  let all = problems([]), allowed = problems(["--allow-failures"]), later = problems(["--since", "2027-01-15T09:00:00Z", "--allow-failures"])
  check(all.0 == 1 && all.1 == ["failed", "invalid_lines", "missing_events", "unclean_session", "unknown_name"], "check finds every kind of problem (\(all))")
  check(allowed.1 == ["invalid_lines", "missing_events", "unclean_session", "unknown_name"], "check --allow-failures leaves out failures only")
  check(later.1 == ["unclean_session", "unknown_name"], "--since leaves out the session before it")
  let coverage = reader(["coverage"], folder).answer["operations"] as? [String: [String]]
  expectEqual(coverage?["seen"], ["session.start", "session.end", "memo.capture", "memo.notes.save"], "coverage lists the operations seen")
  expectEqual(Set((coverage?["seen"] ?? []) + (coverage?["unseen"] ?? [])), Set(MemoEvents.Operation.allCases.map(\.rawValue)), "coverage reads every operation from Event.swift")
  let reasons = reader(["coverage"], folder).answer["skip_reasons"] as? [String: [String]]
  expectEqual(Set((reasons?["seen"] ?? []) + (reasons?["unseen"] ?? [])), Set(SkipReason.allCases.map(\.rawValue)), "and every skip reason, some declared on one line")

  expectAnswer(reader(["sql", "SELECT session, count(*) AS n FROM events GROUP BY session ORDER BY session"], folder).answer["rows"],
    #"[{"session": "A", "n": 7}, {"session": "B", "n": 3}]"#, "sql answers rows as objects")
  expectEqual(reader(["sql", "SELECT a.seq, b.seq FROM events a, events b"], folder).status, 2, "sql refuses two columns of one name, which an object cannot hold")
  for write in ["DELETE FROM events", "ATTACH '\(folder.path)/other.db' AS other", "PRAGMA user_version = 1", "SELECT 1; SELECT 2"] {
    check(reader(["sql", write], folder).status == 2, "sql refuses \(write.prefix(6))")
  }
  let last = reader(["tail", "2"], folder).answer["events"] as? [[String: Any]]
  expectEqual(last?.map { $0["event"] as? String }, ["memo.capture", "memo.surprise"], "tail shows the newest events, newest last")
  let recent = reader(["check", "--since", "2027-01-15T09:00:00Z"], folder).answer["problems"] as? [[String: Any]]
  check(recent?.contains { $0["problem"] as? String == "invalid_lines" } == false, "--since leaves out a broken line from before it")
  expectEqual(reader(["summary"], folder.appending(path: "none")).status, 2, "a folder without a log is no answer")
}

/// A log the app wrote, damaged in one place at a time. On 2026-12-28 `check` passed a line twice, two lines swapped and
/// an unknown outcome, so its numbers could not be trusted. What MEMO itself can leave must still pass.
private func checkDamagedLogs(_ folder: URL) {
  func written(_ name: String) -> [String] {
    let place = folder.appending(path: name), log = eventLog(place)
    log.record(Event(.sessionStart))
    for number in 1...12 { log.record(Event(.noteEdit, number == 2 ? .failed(.unwritable) : .ok)) }
    log.record(Event(.sessionEnd))
    return String(decoding: contents(place), as: UTF8.self).split(separator: "\n").map(String.init)
  }
  func moved(_ line: String, hours: Int) -> String {
    line.replacing(/"timeUnixNano":"(\d+)"/) { "\"timeUnixNano\":\"\(Int($0.output.1)! + hours * 3_600_000_000_000)\"" }
  }
  let log = written("log"), other = written("other")
  guard log.count == 14, other.count == 14 else { return check(false, "a run of 14 events is 14 lines") }
  /// What both kinds of `check` find, the recorded failure aside, or nil when their exit does not say so.
  func found(_ lines: some Sequence<String>, older: some Sequence<String> = [String](), _ options: [String] = []) -> [String]? {
    let place = folder.appending(path: "changed")
    try? FileManager.default.removeItem(at: place)
    if !Array(older).isEmpty { writeLog(Array(older), place, OTLPLogFile.previousName) }
    writeLog(Array(lines), place)
    let answers = [["--allow-failures"], []].map { extra in
      let (status, answer, _) = reader(["check"] + extra + options, place)
      let names = (answer["problems"] as? [[String: Any]] ?? []).map { "\($0["problem"] ?? "") \($0["count"] ?? $0["missing"] ?? "")" }
      return (status, names.filter { !$0.hasPrefix("failed") }, names.count)
    }
    return answers[0].1 == answers[1].1 && answers.allSatisfy { ($0.0 == 1) == ($0.2 > 0) } ? answers[0].1 : nil
  }
  expectEqual(found(log), [], "a log as MEMO wrote it has no problem")
  expectEqual(found(log[..<3] + [log[2]] + log[3...]), ["duplicate_events 1"], "check finds a line that is there twice")
  expectEqual(found(log + log), ["duplicate_events 14"], "and a whole run that is, though every number is there")
  expectEqual(found(log[6...], older: log[...6]), ["duplicate_events 1"], "and a line on both sides of a rotation")
  expectEqual(found(log[..<2] + [log[3], log[2]] + log[4...]), ["out_of_order 1"], "check finds two lines that changed places")
  let mystery = log[2].replacing(#""memo.outcome","value":{"stringValue":"failed""#, with: #""memo.outcome","value":{"stringValue":"mystery""#)
  check(mystery != log[2], "line 3 can be given another outcome")
  expectEqual(found(log[..<2] + [mystery] + log[3...]), ["unknown_name 1"], "check finds an outcome that is not ok, skipped or failed")
  expectEqual(found(log[..<2] + log[3...]), ["missing_events 1"], "a line that is gone is a lost event and nothing else")

  expectEqual(found(log[7...], older: log[..<7]), [], "a rotation is no problem")
  expectEqual(found(zip(log, other).flatMap { [$0, $1] }), [], "nor are two runs that wrote by turns, with the same numbers")
  expectEqual(found(log[..<5] + log[5...].map { moved($0, hours: -1) }), [], "nor is a clock set back, since the numbers go on")

  let soon = (Date().addingTimeInterval(1800)).formatted(.iso8601)
  let glimpse = log[..<2] + [moved(log[3], hours: 1)] + log[4...]
  expectEqual(found(glimpse, ["--since", soon]), ["missing_events 1"], "--since takes in a run with one event in the time, though its last one is older")
  expectEqual(found(log, ["--since", soon]), ["no_events "], "and leaves out a run with none")
}

/// The query in the memo-events skill, run as it is written there, on questions that went each way and on older lines.
private func checkQuestionQuery(_ folder: URL) {
  func id(_ digit: String) -> String { String(repeating: digit, count: 32) }
  func failed(_ kind: String) -> [String: Any] { ["memo.outcome": "failed", "error.type": kind] }
  let request = "memo.ask.request", answer = "memo.ask.answer"
  writeLog([
    otlp("A", 1, "session.start", at: 0), otlp("A", 2, answer, at: 1, failed("busy")),
    // Question 1 recovers while question 2, asked in between, fails for good.
    otlp("A", 3, request, at: 2, failed("busy"), trace: id("1")), otlp("A", 4, request, at: 3, failed("network"), trace: id("2")),
    otlp("A", 5, request, at: 4, failed("network"), trace: id("1")), otlp("A", 6, request, at: 5, failed("network"), trace: id("2")),
    otlp("A", 7, request, at: 6, trace: id("1")), otlp("A", 8, answer, at: 7, failed("network"), trace: id("2")),
    otlp("A", 9, answer, at: 8, trace: id("1")),
    otlp("A", 10, request, at: 9, trace: id("3")), otlp("A", 11, answer, at: 10, trace: id("3")),
    otlp("A", 12, answer, at: 11, failed("no_key"), trace: id("4")), otlp("A", 13, request, at: 12, failed("busy"), trace: id("5")),
    otlp("A", 14, answer, at: 13, trace: id("0")), otlp("A", 15, answer, at: 14, trace: "not an id"), otlp("A", 16, answer, at: 15, trace: id("A")),
    otlp("A", 17, "session.end", at: 16),
  ], folder)
  let text = (try? String(contentsOf: repoRoot.appending(path: ".claude/skills/memo-events/SKILL.md"), encoding: .utf8)) ?? ""
  guard let query = text.firstMatch(of: /```sql\n([^`]*)```/)?.output.1 else { return check(false, "the skill has a query for questions") }
  let rows = reader(["sql", String(query)], folder).answer["rows"] as? [[String: Any]] ?? []
  let found = rows.map { row in
    ["requests", "failed_requests", "request_errors", "answer_error", "result"].map { "\(row[$0].flatMap { $0 is NSNull ? nil : $0 } ?? "-")" }.joined(separator: " ")
  }
  expectEqual(found, [
    "3 2 busy,network - recovered", "2 2 network,network network failed", "1 0 - - answered", "0 0 - no_key failed", "1 1 busy - no answer recorded", "0 0 - - answered",
  ], "the skill's query tells a recovery from a failure the user saw, question by question")
  expectEqual(rows.last?["trace_id"] as? String, id("a"), "an id in capitals is read as the same id")
  let later = folder.appending(path: "cut"), took: [String: Any] = ["memo.duration_ms": 6000.0]
  writeLog([
    otlp("A", 1, "session.start", at: 0), otlp("A", 2, request, at: 2, failed("busy"), trace: id("1")), otlp("A", 3, request, at: 6, trace: id("1")),
    otlp("A", 4, answer, at: 7, took, trace: id("1")), otlp("A", 5, answer, at: 20, took.merging(["memo.outcome": "skipped", "memo.skip_reason": "cancelled"]) { $1 }, trace: id("2")),
  ], later)
  let turned = folder.appending(path: "turned")
  writeLog([
    otlp("A", 1, "session.start", at: 0), otlp("A", 2, request, at: 2, failed("busy"), trace: id("1")), otlp("A", 3, answer, at: -3600, took, trace: id("1")),
  ], turned)
  let back = reader(["sql", String(query)], turned).answer["rows"] as? [[String: Any]]
  expectEqual(back?.map { $0["result"] as? String ?? "" }, ["recovered"], "a clock set back during a question does not hide its requests")
  let whole = reader(["sql", String(query)], later).answer["rows"] as? [[String: Any]]
  let part = reader(["sql", String(query), "--since", "2027-01-15T08:00:05Z"], later).answer["rows"] as? [[String: Any]]
  expectEqual([whole, part].map { $0?.map { $0["result"] as? String ?? "" } }, [["recovered", "cancelled"], ["history cut", "cancelled"]], "a question whose first request is out of sight is not called answered")
  expectAnswer(reader(["sql", "SELECT seq FROM events WHERE trace_id IS NULL AND span_id IS NULL ORDER BY seq"], folder).answer["rows"],
    #"[{"seq": 1}, {"seq": 2}, {"seq": 14}, {"seq": 15}, {"seq": 17}]"#, "older lines have no ids, an id that is all zeros or no hex is none, and every line stays")
}

private func checkSessionStates(_ base: URL) {
  try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
  let memo = Process()
  memo.executableURL = base.appending(path: "MEMO")
  memo.arguments = ["60"]
  try? FileManager.default.createSymbolicLink(atPath: base.appending(path: "MEMO").path, withDestinationPath: "/bin/sleep")
  guard (try? memo.run()) != nil else { return check(false, "a process named MEMO starts") }
  defer { memo.terminate() }
  let now = Date().timeIntervalSince1970 - 1_800_000_000, pid = Int(memo.processIdentifier)
  writeLog([
    otlp("before the pid was reused", 1, "session.start", at: now - 3600, pid: pid), otlp("this check", 1, "session.start", at: now, pid: Int(getpid())),
    otlp("MEMO", 1, "session.start", at: now, pid: pid),
  ], base)
  let states = (reader(["sessions"], base).answer["sessions"] as? [[String: Any]])?.map { "\($0["session"] ?? ""): \($0["state"] ?? "")" }
  expectEqual(states, ["before the pid was reused: unclean", "this check: unclean", "MEMO: running"], "only a live MEMO that started before the session is running")

  checkSteppedAside(base.appending(path: "second"))
  checkRealExits(base.appending(path: "exits"))
}

/// A second MEMO on the same notes file records `memo.app.lock` skipped as already_running and quits. On 2026-12-27 a
/// Mac run showed it as a crash. Only that one event, numbered 1, may excuse a missing session.end.
private func checkSteppedAside(_ folder: URL) {
  let aside: [String: Any] = ["memo.outcome": "skipped", "memo.skip_reason": "already_running"]
  func answers(_ lines: [String]) -> (state: String?, check: Int32) {
    writeLog(lines, folder)
    let sessions = reader(["sessions"], folder).answer["sessions"] as? [[String: Any]]
    return (sessions?.first?["state"] as? String, reader(["check"], folder).status)
  }
  let second = answers([otlp("second", 1, "memo.app.lock", at: 0, aside)])
  check(second == ("stepped_aside", 0), "a second MEMO that quits is no crash and no problem (\(second))")
  // Right after a rotation, before the running MEMO writes again, the older file can begin with the second MEMO's line.
  writeLog([otlp("second", 1, "memo.app.lock", at: 0, aside), otlp("main", 41, "memo.capture", at: 1)], folder, OTLPLogFile.previousName)
  writeLog([otlp("main", 42, "session.end", at: 2)], folder)
  let cut = reader(["sessions"], folder).answer["sessions"] as? [[String: Any]]
  check(cut?.last?["truncated"] as? Bool == true && reader(["check"], folder).status == 0, "a session rotation cut into is truncated though a second MEMO's line comes first")
  // Rotation dropped lines from before second 0. A session's id says whether it had begun by then.
  func born(at second: Double) -> String { EventLog.newSession(at: Date(timeIntervalSince1970: 1_800_000_000 + second)).uuidString }
  func missing(_ older: [String], _ newer: [String]) -> [String]? {
    writeLog(older, folder, OTLPLogFile.previousName)
    writeLog(newer, folder)
    return (reader(["check"], folder).answer["problems"] as? [[String: Any]])?.map { "\($0["problem"] ?? "") \($0["session"] ?? "")" }
  }
  let one = born(at: -9), two = born(at: -8), late = born(at: 1)
  expectEqual(missing([otlp(one, 31, "memo.capture", at: 0), otlp(two, 88, "memo.capture", at: 1)], [otlp(one, 32, "session.end", at: 2), otlp(two, 89, "session.end", at: 3)]), [],
    "rotation may cut into two sessions at once")
  expectEqual(missing([otlp(one, 31, "session.end", at: 0)], [otlp(two, 88, "session.end", at: 2)]), [], "also into one that was quiet until the other had ended")
  expectEqual(missing([otlp(one, 31, "memo.capture", at: 0)], [otlp(one, 32, "session.end", at: -3600)]), [], "nor does a clock set back make rotated events lost ones")
  expectEqual(missing([otlp(one, 31, "memo.capture", at: 0), otlp(late, 2, "memo.capture", at: 2)], [otlp(one, 32, "session.end", at: 3), otlp(late, 3, "session.end", at: 4)]),
    ["missing_events \(late)"], "but a session that began since then lost its start for another reason")
  try? FileManager.default.removeItem(at: folder.appending(path: OTLPLogFile.previousName))
  let crashes = [
    "a session with only its start": [otlp("s", 1, "session.start", at: 0)],
    "a session that lost its start": [otlp("s", 2, "memo.app.lock", at: 0, aside)],
    "a session that went on after the lock": [otlp("s", 1, "memo.app.lock", at: 0, aside), otlp("s", 2, "memo.capture", at: 1)],
    "a session that started before the lock": [otlp("s", 1, "session.start", at: 0), otlp("s", 2, "memo.app.lock", at: 0, aside)],
    "another event alone": [otlp("s", 1, "memo.app.lock", at: 0, ["memo.outcome": "failed", "error.type": "lock_unavailable"])],
  ]
  for (label, lines) in crashes.sorted(by: { $0.key < $1.key }) {
    let found = answers(lines)
    check(found == ("unclean", 1), "\(label) is still unclean (\(found))")
  }
}

/// `memo-check --event-session FOLDER end|abort|kill` records a session as MEMO does and leaves it that way.
func runEventSession(_ folder: String, _ exit: String) -> Never {
  Events.start(EventLog(folder: URL(fileURLWithPath: folder), version: "check"))
  Events.record(.noteAdd, count: 1)
  switch exit {
  case "abort": abort()
  case "kill": kill(getpid(), SIGKILL)
  default: Events.end()
  }
  Foundation.exit(0)
}

private func checkRealExits(_ base: URL) {
  for (exit, state, last) in [("end", "ended", "session.end"), ("abort", "unclean", "memo.note.add"), ("kill", "unclean", "memo.note.add")] {
    let folder = base.appending(path: exit), process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = ["--event-session", folder.path, exit]
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return check(false, "memo-check starts itself") }
    process.waitUntilExit()
    let sessions = reader(["sessions"], folder).answer["sessions"] as? [[String: Any]]
    let found = [sessions?.first?["state"] as? String, sessions?.first?["last_event"] as? String]
    check(found == [state, last] && (process.terminationReason == .uncaughtSignal) == (exit != "end"), "a process that ends by \(exit) is \(state) (\(found))")
    expectEqual(reader(["check"], folder).status, exit == "end" ? 0 : 1, "and check \(exit == "end" ? "passes" : "reports it")")
  }
}

private func checkCrashReports(_ folder: URL) {
  writeLog([otlp("A", 1, "session.start", at: 0, pid: 4321), otlp("A", 2, "memo.capture", at: 5, pid: 4321)], folder)
  let reports = folder.appending(path: "reports")
  let header = #"{"app_name":"MEMO","timestamp":"2027-01-15 17:00:09.00 +0900","app_version":"0.1.0","name":"MEMO"}"#
  let body = """
    {"pid": 4321, "procName": "MEMO", "procPath": "/Users/owner/dev/MEMO.app/Contents/MacOS/MEMO", "parentProc": "Private Editor",
     "procLaunch": "2027-01-15 16:59:59.0000 +0900", "captureTime": "2027-01-15 17:00:08.5000 +0900", "bundleInfo": {"CFBundleShortVersionString": "0.1.0", "CFBundleIdentifier": "io.github.ikusaba-tohki-0415.memo"},
     "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP", "message": "private note"},
     "termination": {"namespace": "SIGNAL", "code": 5, "indicator": "private note", "byProc": "Private Editor"},
     "asi": {"libswiftCore.dylib": ["Fatal error: private note"]}, "faultingThread": 1,
     "usedImages": [{"name": "libswiftCore.dylib", "path": "/usr/lib/swift/libswiftCore.dylib"},
       {"name": "MEMO", "path": "/Users/owner/dev/MEMO.app/Contents/MacOS/MEMO"}],
     "threads": [{"frames": [{"imageIndex": 1, "symbol": "main"}]},
       {"triggered": true, "frames": [{"imageIndex": 0, "symbol": "_assertionFailure"}, {"imageIndex": 1, "symbol": "PanelModel.save()"},
         {"imageIndex": 1, "imageOffset": 4096, "symbol": "/Users/owner/private"}]}]}
    """
  writeLog([header, body], reports, "MEMO-2027-01-15-170009.ips")
  writeLog([header, "{"], reports, "MEMO-2027-01-15-180000.ips")
  writeLog([header, body], reports, "Other-2027-01-15-170009.ips")
  let (_, answer, text) = reader(["crashes", "--reports", reports.path], folder)
  expectAnswer(answer, """
    {"crashes": [{"time": "2027-01-15T08:00:08.500Z", "pid": 4321, "exception_type": "EXC_BREAKPOINT", "signal": "SIGTRAP",
       "termination_namespace": "SIGNAL", "termination_code": 5, "version": "0.1.0", "functions": ["PanelModel.save()", "MEMO + 4096"],
       "session": "A", "revision": "r1", "last_event": "memo.capture"}], "unreadable_reports": 1}
    """, "crashes gives the crash, MEMO's functions on its thread and the session it ended")
  // The same pid a day later, and the same process under another version, are not the session above.
  for (from, to) in [("2027-01-15 1", "2027-01-16 1"), (#"ShortVersionString": "0.1.0""#, #"ShortVersionString": "0.2.0""#)] {
    let other = folder.appending(path: "other")
    writeLog([header, body.replacingOccurrences(of: from, with: to)], other, "MEMO-2027-01-16-170009.ips")
    let crash = (reader(["crashes", "--reports", other.path], folder).answer["crashes"] as? [[String: Any]])?.first
    check(crash?["pid"] as? Int == 4321 && crash?["session"] is NSNull && crash?["revision"] is NSNull, "crashes blames no session of another \(to.hasPrefix("2027") ? "process with that pid" : "version")")
  }
  check(!text.isEmpty && !["owner", "rivate"].contains { text.contains($0) }, "crashes leaves out paths, messages and other apps")
}

// The vocabulary

/// Swift without its comments, so that a call in one does not count.
private func code(_ file: URL) -> String {
  let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
  return text.components(separatedBy: "\n").map { $0.replacingOccurrences(of: #"(^|\s)//.*"#, with: "", options: .regularExpression) }
    .joined(separator: "\n")
}

/// What each match of `pattern`, which ends in an opening bracket, encloses.
private func enclosed(_ pattern: String, in source: String) -> [Substring] {
  guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
  return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
    guard let start = Range(match.range, in: source)?.upperBound else { return nil }
    var depth = 1
    let end = source[start...].firstIndex { character in
      if "({".contains(character) { depth += 1 } else if ")}".contains(character) { depth -= 1 }
      return depth == 0
    }
    return source[start..<(end ?? source.endIndex)]
  }
}

/// The cases of `type` that `source` can record. A bare `.busy` may be another enum's, so only these places count: the
/// arguments of `doors` and of functions that take a `type`, the value of a variable or function of that type, and
/// `Type.name`. The pattern of a `case` in a switch is what is asked, not what is recorded.
private func recorded(_ type: String, doors: [String], in source: String) -> Set<String> {
  let name = #"(?:MemoEvents\.)?\#(type)\b\??"#
  func matches(_ text: some StringProtocol, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
  let functions = source.matches(of: /func (\w+)(?:<[^>]*>)?\(([^{]*)/).filter { matches($0.output.2, ": \(name)") }.map { "\\b\($0.output.1)\\(" }
  let places = (doors + functions + [#"(?::|->) \#(name)\s*(?:=\s*)?\{"#]).flatMap { enclosed($0, in: source) }.map(String.init)
    + source.components(separatedBy: "\n").filter { matches($0, ": \(name) =") }
  let bare = places.map { $0.replacing(/\bcase [^:\n]*:/, with: "") }.flatMap { $0.matches(of: /(?:^|[^\w)\]?])\.(\w+)/).map { String($0.output.1) } }
  let qualified = source.components(separatedBy: "\(type).").dropFirst().map { String($0.prefix { $0.isLetter || $0.isNumber }) }
  return Set(bare + qualified)
}

private func checkEventVocabulary() {
  let source = ["Sources/Memo", "Sources/MemoCore"].flatMap { folder -> [URL] in
    (try? FileManager.default.contentsOfDirectory(at: repoRoot.appending(path: folder), includingPropertiesForKeys: nil)) ?? []
  }.filter { $0.pathExtension == "swift" }.map(code).joined(separator: "\n")
  let failed = #"\.failed\("#, skipped = #"\.skipped\("#
  let operations = recorded("Operation", doors: [#"\bEvents\.record\("#], in: source)
  let session = [(MemoEvents.Operation.sessionStart, "Events.start("), (.sessionEnd, "Events.end(")].filter { source.contains($0.1) }.map { "\($0.0)" }
  func unused<T>(_ cases: [T], _ used: Set<String>) -> [String] { cases.map { "\($0)" }.filter { !used.contains($0) } }
  expectEqual(unused(MemoEvents.Operation.allCases, operations.union(session)), [], "MEMO records every Operation")
  expectEqual(unused(Fault.allCases, recorded("Fault", doors: [failed], in: source)), [], "MEMO records every Fault")
  expectEqual(unused(SkipReason.allCases, recorded("SkipReason", doors: [skipped], in: source)), [], "MEMO records every SkipReason")
  let sample = """
    Events.record(done ? .undo : .redo, .failed(.busy))
    mode = .capture
    let why: SkipReason = .paused
    func skip<T>(_ value: T, _ why: SkipReason) {}
    skip(1, .editing)
    var fault: Fault { switch self { case .blocked: .unwritable; case .full: .network } }
    let lost: Fault? = none ? nil : .keychain
    """
  expectEqual(recorded("Operation", doors: [#"\bEvents\.record\("#], in: sample).intersection(["undo", "redo", "capture"]), ["undo", "redo"],
    "the usage rule counts a recorded case and not another enum's")
  expectEqual(recorded("SkipReason", doors: [skipped], in: sample), ["paused", "editing"], "and tells a skip reason from a fault of the same name")
  expectEqual(recorded("Fault", doors: [failed], in: sample), ["busy", "unwritable", "network", "keychain"], "and finds the faults a property or a variable chooses")

  let text = /\b(String|Substring|StaticString|Character|URL|Data|Any|CustomStringConvertible)\b/
  let doors = code(repoRoot.appending(path: "Sources/MemoEvents/Event.swift")).components(separatedBy: "\n")
    .filter { $0.replacing(/enum \w+: String,/, with: "").contains(text) }
  expectEqual(doors, [], "Event.swift takes no text, so no private text can reach the log")
  let record = enclosed(#"func record\("#, in: code(repoRoot.appending(path: "Sources/MemoEvents/EventLog.swift")))
  check(record.count == 2 && !record.contains { $0.contains(text) }, "neither do the functions that record")
}
