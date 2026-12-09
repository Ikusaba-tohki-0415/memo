import Foundation
import MemoCore

private func names(_ attachments: [Attachment]) -> [String] { attachments.map(\.name) }

@MainActor
func checkAttachments() {
  let root = FileManager.default.temporaryDirectory.appending(path: "memo-check-attachments-\(getpid())")
  defer { try? FileManager.default.removeItem(at: root) }
  checkAttachmentLines()
  checkAttachmentText()
  checkAttachmentNames()
  checkAttachmentFolder(in: scratch(root, "folder"))
  checkAttachmentSources(in: scratch(root, "sources"))
  checkAttachmentCopy()
  checkAttachmentFile()
  checkAttachmentStore(in: scratch(root, "store"))
  checkPictureEditStore(in: scratch(root, "edit"))
  checkPasteContents()
}

private func checkAttachmentLines() {
  let image = Attachments.split("![](attachments/shot.png)")
  expectEqual(names(image.attachments), ["shot.png"], "an image line is an attachment")
  expectEqual(image.body, "", "a note that is only an attachment has no text left")
  expectEqual(image.attachments.first?.kind, .image, "a picture is an image attachment")

  let file = Attachments.split("[report.pdf](attachments/report.pdf)")
  expectEqual(names(file.attachments), ["report.pdf"], "a link line into attachments is an attachment")
  expectEqual(file.attachments.first?.kind, .file, "a PDF is a file attachment")
  expectEqual(file.attachments.first?.label, "report.pdf", "a link's text is its label")
  expectEqual(Attachments.split("![a picture](attachments/a.png)").attachments.first?.label, "a picture", "alt text is the label")
  expectEqual(Attachments.split("![](attachments/a.png)").attachments.first?.label, "a.png", "without alt text the file name is the label")
  expectEqual(Attachments.split("[notes](attachments/diagram.png)").attachments.first?.kind, .image, "a link to a picture file is an image attachment")

  let mixed = Attachments.split("caption\n\n![](attachments/a.png)\n[b.pdf](attachments/b.pdf)")
  expectEqual(mixed.body, "caption", "attachment lines leave the note's text")
  expectEqual(names(mixed.attachments), ["a.png", "b.pdf"], "attachments keep the order the text lists them")
  expectEqual(Attachments.split("before\n![](attachments/a.png)\nafter").body, "before\nafter", "an attachment between lines leaves the lines")
  expectEqual(Attachments.split("one\n\n![](attachments/a.png)\n\ntwo").body, "one\n\ntwo", "taking out a paragraph of its own leaves one blank line")
  expectEqual(Attachments.split("![](attachments/a.png)\n\ntext").body, "text", "text after a leading attachment loses the blank line before it")
  expectEqual(Attachments.split("![](attachments/a.png)\r\n![](attachments/b.png)\r\nwords").body, "words", "Windows line endings parse the same")
  expectEqual(Attachments.split("![](attachments/a.png)  ").attachments.count, 1, "trailing spaces after an attachment are fine")

  expectEqual(names(Attachments.split("![](attachments/My%20Shot.png)").attachments), ["My Shot.png"], "a percent-encoded name is decoded")
  expectEqual(names(Attachments.split("![](<attachments/My Shot.png>)").attachments), ["My Shot.png"], "an angle-bracketed name may hold spaces")
  expectEqual(names(Attachments.split("![](attachments/%E3%82%B9%E3%82%AF.png)").attachments), ["スク.png"], "a percent-encoded Japanese name is decoded")
  expectEqual(names(Attachments.split("![](attachments/スクショ.png)").attachments), ["スクショ.png"], "a Japanese name needs no encoding")
  expectEqual(names(Attachments.split("![alt](attachments/a.png \"a title\")").attachments), ["a.png"], "a title after the path is allowed")
  expectEqual(names(Attachments.split("![](attachments/a(1).png)").attachments), ["a(1).png"], "parentheses in a name are kept")

  let notAttachments = [
    "see ![](attachments/a.png) here",
    "![](other/a.png)",
    "![](attachments/../secret.png)",
    "![](attachments/sub/a.png)",
    "![](/attachments/a.png)",
    "![](attachments/)",
    "![](attachments/.)",
    "![](http://example.com/attachments/a.png)",
    "![](attachments/a.png?x=1)",
    "![](attachments/a.png#top)",
    "    ![](attachments/a.png)",
    "- ![](attachments/a.png)",
    "> ![](attachments/a.png)",
    "![](attachments/a.png) trailing words",
    "[x](attachments/a.png)[y](attachments/b.png)",
    "![](attachments/a.png \"broken)",
    "![](attachments/..%2Fsecret.png)",
    "![one [two]](attachments/a.png)",
    "![](attachments/a.png)(x)",
    "[x](attachments/a.pdf)[y](b.pdf)",
    "![](attachments/a(1.png)",
    "![](attachments/a.png)) ",
    "\t![](attachments/a.png)",
    "![](<attachments/a.png> extra)",
  ]
  for line in notAttachments {
    let parsed = Attachments.split(line)
    check(parsed.attachments.isEmpty && parsed.body == line, "not an attachment, so plain text: \(line)")
  }

  let fenced = Attachments.split("```\n![](attachments/a.png)\n```\n![](attachments/b.png)")
  expectEqual(names(fenced.attachments), ["b.png"], "a reference inside a code fence is text")
  expectEqual(fenced.body, "```\n![](attachments/a.png)\n```", "a code fence keeps its lines")
  expectEqual(Attachments.split("~~~\n![](attachments/a.png)").attachments.count, 0, "a fence that never closes covers the rest of the note")

  expectEqual(names(Attachments.split("![](attachments/a(1)(2).png)").attachments), ["a(1)(2).png"], "balanced parentheses in a name are kept")
  expectEqual(names(Attachments.split("![](attachments/a.png 'it\\'s')").attachments), ["a.png"], "a single-quoted title may hold an escaped quote")

  check(Attachment(name: "") == nil && Attachment(name: ".") == nil && Attachment(name: "..") == nil, "an attachment needs a real name")
  check(Attachment(name: "a/b.png") == nil && Attachment(name: "a\nb.png") == nil, "an attachment name is one path component without control characters")
  for name in ["a.png", "My Shot (1).png", "スクショ.png", "100%.pdf", "a[1].txt", "x.tar.gz"] {
    let attachment = Attachment(name: name)!
    expectEqual(names(Attachments.split(attachment.markdown).attachments), [name], "the reference MEMO writes for \(name) reads back")
  }
  expectEqual(Attachment(name: "a.png")!.markdown, "![](attachments/a.png)", "an image is written as a Markdown image")
  expectEqual(Attachment(name: "a.pdf")!.markdown, "[a.pdf](attachments/a.pdf)", "another file is written as a Markdown link")
  expectEqual(Attachment(name: "noext")!.kind, .file, "a name without an extension is a file")
}

