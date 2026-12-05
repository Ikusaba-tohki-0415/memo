import Foundation
import MemoCore

private func utf8(_ text: String) -> Data { Data(text.utf8) }

private struct FakePasteboard {
  var items: [[(type: String, data: Data?)]]
  private(set) var reads: [String] = []

  init(_ items: [[(type: String, data: Data?)]]) { self.items = items }

  mutating func snapshot() -> PasteboardSnapshot {
    var reads: [String] = []
    let snapshot = PasteboardSnapshot(itemTypes: items.map { $0.map(\.type) }) { item, type in
      reads.append(type)
      return items[item].first { $0.type == type }?.data
    }
    self.reads = reads
    return snapshot
  }
}

private func entries(_ snapshot: PasteboardSnapshot) -> [[String]] {
  snapshot.items.map { $0.map { "\($0.type)=\(String(decoding: $0.data, as: UTF8.self))" } }
}

private func fingerprint(_ count: Int, _ items: [[(type: String, data: Data?)]]) -> PasteboardFingerprint {
  var board = FakePasteboard(items)
  return PasteboardFingerprint(changeCount: count, snapshot: board.snapshot())
}

func checkPasteboard() {
  var plain = FakePasteboard([[("public.html", utf8("<b>x</b>")), ("public.utf8-plain-text", utf8("x"))]])
  expectEqual(
    entries(plain.snapshot()), [["public.html=<b>x</b>", "public.utf8-plain-text=x"]],
    "snapshot keeps ordinary types and their order")

  var concealed = FakePasteboard([[
    ("public.utf8-plain-text", utf8("hunter2")), (PasteboardPolicy.concealedType, Data()),
  ]])
  let concealedSnapshot = concealed.snapshot()
  expectEqual(entries(concealedSnapshot), [], "a concealed item is never snapshotted")
  check(concealedSnapshot.hadItems, "a snapshot that left everything out still knows the clipboard was not empty")
  check(!concealed.reads.contains("public.utf8-plain-text"), "a concealed item's data is never read")

  var markerWithoutData = FakePasteboard([[("public.utf8-plain-text", utf8("hunter2")), (PasteboardPolicy.concealedType, nil)]])
  expectEqual(entries(markerWithoutData.snapshot()), [], "a concealed marker is honored even when its data reads as nil")

  var transient = FakePasteboard([[("public.utf8-plain-text", utf8("123456")), (PasteboardPolicy.transientType, Data())]])
  expectEqual(entries(transient.snapshot()), [], "a transient item is never snapshotted")

  var mixed = FakePasteboard([
    [("public.utf8-plain-text", utf8("secret")), (PasteboardPolicy.concealedType, Data())],
    [("public.file-url", utf8("file:///a"))],
  ])
  expectEqual(entries(mixed.snapshot()), [["public.file-url=file:///a"]], "only the secret item is dropped from a multi-item clipboard")

  var lazy = FakePasteboard([[
    ("public.utf8-plain-text", utf8("x")),
    ("dyn.ah62d4rv4gu8yc6durvwwaznwmuuha2pxsvw0e55bsmwca7d3sbwu", utf8("legacy")),
    ("com.apple.pasteboard.promised-file-url", utf8("promised")),
    ("com.apple.NSFilePromiseItemMetaData", utf8("meta")),
    ("Apple files promise pasteboard type", utf8("files")),
  ]])
  expectEqual(entries(lazy.snapshot()), [["public.utf8-plain-text=x"]], "dynamic and promised types are skipped")
  expectEqual(lazy.reads, ["public.utf8-plain-text"], "promised and dynamic data is never materialized")

  let atCap = Data(count: PasteboardPolicy.maxEntryBytes)
  let overCap = Data(count: PasteboardPolicy.maxEntryBytes + 1)
  var sizes = FakePasteboard([[("public.tiff", overCap), ("public.png", atCap), ("public.utf8-plain-text", utf8("x"))]])
  expectEqual(
    sizes.snapshot().items.map { $0.map(\.type) }, [["public.png", "public.utf8-plain-text"]],
    "a type over the size cap is dropped and one at the cap is kept")

  var unreadable = FakePasteboard([[("public.png", nil)], [("public.utf8-plain-text", utf8("y"))]])
  let unreadableSnapshot = unreadable.snapshot()
  expectEqual(entries(unreadableSnapshot), [["public.utf8-plain-text=y"]], "an item whose data cannot be read is dropped")

  var onlyUnreadable = FakePasteboard([[("public.png", nil)]])
  let onlyUnreadableSnapshot = onlyUnreadable.snapshot()
  check(onlyUnreadableSnapshot.items.isEmpty && onlyUnreadableSnapshot.hadItems, "an all-unreadable clipboard is empty but not marked as empty")

  var empty = FakePasteboard([])
  let emptySnapshot = empty.snapshot()
  check(emptySnapshot.items.isEmpty && !emptySnapshot.hadItems, "an empty clipboard snapshots as truly empty")

  var restored = FakePasteboard([[("public.utf8-plain-text", utf8("x")), (PasteboardPolicy.restoredType, Data())]])
  expectEqual(entries(restored.snapshot()), [["public.utf8-plain-text=x"]], "our own restore marker is not carried into the next snapshot")

  check(PasteboardPolicy.holdsSecret(["public.utf8-plain-text", PasteboardPolicy.concealedType]), "concealed type counts as secret")
  check(PasteboardPolicy.holdsSecret([PasteboardPolicy.transientType]), "transient type counts as secret")
  check(!PasteboardPolicy.holdsSecret(["public.utf8-plain-text", "public.html", PasteboardPolicy.restoredType]), "ordinary and restored types are not secret")
  check(!PasteboardPolicy.holdsSecret([String]()), "no types is not secret")

  let copied: [[(type: String, data: Data?)]] = [[("public.utf8-plain-text", utf8("late copy")), ("public.html", utf8("<p>late copy</p>"))]]
  let arrived = fingerprint(7, copied)
  expectEqual(fingerprint(7, copied), arrived, "the same content at the same change count has the same fingerprint")
  check(fingerprint(8, copied) != arrived, "a pasteboard written again with identical content has a new fingerprint")
  check(fingerprint(7, [[("public.utf8-plain-text", utf8("my own copy"))]]) != arrived, "different content has a different fingerprint")
  check(
    fingerprint(7, [[("public.utf8-plain-text", utf8("late copy"))]]) != arrived,
    "a missing type has a different fingerprint")
  check(
    fingerprint(7, [[("public.html", utf8("<p>late copy</p>")), ("public.utf8-plain-text", utf8("late copy"))]]) != arrived,
    "reordered types have a different fingerprint")
  check(fingerprint(7, []) != arrived, "an empty clipboard has a different fingerprint")

  let big = Data(repeating: 1, count: 200_000)
  var longer = big
  longer.append(1)
  check(
    fingerprint(1, [[("public.tiff", big)]]) != fingerprint(1, [[("public.tiff", longer)]]),
    "large data of a different length has a different fingerprint")

  var waiting = PasteboardChanges(changeCount: 7)
  check(!waiting.sawCopy(changeCount: 7, types: ["public.utf8-plain-text"]), "an unchanged clipboard is not a copy")
  check(
    !waiting.sawCopy(changeCount: 8, types: ["public.utf8-plain-text", PasteboardPolicy.restoredType]),
    "a write marked as a restore is not the copy we wait for")
  check(!waiting.sawCopy(changeCount: 8, types: ["public.utf8-plain-text"]), "a restore is seen once and then the clipboard is unchanged again")
  check(waiting.sawCopy(changeCount: 9, types: ["public.html", "public.utf8-plain-text"]), "a write after a restore is the copy")
  var lateRead = 0
  var idle = PasteboardChanges(changeCount: 3)
  _ = idle.sawCopy(changeCount: 3, types: { lateRead += 1; return [] }())
  expectEqual(lateRead, 0, "the types are not read while the clipboard has not changed")
  expectEqual(waiting.seen, 9, "the detector remembers the latest change count it saw")

  let someItem = [[("public.utf8-plain-text", utf8("mine"))]]
  let secretTypes = ["public.utf8-plain-text", PasteboardPolicy.concealedType]
  var restorable = FakePasteboard(someItem)
  expectEqual(restorable.snapshot().restoreAction(currentTypes: ["public.utf8-plain-text"]), .write, "a clipboard with content is written back")
  expectEqual(restorable.snapshot().restoreAction(currentTypes: secretTypes), .write, "a concealed copy is replaced by the saved clipboard")
  var cleared = FakePasteboard([])
  expectEqual(cleared.snapshot().restoreAction(currentTypes: ["public.utf8-plain-text"]), .clear, "a clipboard that was empty is emptied again")
  var unrestorable = FakePasteboard([[("dyn.ah62d4rv4gu8y", utf8("x"))]])
  expectEqual(
    unrestorable.snapshot().restoreAction(currentTypes: ["public.utf8-plain-text"]), .leave,
    "a plain copy stays when the saved clipboard had nothing restorable")
  expectEqual(
    unrestorable.snapshot().restoreAction(currentTypes: secretTypes), .clear,
    "a concealed copy is cleared when the saved clipboard had nothing restorable")
  var onlySecret = FakePasteboard([[("public.utf8-plain-text", utf8("old")), (PasteboardPolicy.concealedType, Data())]])
  expectEqual(
    onlySecret.snapshot().restoreAction(currentTypes: [PasteboardPolicy.transientType]), .clear,
    "a transient copy is cleared when the saved clipboard was itself concealed")
}
