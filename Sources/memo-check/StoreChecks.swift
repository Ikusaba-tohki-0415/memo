import Foundation
import MemoCore

@MainActor
func checkStore() {
  let root = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())")
  defer { try? FileManager.default.removeItem(at: root) }
  checkWatcher(in: scratch(root, "watcher"))
  checkFirstRun(in: scratch(root, "first-run"))
  checkUnreadable(in: scratch(root, "unreadable"))
  checkUnreadableRecovers(in: scratch(root, "recovers"))
  checkUndecodable(in: scratch(root, "undecodable"))
  checkFailedSave(in: scratch(root, "failed-save"))
  checkUnsavedElsewhere(in: scratch(root, "unsaved-elsewhere"))
  checkOutsideEdits(in: scratch(root, "outside"))
  checkEditAcrossOutsideEdit(in: scratch(root, "edit"))
  checkEmptyRead(in: scratch(root, "empty"))
  checkSymlink(in: scratch(root, "symlink"))
  checkRestore(in: scratch(root, "restore"))
  checkBackup(in: scratch(root, "backup"))
  checkLock(in: scratch(root, "lock"))
  checkTyping(in: scratch(root, "typing"))
}

@MainActor
private func checkTyping(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("- [ ] a\n- [ ] b\n", to: url)
  let store = BoardStore(fileURL: url)
  let (a, b) = (store.board.allNotes[0].id, store.board.allNotes[1].id)
  let text = { (id: NoteID) in store.board.note(id)?.text }
  let start = ContinuousClock.now

  store.update { $0.add("kept") }
  for (index, typed) in (1...150).map({ "a" + String(repeating: "x", count: $0) }).enumerated() {
    store.updateText(of: a, to: typed, at: start + .milliseconds(300 * index))
  }
  store.undo()
  expectEqual(text(a), "a", "undo takes back a whole run of 150 keystrokes at once")
  store.undo()
  check(!store.board.allNotes.contains { $0.text == "kept" }, "a long typing run leaves earlier undo history in place")
  store.redo()
  store.redo()
  expectEqual(text(a), "a" + String(repeating: "x", count: 150), "redo restores the whole run")

  let later = start + .seconds(60)
  store.updateText(of: a, to: "a1", at: later)
  store.updateText(of: a, to: "a12", at: later + .milliseconds(1500))
  store.undo()
  expectEqual(text(a), "a1", "a pause of over a second starts a new undo step")

  store.updateText(of: a, to: "a1!", at: later + .seconds(3))
  store.updateText(of: b, to: "b!", at: later + .milliseconds(3200))
  store.undo()
  check(text(a) == "a1!" && text(b) == "b", "typing in another note starts a new undo step")

  store.updateText(of: a, to: "a1!?", at: later + .seconds(5))
  store.update { $0.toggleDone([b]) }
  store.updateText(of: a, to: "a1!?#", at: later + .milliseconds(5200))
  store.undo()
  expectEqual(text(a), "a1!?", "another change between keystrokes ends the run")

  store.flush()
  check(read(url)?.contains("- [ ] a1!?") == true, "typed text is saved")
}

@MainActor
private func checkWatcher(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("- [ ] one\n", to: url)
  var changes = 0
  let watcher = FileWatcher(url: url) { changes += 1 }
  try? FileManager.default.removeItem(at: url)
  check(spin { changes > 0 }, "the watcher reports a deleted notes file")
  spin(for: 0.7)
  let beforeRestore = changes
  write("- [ ] restored\n", to: url)
  check(spin { changes > beforeRestore }, "the watcher reports a notes file restored after a delete")
  write("- [ ] restored\n- [ ] edited\n", to: url)
  let beforeEdit = changes
  check(spin { changes > beforeEdit }, "the watcher keeps reporting edits to the restored file")
  withExtendedLifetime(watcher) {}
}