private func checkAttachmentText() {
  let a = Attachment(name: "a.png")!
  let b = Attachment(name: "b.pdf")!
  expectEqual(Attachments.append([a], to: "hello"), "hello\n\n![](attachments/a.png)", "an attachment goes after the text, set apart by a blank line")
  expectEqual(Attachments.append([a, b], to: ""), "![](attachments/a.png)\n[b.pdf](attachments/b.pdf)", "attachments to an empty note are the whole note")
  expectEqual(Attachments.append([b], to: "hello\n\n![](attachments/a.png)\n\n"), "hello\n\n![](attachments/a.png)\n[b.pdf](attachments/b.pdf)", "a run of attachments grows in place")
  expectEqual(Attachments.append([a], to: "hello  \n\n"), "hello\n\n![](attachments/a.png)", "trailing blank lines do not pile up")
  expectEqual(Attachments.append([], to: "hello\n"), "hello\n", "no attachments leave the text alone")
  let fenced = Attachments.append([a], to: "code:\n```\nlet x = 1")
  expectEqual(Attachments.split(fenced).attachments.map(\.name), ["a.png"], "an attachment added to a note that ends in an open code fence is still an attachment")
  expectEqual(Attachments.split(fenced).body, "code:\n```\nlet x = 1", "and the code is left as it was")
  expectEqual(Attachments.append([a], to: "```\ncode\n```"), "```\ncode\n```\n\n![](attachments/a.png)", "after a closed fence the reference goes last")
  let written = Attachments.append([a, b], to: "line one\nline two")
  let read = Attachments.split(written)
  check(read.body == "line one\nline two" && names(read.attachments) == ["a.png", "b.pdf"], "what append writes, split reads back")

  let board = Board(sections: [Section(title: nil, notes: [note("meeting\n\n![](attachments/Screenshot-2026.png)")])])
  expectEqual(board.filtered(by: "screenshot").allNotes.count, 1, "a search finds a note by its attachment's file name")
}

