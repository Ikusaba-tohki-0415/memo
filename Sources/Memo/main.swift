import AppKit
import MemoCore

if let flag = CommandLine.arguments.firstIndex(of: "--render") {
  exit(MainActor.assumeIsolated { Snapshot.run(Array(CommandLine.arguments[(flag + 1)...])) })
}

if CommandLine.arguments.contains("--selfcheck") {
  exit(MainActor.assumeIsolated { SelfCheck.run() })
}

let notesURL = BoardStore.defaultURL()
guard let notesLock = NotesLock(notesURL: notesURL) else {
  NSLog("MEMO is already running for \(notesURL.path). Exiting.")
  exit(0)
}
let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