@MainActor
private func checkFirstRun(in dir: URL) {
  let url = dir.appending(path: "folder/notes.md")
  let store = BoardStore(fileURL: url)
  check(store.isFirstRun, "a missing notes file is a first run")
  check(read(url)?.contains("double-tap Shift") == true, "a first run writes the starter board and creates its folder")

  let existing = dir.appending(path: "existing.md")
  let text = "- plain bullet\n## Work\n- [X] shouted done\n"
  write(text, to: existing)
  let loaded = BoardStore(fileURL: existing)
  check(!loaded.isFirstRun, "an existing notes file is not a first run")
  expectEqual(read(existing), text, "loading leaves a readable notes file exactly as it was")
}

@MainActor
private func checkUnreadable(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  let original = "## Work\n- [ ] keep me\n"
  write(original, to: url)
  chmod(url.path, 0)
  let store = BoardStore(fileURL: url)
  check(!store.isFirstRun, "an unreadable notes file is not a first run")
  check(isUnreadable(store.failure), "an unreadable notes file is reported")
  store.update { $0.add("captured while unreadable") }
  store.flush()
  chmod(url.path, 0o644)
  expectEqual(read(url), original, "MEMO never writes over a notes file it cannot read")
  let unsaved = store.keptCopies.filter { $0.lastPathComponent.hasPrefix("notes.unsaved-") }
  check(
    unsaved.count == 1 && read(unsaved[0])?.contains("captured while unreadable") == true,
    "quitting while the notes file is unreadable keeps unsaved notes beside it")

  let folder = dir.appending(path: "folder.md")
  try? FileManager.default.createDirectory(at: folder.appending(path: "inside"), withIntermediateDirectories: true)
  let blocked = BoardStore(fileURL: folder)
  check(!blocked.isFirstRun && isUnreadable(blocked.failure), "a folder at the notes path is unreadable, not a first run")
  blocked.update { $0.add("captured") }
  blocked.flush()
  check(
    FileManager.default.fileExists(atPath: folder.appending(path: "inside").path),
    "a folder at the notes path is left alone")
}

@MainActor
private func checkUnreadableRecovers(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("## Work\n- [ ] keep me\n", to: url)
  chmod(url.path, 0)
  let store = BoardStore(fileURL: url)
  store.update { $0.add("captured while unreadable") }
  spin(for: 0.5)
  chmod(url.path, 0o644)
  check(spin(timeout: 5) { store.failure == nil }, "MEMO recovers once the notes file can be read again")
  let expected = "- [ ] captured while unreadable\n\n## Work\n- [ ] keep me\n"
  expectEqual(read(url), expected, "notes captured while the file was unreadable join the notes already in it")
  expectEqual(snapshot(store.board), snapshot(MarkdownFile.parse(expected)), "the panel shows both after recovery")
}