private func checkAttachmentNames() {
  let cases: [(String, String)] = [
    ("Screenshot 2026-11-18 at 15.30.12.png", "Screenshot-2026-11-18-at-15.30.12.png"),
    ("スクリーンショット 2026-11-18 15.30.png", "スクリーンショット-2026-11-18-15.30.png"),
    ("\u{30AB}\u{3099}.PNG", "\u{30AC}.png"),
    ("a/b\\c:d*e?.PNG", "a-b-c-d-e.png"),
    ("(1) copy [final].pdf", "1-copy-final.pdf"),
    ("100% done & dusted.txt", "100-done-dusted.txt"),
    (".hidden", "hidden"),
    ("..", "file"),
    ("", "file"),
    ("   .png", "file.png"),
    ("x.tar.gz", "x.tar.gz"),
    ("report.documentation", "report.documentation"),
    ("a.mobileprovision", "a.mobileprovision"),
    ("name.with.dots.JPEG", "name.with.dots.jpeg"),
    ("tab\tand\nnewline.txt", "tab-and-newline.txt"),
    ("notes.", "notes"),
    ("😀 smile.png", "😀-smile.png"),
  ]
  for (input, expected) in cases {
    // Swift treats a composed and a decomposed kana as equal, so the scalars are what show whether it was composed.
    expectEqual(Array(AttachmentName.sanitized(input).unicodeScalars), Array(expected.unicodeScalars), "the file name \(input.debugDescription) is cleaned up")
  }
  let long = AttachmentName.sanitized(String(repeating: "あ", count: 300) + ".png")
  check(long.utf8.count <= 255 && long.hasSuffix(".png"), "a very long name still fits a file system name")
  check(AttachmentName.numbered(long, 1000).utf8.count <= 255, "a numbered long name still fits")
  expectEqual(AttachmentName.sanitized(AttachmentName.sanitized("a b (1).png")), "a-b-1.png", "cleaning a clean name changes nothing")
  check(!AttachmentName.sanitized(String(repeating: "a", count: 99) + ".bbbb.png").contains(".."), "cutting a long name short leaves no dangling dot")
  let gregorian = AttachmentName.stamped("Drawing", ext: "png", at: Date(timeIntervalSince1970: 1_795_015_812))
  check(gregorian.hasPrefix("Drawing-2026-11-"), "a stamped name uses the Gregorian calendar whatever the system calendar is")

  var utc = Calendar(identifier: .gregorian)
  utc.timeZone = TimeZone(identifier: "UTC")!
  let moment = Date(timeIntervalSince1970: 1_795_015_812)
  expectEqual(AttachmentName.stamped("Drawing", ext: "png", at: moment, calendar: utc), "Drawing-2026-11-18-153012.png", "a stamped name reads as a date and time")
  expectEqual(AttachmentName.stamped("Pasted image", ext: "png", at: moment, calendar: utc), "Pasted-image-2026-11-18-153012.png", "a stamped title loses its spaces")
  expectEqual(AttachmentName.numbered("a.png", 1), "a.png", "the first try is the name itself")
  expectEqual(AttachmentName.numbered("a.png", 3), "a-3.png", "later tries count before the extension")
  expectEqual(AttachmentName.numbered("noext", 2), "noext-2", "a name without an extension is numbered at the end")
}

@MainActor
private func checkAttachmentFolder(in dir: URL) {
  let notes = dir.appending(path: "notes.md")
  expectEqual(AttachmentFolder(notesFile: notes).url.standardizedFileURL, dir.appending(path: "attachments").standardizedFileURL, "attachments live in a folder beside the notes file")

  let real = scratch(dir, "real")
  let link = scratch(dir, "link")
  try? FileManager.default.createSymbolicLink(at: link.appending(path: "notes.md"), withDestinationURL: real.appending(path: "notes.md"))
  expectEqual(AttachmentFolder(notesFile: link.appending(path: "notes.md")).url.standardizedFileURL, real.appending(path: "attachments").standardizedFileURL, "a symlinked notes file keeps its attachments beside the file it points at")

  let custom = scratch(dir, "custom").appending(path: "my notes.md")
  let isolated = ProcessInfo.processInfo.environment["MEMO_NOTES_PATH"] ?? ""
  setenv("MEMO_NOTES_PATH", custom.path, 1)
  // Unsetting it would point every later check at the owner's notes file.
  defer { setenv("MEMO_NOTES_PATH", isolated, 1) }
  expectEqual(BoardStore.defaultURL().path, custom.path, "MEMO_NOTES_PATH sets the notes file")
  expectEqual(AttachmentFolder(notesFile: BoardStore.defaultURL()).url.deletingLastPathComponent().path, custom.deletingLastPathComponent().path, "the attachments folder follows MEMO_NOTES_PATH")
  check(!FileManager.default.fileExists(atPath: dir.appending(path: "custom/attachments").path), "looking up the folder does not create it")
}

/// The files under `folder` by their path inside it, with their bytes.
private func files(in folder: URL) -> [String: Data] {
  var files: [String: Data] = [:]
  for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
    let file = folder.appending(path: path)
    if (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files[path] = try? Data(contentsOf: file) }
  }
  return files
}

