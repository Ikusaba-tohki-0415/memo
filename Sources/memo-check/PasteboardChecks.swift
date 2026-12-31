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

  // The bytes VS Code's editor put on the clipboard in Chrome on 2026-12-27, for its caret's line and for whole lines selected.
  let fixtures = repoRoot.appending(path: "tests/fixtures")
  let lineMark = try? Data(contentsOf: fixtures.appending(path: "vscode-copied-line.bin"))
  let selectionMark = try? Data(contentsOf: fixtures.appending(path: "vscode-copied-selection.bin"))
  check(lineMark != nil && selectionMark != nil, "VS Code's clipboard fixtures are readable")
  for standIn in [true, false] {
    check(CopiedSelection.isCaretLine(plain: "a line\n", webData: lineMark, fromStandIn: standIn), "VS Code's copy of the caret's line is not a selection (stand-in \(standIn))")
    check(!CopiedSelection.isCaretLine(plain: "a line\n", webData: selectionMark, fromStandIn: standIn), "one whole line selected in VS Code is a selection (stand-in \(standIn))")
  }
  check(CopiedSelection.isCaretLine(plain: "a line\n", webData: nil, fromStandIn: true), "an unmarked line from an empty input is the caret's line")
  check(CopiedSelection.isCaretLine(plain: "a line\r\n", webData: nil, fromStandIn: true), "and so is one with a Windows line break")
  check(!CopiedSelection.isCaretLine(plain: "a line\n", webData: nil, fromStandIn: false), "an unmarked line from an app that reports its selection stays a selection")
  check(!CopiedSelection.isCaretLine(plain: "two\nlines\n", webData: nil, fromStandIn: true), "two unmarked lines are a selection")
  check(!CopiedSelection.isCaretLine(plain: "part of a line", webData: Data("other data".utf8), fromStandIn: true), "text without a line break is a selection")
  check(!CopiedSelection.isCaretLine(plain: nil, webData: nil, fromStandIn: true), "a copy with no text is not a line")

  func answers(_ plain: String?, _ reported: String?, marked: Bool = false, late: Bool = false) -> Bool {
    CopiedSelection.isAnswer(plain: plain, webData: marked ? selectionMark : nil, reported: reported, isLate: late)
  }
  for late in [false, true] {
    for (copy, reported) in [
      ("one\n\ntwo", "one two"), ("Fourteen chars", "Fourteen chars"), ("選択した文章です", "選択した文章です"), ("→ ✓", "→ ✓"),
      ("1. Open the lid\n2. Press the switch", "Open the lid\u{FFFC}Press the switch"), ("OPEN THE LID", "Open the lid"),
    ] { check(answers(copy, reported, late: late), "\(reported.debugDescription) copied as \(copy.debugDescription) is the answer (late \(late))") }
    for (copy, reported) in [
      ("手動コピー（テスト専用）", "選択中の十四文字のテスト文"), ("手動コピー（テスト専用）", "fourteen chars"), ("nowhere", "now here"), ("chars", "fourteen chars"),
      ("ab", "abcdefgh"), ("", "fourteen chars"), ("Order 5678 shipped Monday", "Order 1234 shipped Monday"),
      ("ふたを開けて、電源を入れます。\n\n出典 https://example.com", "ふたを開けて、電源を入れます。"), (nil, "fourteen chars"),
    ] as [(String?, String)] { check(!answers(copy, reported, late: late), "\(reported.debugDescription) is not answered by \(copy.debugDescription) (late \(late))") }
    check(!answers("other text here", "fourteen chars", marked: true, late: late), "nor by VS Code's copy of another text (late \(late))")
  }
  check(answers("anything", nil), "a copy in time counts for an app that reported no text")
  check(!answers("anything", nil, late: true), "a late one does not")
  check(!answers("anything", " ", late: true), "nor when the reported text is blank")
  check(answers("anything", nil, marked: true, late: true), "a late copy marked by VS Code's editor does")

  checkSameSelection()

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