@MainActor
private func checkUndecodable(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  let bytes = Data("## Work\n- [ ] caf".utf8) + Data([0xE9]) + Data(" au lait\n".utf8)
  FileManager.default.createFile(atPath: url.path, contents: bytes)
  let store = BoardStore(fileURL: url)
  check(!store.isFirstRun && isUnreadable(store.failure), "a notes file no known encoding reads back exactly is unreadable")
  store.update { $0.add("captured meanwhile") }
  spin(for: 1.5)
  expectEqual(FileManager.default.contents(atPath: url.path), bytes, "MEMO never writes over a notes file it cannot decode")
  let copies = store.keptCopies
  check(
    copies.count == 1 && copies[0].lastPathComponent.hasPrefix("notes.unreadable-") && copies[0].pathExtension == "md",
    "the undecodable original is kept once as notes.unreadable-<time>.md, however often the sync retries")
  expectEqual(copies.first.flatMap { FileManager.default.contents(atPath: $0.path) }, bytes, "the kept original is byte for byte")
  write("## Work\n- [ ] café au lait\n", to: url)
  check(spin(timeout: 5) { store.failure == nil }, "MEMO recovers once the notes file decodes")
  expectEqual(
    read(url), "- [ ] captured meanwhile\n\n## Work\n- [ ] café au lait\n",
    "notes captured while the file could not be decoded join the fixed file")

  let text = "## 仕事\n- [x] 日本語のメモ、ｶﾀｶﾅ\n- [ ] ascii\n"
  let encodings: [(name: String, bytes: Data)] = [
    ("UTF-16 with a little-endian mark", text.data(using: .utf16LittleEndian).map { Data([0xFF, 0xFE]) + $0 }!),
    ("UTF-16 with a big-endian mark", text.data(using: .utf16BigEndian).map { Data([0xFE, 0xFF]) + $0 }!),
    ("Shift-JIS", text.data(using: .shiftJIS)!),
    ("EUC-JP", text.data(using: .japaneseEUC)!),
  ]
  for (name, original) in encodings {
    let other = dir.appending(path: "\(name).md")
    FileManager.default.createFile(atPath: other.path, contents: original)
    let converted = BoardStore(fileURL: other)
    expectEqual(snapshot(converted.board), snapshot(MarkdownFile.parse(text)), "a \(name) notes file reads without loss")
    expectEqual(read(other), text, "a \(name) notes file is rewritten as UTF-8")
    expectEqual(
      converted.keptCopies.first.flatMap { FileManager.default.contents(atPath: $0.path) }, original,
      "the \(name) original is kept")
  }
}

@MainActor
private func checkFailedSave(in dir: URL) {
  let folder = dir.appending(path: "notes")
  let url = folder.appending(path: "notes.md")
  try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  write("## Work\n- [ ] a\n", to: url)
  let store = BoardStore(fileURL: url)
  chmod(folder.path, 0o555)
  store.update { $0.add("b") }
  check(spin { isUnwritable(store.failure) }, "a failed save is reported")
  expectEqual(read(url), "## Work\n- [ ] a\n", "a failed save leaves the file as it was")
  chmod(folder.path, 0o755)
  store.flush()
  expectEqual(read(url), "## Work\n- [ ] a\n- [ ] b\n", "flush saves a change whose save failed earlier")
  check(store.failure == nil, "a successful save clears the failure")

  chmod(folder.path, 0o555)
  store.update { $0.add("c") }
  check(spin { isUnwritable(store.failure) }, "a second failed save is reported")
  chmod(folder.path, 0o755)
  check(
    spin(timeout: 4) { read(url) == "## Work\n- [ ] a\n- [ ] b\n- [ ] c\n" },
    "a failed save retries by itself once the file can be written")

  try? FileManager.default.removeItem(at: folder)
  store.update { $0.add("d") }
  store.flush()
  expectEqual(read(url), "## Work\n- [ ] a\n- [ ] b\n- [ ] c\n- [ ] d\n", "a save recreates a deleted notes folder")
}

@MainActor
private func checkUnsavedElsewhere(in dir: URL) {
  let folder = dir.appending(path: "notes")
  let fallback = dir.appending(path: "fallback")
  for path in [folder, fallback] { try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) }
  let url = folder.appending(path: "notes.md")
  write("## Work\n- [ ] a\n", to: url)
  let store = BoardStore(fileURL: url, fallbackFolders: [dir.appending(path: "missing"), fallback])
  chmod(folder.path, 0o555)
  store.update { $0.add("b") }
  store.flush()
  let kept = store.keptCopies.filter { $0.lastPathComponent.hasPrefix("notes.unsaved-") }
  check(
    kept.count == 1 && kept[0].deletingLastPathComponent().path == fallback.path
      && read(kept[0]) == "## Work\n- [ ] a\n- [ ] b\n",
    "unsaved notes the notes folder cannot take on quit go to the first fallback folder that can")
  check(isUnwritable(store.failure) && !store.lostUnsavedNotes, "notes kept elsewhere are reported as not saved but not lost")

  chmod(fallback.path, 0o555)
  store.update { $0.add("c") }
  store.flush()
  check(isUnwritable(store.failure) && store.lostUnsavedNotes, "a quit with nowhere to keep the unsaved notes reports them lost")
  chmod(folder.path, 0o755)
  chmod(fallback.path, 0o755)
  store.flush()
  check(store.failure == nil && !store.lostUnsavedNotes, "a save that goes through clears both warnings")
  expectEqual(read(url), "## Work\n- [ ] a\n- [ ] b\n- [ ] c\n", "the notes are saved once the folder can be written")
}