private func sparse(_ file: URL, bytes: Int) {
  FileManager.default.createFile(atPath: file.path, contents: nil)
  if let handle = try? FileHandle(forWritingTo: file) {
    try? handle.truncate(atOffset: UInt64(bytes))
    try? handle.close()
  }
}

private func checkFolderSources(_ folder: AttachmentFolder, originals: URL) {
  let trip = scratch(originals, "Trip Notes")
  try? Data("plan".utf8).write(to: trip.appending(path: "plan.txt"))
  try? Data("map".utf8).write(to: scratch(trip, "day 1").appending(path: "map.png"))
  let tree = ["plan.txt": Data("plan".utf8), "day 1/map.png": Data("map".utf8)]
  let first = try? folder.add(.file(trip))
  expectEqual(first?.name, "Trip-Notes", "a dropped folder is copied under a clean name")
  expectEqual(first.map { files(in: folder.fileURL(for: $0)) }, tree, "the copy has the folder's files, subfolders and bytes")
  expectEqual(files(in: trip), tree, "the original folder is left as it was")
  try? Data("later".utf8).write(to: trip.appending(path: "later.txt"))
  let second = try? folder.add(.file(trip))
  expectEqual(second?.name, "Trip-Notes-2", "the same folder twice gets a number, never a merge")
  expectEqual(second.map { files(in: folder.fileURL(for: $0)).count }, 3, "the second copy has the folder as it is now")
  expectEqual(first.map { files(in: folder.fileURL(for: $0)) }, tree, "the first copy is untouched by the second")
  let note = first.map { Attachments.split(Attachments.append([$0], to: "Trip")) }
  expectEqual(note.map { names($0.attachments) }, ["Trip-Notes"], "a folder's reference line reads back as its attachment")
  expectEqual(note?.body, "Trip", "and leaves the note's text as it was")

  let package = scratch(originals, "Doc.rtfd")
  try? Data("rtf".utf8).write(to: package.appending(path: "TXT.rtf"))
  let document = try? folder.add(.file(package))
  expectEqual(document?.name, "Doc.rtfd", "a package attaches whole under its own name")
  expectEqual(document.map { files(in: folder.fileURL(for: $0)) }, ["TXT.rtf": Data("rtf".utf8)], "the package keeps its contents")

  var failure: AttachmentError?
  let heavy = scratch(originals, "heavy")
  sparse(heavy.appending(path: "a.bin"), bytes: AttachmentFolder.maxBytes / 2 + 1)
  sparse(scratch(heavy, "inner").appending(path: "b.bin"), bytes: AttachmentFolder.maxBytes / 2 + 1)
  let before = (try? FileManager.default.contentsOfDirectory(atPath: folder.url.path))?.count
  do { try folder.add(.file(heavy)) } catch { failure = error as? AttachmentError }
  expectEqual(failure, .tooLarge(name: "heavy", bytes: AttachmentFolder.maxBytes + 2), "a folder whose files together pass the cap is refused")
  expectEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path))?.count, before, "a refused folder leaves nothing behind")

  let locked = scratch(originals, "locked")
  try? Data("open".utf8).write(to: locked.appending(path: "a.txt"))
  try? Data("shut".utf8).write(to: locked.appending(path: "b.txt"))
  chmod(locked.appending(path: "b.txt").path, 0)
  failure = nil
  do { try folder.add(.file(locked)) } catch { failure = error as? AttachmentError }
  chmod(locked.appending(path: "b.txt").path, 0o644)
  check(failure.map { if case .unwritable = $0 { true } else { false } } == true, "a folder that cannot be copied whole is reported")
  expectEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path))?.count, before, "and leaves no half copy behind")

  // The folder that holds the notes file holds attachments/ too, and copying it there would copy it into itself.
  let home = originals.deletingLastPathComponent()
  for dropped in [home, folder.url] {
    failure = nil
    do { try folder.add(.file(dropped)) } catch { failure = error as? AttachmentError }
    expectEqual(failure, .holdsAttachments(name: dropped.lastPathComponent), "a folder that holds the attachments folder is refused: \(dropped.lastPathComponent)")
    expectEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path))?.count, before, "and nothing is copied: \(dropped.lastPathComponent)")
  }
}