/// The same selection reported and copied, and long texts that differ in one place.
private func checkSameSelection() {
  func same(_ copy: String, _ reported: String) -> Bool {
    CopiedSelection.isAnswer(plain: copy, webData: nil, reported: reported, isLate: false)
  }

  // What Chrome 151 on Linux held in its accessibility tree and copied for one selection of each kind, on 2026-12-27.
  let pages = [
    ("paragraphs", "First paragraph here.Second bold and a link.", "First paragraph here.\n\nSecond bold and a link."),
    ("a numbered list", "Steps:1. Open the lid2. Press the switch", "Steps:\n\nOpen the lid\nPress the switch"),
    ("bullets", "• Apples• Pears", "Apples\nPears"), ("a table", "NamePriceLamp1,200", "Name\tPrice\nLamp\t1,200"),
    ("capitals by style", "OPEN THE LID", "Open the lid"), ("line breaks", "line one\nline two", "line one\nline two"),
    ("a picture", "Before the pictureA lampAfter the picture", "Before the picture\n\nA lamp\nAfter the picture"),
    ("code", "if (a) {\n\treturn 15;\n}", "if (a) {\n\treturn 15;\n}"),
    ("Japanese paragraphs", "次の会議は木曜の15時です。場所は本社です。", "次の会議は木曜の15時です。\n\n場所は本社です。"),
  ]
  for (label, reported, copy) in pages { check(same(copy, reported), "a selection of \(label) in Chrome matches its copy") }
  check(same("- Open the lid\n- Press it", "Open the lid\nPress it"), "a copy that adds list dashes matches")
  check(same("1. One\n1. In\n2. Side\n2. Two", "One\nIn\nSide\nTwo"), "a copy that adds the numbers of a list in a list matches")
  // The page's own text differs from its copy here, so nothing tells the copy from another text.
  for (label, reported, copy) in [
    ("hidden from accessibility", "Shown  text", "Shown decor text"), ("that cannot be selected", "Kept not copied text", "Kept  text"), ("in ruby", "漢字を読む", "漢字かんじを読む"),
  ] { check(!same(copy, reported), "a selection with text \(label) does not match") }

  let before = "平素より大変お世話になっております。下記の内容をご確認のうえ、変更がある場合は前日までにご連絡ください。"
  let after = "当日は受付で氏名をお伝えいただき、案内があるまでロビーでお待ちください。資料は会場で配布いたします。"
  let letter = "\(before)\n次の会議は木曜の15時です。参加費は12,500円、担当は佐藤 花子です。日付は2026/12/28です。\n\(after)"
  let notice = """
    Thank you for your order. Please read the details below and tell us about any change by the day before.
    The delivery is on Thursday, 28 December at 15:00. The total is $1,250.00 and the driver is Hanako Sato.
    Keep this notice until the parcel has arrived. Our desk is open on weekdays from nine to five.
    """
  for (text, old, new) in [
    (letter, "15時", "16時"), (letter, "木曜", "金曜"), (letter, "12,500円", "12,600円"), (letter, "12,500円", "1,2500円"), (letter, "佐藤", "佐野"),
    (letter, "12/28", "12/29"), (letter, "です。参加費", "でした。参加費"), (notice, "15:00", "16:00"), (notice, "28 December", "29 December"),
    (notice, "$1,250.00", "$1,250.90"), (notice, "$1,250.00", "€1,250.00"), (notice, "$1,250.00", "$125,000"), (notice, "$1,250.00", "-$1,250.00"), (notice, "Hanako Sato", "Hanako Saito"),
    (notice, "is on Thursday", "is not on Thursday"), (notice, "nine to five", "five to nine"), (notice, "any change", "anychange"),
  ] {
    let other = text.replacingOccurrences(of: old, with: new)
    check(other != text && !same(other, text) && !same(text, other), "a long text with \(new) for \(old) is another text")
  }
  for text in [letter, notice] {
    let lines = text.components(separatedBy: "\n")
    for tail in ["https://example.com/reset?token=abc123", "password: hunter2", "以上"] {
      check(!same("\(text)\n\(tail)", text) && !same("\(text) \(tail)", text) && !same("\(tail)\n\(text)", text), "a long text with \(tail) added is another text")
    }
    check(!same([lines[1], lines[0], lines[2]].joined(separator: "\n"), text), "a long text with its first two paragraphs swapped is another text")
    check(!same([lines[2], lines[1], lines[0]].joined(separator: "\n"), text), "a long text with its paragraphs in reverse is another text")
    check(!same([lines[0], lines[2]].joined(separator: "\n"), text), "a long text without a paragraph is another text")
    check(!same("1. \(lines[0])\n2. \(lines[1])", "1. \(lines[0])\n3. \(lines[1])"), "two lists that number an item differently are not the same")
    check(!same("- 500円\n\(text)", "500円\n\(text)"), "a dash before an amount is a sign, not a list marker")
    check(same(lines.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n"), text), "a long text copied as a numbered list is the same text")
    check(same(text.uppercased().replacingOccurrences(of: "\n", with: "\r\n\r\n"), text), "a long text in capitals with other line breaks is the same text")

    // Every place where one character can be changed, dropped or added, but for line breaks, which may differ.
    var (tried, taken) = (0, 0)
    for index in text.indices where text[index] != "\n" {
      let rest = text.index(after: index)
      for middle in ["", "7", "犬", "\(text[index])\(text[index])", "\(text[index])x"] where middle != String(text[index]) {
        let other = text[..<index] + middle + text[rest...]
        guard !(text[index] == " " && middle == "  ") else { continue }
        tried += 1
        if same(String(other), text) { taken += 1 }
      }
    }
    check(tried > 500 && taken == 0, "one changed character anywhere in a long text makes it another text (\(taken) of \(tried) taken for it)")
    print("one-character changes: \(taken) of \(tried) taken for the same selection")
  }
}