@MainActor
private func checkOutsideEdits(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("## Work\n- [ ] a\n", to: url)
  let store = BoardStore(fileURL: url)
  store.update { $0.add("mine") }
  write("## Work\n- [ ] a\n- [ ] theirs\n", to: url)
  spin(for: 0.6)
  let merged = "## Work\n- [ ] a\n- [ ] mine\n- [ ] theirs\n"
  expectEqual(read(url), merged, "an outside edit that lands while a save is pending is merged, not overwritten")
  expectEqual(snapshot(store.board), snapshot(MarkdownFile.parse(merged)), "the panel shows the merged notes")
  check(store.keptCopies.isEmpty, "a clean merge keeps no copy")

  let overlap = dir.appending(path: "overlap.md")
  write("## Work\n- [ ] a\n", to: overlap)
  let editing = BoardStore(fileURL: overlap)
  let id = editing.board.allNotes[0].id
  editing.update { $0.setText("a, mine", of: id) }
  let theirs = "## Work\n- [ ] a, theirs\n"
  write(theirs, to: overlap)
  spin(for: 0.6)
  expectEqual(read(overlap), "## Work\n- [ ] a, mine\n- [ ] a, theirs\n", "a note edited on both sides keeps both versions")
  let conflict = editing.keptCopies.filter { $0.lastPathComponent.hasPrefix("overlap.conflict-") }
  check(conflict.count == 1 && read(conflict[0]) == theirs, "overlapping edits also keep the outside version as it was")

  let idle = dir.appending(path: "idle.md")
  write("## Work\n- [ ] a\n", to: idle)
  let watching = BoardStore(fileURL: idle)
  let outside = "- loose bullet\n## Work\n- [X] a\n"
  write(outside, to: idle)
  check(spin { watching.board.allNotes.count == 2 }, "an outside edit reaches the panel")
  expectEqual(read(idle), outside, "an outside edit with no local changes is not rewritten")
}

@MainActor
private func checkEditAcrossOutsideEdit(in dir: URL) {
  func edit(_ before: String, note index: Int, outside: String, draft: String) -> String? {
    let url = dir.appending(path: "notes-\(UUID().uuidString).md")
    write(before, to: url)
    let store = BoardStore(fileURL: url)
    let note = store.board.allNotes[index]
    let slot = Placement.after(note.id, in: store.board.sections)
    write(outside, to: url)
    check(spin { snapshot(store.board) == snapshot(MarkdownFile.parse(outside)) }, "the outside edit reaches the panel")
    store.update { $0.saveEdit(draft, of: note.id, from: note.text, at: slot) }
    store.flush()
    return read(url)
  }

  expectEqual(
    edit("## Work\n- [ ] a\n- [ ] b\n", note: 0, outside: "## Work\n- [ ] a, theirs\n- [ ] b\n", draft: "a, mine"),
    "## Work\n- [ ] a, theirs\n- [ ] a, mine\n- [ ] b\n",
    "an edit of a note changed on disk meanwhile is kept beside the outside version")
  expectEqual(
    edit("## Work\n- [ ] a\n- [ ] b\n- [ ] c\n", note: 1, outside: "## Work\n- [ ] a\n- [ ] c\n", draft: "b, mine"),
    "## Work\n- [ ] a\n- [ ] b, mine\n- [ ] c\n",
    "an edit of a note deleted on disk meanwhile comes back where the note was")
  expectEqual(
    edit("## Work\n- [ ] a\n\n## Home\n- [ ] h\n", note: 0, outside: "## Work\n\n## Home\n- [ ] h\n", draft: "a, mine"),
    "## Work\n- [ ] a, mine\n\n## Home\n- [ ] h\n",
    "an edit of the last note in a section comes back in that section")
  expectEqual(
    edit("## Work\n- [ ] a\n- [ ] b\n", note: 0, outside: "## Work\n- [ ] a, theirs\n- [ ] b\n", draft: "a"),
    "## Work\n- [ ] a, theirs\n- [ ] b\n",
    "an edit left unchanged does not bring back a note changed on disk")
  expectEqual(
    edit("## Work\n- [ ] a\n- [ ] b\n", note: 0, outside: "## Work\n- [ ] a\n- [ ] b\n- [ ] c\n", draft: "a, mine"),
    "## Work\n- [ ] a, mine\n- [ ] b\n- [ ] c\n",
    "an edit of a note the outside edit left alone replaces it in place")
}