private func checkAttachmentSources(in dir: URL) {
  let folder = AttachmentFolder(notesFile: dir.appending(path: "notes.md"))
  let originals = scratch(dir, "originals")
  let bytes = Data("hello attachment".utf8)
  let original = originals.appending(path: "Report Final (v2).pdf")
  try? bytes.write(to: original)

  let first = try? folder.add(.file(original))
  expectEqual(first?.name, "Report-Final-v2.pdf", "a file is copied under a clean name")
  expectEqual(first.flatMap { try? Data(contentsOf: folder.fileURL(for: $0)) }, bytes, "the copy has the file's bytes")
  expectEqual(try? Data(contentsOf: original), bytes, "the original is left where it was")
  check(first.map(folder.exists) == true, "an added attachment exists")
  let second = try? folder.add(.file(original))
  expectEqual(second?.name, "Report-Final-v2-2.pdf", "the same name twice gets a number, never a replacement")
  expectEqual(first.flatMap { try? Data(contentsOf: folder.fileURL(for: $0)) }, bytes, "the first copy is untouched by the second")
  expectEqual(try? folder.add(.file(original)).name, "Report-Final-v2-3.pdf", "a third copy is numbered again")

  let japanese = originals.appending(path: "スクリーンショット 2026-11-18 15.30.12.png")
  try? bytes.write(to: japanese)
  expectEqual(try? folder.add(.file(japanese)).name, "スクリーンショット-2026-11-18-15.30.12.png", "a Japanese name with spaces survives")

  let link = originals.appending(path: "link.txt")
  try? bytes.write(to: originals.appending(path: "target.txt"))
  try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: originals.appending(path: "target.txt"))
  let linked = try? folder.add(.file(link))
  check(linked.flatMap { try? FileManager.default.destinationOfSymbolicLink(atPath: folder.fileURL(for: $0).path) } == nil, "a symlink is attached as the file it points at, not as a link")
  expectEqual(linked.flatMap { try? Data(contentsOf: folder.fileURL(for: $0)) }, bytes, "the file behind a symlink is copied")

  let held = folder.url.appending(path: "taken.png")
  try? Data("someone else's".utf8).write(to: held)
  let drawn = try? folder.add(.data(Data("png bytes".utf8), name: "taken.png"))
  expectEqual(drawn?.name, "taken-2.png", "data never overwrites a file that is already there")
  expectEqual(try? Data(contentsOf: held), Data("someone else's".utf8), "the file that was there is intact")
  expectEqual(drawn.flatMap { try? Data(contentsOf: folder.fileURL(for: $0)) }, Data("png bytes".utf8), "data lands in the new file")
  let stamped = try? folder.add(.image(Data("x".utf8), title: "Drawing", at: Date(timeIntervalSince1970: 0)))
  check(stamped?.name.hasPrefix("Drawing-19") == true && stamped?.kind == .image, "an image source gets a time-stamped name")

  var failure: AttachmentError?
  checkFolderSources(folder, originals: originals)
  do { try folder.add(.file(originals.appending(path: "gone.txt"))) } catch { failure = error as? AttachmentError }
  expectEqual(failure, .notFound(name: "gone.txt"), "attaching a missing file says so")

  let huge = originals.appending(path: "huge.bin")
  FileManager.default.createFile(atPath: huge.path, contents: nil)
  if let handle = try? FileHandle(forWritingTo: huge) {
    try? handle.truncate(atOffset: UInt64(AttachmentFolder.maxBytes + 1))
    try? handle.close()
  }
  let before = (try? FileManager.default.contentsOfDirectory(atPath: folder.url.path))?.count
  do { try folder.add(.file(huge)) } catch { failure = error as? AttachmentError }
  expectEqual(failure, .tooLarge(name: "huge.bin", bytes: AttachmentFolder.maxBytes + 1), "a file over the cap is refused")
  expectEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path))?.count, before, "a refused file leaves nothing behind")
  check(failure?.errorDescription?.contains("100 MB") == true, "the refusal names the limit")
  do { try folder.add(.data(Data(count: AttachmentFolder.maxBytes + 1), name: "big.png")) } catch { failure = error as? AttachmentError }
  expectEqual(failure, .tooLarge(name: "big.png", bytes: AttachmentFolder.maxBytes + 1), "image data over the cap is refused")

  let locked = originals.appending(path: "locked.txt")
  try? bytes.write(to: locked)
  chmod(locked.path, 0)
  do { try folder.add(.file(locked)) } catch { failure = error as? AttachmentError }
  chmod(locked.path, 0o644)
  expectEqual(failure, .unreadable(name: "locked.txt", reason: "no permission"), "a file MEMO cannot read is reported")

  let result = folder.addAll([.file(original), .file(originals.appending(path: "gone.txt")), .data(bytes, name: "c.txt")])
  expectEqual(result.added.count, 2, "addAll keeps the sources that worked")
  expectEqual(result.failures, [.notFound(name: "gone.txt")], "addAll reports the one that did not")

  if result.added.count == 2 {
    folder.discard(result.added[1])
    check(!folder.exists(result.added[1]), "discarding removes only that file")
    check(folder.exists(result.added[0]), "discarding leaves the others")
  }
  check(!folder.exists(Attachment(name: "never-there.png")!), "a referenced file that is missing does not exist")
}

