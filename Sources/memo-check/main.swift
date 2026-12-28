import Foundation
import MemoCore

// Whatever reaches BoardStore.defaultURL() during a run gets this throwaway file, never the owner's notes. A development
// build of the attachment checks wrote eleven files into the owner's real attachments folder on 2026-11-18.
let isolatedNotes = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())/notes.md")
setenv("MEMO_NOTES_PATH", isolatedNotes.path, 1)

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--try-lock" {
  exit(NotesLock(notesURL: URL(fileURLWithPath: CommandLine.arguments[2])) == nil ? 1 : 0)
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--event-session" {
  runEventSession(CommandLine.arguments[2], CommandLine.arguments[3])
}
if CommandLine.arguments.dropFirst().first == "--bench" { runPanelBench() }
// `memo-check --replay FILE` plays a keylog recording (scripts/keylog.swift) through the gesture detectors MEMO's
// key tap uses, and prints each gesture with the event that made it.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--replay" {
  guard let text = try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8) else {
    print("cannot read \(CommandLine.arguments[2])")
    exit(2)
  }
  let events = RecordedKey.parse(text)
  let made = KeyGestures.replay(events)
  for (index, event) in events.enumerated() {
    let gesture = made.first { $0.index == index }.map { "  -> \($0.gesture)" } ?? ""
    let ms = Double(event.t &- events[0].t) / 1e6
    print(String(format: "%8.1f ms  key %2lld  flags 0x%llx%@", ms, event.keyCode, event.flags, gesture))
  }
  print("\(events.count) events, gestures: \(made.map { "\($0.gesture)" })")
  exit(made.isEmpty ? 1 : 0)
}

// `memo-check --repo DIR` lists the lines of DIR's Sources, scripts, tests and AGENTS.md that break the repository rules.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--repo" {
  let found = repoViolations(root: URL(fileURLWithPath: CommandLine.arguments[2]))
  found.forEach { print($0) }
  exit(found.isEmpty ? 0 : 1)
}
checkEvents()
checkDoubleTap()
checkShiftChord()
checkCommandDoubleTap()
checkMarkdownFile()
checkBoard()
checkMerge()
checkHTML()
checkHTMLTagSoup()
checkStore()
checkHTMLCode()
checkHTMLCodeSoup()
checkMarkdownEscape()
checkCaptureRules()
checkPasteboard()
checkCaptureText()
checkPanel()
checkMarkdownBlocks()
checkAttachments()
checkDrawing()
checkDrawingRender()
checkDrawingBackdrop()
checkDrops()
checkChat()
checkGeminiAnswer()
checkCancellableStart()
checkRepo()
checkGuard()
checkRedGreen()
expectEqual(BoardStore.defaultURL().path, isolatedNotes.path, "after every check, the default notes file is still memo-check's own")
finishChecks()