@MainActor
private func checkEmptyRead(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("## Work\n- [ ] a\n", to: url)
  let store = BoardStore(fileURL: url)
  store.update { $0.add("mine") }
  write("", to: url)
  spin(for: 0.25)
  write("## Work\n- [ ] a\n- [ ] theirs\n", to: url)
  let merged = "## Work\n- [ ] a\n- [ ] mine\n- [ ] theirs\n"
  check(spin { read(url) == merged }, "a file caught empty in the middle of an outside save is merged once the save lands")
  expectEqual(snapshot(store.board), snapshot(MarkdownFile.parse(merged)), "the panel keeps both the local and the outside note")

  let cleared = dir.appending(path: "cleared.md")
  write("## Work\n- [ ] a\n", to: cleared)
  let clearing = BoardStore(fileURL: cleared)
  clearing.update { $0.add("mine") }
  write("", to: cleared)
  check(spin { read(cleared) == "- [ ] mine\n" }, "a file that stays empty counts as cleared, keeping notes added since")

  let idle = dir.appending(path: "idle.md")
  write("## Work\n- [ ] a\n", to: idle)
  let watching = BoardStore(fileURL: idle)
  write("", to: idle)
  check(spin { watching.board.allNotes.isEmpty }, "a file emptied with no local changes empties the panel")
  expectEqual(read(idle), "", "an emptied file with no local changes is not rewritten")
}

@MainActor
private func checkSymlink(in dir: URL) {
  let link = dir.appending(path: "notes.md")
  let real = dir.appending(path: "real/notes.md")
  try? FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
  write("## Work\n- [ ] a\n", to: real)
  try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "real/notes.md")
  let store = BoardStore(fileURL: link)
  store.update { $0.add("b") }
  store.flush()
  expectEqual(
    try? FileManager.default.destinationOfSymbolicLink(atPath: link.path), "real/notes.md",
    "saving through a symlinked notes file keeps the link")
  expectEqual(read(real), "## Work\n- [ ] a\n- [ ] b\n", "saving through a symlink writes the linked file")
  write("## Work\n- [ ] a\n- [ ] b\n- [ ] outside\n", to: real)
  check(spin { store.board.allNotes.count == 3 }, "an edit to the linked file reaches the panel")

  let dangling = dir.appending(path: "dangling.md")
  try? FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "elsewhere/notes.md")
  let fresh = BoardStore(fileURL: dangling)
  check(fresh.isFirstRun, "a symlink to a missing file is a first run")
  check(
    (try? FileManager.default.destinationOfSymbolicLink(atPath: dangling.path)) == "elsewhere/notes.md"
      && read(dir.appending(path: "elsewhere/notes.md"))?.contains("double-tap Shift") == true,
    "a first run through a dangling symlink creates the linked file and keeps the link")
}

