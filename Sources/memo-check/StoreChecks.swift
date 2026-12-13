import Foundation
import MemoCore

/// What the store and the lock do is judged by the store and notes-lock oracles, which sync at a flush. These stay plain
/// examples because they claim that syncs happen by themselves: after a pause, on a watcher event, on a retry with
/// backoff, or once an empty read has waited. That timing lives in Task.sleep and the kernel's file events, which no
/// history can step through, so each waits on the real clock.
@MainActor
func checkStore() {
  let root = FileManager.default.temporaryDirectory.appending(path: "memo-check-\(getpid())")
  defer { try? FileManager.default.removeItem(at: root) }
  checkWatcher(in: scratch(root, "watcher"))
  checkStoreByItself(in: scratch(root, "by-itself"))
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

/// Every scenario starts at once and the run loop turns until all of them land, so the waits overlap.
@MainActor
private func checkStoreByItself(in dir: URL) {
  func store(_ name: String, _ text: String?, folder: Bool = false) -> (store: BoardStore, url: URL) {
    let url = folder ? scratch(dir, name).appending(path: "notes.md") : dir.appending(path: "\(name).md")
    if let text { write(text, to: url) }
    return (BoardStore(fileURL: url, fallbackFolders: [dir]), url)
  }
  let work = "## Work\n- [ ] a\n"

  let pending = store("pending", work)
  pending.store.update { $0.add("mine", to: $0.sections[1].id) }
  write("## Work\n- [ ] a\n- [ ] theirs\n", to: pending.url)

  let idle = store("idle", work)
  write("- loose bullet\n## Work\n- [X] a\n", to: idle.url)

  let failing = store("failing", work, folder: true)
  chmod(failing.url.deletingLastPathComponent().path, 0o555)
  failing.store.update { $0.add("b", to: $0.sections[1].id) }

  let unreadableURL = dir.appending(path: "unreadable.md")
  write(work, to: unreadableURL)
  chmod(unreadableURL.path, 0)
  let unreadable = (store: BoardStore(fileURL: unreadableURL, fallbackFolders: [dir]), url: unreadableURL)
  unreadable.store.update { $0.add("captured while unreadable") }

  let cafe = Data("## Work\n- [ ] caf".utf8) + Data([0xE9]) + Data(" au lait\n".utf8)
  let undecodableURL = dir.appending(path: "undecodable.md")
  FileManager.default.createFile(atPath: undecodableURL.path, contents: cafe)
  let undecodable = (store: BoardStore(fileURL: undecodableURL, fallbackFolders: [dir]), url: undecodableURL)
  undecodable.store.update { $0.add("captured meanwhile") }

  let halfway = store("halfway", work)
  halfway.store.update { $0.add("mine", to: $0.sections[1].id) }
  write("", to: halfway.url)
  let cleared = store("cleared", work)
  cleared.store.update { $0.add("mine") }
  write("", to: cleared.url)

  let restored = store("restored", work)
  try? FileManager.default.removeItem(at: restored.url)

  let real = scratch(dir, "real").appending(path: "notes.md")
  write(work, to: real)
  let link = dir.appending(path: "link.md")
  try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "real/notes.md")
  let linked = BoardStore(fileURL: link, fallbackFolders: [dir])
  write("## Work\n- [ ] a\n- [ ] outside\n", to: real)

  spin(for: 0.25)
  write("## Work\n- [ ] a\n- [ ] theirs\n", to: halfway.url)
  spin(for: 0.5)
  write("## Work\n- [ ] restored\n", to: restored.url)
  check(spin { isUnwritable(failing.store.failure) }, "a failed save is reported by itself")
  chmod(failing.url.deletingLastPathComponent().path, 0o755)
  chmod(unreadableURL.path, 0o644)
  write("## Work\n- [ ] café au lait\n", to: undecodableURL)

  let merged = "## Work\n- [ ] a\n- [ ] mine\n- [ ] theirs\n"
  spin(timeout: 5) {
    read(pending.url) == merged && idle.store.board.allNotes.count == 2 && read(failing.url) == "## Work\n- [ ] a\n- [ ] b\n"
      && unreadable.store.failure == nil && undecodable.store.failure == nil && read(halfway.url) == merged
      && read(cleared.url) == "- [ ] mine\n" && texts(restored.store.board) == ["restored"] && linked.board.allNotes.count == 2
  }
  expectEqual(read(pending.url), merged, "an outside edit that lands while a save is pending is merged by itself")
  check(idle.store.board.allNotes.count == 2, "an outside edit reaches the panel by itself")
  expectEqual(read(failing.url), "## Work\n- [ ] a\n- [ ] b\n", "a failed save retries by itself once the file can be written")
  check(unreadable.store.failure == nil && read(unreadableURL)?.contains("captured while unreadable") == true, "MEMO recovers by itself once the notes file can be read again")
  check(undecodable.store.failure == nil && read(undecodableURL)?.contains("captured meanwhile") == true, "MEMO recovers by itself once the notes file decodes")
  check(undecodable.store.keptCopies.count { $0.lastPathComponent.hasPrefix("undecodable.unreadable-") } == 1, "the undecodable original is kept once, however often the sync retries")
  expectEqual(read(halfway.url), merged, "a file caught empty in the middle of an outside save is merged once the save lands")
  expectEqual(read(cleared.url), "- [ ] mine\n", "a file that stays empty counts as cleared by itself")
  expectEqual(texts(restored.store.board), ["restored"], "a notes file restored after a delete is reloaded by itself")
  check(linked.board.allNotes.count == 2, "an edit to the linked file reaches the panel by itself")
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