private func checkAttachmentCopy() {
  var board = Board()
  let a = board.add("see this\n\n![](attachments/a.png)")
  let b = board.add("![](attachments/b.png)")
  let c = board.add("plain")
  let d = board.add("again\n![](attachments/a.png)\n[doc.pdf](attachments/doc.pdf)")
  let fenced = board.add("```\n![](attachments/x.png)\n```")

  let all = board.copyContent([a, b, c, d], asList: false)
  expectEqual(all.text, "see this\n\nplain\n\nagain", "copied text leaves the attachment lines out and skips a note that is only attachments")
  expectEqual(names(all.attachments), ["a.png", "b.png", "doc.pdf"], "copying collects each file once, in note order")
  expectEqual(board.copyContent([a, b, c, d], asList: true).text, "- see this\n- plain\n- again", "a list copy has no item for a note that is only attachments")
  let alone = board.copyContent([b], asList: false)
  expectEqual(alone.text, "", "a note that is only an attachment copies no text")
  expectEqual(names(alone.attachments), ["b.png"], "it copies its file")
  expectEqual(board.copyContent([c], asList: false), CopyContent(text: "plain", attachments: []), "a text-only note copies exactly its text and no files")
  expectEqual(board.copyContent([fenced], asList: false).text, "```\n![](attachments/x.png)\n```", "a quoted reference copies as text")
  check(board.copyContent([fenced], asList: false).attachments.isEmpty, "a quoted reference carries no file")
  let withoutDoc = board.copyContent([a, b, c, d], asList: false) { $0.name != "doc.pdf" }
  expectEqual(withoutDoc.text, "see this\n\nplain\n\nagain\n[doc.pdf](attachments/doc.pdf)", "a reference whose file is missing stays in the copied text")
  expectEqual(names(withoutDoc.attachments), ["a.png", "b.png"], "and only the files that are there are copied")
  expectEqual(names(withoutDoc.missing), ["doc.pdf"], "and the missing one is reported")
  let allMissing = board.copyContent([b], asList: false) { _ in false }
  expectEqual(allMissing, CopyContent(text: "![](attachments/b.png)", attachments: [], missing: [Attachment(name: "b.png")!]), "a note whose only file is missing copies its reference as text, so the clipboard is not emptied")
  expectEqual(board.copyText([a], asList: false), "see this", "copyText leaves the attachment out")
  let relabelled = board.add("same file\n\n![a picture](attachments/a.png)")
  expectEqual(names(board.copyContent([a, relabelled], asList: false).attachments), ["a.png"], "one file referenced under two labels is copied once")

  let png = { Attachment(name: $0)! }
  expectEqual(board.dragContent([b]), DragContent(files: [png("b.png")]), "dragging a note that is only a picture hands out that picture's file and no text")
  expectEqual(board.dragContent([a]), DragContent(text: "see this", files: [png("a.png")]), "a note with text beside its picture hands out its text and the file")
  expectEqual(board.dragContent([c]), DragContent(text: "plain"), "a note of text hands out its text")
  expectEqual(board.dragContent([b, c]), DragContent(text: "plain", files: [png("b.png")]), "several notes hand out their text and their one file")
  expectEqual(board.dragContent([a, b]), DragContent(text: "see this", files: [png("a.png"), png("b.png")]), "a drag of two notes hands out the text and both files, in note order")
  expectEqual(board.dragContent([b]) { _ in false }, DragContent(text: "![](attachments/b.png)"), "a picture whose file is missing hands out its reference as text")
  let two = board.add("![](attachments/b.png)\n![](attachments/c.png)")
  expectEqual(board.dragContent([two]), DragContent(files: [png("b.png"), png("c.png")]), "a note of two files and no text hands out both files, in its order, and no text")
}