@MainActor
private func checkRestore(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  write("## Work\n- [ ] a\n", to: url)
  let store = BoardStore(fileURL: url)
  try? FileManager.default.removeItem(at: url)
  spin(for: 0.7)
  write("## Work\n- [ ] restored\n", to: url)
  check(spin { texts(store.board) == ["restored"] }, "a notes file restored after a delete is reloaded")
  store.update { $0.add("after restore") }
  store.flush()
  expectEqual(read(url), "## Work\n- [ ] restored\n- [ ] after restore\n", "the next save keeps the restored notes")
}

@MainActor
private func checkBackup(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  let bak = dir.appending(path: "notes.md.bak")
  write("## Work\n- [ ] a\n", to: url)
  let store = BoardStore(fileURL: url)
  check(!FileManager.default.fileExists(atPath: bak.path), "loading alone writes no backup")
  store.update { $0.add("b") }
  store.flush()
  expectEqual(read(bak), "## Work\n- [ ] a\n", "the first save of a launch backs up the version it replaces")
  store.update { $0.add("c") }
  store.flush()
  expectEqual(read(bak), "## Work\n- [ ] a\n", "later saves in the same launch keep that backup")
  let relaunched = BoardStore(fileURL: url)
  relaunched.update { $0.add("d") }
  relaunched.flush()
  expectEqual(read(bak), "## Work\n- [ ] a\n- [ ] b\n- [ ] c\n", "the next launch backs up what the last one left")

  FileManager.default.createFile(atPath: url.path, contents: Data("- [ ] caf".utf8) + Data([0xE9]))
  _ = BoardStore(fileURL: url)
  expectEqual(
    read(bak), "## Work\n- [ ] a\n- [ ] b\n- [ ] c\n",
    "a file that is not UTF-8 is kept as its own copy and never replaces the good backup")

  let fresh = dir.appending(path: "fresh.md")
  _ = BoardStore(fileURL: fresh)
  check(!FileManager.default.fileExists(atPath: fresh.path + ".bak"), "a first run has nothing to back up")
}

private func checkLock(in dir: URL) {
  let url = dir.appending(path: "notes.md")
  let link = dir.appending(path: "link.md")
  try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "notes.md")
  do {
    let first = NotesLock(notesURL: url)
    check(first != nil, "the first MEMO on a notes file takes the lock")
    withExtendedLifetime(first) {
      check(!otherProcessCanLock(url), "a second MEMO on the same notes file is turned away")
      check(!otherProcessCanLock(link), "a second MEMO reaching the same file through a symlink is turned away")
      check(otherProcessCanLock(dir.appending(path: "other.md")), "a MEMO on a different notes file still runs")
    }
  }
  check(otherProcessCanLock(url), "the lock is free once the first MEMO is gone")

  let unlockable = dir.appending(path: "fifo.md")
  mkfifo(dir.appending(path: ".fifo.md.lock").path, 0o644)
  check(otherProcessCanLock(unlockable), "a lock file that cannot be locked lets MEMO run instead of passing for a second one")
}

private func otherProcessCanLock(_ url: URL) -> Bool {
  let process = Process()
  process.executableURL = Bundle.main.executableURL
  process.arguments = ["--try-lock", url.path]
  guard (try? process.run()) != nil else { return false }
  process.waitUntilExit()
  return process.terminationStatus == 0
}

private func isUnreadable(_ failure: SyncFailure?) -> Bool {
  if case .unreadable = failure { true } else { false }
}

private func isUnwritable(_ failure: SyncFailure?) -> Bool {
  if case .unwritable = failure { true } else { false }
}

func scratch(_ root: URL, _ name: String) -> URL {
  let dir = root.appending(path: name)
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

func write(_ text: String, to url: URL) {
  FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
}

func read(_ url: URL) -> String? {
  FileManager.default.contents(atPath: url.path).flatMap { String(data: $0, encoding: .utf8) }
}

@MainActor @discardableResult
func spin(timeout: TimeInterval = 3, until done: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
  return done()
}

@MainActor
func spin(for seconds: TimeInterval) {
  spin(timeout: seconds) { false }
}
