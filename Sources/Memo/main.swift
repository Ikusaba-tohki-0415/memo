import AppKit
import MemoCore
import MemoEvents

if let flag = CommandLine.arguments.firstIndex(of: "--render") {
  exit(MainActor.assumeIsolated { Snapshot.run(Array(CommandLine.arguments[(flag + 1)...])) })
}

if CommandLine.arguments.contains("--selfcheck") {
  exit(MainActor.assumeIsolated { SelfCheck.run() })
}

let bundle = Bundle.main.infoDictionary
let eventLog = EventLog(
  folder: EventLog.folder(), version: bundle?["CFBundleShortVersionString"] as? String ?? "dev", revision: bundle?["MEMORevision"] as? String)
let notesURL = BoardStore.defaultURL()
guard let notesLock = NotesLock(notesURL: notesURL) else {
  // Not `Events.start`: a process that steps aside has no session.
  eventLog.record(.init(.instanceLock, .skipped(.alreadyRunning)))
  NSLog("MEMO is already running for this notes file. Exiting.")
  exit(0)
}
Events.start(eventLog)
if let code = notesLock.failure {
  Events.record(.instanceLock, .failed(.lockUnavailable, SystemCode(.posix, Int(code))))
} else {
  Events.record(.instanceLock)
}
let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