private func checkAttachmentFile() {
  let text = "caption\n\n![](attachments/a.png)\n[My Doc.pdf](<attachments/My Doc.pdf>)"
  let board = Board(sections: [Section(title: "Work", notes: [Note(text: text), Note(text: "![](attachments/b.png)", isDone: true)])])
  let serialized = MarkdownFile.serialize(board)
  check(serialized.contains("\n  ![](attachments/a.png)\n"), "a reference is an indented continuation line in the notes file")
  expectEqual(MarkdownFile.parse(serialized).allNotes.map(\.text), [text, "![](attachments/b.png)"], "references survive the notes file, even for a note that is only one")

  let base = Board(sections: [Section(title: nil, notes: [Note(text: "a\n\n![](attachments/x.png)")])])
  var ours = base
  ours.setText("a edited\n\n![](attachments/x.png)", of: ours.allNotes[0].id)
  let theirs = Board(sections: [Section(title: nil, notes: [Note(text: "a\n\n![](attachments/y.png)")])])
  let merged = Board.merge(base: base, ours: ours, theirs: theirs)
  expectEqual(Set(merged.board.allNotes.map(\.text)), ["a edited\n\n![](attachments/x.png)", "a\n\n![](attachments/y.png)"], "an outside edit that swaps a reference merges as text, keeping both versions")
  check(merged.conflicted, "swapping a reference while the note was edited here is a conflict")
  let alone = Board.merge(base: base, ours: base, theirs: theirs)
  expectEqual(alone.board.allNotes.map(\.text), ["a\n\n![](attachments/y.png)"], "an outside edit of a reference alone just applies")
}

@MainActor
private func checkAttachmentStore(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("- [ ] first\n- [ ] second\n", to: url)
  let store = BoardStore(fileURL: url)
  let first = store.board.allNotes[0].id
  let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

  let result = store.attach([.data(png, name: "Shot 1.png"), .file(dir.appending(path: "gone.txt"))], to: first)
  expectEqual(names(result.added), ["Shot-1.png"], "attaching returns what it added")
  expectEqual(result.failures, [.notFound(name: "gone.txt")], "attaching reports what it could not add")
  expectEqual(store.board.note(first)?.text, "first\n\n![](attachments/Shot-1.png)", "the note's text gains the reference")
  expectEqual(try? Data(contentsOf: store.attachments.url.appending(path: "Shot-1.png")), png, "the file is beside the notes file")
  expectEqual(store.attachments.url.standardizedFileURL, dir.appending(path: "attachments").standardizedFileURL, "the store's attachments folder is beside its notes file")
  store.flush()
  check(read(url)?.contains("- [ ] first\n\n  ![](attachments/Shot-1.png)\n") == true, "the notes file holds the reference")
  let reopened = BoardStore(fileURL: url)
  expectEqual(Attachments.split(reopened.board.allNotes[0].text).attachments.map(\.name), ["Shot-1.png"], "a reopened board still has the attachment")

  store.attach([.data(png, name: "Shot 1.png")], to: first)
  expectEqual(store.board.note(first)?.text, "first\n\n![](attachments/Shot-1.png)\n![](attachments/Shot-1-2.png)", "a second attachment joins the first without a blank line")
  store.undo()
  expectEqual(store.board.note(first)?.text, "first\n\n![](attachments/Shot-1.png)", "undo takes the last attachment out of the note in one step")
  check(FileManager.default.fileExists(atPath: store.attachments.url.appending(path: "Shot-1-2.png").path), "undo leaves the file in the folder")
  store.redo()
  expectEqual(Attachments.split(store.board.note(first)?.text ?? "").attachments.count, 2, "redo puts the reference back")

  let before = store.board
  let bad = store.attach([.file(dir.appending(path: "gone.txt"))], to: first)
  check(bad.added.isEmpty && store.board == before, "attaching nothing changes nothing")
  let gone = NoteID()
  let folderBefore = (try? FileManager.default.contentsOfDirectory(atPath: store.attachments.url.path))?.count
  check(store.attach([.data(png, name: "orphan.png")], to: gone).added.isEmpty, "attaching to a note that is gone adds nothing")
  expectEqual((try? FileManager.default.contentsOfDirectory(atPath: store.attachments.url.path))?.count, folderBefore, "and copies no file")

  store.flush()
  write("- [ ] first\n\n  ![](attachments/Other.png)\n- [ ] second\n", to: url)
  check(spin { Attachments.split(store.board.allNotes[0].text).attachments.map(\.name) == ["Other.png"] }, "an outside editor changing a reference shows up in the board")
  store.flush()
}

