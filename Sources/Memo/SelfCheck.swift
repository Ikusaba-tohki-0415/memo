import AppKit
import MemoCore
import SwiftUI
import UniformTypeIdentifiers

/// Checks the app's side of attachments without a screen or the user's clipboard: `MEMO --selfcheck`. It drives the real
/// panel model and views offscreen, with a notes file in a temporary folder, a pasteboard of its own and throwaway settings.
@MainActor
enum SelfCheck {
  private static var failures: [String] = []
  private static var toasts: [String] = []
  private static var passed = 0

  /// Keys from the keyboard, not sent by a check, that reached an offscreen window: the owner's typing in another app.
  private static var foreignKeys = 0

  /// Raised by an observation's onChange, which may run on any thread.
  private final class Flag: @unchecked Sendable {
    var raised = false
  }

  private static func check(_ ok: Bool, _ label: String) {
    if ok { passed += 1 } else { failures.append(label); print("FAIL  \(label)") }
  }

  private static func spin(timeout: Double = 3, until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
  }

  /// Turns the main run loop one pass at a time until `started`, so a check acts while the work it started is still
  /// under way. A fixed 5 ms wait let a 40 MB copy finish first on a CI runner, and the race the check is for never
  /// happened.
  private static func spinUntilStarted(_ started: () -> Bool) {
    let deadline = Date().addingTimeInterval(3)
    while !started(), Date() < deadline { RunLoop.main.run(mode: .default, before: Date()) }
  }

  static func run() -> Int32 {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("memo-selfcheck-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let notes = dir.appendingPathComponent("notes.md")
    try? "## Work\n- [ ] first\n- [ ] second\n".write(to: notes, atomically: true, encoding: .utf8)
    let store = BoardStore(fileURL: notes)
    let model = PanelModel(store: store, prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.github.ikusaba-tohki-0415.memo.selfcheck.\(UUID().uuidString)"))
    model.pasteboard = pasteboard
    defer { pasteboard.releaseGlobally() }
    model.notify = { toasts.append($0) }

    checkCopy(model, store, pasteboard, dir)
    checkPaste(model, store, pasteboard, dir)
    checkAttachToNote(model, store, dir)
    checkDrop(model, store, dir)
    checkDropMakesNote(model, store)
    checkComposerHeading(model)
    checkDropsReachTheComposer()
    checkDrawingNote(model, store, dir)
    checkAttachInterleavings(dir)
    checkDrawingCanvas()
    checkDrawingHistoryButtons()
    checkPanelClicks(dir)
    checkDisplayHop(dir)
    checkDeleteDone(dir)
    checkDragRedraws(dir)
    checkDragImage()
    checkLongMessage()
    checkTurnedPhotoTile(dir)
    checkHighlightDuringCapture()
    checkAPIKey()
    checkAskModel()
    // The panel the checks drive is not a nonactivating one, so it never takes the keyboard from the app in front.
    check(foreignKeys == 0, "no key typed in another app reached the offscreen panel (\(foreignKeys) arrived)")

    if failures.isEmpty {
      print("memo --selfcheck: \(passed) checks passed")
      return 0
    }
    print("memo --selfcheck: \(failures.count) failed, \(passed) passed")
    return 1
  }

  /// A fake Gemini that answers only when told to, so a check can act while a question is waiting.
  @MainActor
  private final class FakeGemini {
    private(set) var asked: [Conversation] = []
    private var waiting: [CheckedContinuation<Result<String, ChatFailure>, Never>] = []

    func send(_ conversation: Conversation) async -> Result<String, ChatFailure> {
      asked.append(conversation)
      return await withCheckedContinuation { waiting.append($0) }
    }

    func answer(_ result: Result<String, ChatFailure>) {
      guard !waiting.isEmpty else { return }
      waiting.removeFirst().resume(returning: result)
    }
  }

  /// The Ask panel's model: one request per question, a retry asks the same question once more, and an answer to a
  /// conversation that was started over since is dropped.
  private static func checkAskModel() {
    let gemini = FakeGemini()
    let model = AskModel { await gemini.send($0) }
    func settle() { spin(timeout: 0.2) { false } }

    model.draft = "first"
    model.submit()
    spin { gemini.asked.count == 1 }
    check(gemini.asked.count == 1 && model.draft.isEmpty && model.isWaiting, "a question is sent once and empties the composer")
    model.draft = "second"
    model.submit()
    model.send("third")
    settle()
    check(gemini.asked.count == 1, "a question asked while one is waiting makes no second request (\(gemini.asked.count) made)")
    check(model.draft == "second" && model.conversation.messages.map(\.text) == ["first"], "and it is kept in the composer, not added to the conversation")

    gemini.answer(.failure(.busy))
    spin { model.conversation.reply == .failed(.busy) }
    check(model.conversation.reply == .failed(.busy), "a failed answer shows as failed")
    model.retry()
    spin { gemini.asked.count == 2 }
    settle()
    check(gemini.asked.count == 2, "a retry makes exactly one more request (\(gemini.asked.count) made)")
    check(
      gemini.asked.last?.messages.map(\.text) == ["first"] && model.conversation.messages.map(\.text) == ["first"],
      "and asks the same question again, without repeating it in the conversation")
    gemini.answer(.success("an answer"))
    spin { !model.isWaiting }
    check(model.conversation.messages.map(\.text) == ["first", "an answer"], "the retried question gets its answer")

    model.send("one more")
    spin { gemini.asked.count == 3 }
    let quote = Quote(text: "a new selection", app: "Safari")
    model.startOver(quote: quote)
    model.send("")
    spin { gemini.asked.count == 4 }
    gemini.answer(.success("too late"))
    settle()
    check(
      model.conversation.quote == quote && model.conversation.messages.map(\.text) == [Conversation.defaultQuestion] && model.isWaiting,
      "an answer to the conversation before Start Over is not taken as the new question's answer")
    gemini.answer(.success("fresh"))
    spin { !model.isWaiting }
    check(
      model.conversation.messages.map(\.text) == [Conversation.defaultQuestion, "fresh"],
      "the new conversation asks and gets its own answer (\(model.conversation.messages.map(\.text)))")

    for (failure, actions) in [
      (ChatFailure.busy, [FailureNotice.Action.retry]), (.network("offline"), [.retry]), (.noKey, [.openSettings, .retry]),
      (.badKey, [.openSettings, .retry]),
    ] {
      check(FailureNotice(failure).actions == actions, "a \(failure) failure offers \(actions.map(\.title))")
    }
    check(FailureNotice(.network("The request timed out.")).message == "The request timed out.", "a network failure shows its own message")
    for failure in [ChatFailure.rateLimited, .blocked("SAFETY")] {
      check(FailureNotice(failure).actions.isEmpty, "a \(failure) failure offers nothing to press")
    }
  }

  /// Round-trips a key through the login keychain under a service of its own, and leaves nothing there.
  private static func checkAPIKey() {
    let key = APIKey(service: "io.github.ikusaba-tohki-0415.memo.selfcheck")
    try? key.delete()
    defer { try? key.delete() }
    check(key.read() == nil, "the selfcheck keychain item starts empty")
    check((try? key.save("first-key")) != nil && key.read() == "first-key", "a saved key reads back")
    check((try? key.save("  second-key\n")) != nil && key.read() == "second-key", "saving again replaces the key, trimmed")
    check((try? key.save(" \n")) != nil && key.read() == nil, "saving a blank key deletes it")
    check((try? key.save("third-key")) != nil && (try? key.delete()) != nil && key.read() == nil, "deleting a key leaves none")
    check((try? key.delete()) != nil, "deleting a key that is not there succeeds")
    for (value, expected) in [(" env-key\n", "env-key"), ("", nil)] {
      let source = APIKey.gemini(environment: [APIKey.environmentName: value])
      guard case .environment = source else { return check(false, "MEMO_GEMINI_KEY=\(value.debugDescription) keeps the keychain out") }
      check(source.key == expected, "MEMO_GEMINI_KEY=\(value.debugDescription) gives the key \(expected ?? "none")")
    }
  }

  /// `attach` copies off the main thread, so wait for it as a caller would.
  @discardableResult
  private static func attach(_ model: PanelModel, _ sources: [AttachmentSource], to target: AttachTarget) -> AttachResult {
    var result: AttachResult?
    Task { result = await model.attach(sources, to: target) }
    spin { result != nil }
    return result ?? AttachResult()
  }

  /// Where a file copied for the draft lands, in every order of up to three panel actions (`AttachInterleavings`).
  private static func checkAttachInterleavings(_ dir: URL) {
    let (runs, wrong) = AttachInterleavings.run(in: dir.appendingPathComponent("interleavings"))
    wrong.prefix(5).forEach { print("      \($0)") }
    check(wrong.isEmpty, "a file copied for the draft lands where it belongs in every order of up to 3 panel actions (\(runs) runs, \(wrong.count) wrong)")
  }

  private static func png(_ color: NSColor) -> Data { SampleImages.window(color, color) }

  private static func fileURLs(_ pasteboard: NSPasteboard) -> [String] {
    (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
      .map { $0.resolvingSymlinksInPath().path }
  }

  private static func noteID(_ store: BoardStore, _ prefix: String) -> NoteID? {
    store.board.allNotes.first { $0.text.hasPrefix(prefix) }?.id
  }

  private static func checkCopy(_ model: PanelModel, _ store: BoardStore, _ pasteboard: NSPasteboard, _ dir: URL) {
    guard let shot = try? store.attachments.add(.image(png(.systemTeal), title: "Shot")),
      let doc = try? store.attachments.add(.data(Data("doc".utf8), name: "Report 1.txt"))
    else { return check(false, "the sample attachments can be made") }
    store.update { board in
      board.add(Attachments.append([shot, doc], to: "see these"))
      board.add(Attachments.append([shot], to: ""))
      board.add("plain words")
    }
    let withFiles = noteID(store, "see these")!
    let onlyPicture = noteID(store, "![](")!
    let plain = noteID(store, "plain")!
    let shotPath = store.attachments.fileURL(for: shot).resolvingSymlinksInPath().path
    let docPath = store.attachments.fileURL(for: doc).resolvingSymlinksInPath().path

    model.perform(.copy, on: [withFiles])
    check(pasteboard.string(forType: .string) == "see these", "copying a note with attachments puts its text, without the attachment lines, on the clipboard")
    check(fileURLs(pasteboard) == [shotPath, docPath], "copying a note with attachments puts its files on the clipboard as file URLs, in order")
    check(fileURLs(pasteboard).first.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } == png(.systemTeal), "the file on the clipboard is the attached picture")
    check(toasts.last == "Copied", "copying says Copied")

    model.perform(.copyAsList, on: [withFiles, plain])
    check(pasteboard.string(forType: .string) == "- see these\n- plain words", "copy as list gives list text and still carries the files")
    check(fileURLs(pasteboard) == [shotPath, docPath], "copy as list carries each file once")

    model.perform(.copy, on: [onlyPicture])
    check(pasteboard.data(forType: .png) == png(.systemTeal) && fileURLs(pasteboard).isEmpty, "copying a note that is only a PNG picture puts the picture on the clipboard as image data, with no file URL")
    check((pasteboard.string(forType: .string) ?? "").isEmpty, "and no text")

    model.perform(.copy, on: [withFiles, onlyPicture])
    check(fileURLs(pasteboard) == [shotPath, docPath] && pasteboard.data(forType: .png) == nil, "a copy with a file that is not a PNG sends every file as a file URL")

    store.update { board in board.add(Attachments.append([shot], to: "caption two")) }
    let second = noteID(store, "caption two")!
    model.perform(.copy, on: [withFiles, second])
    check(fileURLs(pasteboard) == [shotPath, docPath], "the same picture in two notes is copied once")

    if let other = try? store.attachments.add(.image(png(.systemRed), title: "Other")) {
      store.update { board in board.add(Attachments.append([other], to: "red one")) }
      model.perform(.copy, on: [onlyPicture, noteID(store, "red one")!])
      let items = pasteboard.pasteboardItems ?? []
      check(items.count == 2 && fileURLs(pasteboard).isEmpty, "two PNG pictures leave as two image items and no file URL")
      check(items.first?.data(forType: .png) == png(.systemTeal) && items.first?.string(forType: .string) == "red one", "the text rides with the first picture")
      check(items.last?.data(forType: .png) == png(.systemRed) && items.last?.string(forType: .string) == nil, "and the next picture is an item of its own")
    }

    let bulky = dir.appendingPathComponent("bulky.png")
    try? Data(count: 41_000_000).write(to: bulky)
    if let big = try? store.attachments.add(.file(bulky)) {
      store.update { board in board.add(Attachments.append([big], to: "bulky one")) }
      model.perform(.copy, on: [noteID(store, "bulky one")!])
      check(pasteboard.data(forType: .png) == nil && fileURLs(pasteboard).count == 1, "pictures too big to keep on the clipboard go as a file URL")
    }

    model.perform(.copy, on: [plain])
    check(pasteboard.string(forType: .string) == "plain words" && fileURLs(pasteboard).isEmpty, "a text-only note copies as text alone, with no file")
    check(pasteboard.pasteboardItems?.count == 1, "a text-only copy is one clipboard item, as it always was")

    model.perform(.copy, on: [plain, withFiles])
    check(pasteboard.string(forType: .string) == "see these\n\nplain words", "a plain note and one with files copy together in order")

    try? FileManager.default.removeItem(at: store.attachments.fileURL(for: doc))
    model.perform(.copy, on: [withFiles])
    check(pasteboard.data(forType: .png) == png(.systemTeal) && fileURLs(pasteboard).isEmpty, "a missing file is left out and the rest still copies, a lone picture as image data")
    check(pasteboard.string(forType: .string) == "see these\n\n[Report-1.txt](attachments/Report-1.txt)", "its reference stays in the copied text")
    check(toasts.last == "Copied, 1 attachment is missing", "a missing file is mentioned")
    try? FileManager.default.removeItem(at: store.attachments.fileURL(for: shot))
    model.perform(.copy, on: [onlyPicture])
    check(
      fileURLs(pasteboard).isEmpty && pasteboard.string(forType: .string)?.hasPrefix("![](attachments/Shot-") == true,
      "copying a note whose only file is missing copies its reference, not an empty clipboard")
  }

  private static func checkPaste(_ model: PanelModel, _ store: BoardStore, _ pasteboard: NSPasteboard, _ dir: URL) {
    func putPicture(_ data: Data) {
      pasteboard.clearContents()
      pasteboard.setData(data, forType: .png)
      pasteboard.setData(NSBitmapImageRep(data: data)?.tiffRepresentation, forType: .tiff)
    }
    model.setFocus(.list)
    pasteboard.clearContents()
    pasteboard.setString("just words", forType: .string)
    check(!model.paste().handled, "pasting text is left to the text field")
    check(model.state.pending.isEmpty, "and attaches nothing")

    let picture = png(.systemOrange)
    putPicture(picture)
    let result = model.paste()
    check(result.handled && result.insert == nil, "pasting a picture in the list is handled")
    check(model.state.focus == .composer, "and moves to the composer")
    spin { model.state.pending.count == 1 }
    check(model.state.pending.count == 1, "and waits there as one attachment")
    if let pending = model.state.pending.first {
      check(pending.name.hasPrefix("Pasted-image-") && pending.name.hasSuffix(".png"), "a pasted picture gets a stamped PNG name")
      check((try? Data(contentsOf: store.attachments.fileURL(for: pending))) == picture, "and is saved with the picture's bytes")
    }
    check(toasts.last == "Attached 1 file", "attaching says Attached 1 file")

    model.state.draft = "caption"
    let before = store.board.allNotes.count
    model.addFromComposer()
    check(store.board.allNotes.count == before + 1, "Return saves the note")
    check(store.board.allNotes.last.map { Attachments.split($0.text).body == "caption" && Attachments.split($0.text).attachments.count == 1 } == true, "with its text and one attachment")
    check(model.state.pending.isEmpty && model.state.draft.isEmpty, "and empties the composer")

    // A file copied in Finder: URL plus its name as text.
    let source = dir.appendingPathComponent("Quarterly Report 2.txt")
    try? Data("report".utf8).write(to: source)
    pasteboard.clearContents()
    pasteboard.writeObjects([source as NSURL])
    pasteboard.setString(source.lastPathComponent, forType: .string)
    model.setFocus(.composer)
    let files = model.paste()
    check(files.handled && files.insert == nil, "pasting a file from Finder attaches it and does not paste its name")
    spin { !model.state.pending.isEmpty }
    check(model.state.pending.map(\.name) == ["Quarterly-Report-2.txt"], "the file is attached under a clean name")
    check(FileManager.default.fileExists(atPath: source.path), "the original file stays")
    if let pending = model.state.pending.first {
      model.removePending(pending)
      check(model.state.pending.isEmpty && !store.attachments.exists(pending), "removing a waiting attachment deletes its copy")
    }
    check(FileManager.default.fileExists(atPath: source.path), "and never the original")
    model.addFromComposer()

    // Files and text that is not their names: both.
    pasteboard.clearContents()
    pasteboard.writeObjects([source as NSURL])
    pasteboard.setString("some words", forType: .string)
    check(model.paste().insert == "some words", "text that is not the file's name is handed back to be pasted too")
    spin { !model.state.pending.isEmpty }
    if let waiting = model.state.pending.first { model.removePending(waiting) }

    // A secret is never an attachment.
    putPicture(picture)
    pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(PasteboardPolicy.concealedType))
    check(!model.paste().handled && model.state.pending.isEmpty, "a concealed clipboard is not attached")

    // While a note is edited, the reference goes into its draft.
    guard let id = noteID(store, "first") else { return check(false, "the first note exists") }
    model.setFocus(.list)
    model.perform(.edit, on: [id])
    putPicture(picture)
    check(model.paste().handled, "pasting a picture while editing is handled")
    spin { model.state.editDraft.contains("![](attachments/Pasted-image-") }
    check(model.state.editDraft.contains("![](attachments/Pasted-image-"), "and puts the reference in the edit draft")
    check(store.board.note(id)?.text == "first", "the note itself is not changed until the edit is saved")
    model.setFocus(.list)
    check(store.board.note(id).map { Attachments.split($0.text).attachments.count == 1 } == true, "saving the edit keeps the attachment")

    // Files together with text that is not their names, pasted into a note being edited: the text and the reference both stay.
    pasteboard.clearContents()
    pasteboard.writeObjects([source as NSURL])
    pasteboard.setString("some words", forType: .string)
    model.perform(.edit, on: [id])
    let combined = model.paste()
    check(combined.handled && combined.insert == nil, "pasting files and text while editing is handled by the model")
    spin { model.state.editDraft.contains("attachments/Quarterly-Report-2") }
    check(model.state.editDraft.contains("some words") && model.state.editDraft.contains("[Quarterly-Report-2.txt](attachments/Quarterly-Report-2.txt)"), "the pasted text and the reference are both in the draft")
    let draft = model.state.editDraft
    if let words = draft.range(of: "some words"), let reference = draft.range(of: "[Quarterly-Report-2") {
      check(words.lowerBound < reference.lowerBound, "with the reference after the text")
    } else {
      check(false, "with the reference after the text")
    }
    model.setFocus(.list)

    // Searching and typing while attachments are pending are not affected.
    model.setFocus(.search)
    putPicture(picture)
    check(!model.paste().handled, "pasting a picture in the search box is left alone")
  }

  private static func checkAttachToNote(_ model: PanelModel, _ store: BoardStore, _ dir: URL) {
    guard let id = noteID(store, "second") else { return check(false, "the second note exists") }
    model.setFocus(.list)
    let result = attach(model, [.data(Data("x".utf8), name: "a.txt"), .file(dir.appendingPathComponent("not there.txt"))], to: .note(id))
    check(result.added.count == 1 && result.failures.count == 1, "attaching reports what worked and what did not")
    check(store.board.note(id)?.text == "second\n\n[a.txt](attachments/a.txt)", "attaching to a note adds the reference to its text")
    model.perform(.toggleDone, on: [id])
    model.perform(.toggleDone, on: [id])
    for _ in 0..<2 { model.perform(.undo) }
    model.perform(.undo)
    check(store.board.note(id)?.text == "second", "undo takes the attachment back out of the note")
    check(store.attachments.exists(Attachment(name: "a.txt")!), "and leaves the file")

    // The note is deleted while the file is copied: nothing claims it was attached, and the copy nothing names is gone.
    let doomed = store.update { $0.add("doomed note") }
    var messages: [String] = []
    let notify = model.notify
    model.notify = { messages.append($0) }
    defer { model.notify = notify }
    let notesBefore = store.board.allNotes.map(\.text)
    var finished: AttachResult?
    Task { finished = await model.attach([.data(Data("late".utf8), name: "late.txt")], to: .note(doomed)) }
    store.update { $0.delete([doomed]) }
    spin { finished != nil }
    let leftover = (try? FileManager.default.contentsOfDirectory(atPath: store.attachments.url.path))?.filter { $0.hasPrefix("late") } ?? []
    check(!messages.contains { $0.hasPrefix("Attached") } && messages.count == 1 && finished?.added.isEmpty == true,
      "a file copied for a note deleted meanwhile is not reported as attached (messages \(messages))")
    check(leftover.isEmpty && store.board.allNotes.map(\.text) == notesBefore.filter { $0 != "doomed note" },
      "and its copy is removed, with no other note changed")
  }

  private static func checkDrop(_ model: PanelModel, _ store: BoardStore, _ dir: URL) {
    let file = dir.appendingPathComponent("Dropped one.txt")
    try? Data("dropped".utf8).write(to: file)
    model.state.pending = []
    // A note is being typed, so the drops below wait in the composer with it (checkDropMakesNote has the empty one).
    model.state.draft = "a caption"
    let drag = NSPasteboard(name: NSPasteboard.Name("io.github.ikusaba-tohki-0415.memo.selfcheck.drag.\(UUID().uuidString)"))
    defer { drag.releaseGlobally() }

    // Finder names the file by a file reference URL.
    drag.clearContents()
    let reference: NSURL = (file as NSURL).fileReferenceURL().map { $0 as NSURL } ?? (file as NSURL)
    drag.writeObjects([reference])
    model.drop(AttachmentIntake.droppedItems(from: drag), onto: .composer)
    spin { !model.state.pending.isEmpty }
    check(model.state.pending.map(\.name) == ["Dropped-one.txt"], "a dropped file attaches to the composer")

    // A picture dragged out of a page in Chrome, written the way Chrome writes it (tests/probes/drop-lab.swift): the WebP's
    // bytes, the page's URL and a promise of a file, on one item.
    let webp = SampleImages.webp
    let chrome = NSPasteboardItem()
    chrome.setString("https://example.com/sunflower.webp", forType: .URL)
    chrome.setData(webp, forType: .init("org.webmproject.webp"))
    chrome.setData(Data(), forType: .init("com.apple.pasteboard.promised-file-url"))
    chrome.setString("org.webmproject.webp", forType: .init("com.apple.pasteboard.promised-file-content-type"))
    drag.clearContents()
    drag.writeObjects([chrome])
    let items = AttachmentIntake.droppedItems(from: drag)
    check(items.count == 1 && items[0].picture?.data == webp && items[0].fileURL == nil, "a Chrome drag is read as its picture bytes")
    model.drop(items, onto: .composer)
    spin { model.state.pending.count == 2 }
    let saved = model.state.pending.count == 2 ? try? Data(contentsOf: store.attachments.fileURL(for: model.state.pending[1])) : nil
    check(model.state.pending.count == 2 && model.state.pending[1].name.hasPrefix("Dropped-image-"), "a dropped WebP with no file behind it is attached")
    check(saved.flatMap { NSBitmapImageRep(data: $0) }.map { "\($0.pixelsWide)x\($0.pixelsHigh)" } == "4x3", "as a picture of the same size")
    check(saved.map { SampleImages.samePixels($0, webp) } == true, "with the same pixels")

    let picture = png(.systemPink)
    let pngItem = NSPasteboardItem()
    pngItem.setData(picture, forType: .png)
    drag.clearContents()
    drag.writeObjects([pngItem])
    model.drop(AttachmentIntake.droppedItems(from: drag), onto: .composer)
    spin { model.state.pending.count == 3 }
    check((try? Data(contentsOf: store.attachments.fileURL(for: model.state.pending[2]))) == picture, "a dropped PNG keeps its bytes")

    toasts = []
    let link = NSPasteboardItem()
    link.setString("https://example.com/page", forType: .URL)
    link.setData(Data("not a picture".utf8), forType: .init("org.webmproject.webp"))
    drag.clearContents()
    drag.writeObjects([link])
    model.drop(AttachmentIntake.droppedItems(from: drag), onto: .composer)
    spin { !toasts.isEmpty }
    check(
      toasts.last?.contains("org.webmproject.webp") == true && toasts.last?.contains("could not be read as a picture") == true,
      "a drop that attaches nothing says which type came and why: \(toasts.last ?? "no message")")

    model.state.attachDrop = .composer
    model.drop([], onto: .composer)
    check(model.state.attachDrop == nil, "finishing a drop clears the highlight")
    model.state.pending = []

    model.state.draft = "line one"
    model.dropText(NSItemProvider(object: "dropped words" as NSString))
    spin { model.state.draft.contains("dropped words") }
    check(model.state.draft == "line one\ndropped words" && model.state.focus == .composer, "text dropped on the composer is added to its draft")
    model.state.draft = ""
  }

  /// A picture dropped on an empty composer is a note at once, in the section the panel aims at, as one undo step. While a
  /// note is being typed it waits with that note instead.
  private static func checkDropMakesNote(_ model: PanelModel, _ store: BoardStore) {
    model.state.pending = []
    model.state.draft = ""
    model.setFocus(.composer)
    let drag = NSPasteboard(name: NSPasteboard.Name("io.github.ikusaba-tohki-0415.memo.selfcheck.drag.\(UUID().uuidString)"))
    defer { drag.releaseGlobally() }
    func dropPicture() {
      let item = NSPasteboardItem()
      item.setData(png(.systemTeal), forType: .png)
      drag.clearContents()
      drag.writeObjects([item])
      model.drop(AttachmentIntake.droppedItems(from: drag), onto: .composer)
    }
    let before = Set(store.board.allNotes.map(\.id))
    let section = model.targetSection.id
    dropPicture()
    spin { store.board.allNotes.count > before.count }
    let added = store.board.allNotes.filter { !before.contains($0.id) }
    check(added.count == 1 && model.state.pending.isEmpty, "a picture dropped on an empty composer becomes a note with no Return: \(added.map(\.text))")
    if let note = added.first {
      check(note.text.hasPrefix("![](attachments/") && !note.text.contains("\n"), "the note holds only the picture: \(note.text)")
      check(store.board.section(of: note.id) == section, "in the section the panel aims at")
      check(model.capturer.state == .added(note.id), "highlighted as a capture is")
    }
    check(model.state.focus == .list, "the empty composer gives the list the keyboard, so Command-Z reaches the undo")
    // What is typed next, then Return, is the picture's title, not a note of its own (owner, 2026-11-20).
    if let note = added.first {
      model.setFocus(.composer)
      model.state.draft = "Sunflower"
      model.addFromComposer()
      let titled = store.board.note(note.id)?.text ?? ""
      check(titled == "Sunflower\n\n" + note.text && store.board.allNotes.count == before.count + 1, "text typed after the drop titles the picture's note: \(titled.debugDescription)")
      check(model.state.draft.isEmpty, "and the composer empties")
      model.state.draft = "a note of its own"
      model.addFromComposer()
      check(store.board.allNotes.count == before.count + 2, "the next text after that is a note of its own again")
      store.undo()
      store.undo()
      check(store.board.note(note.id)?.text == note.text, "one undo takes the title back and leaves the picture's note")
    }
    if added.count == 1 { store.undo() }
    check(added.count == 1 && Set(store.board.allNotes.map(\.id)) == before, "one undo takes the dropped note back")

    // Anything that happens after the drop ends the titling: an undo, a click on another card, a search, a capture.
    func dropAndWait() -> NoteID? {
      let known = Set(store.board.allNotes.map(\.id))
      dropPicture()
      spin { store.board.allNotes.count > known.count }
      return store.board.allNotes.first { !known.contains($0.id) }?.id
    }
    func sendsAsOwnNote(_ label: String, after interrupt: () -> Void) {
      guard let dropped = dropAndWait() else { return check(false, "\(label): the drop made a note") }
      let picture = store.board.note(dropped)?.text
      interrupt()
      check(model.titlingNote == nil, "\(label), the composer no longer offers to title the picture")
      let unrelated = { store.board.allNotes.filter { $0.text == "unrelated" }.count }
      let count = unrelated()
      model.state.draft = "unrelated"
      model.addFromComposer()
      check((store.board.note(dropped).map { $0.text == picture } ?? true) && unrelated() == count + 1, "\(label), the next text is a note of its own")
      model.query = ""
      model.state.selection = Selection()
    }
    sendsAsOwnNote("after Command-Z takes the dropped note back") { store.undo() }
    sendsAsOwnNote("after a click on another card") { if let other = store.board.allNotes.first?.id { model.click(other, modifiers: []) } }
    sendsAsOwnNote("after a search") { model.query = "zzz" }
    sendsAsOwnNote("after a capture adds a note") { _ = store.update { $0.add("captured") } }
    sendsAsOwnNote("after Command-Z and redo bring the note back") { store.undo(); store.redo() }
    sendsAsOwnNote("after a search typed and erased") { model.query = "zzz"; model.query = "" }
    sendsAsOwnNote("after a capture that is taken back") { _ = store.update { $0.add("captured") }; store.undo() }
    sendsAsOwnNote("after aiming at another section") {
      if let other = store.board.sections.first(where: { $0.id != model.targetSection.id }) { model.chooseTarget(other.id) }
    }
    // A search while the dropped file is still being copied.
    var known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    model.query = "zzz"
    spin { store.board.allNotes.count > known.count }
    let searched = store.board.allNotes.first { !known.contains($0.id) }
    check(model.query == "zzz", "a search typed while the drop is copied stays when the picture's note lands (query \(model.query.debugDescription))")
    model.query = ""
    model.state.draft = "after a search"
    model.addFromComposer()
    check(
      searched?.text.hasPrefix("![](attachments/") == true && store.board.note(searched!.id)?.text == searched?.text
        && store.board.allNotes.filter { $0.text == "after a search" }.count == 1,
      "a search while the drop is copied ends the titling: the picture's note stays as it was")
    // An outside edit of the notes file while the dropped file is still being copied.
    known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    _ = store.update { $0.add("edited outside") }
    spin { store.board.allNotes.count > known.count + 1 }
    check(model.titlingNote == nil, "a change of the board while the drop is copied ends the titling")
    // Escape while the dropped file is still being copied.
    known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    model.perform(.escape)
    spin { store.board.allNotes.count > known.count }
    model.state.draft = "after escape"
    model.addFromComposer()
    check(store.board.allNotes.contains { $0.text == "after escape" }, "Escape while the drop is copied ends the titling too")

    // Escape, then a letter in the list, while the drop is copied: the letter reopened the composer and waits for its
    // field. The finished drop leaves the keyboard there, though the composer is empty and has it as at the drop.
    known = Set(store.board.allNotes.map(\.id))
    model.setFocus(.composer)
    dropPicture()
    model.perform(.escape)
    model.setFocus(.composer)
    spin { store.board.allNotes.count > known.count }
    check(model.state.focus == .composer, "Escape and typing while a drop is copied: the composer the typing opened keeps the keyboard (focus \(model.state.focus))")
    // A click on the list's empty space, then a letter, while the drop is copied: nothing moved on, but the keyboard did.
    known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    model.setFocus(.list)
    model.setFocus(.composer)
    spin { store.board.allNotes.count > known.count }
    check(model.state.focus == .composer, "a click on the list and typing while a drop is copied: the composer keeps the keyboard (focus \(model.state.focus))")
    // A note typed and saved with Return while the drop is copied: the composer is empty again, but it was used.
    known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    model.state.draft = "typed meanwhile"
    model.addFromComposer()
    spin { store.board.allNotes.count > known.count + 1 }
    check(model.state.focus == .composer, "a note saved from the composer while a drop is copied: the composer keeps the keyboard (focus \(model.state.focus))")

    // A file pasted into the draft, and Return before its copy is done: the file goes with the note that draft became.
    model.state.pending = []
    model.state.draft = "sent while copying"
    var copied: AttachResult?
    var started = false
    // Big enough that its copy is still under way after the attach has begun.
    Task { started = true; copied = await model.attach([.data(Data(count: 40_000_000), name: "sent.bin")], to: .composer) }
    spinUntilStarted { started }
    let stillCopying = started && copied == nil
    model.addFromComposer()
    spin { copied != nil }
    let sentNote = store.board.allNotes.first { $0.text.hasPrefix("sent while copying") }
    check(stillCopying && sentNote?.text.contains("](attachments/sent") == true && model.state.pending.isEmpty,
      "Return while a file for the draft is copied: the file joins the note sent (note \(sentNote?.text.debugDescription ?? "none"), waiting \(model.state.pending.count))")
    model.state.pending = []

    // The same, and the sent note opened for editing before the file lands: the file goes into the edit, which keeps it.
    model.state.draft = "edited while copying"
    copied = nil
    started = false
    Task { started = true; copied = await model.attach([.data(Data(count: 40_000_000), name: "edited.bin")], to: .composer) }
    spinUntilStarted { started }
    model.addFromComposer()
    if let edited = store.board.allNotes.first(where: { $0.text == "edited while copying" }) {
      model.perform(.edit, on: [edited.id])
      spin { copied != nil }
      model.setFocus(.list)
      check(store.board.note(edited.id)?.text.contains("](attachments/edited") == true && model.state.pending.isEmpty,
        "a note sent and opened for editing while its file is copied keeps the file after the edit (\(store.board.note(edited.id)?.text.debugDescription ?? "gone"))")
    } else {
      check(false, "the draft edited while copying was sent")
    }
    model.state.pending = []

    // A second picture dropped while the first offers a title: text sent during the second's copy titles neither.
    model.moveOn()
    model.state.draft = ""
    model.state.pending = []
    model.setFocus(.composer)
    known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    spin { store.board.allNotes.count > known.count }
    let firstPicture = store.board.allNotes.first { !known.contains($0.id) }
    known = Set(store.board.allNotes.map(\.id))
    dropPicture()
    model.state.draft = "typed during the second drop"
    model.addFromComposer()
    spin { store.board.allNotes.count > known.count + 1 }
    check(firstPicture.map { store.board.note($0.id)?.text == $0.text } == true && store.board.allNotes.contains { $0.text == "typed during the second drop" },
      "text sent while a second dropped picture is copied does not title the first (\(firstPicture.flatMap { store.board.note($0.id)?.text.debugDescription } ?? "none"))")
    model.moveOn()

    // Text dropped on the composer that takes a moment to arrive, while the user went to search: the text goes into
    // the draft, and search keeps the keyboard and what was typed in it.
    model.state.draft = ""
    model.setFocus(.list)
    let slowText = NSItemProvider()
    slowText.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .all) { completion in
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { completion(Data("dropped words".utf8), nil) }
      return nil
    }
    model.dropText(slowText)
    model.setFocus(.search)
    model.query = "q"
    spin(timeout: 2) { model.state.draft.contains("dropped words") }
    check(model.state.draft == "dropped words" && model.state.focus == .search && model.query == "q",
      "text dropped while the user moves to search lands in the draft and leaves search alone (focus \(model.state.focus), query \(model.query.debugDescription), draft \(model.state.draft.debugDescription))")
    model.query = ""
    model.state.draft = ""
    model.setFocus(.composer)

    // Two drafts sent while a picture dropped on the first is copied: the picture goes with the first.
    model.state.draft = "first of two"
    dropPicture()
    model.addFromComposer()
    model.state.draft = "second of two"
    model.addFromComposer()
    spin { store.board.allNotes.contains { $0.text.hasPrefix("first of two") && $0.text.contains("attachments/") } }
    check(store.board.allNotes.contains { $0.text.hasPrefix("first of two") && $0.text.contains("attachments/") } && model.state.pending.isEmpty,
      "two drafts sent while a picture dropped on the first is copied: it joins the first (waiting \(model.state.pending.count))")
    model.state.pending = []

    // A large photo that is neither PNG nor JPEG is re-encoded as PNG off the main thread: the panel keeps answering.
    let wide = CGContext(
      data: nil, width: 7680, height: 4320, bitsPerComponent: 8, bytesPerRow: 7680 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for x in stride(from: 0, to: 7680, by: 240) {
      wide.setFillColor(red: CGFloat(x % 7) / 7, green: CGFloat(x % 11) / 11, blue: CGFloat(x % 13) / 13, alpha: 1)
      wide.fill(CGRect(x: x, y: 0, width: 240, height: 4320))
    }
    let heic = NSMutableData()
    if let destination = CGImageDestinationCreateWithData(heic, UTType.heic.identifier as CFString, 1, nil) {
      CGImageDestinationAddImage(destination, wide.makeImage()!, nil)
      CGImageDestinationFinalize(destination)
    }
    let big = NSPasteboardItem()
    big.setData(heic as Data, forType: NSPasteboard.PasteboardType(UTType.heic.identifier))
    drag.clearContents()
    drag.writeObjects([big])
    model.state.draft = ""
    model.state.pending = []
    known = Set(store.board.allNotes.map(\.id))
    nonisolated(unsafe) var longest = 0.0, last = Date()
    let beat = Timer(timeInterval: 0.005, repeats: true) { _ in
      let now = Date()
      longest = max(longest, now.timeIntervalSince(last))
      last = now
    }
    RunLoop.main.add(beat, forMode: .common)
    model.drop(AttachmentIntake.droppedItems(from: drag), onto: .composer)
    spin(timeout: 10) { store.board.allNotes.count > known.count }
    beat.invalidate()
    check(store.board.allNotes.count > known.count && longest < 0.2,
      "an 8K HEIC dropped on the composer becomes a note without stopping the panel for more than 0.2 s (longest stop \(Int(longest * 1000)) ms)")
    model.setFocus(.composer)

    // A picture pasted into a draft, and Return before the paste's copy has even begun: it joins the note sent.
    let clipboard = NSPasteboard(name: NSPasteboard.Name("io.github.ikusaba-tohki-0415.memo.selfcheck.paste.\(UUID().uuidString)"))
    defer { clipboard.releaseGlobally() }
    let previousBoard = model.pasteboard
    model.pasteboard = clipboard
    clipboard.clearContents()
    clipboard.setData(png(.systemPurple), forType: .png)
    model.moveOn()  // the drop above offers to title its picture; this text is a note of its own
    model.setFocus(.composer)
    model.state.draft = "pasted then sent"
    _ = model.paste()
    model.addFromComposer()
    spin { store.board.allNotes.contains { $0.text.hasPrefix("pasted then sent") && $0.text.contains("attachments/Pasted-image") } }
    check(store.board.allNotes.contains { $0.text.hasPrefix("pasted then sent") && $0.text.contains("attachments/Pasted-image") } && model.state.pending.isEmpty,
      "a picture pasted into a draft sent at once joins that note (waiting \(model.state.pending.count))")
    // An 8K picture pasted as TIFF, as some apps copy pictures: paste() returns at once and saves a PNG.
    clipboard.clearContents()
    if let tiff = NSBitmapImageRep(cgImage: wide.makeImage()!).tiffRepresentation { clipboard.setData(tiff, forType: .tiff) }
    model.moveOn()
    model.state.draft = "an 8K TIFF"
    let pasteStart = Date()
    _ = model.paste()
    let pasteStop = Date().timeIntervalSince(pasteStart)
    spin(timeout: 10) { !model.state.pending.isEmpty }
    check(pasteStop < 0.05 && model.state.pending.first?.name.hasSuffix(".png") == true,
      "pasting an 8K TIFF returns within 0.05 s and saves a PNG (paste took \(Int(pasteStop * 1000)) ms, waiting \(model.state.pending.map(\.name)))")
    model.state.draft = ""
    model.pasteboard = previousBoard
    model.state.pending = []

    // A note of nothing but two pictures, copied from MEMO and pasted back: both arrive, with their bytes.
    if let red = try? store.attachments.add(.image(png(.systemRed), title: "Two")), let blue = try? store.attachments.add(.image(png(.systemBlue), title: "Two")) {
      let pair = store.update { $0.add(Attachments.append([red, blue], to: "")) }
      model.pasteboard = clipboard
      model.copyToClipboard([pair], asList: false)
      model.moveOn()
      model.state.pending = []
      model.state.draft = ""
      model.setFocus(.composer)
      _ = model.paste()
      spin { model.state.pending.count >= 2 }
      let bytes = model.state.pending.compactMap { try? Data(contentsOf: store.attachments.fileURL(for: $0)) }
      check(bytes.count == 2 && Set(bytes) == Set([png(.systemRed), png(.systemBlue)]),
        "two pictures copied from MEMO paste back as two (waiting \(model.state.pending.count))")
      model.pasteboard = previousBoard
      model.state.pending = []
      model.state.draft = ""
    }

    // A picture dropped on a draft, and Return at once: the picture joins the note that draft became.
    model.state.draft = "dropped on a draft"
    dropPicture()
    model.addFromComposer()
    spin { store.board.allNotes.contains { $0.text.hasPrefix("dropped on a draft") && $0.text.contains("attachments/") } }
    check(store.board.allNotes.contains { $0.text.hasPrefix("dropped on a draft") && $0.text.contains("attachments/") } && model.state.pending.isEmpty,
      "a picture dropped on a draft sent at once joins that note (waiting \(model.state.pending.count))")
    model.state.pending = []

    let typingBefore = Set(store.board.allNotes.map(\.id))
    model.state.draft = "typing a note"
    dropPicture()
    spin { !model.state.pending.isEmpty }
    check(model.state.pending.count == 1 && Set(store.board.allNotes.map(\.id)) == typingBefore, "a picture dropped while a note is being typed waits with that note")
    model.state.pending = []
    model.state.draft = ""
  }

  private static func checkComposerHeading(_ model: PanelModel) {
    model.setFocus(.list)
    model.state.draft = "## Docs Review"
    model.addFromComposer()
    check(model.board.sections.last?.title == "Docs Review", "## Docs Review in the composer starts a section")
    check(model.targetSection.title == "Docs Review" && model.state.draft.isEmpty, "later notes go there and the composer empties")
    model.state.draft = "a note"
    model.addFromComposer()
    check(model.board.sections.last?.notes.last?.text == "a note", "the next note lands in the new section")
  }

  /// Save in the drawing window: the picture becomes a note of its own in the target section, nothing else in the panel
  /// moves, and a failure keeps the board as it was and says why.
  private static func checkDrawingNote(_ model: PanelModel, _ store: BoardStore, _ dir: URL) {
    // A search typed while a saved drawing is copied stays when the drawing's note lands.
    do {
      model.query = ""
      var saved: NoteID?
      var started = false
      Task { started = true; saved = try? await model.addDrawing(Data(count: 40_000_000)) }
      spinUntilStarted { started }
      let stillCopying = started && saved == nil
      model.query = "zz"
      spin(timeout: 5) { saved != nil }
      check(stillCopying && saved != nil && model.query == "zz", "a search typed while a drawing is saved stays (query \(model.query.debugDescription), still copying once started \(stillCopying), saved \(saved != nil))")
      if let saved { store.update { $0.delete([saved]) } }
      model.query = ""
    }
    func save(_ picture: Data) -> Result<NoteID, Error> {
      var outcome: Result<NoteID, Error>?
      Task {
        do { outcome = .success(try await model.addDrawing(picture)) } catch { outcome = .failure(error) }
      }
      spin { outcome != nil }
      return outcome ?? .failure(AttachmentError.unwritable(reason: "timed out"))
    }
    guard let work = store.board.sections.first(where: { $0.title == "Work" }) else { return check(false, "the drawing check has its section") }
    let picture = DrawingRenderer.pngData(of: [DrawingShape(kind: .rectangle(CGRect(x: 0, y: 0, width: 80, height: 50)), color: .blue)])!
    let notesBefore = store.board.allNotes.count
    let toastsBefore = toasts.count
    model.state.target = work.id
    model.state.draft = "half typed"
    model.query = "zzz"

    guard case .success(let id) = save(picture), let note = store.board.note(id) else { return check(false, "a drawing is saved") }
    check(store.board.allNotes.count == notesBefore + 1, "saving a drawing adds one note")
    check(store.board.sections.first(where: { $0.title == "Work" })?.notes.last?.id == id, "the note lands at the end of the section the panel is aiming at")
    let (body, attached) = Attachments.split(note.text)
    check(body.isEmpty && attached.count == 1 && attached[0].name.hasPrefix("Drawing-") && attached[0].name.hasSuffix(".png"), "the note holds nothing but a Drawing picture")
    check(attached.first.flatMap { try? Data(contentsOf: store.attachments.fileURL(for: $0)) } == picture, "the picture in the folder is the one that was drawn")
    check(model.query.isEmpty, "a search that would hide the new note is cleared, as a capture clears it")
    check(model.capturer.state == .added(id), "the new note is highlighted as a capture's is")
    check(model.state.draft == "half typed" && model.state.pending.isEmpty, "the text half typed in the composer is left alone, and nothing is queued there")
    check(toasts.count == toastsBefore, "saving a drawing shows no attach toast, since the drawing window reports it")

    // Dragged out of the panel, the drawing's card carries its file, so a browser or a chat takes it as the picture.
    let notesType = NSPasteboard.PasteboardType(UTType.memoNotes.identifier)
    func files(_ items: [NSPasteboardItem]) -> [URL] { items.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:)) } }
    func isCopy(_ dragged: URL, of attachment: Attachment, holding data: Data) -> Bool {
      let original = store.attachments.fileURL(for: attachment)
      return dragged.lastPathComponent == original.lastPathComponent
        && dragged.resolvingSymlinksInPath().deletingLastPathComponent() != original.resolvingSymlinksInPath().deletingLastPathComponent()
        && (try? Data(contentsOf: dragged)) == data
    }
    guard let drawn = attached.first else { return check(false, "the drag checks have the drawing's picture") }
    let drawingDrag = model.dragItems(id)
    check(
      drawingDrag.count == 1 && NoteDrag.ids(from: drawingDrag[0].data(forType: notesType)) == [id] && drawingDrag[0].string(forType: .string) == nil,
      "a drawing's card drags out as one item, the note and its file: \(drawingDrag.map(\.types))")
    check(
      files(drawingDrag).count == 1 && files(drawingDrag).allSatisfy { isCopy($0, of: drawn, holding: picture) },
      "the drag hands out a copy of the picture under its name, not the note's own file: \(files(drawingDrag).map(\.path))")
    // A card of text and one picture: a receiver that takes the first thing it can, as Finder does, gets the picture.
    // The owner's Finder made a text clipping of such a card (owner-drag-check, 2026-11-21).
    let captioned = store.update { $0.add("dog\n\n\(drawn.markdown)") }
    let captionedDrag = model.dragItems(captioned)
    let types = captionedDrag.first?.types ?? []
    let file = types.firstIndex(of: .fileURL), text = types.firstIndex(of: .string)
    check(
      captionedDrag.count == 1 && file != nil && text != nil && file! < text! && captionedDrag[0].string(forType: .string) == "dog",
      "a card of text and a picture offers the picture before the text: \(types)")
    // A card of two pictures hands out both, in order, as Finder drags two files: one item each.
    let other = DrawingRenderer.pngData(of: [DrawingShape(kind: .rectangle(CGRect(x: 0, y: 0, width: 30, height: 60)), color: .red)])!
    if let second = try? store.attachments.add(.image(other, title: "Second")) {
      let pair = store.update { $0.add("\(drawn.markdown)\n\(second.markdown)") }
      let pairDrag = model.dragItems(pair)
      let pairFiles = files(pairDrag)
      check(
        pairDrag.count == 2 && NoteDrag.ids(from: pairDrag[0].data(forType: notesType)) == [pair] && pairDrag[1].data(forType: notesType) == nil
          && pairFiles.count == 2 && isCopy(pairFiles[0], of: drawn, holding: picture) && isCopy(pairFiles[1], of: second, holding: other),
        "a card of two pictures drags out as two items, each a copy of its picture under its name: \(pairDrag.map(\.types)) \(pairFiles.map(\.lastPathComponent))")
      store.update { $0.delete([pair]) }
    } else {
      check(false, "the drag checks save a second picture")
    }
    store.update { $0.delete([captioned]) }
    if let text = store.board.allNotes.first(where: { !$0.text.contains("](attachments/") }) {
      let textDrag = model.dragItems(text.id)
      check(
        textDrag.count == 1 && NoteDrag.ids(from: textDrag[0].data(forType: notesType)) == [text.id] && files(textDrag).isEmpty
          && textDrag[0].string(forType: .string) == text.text,
        "a text note's card drags out as the note and its text, and no file: \(textDrag.map(\.types))")
      // A write to `state` redraws the list, and AppKit's drag waits for that redraw before the session begins
      // (features/drag-bench.md, "Responsiveness").
      model.setFocus(.list)
      let redrawn = Flag()
      withObservationTracking { _ = model.state } onChange: { redrawn.raised = true }
      _ = model.dragItems(text.id)
      check(!redrawn.raised, "a drag of the selected card leaves the panel's state alone")
    }
    model.state.selection = Selection()

    // Quitting with a drawing open saves it without waiting.
    model.state.target = work.id
    let quitting = try? model.addDrawingNow(picture)
    check(quitting.flatMap { store.board.note($0) }.map { Attachments.split($0.text).attachments.count == 1 } == true, "a drawing still open at quit is saved at once as a note")

    // A folder that cannot be created: a file sits where it should be.
    let folder = store.attachments.url
    try? FileManager.default.removeItem(at: folder)
    try? Data("in the way".utf8).write(to: folder)
    let before = store.board
    if case .failure(let error) = save(picture) {
      check((error as? AttachmentError).map { if case .unwritable = $0 { true } else { false } } == true, "a folder that cannot be written throws unwritable")
    } else {
      check(false, "a folder that cannot be written throws")
    }
    check(store.board == before, "and the board is untouched")
    try? FileManager.default.removeItem(at: folder)
  }

  /// The drawing window's canvas gets the pointer and keys a window would send it: the same top-left coordinates reach the
  /// editor, the keys change tools and undo, and what the editor holds is what the canvas draws.
  private static func checkDrawingCanvas() {
    let size = CGSize(width: 400, height: 300)
    let session = DrawingSession()
    let canvas = CanvasView(session: session)
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = canvas
    window.makeFirstResponder(canvas)
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ fromTop: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - fromTop), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code)!
    }
    func drag(_ from: CGPoint, _ to: CGPoint) {
      canvas.mouseDown(with: mouse(.leftMouseDown, from.x, from.y))
      canvas.mouseDragged(with: mouse(.leftMouseDragged, to.x, to.y))
      canvas.mouseUp(with: mouse(.leftMouseUp, to.x, to.y))
    }

    canvas.keyDown(with: key("r", code: 15))
    check(session.editor.tool == .rectangle, "R picks the rectangle tool")
    drag(CGPoint(x: 50, y: 40), CGPoint(x: 250, y: 140))
    check(session.editor.shapes.map(\.kind) == [.rectangle(CGRect(x: 50, y: 40, width: 200, height: 100))], "a drag on the canvas reaches the editor with the top left as its origin")

    // While a save is under way the picture being saved is what the window shows: no drag, text, delete or undo changes it.
    let beforeSaving = session.editor.shapes
    session.isSaving = true
    drag(CGPoint(x: 20, y: 20), CGPoint(x: 120, y: 90))
    canvas.keyDown(with: key("z", code: 6, .command))
    session.undo()
    canvas.keyDown(with: key("t", code: 17))
    canvas.mouseDown(with: mouse(.leftMouseDown, 300, 200))
    check(session.editor.shapes == beforeSaving && session.editor.tool == .rectangle && !session.hasTypedText,
      "while a drawing is being saved, nothing changes it (shapes \(session.editor.shapes.count), tool \(session.editor.tool))")
    session.isSaving = false
    session.finishTyping()

    let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
    canvas.cacheDisplay(in: canvas.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / size.width
    func pixel(_ x: CGFloat, _ y: CGFloat) -> NSColor? { rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) }
    check((pixel(150, 40)?.brightnessComponent ?? 1) < 0.2, "the canvas draws the box where the pointer made it")
    check((pixel(150, 90)?.brightnessComponent ?? 0) > 0.99 && (pixel(10, 10)?.brightnessComponent ?? 0) > 0.99, "and is white elsewhere, in a dark or a light system")

    canvas.keyDown(with: key("v", code: 9))
    drag(CGPoint(x: 50, y: 90), CGPoint(x: 80, y: 120))
    check(session.editor.selected != nil, "V picks the select tool and a click on an outline picks the shape")
    canvas.keyDown(with: key("\u{7f}", code: 51))
    check(session.editor.isEmpty, "Delete removes the picked shape")
    check(canvas.performKeyEquivalent(with: key("z", code: 6, .command)) && session.editor.shapes.count == 1, "Command-Z undoes it")
    check(canvas.performKeyEquivalent(with: key("Z", code: 6, [.command, .shift])) && session.editor.isEmpty, "Shift-Command-Z redoes it")
    var closed = false
    session.close = { closed = true }
    canvas.keyDown(with: key("\u{1b}", code: 53))
    check(closed, "Escape asks the window to close")
  }

  /// The toolbar's undo and redo buttons, pressed through accessibility in the real drawing view: each takes one step,
  /// each is off when there is nothing to take, the keyboard stays with the canvas, and text being typed is taken back whole.
  private static func checkDrawingHistoryButtons() {
    let session = DrawingSession()
    // SwiftUI builds its accessibility tree only once an assistive app asks for it, as VoiceOver does with this attribute.
    _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
    let host = NSHostingView(rootView: DrawingView(session: session))
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 700, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    spin(timeout: 1) { false }
    // SwiftUI's controls are accessibility elements, not views, so they are reached through the accessibility tree.
    func find<T>(_ element: AnyObject, _ match: (AnyObject) -> T?) -> T? {
      if let found = match(element) { return found }
      let kids = (element as? NSView)?.subviews ?? []
      let ax = (element.accessibilityChildren?() ?? nil) ?? []
      for child in kids as [AnyObject] + ax.map({ $0 as AnyObject }) { if let found = find(child, match) { return found } }
      return nil
    }
    func button(_ identifier: String) -> AnyObject? {
      find(host) { element in (element.accessibilityIdentifier?() ?? nil) == identifier ? element : nil }
    }
    func press(_ identifier: String) {
      host.layoutSubtreeIfNeeded()
      spin(timeout: 0.2) { false }
      _ = button(identifier)?.accessibilityPerformPress?()
      spin(timeout: 0.2) { false }
    }
    func isEnabled(_ identifier: String) -> Bool {
      host.layoutSubtreeIfNeeded()
      spin(timeout: 0.2) { false }
      return button(identifier)?.isAccessibilityEnabled?() ?? false
    }
    guard let canvas: CanvasView = find(host, { $0 as? CanvasView }) else { return check(false, "the drawing view holds its canvas") }
    check(button("undo") != nil && button("redo") != nil, "the toolbar has an undo and a redo button")
    check(!isEnabled("undo") && !isEnabled("redo"), "both are off on an empty drawing")

    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ fromTop: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: canvas.convert(NSPoint(x: x, y: fromTop), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func key(_ characters: String, code: UInt16) -> NSEvent {
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }
    func typeText(_ characters: [(String, UInt16)], at point: CGPoint) {
      session.choose(.text)
      canvas.mouseDown(with: mouse(.leftMouseDown, point.x, point.y))
      canvas.mouseUp(with: mouse(.leftMouseUp, point.x, point.y))
      for (character, code) in characters { window.firstResponder?.keyDown(with: key(character, code: code)) }
    }
    typeText([("o", 31)], at: CGPoint(x: 300, y: 300))
    check(!session.editor.canUndo && isEnabled("undo"), "text typed on an empty drawing turns undo on, though the drawing has no shape yet")
    press("undo")
    check(session.editor.isEmpty && !isEnabled("undo"), "and the button takes it back to an empty drawing")

    session.choose(.rectangle)
    canvas.mouseDown(with: mouse(.leftMouseDown, 40, 40))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, 140, 100))
    canvas.mouseUp(with: mouse(.leftMouseUp, 140, 100))
    check(session.editor.shapes.count == 1 && isEnabled("undo") && !isEnabled("redo"), "after a box, undo is on and redo is off")

    canvas.mouseDown(with: mouse(.leftMouseDown, 200, 40))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, 260, 100))
    check(!isEnabled("undo"), "undo is off while a shape is being drawn, as Command-Z does nothing then")
    canvas.mouseUp(with: mouse(.leftMouseUp, 260, 100))

    // A click on a toolbar button can leave the keyboard with the toolbar, so nothing holds it before this press.
    window.makeFirstResponder(nil)
    press("undo")
    check(session.editor.shapes.count == 1, "the undo button takes back the last shape")
    check(isEnabled("redo"), "and turns redo on")
    check(window.firstResponder === canvas, "the canvas has the keyboard after a button press")
    press("redo")
    check(session.editor.shapes.count == 2, "the redo button puts it back")
    press("undo")
    press("undo")
    check(session.editor.isEmpty && !isEnabled("undo"), "undo walks back to an empty drawing and turns itself off")
    press("redo")
    press("redo")
    check(session.editor.shapes.count == 2 && !isEnabled("redo"), "redo walks forward to the end and turns itself off")

    press("undo")
    check(isEnabled("redo"), "with a step to redo")
    typeText([("h", 4), ("i", 34)], at: CGPoint(x: 60, y: 200))
    check(session.editor.canRedo && !isEnabled("redo"), "typing turns redo off, since the text would clear what redo holds")
    press("undo")
    check(session.editor.shapes.count == 1 && window.firstResponder === canvas, "the undo button takes back the text being typed, closes it, and gives the canvas the keyboard")
    press("redo")
    check(session.editor.shapes.last.map { if case .text("hi", _) = $0.kind { true } else { false } } == true, "and redo puts the text back as a shape")
  }

  /// Clicks on the real panel, with real mouse events through the window: a click on the list takes the keyboard from
  /// the search box and the composer and keeps their text, the scroll bar does not, an edit is saved without moving what
  /// the click was aimed at, and a double click still starts an edit.
  private static func checkPanelClicks(_ dir: URL) {
    let notes = dir.appendingPathComponent("clicks.md")
    let long = (1...6).map { "line \($0) of a long note" }.joined(separator: "\n  ")
    let filler = (1...30).map { "- [ ] filler \($0)" }.joined(separator: "\n")
    try? "## Alpha\n- [ ] \(long)\n- [ ] alpha two\n\n## Beta\n- [ ] beta one\n\(filler)\n".write(to: notes, atomically: true, encoding: .utf8)
    let store = BoardStore(fileURL: notes)
    let model = PanelModel(store: store, prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    let controller = PanelController(model: model, remembersFrame: false)
    model.panelIsKey = { true }
    let window = controller.window
    window.setFrame(NSRect(x: -20000, y: -20000, width: 340, height: 560), display: true)
    window.orderFrontRegardless()
    window.makeKey()
    defer { window.orderOut(nil) }
    func pump(_ seconds: Double) {
      let end = Date().addingTimeInterval(seconds)
      while Date() < end {
        if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) { if [.keyDown, .keyUp].contains(event.type) { foreignKeys += 1 }; NSApp.sendEvent(event) }
      }
    }
    pump(0.4)
    // SwiftUI's controls are accessibility elements, so they are found through the accessibility tree.
    func elements() -> [AnyObject] {
      var out: [AnyObject] = []
      func walk(_ element: AnyObject) {
        out.append(element)
        for child in ((element as? NSView)?.subviews ?? []) as [AnyObject] + ((element.accessibilityChildren?() ?? nil) ?? []).map({ $0 as AnyObject }) { walk(child) }
      }
      walk(window.contentView!)
      return out
    }
    func role(_ element: AnyObject) -> String { (element.accessibilityRole?() ?? nil)?.rawValue ?? "" }
    func value(_ element: AnyObject) -> String { ((element as? NSObject)?.value(forKey: "accessibilityValue") as? String) ?? "" }
    func point(_ element: AnyObject) -> NSPoint {
      let frame = element.accessibilityFrame?() ?? .zero
      return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
    }
    func text(_ string: String) -> AnyObject? { elements().first { role($0) == "AXStaticText" && value($0) == string } }
    func fields() -> [AnyObject] {
      elements().filter { ["AXTextField", "AXTextArea"].contains(role($0)) }.sorted { ($0.accessibilityFrame?() ?? .zero).maxY > ($1.accessibilityFrame?() ?? .zero).maxY }
    }
    func click(_ at: NSPoint, count: Int = 1) {
      for n in 1...count {
        func event(_ type: NSEvent.EventType) -> NSEvent {
          NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
        }
        // The release is queued first, since a text field waits for it inside its own mouse-down.
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        NSApp.sendEvent(event(.leftMouseDown))
        pump(0.08)
      }
      pump(0.4)
    }
    func type(_ characters: String) {
      for character in characters {
        let string = String(character)
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: string, charactersIgnoringModifiers: string, isARepeat: false, keyCode: 0)!)
        pump(0.15)
      }
    }
    var editorHolds: Bool { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    guard let search = fields().first, let composer = fields().last, let two = text("alpha two"), let header = text("ALPHA") else {
      return check(false, "the offscreen panel shows its fields, cards and headers")
    }
    let below = point(header)
    let empty = NSPoint(x: below.x, y: 60)

    click(point(search))
    type("a")
    click(point(two))
    check(model.state.focus == .list && !editorHolds, "a click on a card takes the keyboard from the search box")
    check(model.query == "a", "and the search keeps its text")

    click(point(composer))
    type("wip")
    click(point(header))
    check(model.state.focus == .list && !editorHolds, "a click on a section header takes the keyboard from the composer")
    click(point(composer))
    click(empty)
    check(model.state.focus == .list && !editorHolds, "so does a click on the list's empty space")
    check(model.state.draft == "wip", "and the composer keeps its draft")
    type("s")
    check(model.state.focus == .composer && model.state.draft == "wips", "typing then goes back to the end of the draft, not over it")

    if let list = elements().compactMap({ $0 as? NSScrollView }).first, let scroller = list.verticalScroller {
      list.scrollerStyle = .legacy
      list.tile()
      pump(0.2)
      // An overlay scroll bar only takes clicks while the pointer is near it, which an offscreen window never sees. A legacy
      // one, shown with "Show scroll bars: Always" or a mouse attached, always does.
      scroller.isHidden = false
      click(scroller.convert(NSPoint(x: scroller.bounds.midX, y: scroller.bounds.midY), to: nil))
      check(model.state.focus == .composer && editorHolds, "a click on the scroll bar leaves the keyboard with the composer")
    } else {
      check(false, "the list has a scroll bar to click")
    }

    guard let first = store.board.allNotes.first?.id, let longText = text(store.board.allNotes.first?.text ?? "") ?? elements().first(where: { value($0).hasPrefix("line 1") }) else {
      return check(false, "the long note is on screen")
    }
    click(point(longText), count: 2)
    check(model.state.editingNote == first && editorHolds, "a double click on a card still starts an edit after a click on the list")
    let circle = elements().filter { (($0.accessibilityIdentifier?() ?? nil) ?? "") == "circle" }.dropFirst().first
    guard let circle else { return check(false, "the next card's done circle is on screen") }
    let doneBefore = store.board.allNotes.filter(\.isDone).count
    type("!")
    click(point(circle))
    check(store.board.allNotes.filter(\.isDone).count == doneBefore + 1, "a click on the done circle below a note being edited lands, though saving the edit changes the card's height")
    check(model.state.focus == .list && store.board.note(first)?.text == "!", "and the edit is saved")

    // A capture shows the panel without the keyboard, and the search box can take it then while the model, which ignores
    // reports from a panel that is not key, still says the list has it.
    model.panelIsKey = { false }
    let searchField = elements().compactMap { $0 as? NSTextField }.max { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }
    window.makeFirstResponder(searchField)
    pump(0.3)
    model.panelIsKey = { true }
    check(model.state.focus == .list && editorHolds, "the search box can hold the keyboard while the model says the list has it")
    click(empty)
    check(!editorHolds, "a click on the list takes the keyboard from it then too")

    // The hotkey opens the panel with the caret in the composer, though a window that becomes key hands the keyboard to
    // its first field, the search box. A half-written note is kept, and a key typed at once goes after it.
    controller.bringForward = { $0.makeKeyAndOrderFront(nil) }
    controller.hide()
    pump(0.3)
    let draft = model.state.draft, query = model.query
    controller.show(focus: true)
    type("z")  // at once, as when typing straight after the hotkey
    pump(0.4)
    check(model.state.focus == .composer && editorHolds, "opening the panel puts the caret in the composer (focus \(model.state.focus))")
    check(model.state.draft == draft + "z" && model.query == query, "typing after opening goes to the end of the draft, not to search (draft \(draft) became \(model.state.draft), query \(model.query))")

    // Escape leaves the draft for the list, and the panel, still key, is shown again from the menu.
    model.setFocus(.list)
    pump(0.3)
    let kept = model.state.draft
    controller.show(focus: true)
    pump(0.4)
    let selected = (window.firstResponder as? NSTextView)?.selectedRange()
    check(selected == NSRange(location: (kept as NSString).length, length: 0), "showing the panel while it is key puts the caret after the draft, selecting nothing (\(String(describing: selected)))")
    window.sendEvent(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "y", charactersIgnoringModifiers: "y", isARepeat: false, keyCode: 16)!)
    pump(0.4)
    check(model.state.draft == kept + "y", "and a key typed later goes after it (draft \(kept) became \(model.state.draft))")

    // Command-F and a letter typed at once after opening: the letter is searched for, though SwiftUI moves the field
    // editor from the composer to the search box a moment later.
    model.query = ""
    controller.hide()
    pump(0.3)
    let draftBeforeFind = model.state.draft
    controller.show(focus: true)
    for (characters, flags, code) in [("f", NSEvent.ModifierFlags.command, UInt16(3)), ("q", [], UInt16(12))] {
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    pump(1.2)
    check(model.query == "q" && model.state.draft == draftBeforeFind,
      "a letter typed at once after Command-F goes to search, not to the draft (query \(model.query.debugDescription), draft \(draftBeforeFind.debugDescription) became \(model.state.draft.debugDescription))")
    model.query = ""

    // A picture dropped on the empty composer, then Escape and a letter while it is copied: the letter starts a note
    // and stays in the composer, though the finished drop would hand an untouched empty composer's keyboard to the list.
    model.perform(.escape)
    model.state.draft = ""
    model.state.pending = []
    model.setFocus(.composer)
    pump(0.3)
    let drag = NSPasteboard(name: NSPasteboard.Name("io.github.ikusaba-tohki-0415.memo.selfcheck.race.\(UUID().uuidString)"))
    defer { drag.releaseGlobally() }
    let item = NSPasteboardItem()
    item.setData(png(.systemOrange), forType: .png)
    drag.writeObjects([item])
    let notesBeforeDrop = store.board.allNotes.count
    model.drop(AttachmentIntake.droppedItems(from: drag), onto: .composer)
    for (characters, code) in [("\u{1b}", UInt16(53)), ("k", UInt16(40))] {
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    pump(0.8)
    check(store.board.allNotes.count == notesBeforeDrop + 1 && model.state.focus == .composer && model.state.draft == "k",
      "Escape and a letter while a drop is copied: the letter starts a note in the composer (focus \(model.state.focus), draft \(model.state.draft.debugDescription))")
    // Escape and the letter left the composer and came back to it within one update. A click on search still takes
    // the keyboard there.
    click(point(search))
    type("w")
    check(model.state.focus == .search && model.query == "w", "after that, a click on search and a letter search for it (focus \(model.state.focus), query \(model.query.debugDescription))")
    model.query = ""
    model.state.draft = ""
    model.setFocus(.list)
    pump(0.3)

    // Escape, then at once a click on search: the click wins over the move to the list the view has not applied yet.
    for attempt in 1...5 {
      model.setFocus(.composer)
      pump(0.3)
      model.perform(.escape)
      click(point(search))
      type("x")
      let ok = model.state.focus == .search && model.query == "x"
      model.query = ""
      if !ok || attempt == 5 {
        check(ok, "a click on search right after Escape takes the keyboard there (try \(attempt), focus \(model.state.focus))")
        break
      }
    }
    model.setFocus(.list)
    pump(0.3)

    // A click on search while a note is being edited saves the edit and takes the keyboard to search.
    if let edited = store.board.allNotes.first {
      model.perform(.edit, on: [edited.id])
      pump(0.4)
      click(point(search))
      type("e")
      check(model.state.focus == .search && model.query == "e" && model.state.editingNote == nil,
        "a click on search during an edit moves the keyboard to search (focus \(model.state.focus), query \(model.query.debugDescription))")
      model.query = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // A letter typed in the list waits for the composer, and the list takes the keyboard back before the composer has it,
    // as a click on the list would: the letter still starts a note, once. Hidden meanwhile, it is not kept.
    model.state.draft = ""
    model.setFocus(.list)
    window.makeFirstResponder(nil)
    pump(0.3)
    window.sendEvent(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40)!)
    model.setFocus(.list)
    window.makeFirstResponder(nil)
    pump(0.8)
    check(model.state.draft == "k", "a letter waiting for the composer when the list takes the keyboard back still starts a note (draft \(model.state.draft.debugDescription))")
    model.state.draft = ""
    model.setFocus(.list)
    pump(0.3)

    // Delete waiting for the composer, then a click on a card: the key was meant for the composer's text, so it does not
    // delete the card.
    if let card = store.board.allNotes.first?.id {
      let notesBefore = store.board.allNotes.count
      model.setFocus(.composer)
      window.makeFirstResponder(nil)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!)
      model.click(card, modifiers: [])
      window.makeFirstResponder(nil)
      pump(0.8)
      check(store.board.allNotes.count == notesBefore, "Delete waiting for the composer does not delete the card clicked meanwhile (notes \(notesBefore) became \(store.board.allNotes.count))")
      if store.board.allNotes.count < notesBefore { store.undo() }
      model.setFocus(.list)
      pump(0.3)
    }

    // The same with a field editor still holding the keyboard: Command-F moved the model to search, Delete waits for
    // search, and a click on a card takes the model to the list while the composer's editor is still first responder.
    if let card = store.board.allNotes.first?.id {
      let notesBefore = store.board.allNotes.count
      model.setFocus(.composer)
      pump(0.4)
      model.setFocus(.search)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!)
      model.click(card, modifiers: [])
      pump(0.8)
      check(store.board.allNotes.count == notesBefore, "a Delete waiting for search does not delete the card clicked meanwhile, with an editor still first responder (notes \(notesBefore) became \(store.board.allNotes.count))")
      if store.board.allNotes.count < notesBefore { store.undo() }
      model.query = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // Letters typed for search right after Command-F, then Return, wait for the search field; a click on a card first
    // takes the model to the list. The letters do not become a note.
    if let card = store.board.allNotes.first?.id {
      let notesBefore = store.board.allNotes.count
      model.setFocus(.composer)
      pump(0.4)
      model.setFocus(.search)
      for (characters, code) in [("a", UInt16(0)), ("b", UInt16(11)), ("\r", UInt16(36))] {
        window.sendEvent(NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
      }
      model.click(card, modifiers: [])
      pump(0.8)
      check(store.board.allNotes.count == notesBefore && !store.board.allNotes.contains { $0.text == "ab" },
        "letters typed for search and waiting when a card is clicked do not become a note (notes \(notesBefore) became \(store.board.allNotes.count))")
      if let made = store.board.allNotes.first(where: { $0.text == "ab" }) { store.update { $0.delete([made.id]) } }
      model.query = ""
      model.state.draft = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // Letters and Return typed for search wait for it, and the user clicks into the composer first: they do not land in
    // the draft or make a note.
    do {
      let notesBefore = store.board.allNotes.count
      model.state.draft = "kept draft"
      model.setFocus(.composer)
      pump(0.4)
      model.setFocus(.search)
      for (characters, code) in [("a", UInt16(0)), ("b", UInt16(11)), ("\r", UInt16(36))] {
        window.sendEvent(NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
      }
      model.setFocus(.composer)
      pump(0.8)
      check(store.board.allNotes.count == notesBefore && model.state.draft == "kept draft",
        "keys typed for search do not go to the composer the user moved to (notes \(notesBefore) became \(store.board.allNotes.count), draft \(model.state.draft.debugDescription))")
      if store.board.allNotes.count > notesBefore { store.undo() }
      model.query = ""
      model.state.draft = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // The same, and a letter typed in the composer after the click, before the search keys are dropped: it is kept.
    do {
      model.setFocus(.composer)
      pump(0.4)
      model.setFocus(.search)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!)
      model.setFocus(.composer)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7)!)
      pump(0.8)
      check(model.state.draft == "x" && model.query == "", "a letter typed in the composer after leaving search keeps, and the search keys do not follow (draft \(model.state.draft.debugDescription), query \(model.query.debugDescription))")
      model.query = ""
      model.state.draft = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // A letter typed in the list starts a note and waits; Command-F moves to search, a search letter waits, and a click on
    // a card takes the list back before it lands: the search letter does not become a note.
    if let card = store.board.allNotes.first?.id {
      let notesBefore = store.board.allNotes.count
      model.state.draft = ""
      model.setFocus(.list)
      window.makeFirstResponder(nil)
      pump(0.3)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45)!)
      model.setFocus(.search)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!)
      model.click(card, modifiers: [])
      window.makeFirstResponder(nil)
      pump(0.8)
      check(!model.state.draft.contains("s") && store.board.allNotes.count == notesBefore,
        "a search letter waiting when the list comes back does not start a note (draft \(model.state.draft.debugDescription))")
      model.query = ""
      model.state.draft = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // The same, and a letter typed in the list right after the click, before the waiting keys are dropped: that letter
    // starts a note.
    if let card = store.board.allNotes.first?.id {
      model.setFocus(.composer)
      pump(0.4)
      model.setFocus(.search)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!)
      model.click(card, modifiers: [])
      window.makeFirstResponder(nil)
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "n", charactersIgnoringModifiers: "n", isARepeat: false, keyCode: 45)!)
      pump(0.8)
      check(model.state.draft == "n", "a letter typed in the list after the click starts a note, while the search keys are dropped (draft \(model.state.draft.debugDescription), query \(model.query.debugDescription))")
      model.query = ""
      model.state.draft = ""
      model.setFocus(.list)
      pump(0.3)
    }

    // A file's copy lands in an open edit while the mouse is down on the list: the click still ends the edit and saves it.
    if let edited = store.board.allNotes.last {
      model.perform(.edit, on: [edited.id])
      window.pressed(.list)
      model.state.editDraft += "\n![](attachments/landed.png)"
      window.released()
      check(model.state.focus == .list && store.board.note(edited.id)?.text.hasSuffix("![](attachments/landed.png)") == true,
        "a click on the list saves an edit whose draft gained a file while the button was down (focus \(model.state.focus))")
      store.undo()
    }

    // Shown from app A, then the user went to app B and clicked + on the panel: the picker hands the keyboard back to B,
    // the app in front then. (The check needs another app in front, as when it runs from a terminal.)
    if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
      controller.returnFocusTo = NSRunningApplication.current
      controller.rememberFrontApp()
      check(controller.returnFocusTo == front, "the + picker returns the keyboard to the app in front now, not the one the panel was shown from (\(controller.returnFocusTo?.bundleIdentifier ?? "none"))")
      controller.returnFocusTo = nil
    }

    // The first hotkey after launch opens a panel that SwiftUI has not laid out yet.
    let freshModel = PanelModel(store: store, prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    let fresh = PanelController(model: freshModel, remembersFrame: false)
    freshModel.panelIsKey = { true }
    freshModel.state.draft = "wip"
    fresh.bringForward = { $0.makeKeyAndOrderFront(nil) }
    fresh.show(focus: true)
    fresh.window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: fresh.window.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 0)!)
    pump(0.6)
    check(freshModel.state.focus == .composer && freshModel.state.draft == "wipz" && freshModel.query == "", "the first opening after launch also puts the caret after the draft (draft \(freshModel.state.draft), query \(freshModel.query), focus \(freshModel.state.focus))")
    fresh.window.orderOut(nil)
  }

  /// Control-Command-M moves the panel to the next display, in every focus, and says so when there is no other one. The
  /// two displays are the halves of a real one: AppKit moves a panel ordered front onto a real display, so displays
  /// beside the offscreen spot would not hold it.
  private static func checkDisplayHop(_ dir: URL) {
    guard let real = NSScreen.screens.first?.visibleFrame.integral else {
      check(false, "selfcheck has a display to split into two")
      return
    }
    let notes = dir.appendingPathComponent("hop.md")
    try? "## Work\n- [ ] first\n".write(to: notes, atomically: true, encoding: .utf8)
    let model = PanelModel(store: BoardStore(fileURL: notes), prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    model.notify = { toasts.append($0) }
    model.panelIsKey = { true }
    let controller = PanelController(model: model, remembersFrame: false)
    let window = controller.window
    let (left, right) = real.divided(atDistance: (real.width / 2).rounded(.down), from: .minXEdge)
    func topRight(of screen: CGRect) -> CGRect {
      let size = CGSize(width: 340, height: 560)
      let margin: CGFloat = 24
      let origin = CGPoint(x: screen.maxX - margin - size.width, y: screen.maxY - margin - size.height)
      return CGRect(origin: origin, size: size)
    }
    let onLeft = topRight(of: left)
    let onRight = topRight(of: right)
    controller.screens = { [left, right] }
    window.setFrame(onLeft, display: true)
    window.orderFrontRegardless()
    window.makeKey()
    defer { window.orderOut(nil) }
    func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func hop() {
      window.sendEvent(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.control, .command], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46)!)
      pump(0.3)
    }
    pump(0.3)

    hop()
    check(window.frame == onRight, "Control-Command-M moves the panel to the other display's same corner (\(window.frame))")
    hop()
    check(window.frame == onLeft, "and again moves it back (\(window.frame))")

    model.state.draft = "abc"
    model.setFocus(.composer)
    pump(0.4)
    hop()
    check(window.frame == onRight && model.state.draft == "abc" && model.state.focus == .composer,
      "from the composer it moves the panel and leaves the draft alone (frame \(window.frame), draft \(model.state.draft.debugDescription))")
    window.setFrame(onLeft, display: true)

    controller.screens = { [left] }
    hop()
    check(toasts.last == "No other display" && window.frame == onLeft,
      "with one display it says No other display and leaves the panel where it is (\(toasts.last ?? "no message"), \(window.frame))")
  }

  /// A focused text field's editor would take a dropped file as text. The panel's editors keep only text drops.
  private static func checkDropsReachTheComposer() {
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    editor.isFieldEditor = true
    let all = ["NSFilenamesPboardType", "public.url", "Apple URL pasteboard type", "Apple PNG pasteboard type", "NSStringPboardType", "Apple HTML pasteboard type"]
    editor.registerForDraggedTypes(all.map { NSPasteboard.PasteboardType($0) })
    FieldEditorDrops.refuseDrops(editor)
    check(editor.registeredDraggedTypes.isEmpty, "a panel text field's editor takes no drops, so the panel's own targets get them")
  }

  /// The trash button beside the search field deletes every done note, in every section, as one undo step, after a dialog.
  private static func checkDeleteDone(_ dir: URL) {
    let notes = dir.appendingPathComponent("done.md")
    let before = "## Alpha\n- [x] alpha done\n- [ ] alpha open\n\n## Beta\n- [ ] beta open\n- [x] beta done\n"
    try? before.write(to: notes, atomically: true, encoding: .utf8)
    let store = BoardStore(fileURL: notes)
    let defaults = Snapshot.defaults
    let model = PanelModel(store: store, prefs: Preferences(defaults: defaults), capturer: Capturer())
    let showDone = model.prefs.showDone
    model.setShowDone(false)
    defer { model.setShowDone(showDone) }
    let controller = PanelController(model: model, remembersFrame: false)
    let window = controller.window
    window.setFrame(NSRect(x: -20000, y: -20000, width: 340, height: 560), display: true)
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    func pump() { spin(timeout: 0.3) { false } }
    func trash() -> NSObject? {
      var found: NSObject?
      func walk(_ element: AnyObject) {
        if found == nil, let object = element as? NSObject, (object.value(forKey: "accessibilityLabel") as? String) == "Delete Done Notes" { found = object }
        for child in ((element as? NSView)?.subviews ?? []) as [AnyObject] + ((element.accessibilityChildren?() ?? nil) ?? []).map({ $0 as AnyObject }) { walk(child) }
      }
      walk(window.contentView!)
      return found
    }
    func enabled(_ element: NSObject?) -> Bool { (element?.value(forKey: "accessibilityEnabled") as? Bool) ?? false }
    let texts = { store.board.allNotes.map(\.text) }
    pump()

    check(model.doneCount == 2, "the done count includes done notes that Hide Done keeps out of sight")
    let button = trash()
    check(button != nil, "the header has a Delete Done Notes button")
    check(enabled(button), "the Delete Done Notes button is enabled while there are done notes")
    model.askToDeleteDone()
    check(model.state.confirmingDeleteDone, "the trash button asks before deleting")
    check(texts() == ["alpha done", "alpha open", "beta open", "beta done"], "asking deletes nothing yet")
    model.setFocus(.search)
    model.deleteDone()
    check(!model.state.confirmingDeleteDone, "confirming closes the dialog")
    check(model.state.focus == .list, "the list takes the keyboard after the delete, so Command-Z reaches the undo")
    check(texts() == ["alpha open", "beta open"], "confirming deletes the done notes of every section and keeps the rest")
    store.flush()
    let saved = (try? String(contentsOf: notes, encoding: .utf8)) ?? ""
    check(!saved.contains("done") && saved.contains("alpha open") && saved.contains("beta open"), "the notes file loses the done notes")
    store.undo()
    check(texts() == ["alpha done", "alpha open", "beta open", "beta done"], "one undo brings every deleted done note back in place")
    store.redo()
    pump()
    check(model.doneCount == 0, "the done count is zero after the delete")
    check(trash() != nil && !enabled(trash()), "the Delete Done Notes button is disabled with no done notes")
    model.askToDeleteDone()
    check(!model.state.confirmingDeleteDone, "with no done notes the button asks nothing")
  }

  /// The common drag: both Shifts open the panel with the keyboard in the composer, and the card grabbed is not the one
  /// selected.
  private static func checkDragRedraws(_ dir: URL) {
    let notes = dir.appendingPathComponent("redraws.md")
    try? ("## Inbox\n" + (1...12).map { "- [ ] card \($0)" }.joined(separator: "\n") + "\n").write(to: notes, atomically: true, encoding: .utf8)
    let store = BoardStore(fileURL: notes)
    let model = PanelModel(store: store, prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    NoteCard.bodies = 0
    let controller = PanelController(model: model, remembersFrame: false)
    let window = controller.window
    window.setFrame(NSRect(x: -20000, y: -20000, width: 340, height: 900), display: true)
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    func pump() { spin(timeout: 0.3) { false } }
    let cards = store.board.allNotes.map(\.id)
    pump()
    check(NoteCard.bodies >= cards.count, "the redraw check's panel draws all \(cards.count) cards (\(NoteCard.bodies) drawn)")
    model.click(cards[1], modifiers: [])
    model.setFocus(.composer)
    pump()
    NoteCard.bodies = 0
    let changed = Flag()
    withObservationTracking { _ = model.state } onChange: { changed.raised = true }
    _ = model.dragItems(cards[4])
    pump()
    check(!changed.raised && NoteCard.bodies == 0, "the start of a drag of a card not selected changes nothing the panel shows (\(NoteCard.bodies) cards redrawn)")
    model.endDrag(cards[4])
    pump()
    check(model.state.selection.ids == [cards[4]] && model.state.focus == .list, "the drag's end selects its card and takes the keyboard to the list")
    check((1...2).contains(NoteCard.bodies), "the drag's end redraws the two cards whose look it changed, not all \(cards.count) (\(NoteCard.bodies) redrawn)")
  }

  /// A card wider than `NoteDrag.imageWidth` drags as its own pixels at that width, in its own shape, with the spot the
  /// pointer grabbed still under the pointer. A narrower card drags at its own size.
  private static func checkDragImage() {
    final class Card: NSView {
      override var isFlipped: Bool { true }
      override func draw(_ dirtyRect: NSRect) {
        NSColor.systemRed.setFill()
        bounds.fill()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height / 2).fill()
      }
    }
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
    let view = Card(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    window.contentView = view
    let card = CGRect(x: 40, y: 20, width: 316, height: 236)
    let point = CGPoint(x: 40 + 79, y: 20 + 177)
    guard let (frame, image) = NoteDrag.picture(of: view, card: card, at: point),
      let bitmap = image.representations.first as? NSBitmapImageRep
    else { return check(false, "a card's drag image is made") }
    let width = NoteDrag.imageWidth
    check(abs(frame.width - width) < 0.01, "a 316 pt card drags as an image \(Int(width)) pt wide (\(frame.width) pt)")
    check(abs(frame.height / frame.width - card.height / card.width) < 0.01, "the drag image keeps the card's shape (\(frame.size))")
    check(
      abs((point.x - frame.minX) / frame.width - 0.25) < 0.01 && abs((point.y - frame.minY) / frame.height - 0.75) < 0.01,
      "the spot the pointer grabbed stays under the pointer (frame \(frame), pointer \(point))")
    check(
      bitmap.pixelsWide == Int((width * window.backingScaleFactor).rounded()),
      "the drag image has the pixels of its own size (\(bitmap.pixelsWide) wide at scale \(window.backingScaleFactor))")
    func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
      bitmap.colorAt(x: Int(x * CGFloat(bitmap.pixelsWide)), y: Int(y * CGFloat(bitmap.pixelsHigh)))?.usingColorSpace(.sRGB)
    }
    let corner = color(0.25, 0.25), rest = color(0.75, 0.75)
    check(
      (corner?.blueComponent ?? 0) > 0.6 && (corner?.redComponent ?? 1) < 0.4 && (rest?.redComponent ?? 0) > 0.6 && (rest?.blueComponent ?? 1) < 0.4,
      "the drag image shows the card's own pixels, scaled (corner \(String(describing: corner)), rest \(String(describing: rest)))")
    let narrow = CGRect(x: 10, y: 10, width: 120, height: 80)
    let small = NoteDrag.picture(of: view, card: narrow, at: CGPoint(x: 50, y: 50))
    check(small?.frame == narrow, "a card narrower than \(Int(width)) pt drags at its own size (\(String(describing: small?.frame)))")
  }

  /// A message that says what a drop carried and why it was refused is long. The HUD shows all of it, long enough to read.
  /// Measured by the label at the size the HUD gives it, with the types a Chrome drag carries.
  /// A note a drop adds while a capture is reading the selection is not highlighted over it: the capture would look
  /// finished.
  private static func checkHighlightDuringCapture() {
    let id = NoteID()
    check(
      CaptureState.reading.highlighting(id) == .reading, "a note added during a capture leaves the capture running")
    check(CaptureState.idle.highlighting(id) == .added(id), "a note added with no capture running is highlighted")
  }

  /// A photo stored 4 by 2 with EXIF orientation 6, as an iPhone stores a portrait photo: its tile is taller than wide.
  private static func checkTurnedPhotoTile(_ dir: URL) {
    let url = dir.appendingPathComponent("turned.jpg")
    let context = CGContext(
      data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(NSColor.systemTeal.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
    if let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
      CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
      CGImageDestinationFinalize(destination)
    }
    let aspect = Thumbnails.aspect(of: url)
    check(aspect.map { $0 < 1 } == true, "a portrait photo stored turned gets a portrait tile (width over height \(aspect.map { "\($0)" } ?? "none"))")
  }

  private static func checkLongMessage() {
    let chrome = ["public.url", "public.url-name", "org.webmproject.webp", "com.apple.pasteboard.promised-file-url",
      "com.apple.pasteboard.promised-file-content-type", "org.chromium.image-html"]
    func fits(_ text: String) -> (Bool, String) {
      let (label, size, _) = HUD.layout(text)
      label.frame = NSRect(origin: .zero, size: size)
      let needed = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: size.width, height: CGFloat.greatestFiniteMagnitude))
      return (size.width <= 320 && needed.height <= size.height && needed.width <= size.width, "\(size) needs \(needed)")
    }
    let message = DropContents.refusal([DroppedItem(types: chrome)], undecodable: ["org.webmproject.webp"])
    if let folder = ProcessInfo.processInfo.environment["MEMO_SELFCHECK_SHOTS"] {
      let (label, size, _) = HUD.layout(message)
      label.frame = NSRect(origin: .zero, size: size)
      if let rep = label.bitmapImageRepForCachingDisplay(in: label.bounds) {
        label.cacheDisplay(in: label.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/hud-refusal.png"))
      }
    }
    let (whole, saw) = fits(message)
    check(whole, "the HUD shows a long message whole, wrapped at 320 points: \(saw)")
    check(HUD.layout(message).size.height > 40, "on several lines: \(HUD.layout(message).size)")
    check(HUD.layout(message).seconds >= 3, "and keeps it up long enough to read: \(HUD.layout(message).seconds) s")
    let (short, shortSaw) = fits("Attached 1 file")
    check(short && HUD.layout("Attached 1 file").size.height < 24, "a short message is one whole line: \(shortSaw)")
    check(HUD.layout("Attached 1 file").seconds < 2, "and still goes quickly")
  }

}