private func checkPasteContents() {
  let finderFile = URL(fileURLWithPath: "/Users/me/Desktop/Shot 1.png")
  let png = "public.png"
  func contents(files: [URL] = [], image: Bool = false, text: String? = nil, types: [String] = []) -> PasteContents.Intent {
    PasteContents(types: types, fileURLs: files, hasImage: image, text: text).intent
  }
  expectEqual(contents(files: [finderFile], text: "Shot 1.png"), .attach(text: nil), "files copied in Finder attach, and their names are not pasted")
  expectEqual(contents(files: [finderFile], text: finderFile.path), .attach(text: nil), "a path as text is not pasted either")
  expectEqual(contents(files: [finderFile, URL(fileURLWithPath: "/tmp/b.txt")], text: "Shot 1.png\nb.txt"), .attach(text: nil), "several file names are not pasted")
  expectEqual(contents(files: [finderFile], text: "my own words"), .attach(text: "my own words"), "text that is not the file names is pasted as well")
  expectEqual(contents(files: [finderFile], text: "  \n"), .attach(text: nil), "blank text is not pasted")
  expectEqual(contents(files: [finderFile]), .attach(text: nil), "files alone attach")
  expectEqual(contents(image: true, types: [png]), .attach(text: nil), "a copied picture attaches")
  expectEqual(contents(image: true, text: "  ", types: [png]), .attach(text: nil), "a picture with blank text attaches")
  expectEqual(contents(image: true, text: "a caption", types: [png]), .paste, "a picture that comes with text pastes the text")
  expectEqual(contents(text: "just words"), .paste, "text pastes as always")
  expectEqual(contents(), .paste, "an empty clipboard pastes")
  expectEqual(contents(files: [finderFile], types: [PasteboardPolicy.concealedType]), .paste, "a concealed clipboard never becomes an attachment")
  expectEqual(contents(image: true, types: [png, PasteboardPolicy.transientType]), .paste, "a transient clipboard never becomes an attachment")
}

/// Saving an edited picture: the edit is a new file, the note's reference moves to it as one undo step, and the
/// original file is never written, moved or deleted.
@MainActor
private func checkPictureEditStore(in dir: URL) {
  expectEqual(AttachmentName.edited("Screen Shot 1.png"), "Screen-Shot-1-edited.png", "an edited picture is named after the original")
  expectEqual(AttachmentName.edited("photo.JPG"), "photo-edited.png", "and is a PNG whatever the original was")
  expectEqual(AttachmentName.edited("Shot-edited.png"), "Shot-edited.png", "an edit of an edit asks for the same name, not -edited-edited")
  expectEqual(AttachmentName.edited("Shot-edited-3.png"), "Shot-edited.png", "and so does an edit of a numbered edit")

  let shot = Attachment(name: "shot.png")!, edit = Attachment(name: "shot-edited.png")!
  expectEqual(Attachments.replacing(shot, with: edit, in: "words\n\n![](attachments/shot.png)\n[a.pdf](attachments/a.pdf)"),
    "words\n\n![](attachments/shot-edited.png)\n[a.pdf](attachments/a.pdf)", "the reference line is rewritten and the rest of the note kept")
  expectEqual(Attachments.replacing(shot, with: edit, in: "```\n![](attachments/shot.png)\n```\n![](attachments/shot.png)"),
    "```\n![](attachments/shot.png)\n```\n![](attachments/shot-edited.png)", "a reference quoted in a code fence is left alone")
  check(Attachments.replacing(shot, with: edit, in: "```\n![](attachments/shot.png)\n```") == nil, "a note that only quotes it has no reference to swap")
  check(Attachments.replacing(shot, with: edit, in: "see ![](attachments/shot.png) here") == nil, "nor does one that names it inside a sentence")

  let url = dir.appending(path: "notes.md")
  write("- [ ] other\n- [ ] a screenshot\n", to: url)
  let store = BoardStore(fileURL: url)
  let id = store.board.allNotes[1].id
  let png = Data([0x89, 0x50, 0x4E, 0x47, 9, 9, 9])
  guard let original = store.attach([.data(png, name: "Screen Shot.png")], to: id).added.first else {
    return check(false, "a screenshot attaches")
  }
  let originalFile = store.attachments.fileURL(for: original)
  let referenced = store.board.note(id)?.text
  guard let edited = try? store.attachments.add(.data(Data([0x89, 0x50, 0x4E, 0x47, 7]), name: AttachmentName.edited(original.name)))
  else { return check(false, "an edited picture is added beside the original") }
  check(store.replaceReference(original, with: edited, in: id), "the note's reference moves to the edited picture")
  expectEqual(store.board.note(id)?.text, "a screenshot\n\n![](attachments/Screen-Shot-edited.png)", "and the note now shows the edit")
  expectEqual(try? Data(contentsOf: originalFile), png, "the original file is still there with the same bytes")
  store.undo()
  expectEqual(store.board.note(id)?.text, referenced, "one undo brings back the original reference")
  check(store.attachments.exists(edited) && (try? Data(contentsOf: originalFile)) == png, "and both files stay in the folder")
  store.redo()
  store.undo()
  store.undo()
  expectEqual(store.board.note(id)?.text, "a screenshot", "and the step before it is the attach, so the swap was one step")
  store.redo()

  let before = store.board
  check(!store.replaceReference(edited, with: original, in: id), "a note that no longer references the picture gives false")
  check(!store.replaceReference(original, with: edited, in: NoteID()), "a note that is gone gives false")
  check(store.board == before, "and neither changes the board")
  store.flush()
}
