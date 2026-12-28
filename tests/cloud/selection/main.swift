// What the web editors report and copy was measured on 2026-12-27 in Chrome on Linux.
import AppKit
import MemoCore
import MemoEvents

let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
let part = CommandLine.arguments[2]
let flow = AskFlow()
let tap = KeyTap()
tap.onCommandDoubleTap = { flow.askAboutSelection() }
check(tap.start(), "the key tap starts")

var clock = 100.0
let command: UInt64 = 0x10_0008, shift: UInt64 = 0x2_0002, leftArrow: UInt64 = 0xA0_0000

@MainActor func key(_ type: CGEventType, _ code: Int64, _ flags: UInt64) {
  clock += 0.05
  Mac.key(type, code: code, flags: flags, at: clock)
}

@MainActor func tapCommandTwice() {
  clock += 1
  for _ in 0..<2 {
    key(.flagsChanged, 55, command)
    key(.flagsChanged, 55, 0)
  }
}

@MainActor func wait(_ seconds: Double = 2.6, until done: () -> Bool) async {
  let deadline = Date().addingTimeInterval(seconds)
  while !done(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
}

func plain(_ text: String, vscode mark: String? = nil) -> [String: Data] {
  var copied = ["public.utf8-plain-text": Data(text.utf8)]
  if let mark { copied["org.chromium.web-custom-data"] = try! Data(contentsOf: fixtures.appending(path: "vscode-copied-\(mark).bin")) }
  return copied
}

let clipboard = ["public.utf8-plain-text": Data("the user's clipboard".utf8), "public.png": Data([1, 2, 3])]
@MainActor func clipboardNow() -> [String: Data] {
  let items = NSPasteboard.general.pasteboardItems ?? []
  return Dictionary(items.flatMap { item in item.types.map { ($0.rawValue, item.data(forType: $0)!) } }) { first, _ in first }
    .filter { $0.key != "org.nspasteboard.RestoredType" }
}

@MainActor func start(_ app: FakeApp) {
  Mac.app = app
  Mac.commandCs = 0
  HUD.shown = []
  flow.ask.shown = 0
  flow.ask.model.startOver(quote: Quote(text: "an earlier quote"))
  NSPasteboard.general.put(clipboard)
  tapCommandTwice()
}

@MainActor func expectQuote(_ expected: String?, over app: FakeApp, commandCs: Int = 1, _ label: String) async {
  start(app)
  await wait { flow.ask.shown == 1 }
  if expected != nil { await wait { flow.ask.model.conversation.quote != nil } }
  if app.copyDelay > 1 || (expected == nil && commandCs > 0) { await wait(1.8) { !SelectionClipboard.isWatchingForLateCopy } }
  expectEqual(flow.ask.shown, 1, "\(label): the Ask panel shows once")
  expectEqual(flow.ask.model.conversation.quote?.text, expected, "\(label): the quote")
  if expected != nil { expectEqual(flow.ask.model.conversation.quote?.app, app.name, "\(label): the quote names the app") }
  expectEqual(Mac.commandCs, commandCs, "\(label): Command-C presses")
  expectEqual(clipboardNow(), clipboard, "\(label): the clipboard is as it was")
  expectEqual(HUD.shown, [], "\(label): no notice")
}

let slow = FakeApp { ($0.selected, $0.selectedText, $0.copyDelay, $0.copies) = (11, "a slow copy", 1.3, plain("a slow copy")) }

switch part {
case "selected":
  await expectQuote("native text", over: FakeApp { $0.name = "TextEdit"; $0.selected = 11; $0.characters = 90; $0.copies = plain("native text") }, "a native field with a selection")
  await expectQuote("silent app", over: FakeApp { $0.name = "Slack"; $0.hasFocus = false; $0.copies = plain("silent app") }, "an app that reports nothing")
  await expectQuote("in vscode", over: FakeApp { $0.name = "Code"; $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("in vscode", vscode: "selection") }, "a VS Code selection behind its empty input")
  await expectQuote("line one\nline two", over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("line one\nline two\n", vscode: "selection") }, "whole lines selected in VS Code")
  await expectQuote("one whole line", over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("one whole line\n", vscode: "selection") }, "one whole line selected in VS Code")
  await expectQuote("in a terminal", over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("in a terminal") }, "an xterm.js selection behind its empty input")
  await expectQuote("after a restore", over: FakeApp { $0.hasFocus = false; $0.copyDelay = 0.2; $0.restoreDelay = 0.05; $0.copies = plain("after a restore") }, "a clipboard tool's restore just before the copy")
  await expectQuote("a slow copy", over: slow, "a copy that takes 1.3 s, of the text the app reported")
  await expectQuote("slow in vscode", over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copyDelay = 1.3; $0.copies = plain("slow in vscode", vscode: "selection") }, "a copy that takes 1.3 s, marked by VS Code")

  for (label, held) in [("Shift-Left", shift), ("Command-Shift-Left", shift | command)] {
    let app = FakeApp { $0.selected = 4; $0.characters = 9; $0.copies = plain("text") }
    if held & command != 0 { key(.flagsChanged, 55, command) }
    key(.flagsChanged, 56, held)
    for _ in 0..<4 { key(.keyDown, 123, held | leftArrow) }
    key(.flagsChanged, 56, held & command)
    if held & command != 0 { key(.flagsChanged, 55, 0) }
    (flow.ask.shown, Mac.commandCs) = (0, 0)
    await wait(0.1) { false }
    expectEqual([flow.ask.shown, Mac.commandCs], [0, 0], "\(label) by itself neither asks nor copies")
    await expectQuote("text", over: app, "text selected with \(label)")
  }

case "empty":
  await expectQuote(nil, over: FakeApp { $0.selected = 0; $0.characters = 90; $0.copies = plain("the line\n") }, commandCs: 0, "a native field with only a caret")
  await expectQuote(nil, over: FakeApp { $0.selected = 0; $0.characters = 0; $0.copies = plain("beep") }, commandCs: 0, "an empty native field")
  await expectQuote(nil, over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 36; $0.copies = plain("the line") }, commandCs: 0, "CodeMirror 6 with only a caret")
  await expectQuote(nil, over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.copies = plain("the line") }, commandCs: 0, "a web page with only a caret")
  await expectQuote(nil, over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("the line\n", vscode: "line") }, "VS Code copying the line it is on")
  await expectQuote(nil, over: FakeApp { $0.hasFocus = false; $0.copies = plain("the line\n", vscode: "line") }, "VS Code copying the line it is on, reporting nothing")
  await expectQuote(nil, over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("the line\n") }, "CodeMirror 5 copying the line it is on")
  await expectQuote(nil, over: FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0 }, "an empty web field")

case "late":
  start(slow)
  await wait { flow.ask.shown == 1 }
  flow.ask.model.draft = "typed meanwhile"
  await wait { flow.ask.model.conversation.quote != nil }
  expectEqual(flow.ask.model.conversation.quote?.text, "a slow copy", "a late quote arrives while the user types")
  expectEqual(flow.ask.model.draft, "typed meanwhile", "a late quote keeps what the user typed")
  await wait { !SelectionClipboard.isWatchingForLateCopy }

  start(slow)
  await wait { flow.ask.shown == 1 }
  flow.ask.model.startOver(quote: nil)
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  await wait(0.1) { false }
  expectEqual(flow.ask.model.conversation.quote, nil, "a late quote stays out of a conversation the user started since")
  expectEqual(clipboardNow(), clipboard, "and the clipboard is still put back")

  start(slow)
  await wait { flow.ask.shown == 1 }
  expectEqual(flow.ask.asked, 0, "no double tap has asked Gemini anything by itself")
  flow.ask.model.send("a question")
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  await wait(0.1) { false }
  expectEqual(flow.ask.model.conversation.quote, nil, "a late quote stays out of a conversation that has been asked")
  expectEqual(flow.ask.model.conversation.messages.map(\.text), ["a question"], "and the question stays")
  expectEqual(flow.ask.asked, 1, "and nothing more is asked")

case "rewritten":
  // T3 Code 0.1.18 on a Mac on 2026-12-28: it copies a message as its Markdown source beside its HTML, and reports the
  // text on screen without the breaks between blocks. The texts are made up. Only what is on screen may be quoted.
  let messages: [(label: String, reported: String, plain: String, html: String, quote: String)] = [
    ("bold", "東京の天気を教えてください。", "東京の**天気**を教えてください。", "<p>東京の<strong>天気</strong>を教えてください。</p>", "東京の天気を教えてください。"),
    ("code", "Run swift build first.", "Run `swift build` first.", "<p>Run <code>swift build</code> first.</p>", "Run swift build first."),
    ("a link", "See the page for more.", "See [the page](https://example.com/a) for more.", "<p>See <a href=\"https://example.com/a\">the page</a> for more.</p>", "See the page for more."),
    ("a heading and a list", "原因原文を書きます。• 一つ目• 二つ目", "## 原因\n\n**原文**を書きます。\n\n- 一つ目\n- 二つ目", "<h2>原因</h2>\n<p><strong>原文</strong>を書きます。</p>\n<ul>\n<li>一つ目</li>\n<li>二つ目</li>\n</ul>", "原因\n原文を書きます。\n一つ目\n二つ目"),
    ("a table", "NamePriceLamp1,200", "| Name | Price |\n| --- | --- |\n| Lamp | 1,200 |", "<table><thead><tr><th>Name</th><th>Price</th></tr></thead><tbody><tr><td>Lamp</td><td>1,200</td></tr></tbody></table>", "Name\tPrice\nLamp\t1,200"),
  ]
  func copied(_ text: String, _ html: String) -> [String: Data] {
    plain(text).merging(["public.html": Data("<meta charset=\"utf-8\">\(html)".utf8)]) { first, _ in first }
  }
  for (label, reported, text, html, quote) in messages {
    let app = FakeApp { ($0.name, $0.isWeb, $0.selectedText, $0.copies) = ("T3 Code", true, reported, copied(text, html)) }
    let began = Date()
    await expectQuote(MarkdownEscape.lines(quote), over: app, "a message with \(label), copied as its Markdown source")
    check(Date().timeIntervalSince(began) < 0.5, "a message with \(label): Ask does not wait for another copy")
  }

  let (_, reported, text, html, quote) = messages[0]
  await expectQuote(quote, over: FakeApp { ($0.name, $0.selectedText, $0.copyDelay, $0.copies) = ("T3 Code", reported, 1.3, copied(text, html)) }, "a rewritten copy that takes 1.3 s")

  let caret = plain("**東京**\n", vscode: "line").merging(["public.html": Data("<b>東京</b>".utf8)]) { first, _ in first }
  for delay in [0.03, 1.3] {
    start(FakeApp { ($0.selectedText, $0.copyDelay, $0.copies) = ("東京", delay, caret) })
    await wait { flow.ask.shown == 1 }
    await wait { !SelectionClipboard.isWatchingForLateCopy }
    expectEqual(flow.ask.model.conversation.quote, nil, "an explicit empty-selection mark wins over HTML after \(delay) s")
  }

  start(FakeApp { ($0.selectedText, $0.copies) = (reported, plain(text)) })
  await wait { clipboardNow() == plain(text) }
  try? await Task.sleep(for: .milliseconds(22))
  NSPasteboard.general.pasteboardItems?.first?.setData(Data(html.utf8), forType: .html)
  await wait { flow.ask.shown == 1 }
  expectEqual(flow.ask.model.conversation.quote?.text, quote, "HTML added to the same item identifies the copy")
  expectEqual(clipboardNow(), clipboard, "put back the original clipboard, not the unfinished plain text")

  let marked = copied(text, html).merging([PasteboardPolicy.concealedType: Data()]) { first, _ in first }
  start(FakeApp { ($0.selectedText, $0.copies) = (reported, marked) })
  await wait { flow.ask.shown == 1 }
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  expectEqual(flow.ask.model.conversation.quote, nil, "a rewritten copy marked secret is not quoted")

  let crossed = copied("another clipboard writer", html)
  start(FakeApp { ($0.selectedText, $0.copies) = (reported, crossed) })
  await wait { flow.ask.shown == 1 }
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  expectEqual(flow.ask.model.conversation.quote, nil, "unrelated text sharing the right HTML is never quoted")
  expectEqual(clipboardNow(), crossed, "a different writer keeps the clipboard")

  // Another process's page that differs from the selection in one place is still not the selection.
  let rival = copied("Open the **lip** now.", "<p>Open the <strong>lip</strong> now.</p>")
  start(FakeApp { $0.selectedText = "Open the lid now." })
  await wait(0.3) { false }
  NSPasteboard.general.put(rival)
  await wait { flow.ask.shown == 1 }
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  check(flow.ask.model.conversation.quote?.text.contains("lip") != true, "another process's page with one letter changed is not quoted")
  expectEqual(clipboardNow(), rival, "and it is left on the clipboard")

case "parsing":
  let board = NSPasteboard.general
  let before = plain(String(repeating: "x", count: 41_000)).merging(
    ["public.html": Data(String(repeating: "<span class='x'>x</span>", count: 41_000).utf8)]
  ) { first, _ in first }
  @MainActor func begin() async {
    start(FakeApp { $0.selectedText = "東京" })
    await wait { Mac.commandCs == 1 }
  }
  @MainActor func read() async {
    NSPasteboard.duringRead = {}
    await wait { NSPasteboard.duringRead == nil }
    check(NSPasteboard.duringRead == nil, "the consumer read this copy")
  }
  @MainActor func finish() async {
    await wait { flow.ask.shown == 1 }
    await wait { !SelectionClipboard.isWatchingForLateCopy }
  }
  await begin()
  board.put(before)
  await read()
  board.put(plain("東京"))
  await finish()
  expectEqual(flow.ask.model.conversation.quote?.text, "東京", "the selected text arrived during the comparison")
  check(clipboardNow() == clipboard, "a single look at another write cannot establish that it is safe to restore")

  for late in [false, true] {
    for (mark, afterRecheck) in [(PasteboardPolicy.concealedType, false), (PasteboardPolicy.transientType, false),
                                 (PasteboardPolicy.concealedType, true), (PasteboardPolicy.transientType, true)] {
      await begin()
      if late { await wait { SelectionClipboard.isWatchingForLateCopy } }
      board.put(plain("still being written"))
      await read()
      if afterRecheck { await read() }
      // Even after a full second look, the mark can still arrive just as the selection replaces it.
      board.pasteboardItems?.first?.setData(Data(), forType: .init(mark))
      board.put(plain("東京"))
      await finish()
      await wait { flow.ask.model.conversation.quote != nil }
      expectEqual(flow.ask.model.conversation.quote?.text, "東京", "quote the selection after a brief unrelated write")
      expectEqual(clipboardNow(), clipboard, "do not republish the intermediate value without its mark")
    }

    await begin()
    if late { await wait { SelectionClipboard.isWatchingForLateCopy } }
    board.put(before)
    await read()
    await read()
    board.put(plain("東京"))
    await finish()
    await wait { flow.ask.model.conversation.quote != nil }
    expectEqual(flow.ask.model.conversation.quote?.text, "東京", "the selection arrived after a stable copy")
    expectEqual(clipboardNow(), clipboard, "even a stable competing write is not the clipboard saved before Ask")
  }

  await begin()
  board.put(plain("**東京**"))
  await read()
  board.pasteboardItems?.first?.setData(Data("<b>東京</b>".utf8), forType: .html)
  await read()
  board.put(plain("東京"))
  await finish()
  expectEqual(flow.ask.model.conversation.quote?.text, "東京", "the completed item was posted again")
  expectEqual(clipboardNow(), clipboard, "do not put back an intermediate version of the selection")

  await begin()
  await wait { SelectionClipboard.isWatchingForLateCopy }
  let longHTML = "<b>東京</b>" + String(repeating: "&#32;", count: 164_000)
  let rich = plain("**東京**").merging(["public.html": Data(longHTML.utf8)]) { first, _ in first }
  board.put(rich)
  await read()
  Mac.secureInput = true
  try? await Task.sleep(for: .milliseconds(50))
  Mac.secureInput = false
  await finish()
  expectEqual(flow.ask.model.conversation.quote, nil, "secure input during comparison cancels the quote")
  check(clipboardNow() == rich, "an interrupted comparison leaves the clipboard alone")

  await begin()
  await wait { SelectionClipboard.isWatchingForLateCopy }
  let selected = plain("東京").merging(["public.html": Data(longHTML.utf8)]) { first, _ in first }
  board.put(selected)
  await read()
  board.pasteboardItems?.first?.setData(Data(), forType: .init(PasteboardPolicy.concealedType))
  await finish()
  expectEqual(flow.ask.model.conversation.quote, nil, "a copy marked secret during comparison stays out of Ask")
  check(clipboardNow() == clipboard, "a confirmed selection marked secret during comparison must not remain on the clipboard")

case "reasons":
  // Each way to open Ask with no quote says in the log what went wrong, and only an empty selection says so.
  let folder = FileManager.default.temporaryDirectory.appending(path: "memo-reasons-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: folder) }
  Events.start(EventLog(folder: folder, version: "0"))
  /// What the log says of `event`, oldest first: "ok", or why not.
  func logged(_ event: MemoEvents.Operation) -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    let lines = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined().split(separator: "\n")
    return lines.filter { $0.contains("\"\(event.rawValue)\"") }.map { line in
      let reasons = SkipReason.allCases.map(\.rawValue) + Fault.allCases.map(\.rawValue)
      return reasons.first { line.contains("\"stringValue\":\"\($0)\"") } ?? "ok"
    }
  }
  let silent = FakeApp { ($0.selected, $0.characters, $0.selectedText) = (14, 90, "fourteen chars") }
  let deaf = FakeApp { $0.hasFocus = false }
  let other = plain("another text")
  var before = 0
  @MainActor func expectReason(_ expected: String, _ label: String) async {
    await wait(3.2) { logged(.askQuote).count > before }
    let (quote, copy) = (logged(.askQuote), logged(.selectionCopy))
    expectEqual(quote.last, expected, "\(label): why there is no quote")
    expectEqual(copy.last, expected, "\(label): what became of the copy")
    expectEqual(quote.count, before + 1, "\(label): one event for the quote")
    before = quote.count
  }

  start(FakeApp { $0.selected = 0; $0.characters = 90 })
  await expectReason("nothing_selected", "only a caret")

  start(silent)
  await wait(0.3) { false }
  key(.leftMouseDown, 0, 0)
  await expectReason("user_moved_on", "a click before Ask opens")

  start(silent)
  await wait { flow.ask.shown == 1 }
  key(.leftMouseDown, 0, 0)
  await expectReason("user_moved_on", "a click after Ask opened")

  start(silent)
  await expectReason("copy_timed_out", "an app that never copies")

  start(silent)
  await wait(0.3) { false }
  NSPasteboard.general.put(other)
  await expectReason("copy_mismatched", "an app that copies another text")

  start(silent)
  await wait(0.3) { false }
  NSPasteboard.general.put(other.merging([PasteboardPolicy.concealedType: Data()]) { first, _ in first })
  await expectReason("marked_secret", "a secret that is not the selection")

  start(FakeApp { ($0.selected, $0.copyDelay, $0.copies) = (4, 1.3, plain("text")) })
  await expectReason("copy_timed_out", "a length alone cannot establish that a late copy differed")

  start(silent)
  await wait { flow.ask.shown == 1 && SelectionClipboard.isWatchingForLateCopy }
  NSPasteboard.duringRead = { Task { @MainActor in await SelectionClipboard.endLateAsk() } }
  NSPasteboard.general.put(other)
  await expectReason("cancelled", "the next Ask ends the earlier wait during a clipboard comparison")
  check(NSPasteboard.duringRead == nil, "Ask was cancelled during the read")
  expectEqual(clipboardNow(), other, "cancelling the wait leaves the other copy alone")

  start(deaf)
  await wait { flow.ask.shown == 1 }
  start(FakeApp { $0.selected = 4; $0.copies = plain("text") })
  await wait { logged(.askQuote).count == before + 2 }
  expectEqual(Array(logged(.askQuote).suffix(2)).sorted(), ["cancelled", "ok"], "a second double tap ends the first one's wait, and quotes")
  Events.end()

case "own-copy":
  for late in [false, true] {
    for mark in [PasteboardPolicy.concealedType, PasteboardPolicy.transientType] {
      start(FakeApp { $0.selectedText = "東京" })
      await wait { Mac.commandCs == 1 }
      if late { await wait { SelectionClipboard.isWatchingForLateCopy } }
      let board = NSPasteboard.general
      let count = board.changeCount
      board.pasteboardItems?.first?.setData(Data(), forType: .init(mark))
      check(board.changeCount == count && SelectionClipboard.typeNames(of: board).contains(mark), "the saved copy gained a mark without changing owner")
      await wait(0.18) { false }
      board.put(plain("東京"))
      await wait { flow.ask.shown == 1 && flow.ask.model.conversation.quote?.text == "東京" && !SelectionClipboard.isWatchingForLateCopy }
      expectEqual(flow.ask.model.conversation.quote?.text, "東京", "the selection still arrives after a mark on the previous copy")
      expectEqual(clipboardNow(), plain("東京"), "leave the selection in place instead of restoring the previous copy without its mark")
    }
  }

  let emptyField = FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0 }
  let ownCopy = plain("the user's own copy")
  start(emptyField)
  let began = Date()
  await wait { flow.ask.shown == 1 }
  let waited = Date().timeIntervalSince(began)
  check(waited < 1.3, "an empty web field holds the Ask panel up for a second at most (\(waited) s)")
  key(.keyDown, 8, command)
  NSPasteboard.general.put(ownCopy)
  await wait(0.5) { false }
  expectEqual(clipboardNow(), ownCopy, "what the user copies right after Ask opens stays on the clipboard")
  expectEqual(flow.ask.model.conversation.quote, nil, "and is not quoted")

  start(slow)
  await wait { flow.ask.shown == 1 }
  await wait { clipboardNow() != clipboard }
  NSPasteboard.general.put(ownCopy)
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  expectEqual(clipboardNow(), ownCopy, "a write just after the late copy is left alone")
  expectEqual(flow.ask.model.conversation.quote, nil, "and nothing is quoted")

case "rival", "rival-context", "first-second", "endless", "interrupted", "close-calls":
  let unrelated = plain("an unrelated copy")
  let answer = "fourteen chars"
  func reporting(after delay: Double, _ configure: (inout FakeApp) -> Void = { _ in }) -> FakeApp {
    FakeApp {
      ($0.selected, $0.characters, $0.selectedText) = (14, 90, answer)
      ($0.copyDelay, $0.copies) = (delay, plain(answer))
      configure(&$0)
    }
  }
  let mute = FakeApp { $0.hasFocus = false }
  @MainActor func opened(over app: FakeApp) async {
    start(app)
    await wait { flow.ask.shown == 1 }
  }
  @MainActor func watchEnds() async {
    await wait { !SelectionClipboard.isWatchingForLateCopy }
    await wait(0.1) { false }
  }
  @MainActor func expectUntouched(_ expected: [String: Data], _ label: String) {
    expectEqual(flow.ask.model.conversation.quote, nil, "\(label): not quoted")
    expectEqual(clipboardNow(), expected, "\(label): left on the clipboard")
    expectEqual(HUD.shown, [], "\(label): no notice")
  }

  let manual = plain("手動コピー（テスト専用）")

  if part == "first-second" {
    start(reporting(after: 0) { $0.copies = nil })
    await wait(0.75) { false }
    NSPasteboard.general.put(manual)
    await wait { flow.ask.shown == 1 }
    await watchEnds()
    expectUntouched(manual, "another process's one copy at 0.75 s, with 14 characters reported and no answer")

    start(reporting(after: 0.75))
    await wait(0.2) { false }
    NSPasteboard.general.put(manual)
    await wait { flow.ask.shown == 1 }
    expectEqual(flow.ask.model.conversation.quote?.text, answer, "the answer at 0.75 s is quoted after another process's copy at 0.2 s")
    expectEqual(clipboardNow(), clipboard, "the selection replaced the intervening write, so put back the original clipboard")

    let before = "平素より大変お世話になっております。下記をご確認ください。\n", after = "\n変更がある場合は前日までにご連絡ください。"
    let meeting = before + "次の会議は木曜の15時です。" + after
    for (label, other, delay) in [
      ("one hour changed", before + "次の会議は木曜の16時です。" + after, 0.3), ("one hour changed", before + "次の会議は木曜の16時です。" + after, 1.2),
      ("a secret link added", meeting + "\nhttps://example.com/reset?token=abc123", 0.3), ("its paragraphs swapped", after + "\n次の会議は木曜の15時です。\n" + before, 0.3),
    ] {
      start(FakeApp { ($0.selected, $0.selectedText) = (60, meeting) })
      await wait(delay) { false }
      NSPasteboard.general.put(plain(other))
      await wait { flow.ask.shown == 1 }
      await watchEnds()
      expectUntouched(plain(other), "a long text with \(label), written after \(delay) s")
    }

    start(FakeApp { $0.selectedText = answer })
    await wait(0.75) { false }
    NSPasteboard.general.put(manual)
    await wait { flow.ask.shown == 1 }
    await watchEnds()
    expectUntouched(manual, "another process's copy over an app that reports its text and no range")

    let vault = manual.merging([PasteboardPolicy.concealedType: Data()]) { first, _ in first }
    start(reporting(after: 0) { $0.copies = nil })
    await wait(0.75) { false }
    NSPasteboard.general.put(vault)
    await wait { flow.ask.shown == 1 }
    await watchEnds()
    expectUntouched(vault, "another process's secret copy, with 14 characters reported and no answer")

    for when in [0.42, 0.3] {
      start(reporting(after: 0.5) { $0.emptiesFirst = 0.04 })
      await wait(when) { false }
      NSPasteboard.general.put(manual)
      await wait { flow.ask.shown == 1 }
      expectEqual(flow.ask.model.conversation.quote?.text, answer, "an answer from an app that empties the clipboard first is quoted")
      expectEqual(clipboardNow(), clipboard, "restore the pre-Ask clipboard after the app emptied it at 0.46 s (write at \(when) s)")
    }

    for (label, copy) in [
      ("with its list numbers", "1. Open the lid\n2. Press the switch"), ("in capitals", "OPEN THE LID PRESS THE SWITCH"),
    ] {
      start(FakeApp { ($0.selected, $0.selectedText, $0.copies) = (30, "Open the lid Press the switch", plain(copy)) })
      await wait { flow.ask.shown == 1 }
      check(flow.ask.model.conversation.quote?.text.lowercased().contains("press the switch") == true, "a selection copied \(label) is quoted")
      expectEqual(clipboardNow(), clipboard, "a selection copied \(label): the clipboard is as it was")
    }
  } else if part == "close-calls" {
    for (label, first) in [("before the panel opens", 0.3), ("after it", 1.2)] {
      for gap in [0.04, 0.25] {
        start(reporting(after: first + gap))
        await wait(first) { false }
        NSPasteboard.general.put(manual)
        await wait { flow.ask.model.conversation.quote?.text == answer }
        expectEqual(flow.ask.model.conversation.quote?.text, answer, "an answer \(gap) s after another process's copy, \(label), is quoted")
        expectEqual(clipboardNow(), clipboard, "restore the pre-Ask clipboard even after an unrelated write (\(gap) s apart, \(label))")
        await watchEnds()
      }
    }

    start(FakeApp { $0.hasFocus = false; $0.copyDelay = 0.3; $0.copies = plain("one") })
    await wait(0.28) { false }
    NSPasteboard.general.put(manual)
    await wait { flow.ask.shown == 1 }
    await watchEnds()
    expectEqual(flow.ask.model.conversation.quote, nil, "two copies at once from an app that reports nothing: neither is quoted")
    expectEqual(clipboardNow(), plain("one"), "two copies at once from an app that reports nothing: the clipboard is left alone")

    await opened(over: reporting(after: 1.2))
    await wait { clipboardNow() != clipboard }
    Mac.secureInput = true
    await wait(0.05) { false }
    Mac.secureInput = false
    await watchEnds()
    expectEqual(flow.ask.model.conversation.quote, nil, "secure input for 50 ms while a late copy is checked ends the wait")

    await opened(over: mute)
    flow.ask.isShown = false
    Mac.app = reporting(after: 0.1)
    tapCommandTwice()
    await wait { flow.ask.shown == 2 }
    expectEqual(flow.ask.shown, 2, "a double tap right after closing Ask opens it again")
    expectEqual(flow.ask.model.conversation.quote?.text, answer, "and quotes the selection")
    expectEqual(clipboardNow(), clipboard, "and puts the clipboard back")
  } else if part == "endless" {
    for (label, begin) in [("from the start", 0.1), ("once the panel is open", 1.3)] {
      start(mute)
      let began = Date()
      let writer = Task {
        try? await Task.sleep(for: .seconds(begin))
        var count = 0
        while !Task.isCancelled {
          count += 1
          NSPasteboard.general.put(plain("progress \(count)"))
          try? await Task.sleep(for: .milliseconds(20))
        }
      }
      await wait(2) { flow.ask.shown == 1 }
      expectEqual(flow.ask.shown, 1, "a clipboard written without end \(label): the panel opens within 2 s")
      await wait(max(0, began.timeIntervalSinceNow + 3.8)) { began.timeIntervalSinceNow < -1.5 && !SelectionClipboard.isWatchingForLateCopy }
      check(!SelectionClipboard.isWatchingForLateCopy, "a clipboard written without end \(label): the wait ends")
      expectEqual(flow.ask.model.conversation.quote, nil, "a clipboard written without end \(label): nothing is quoted")
      check(NSPasteboard.general.string(forType: .string)?.hasPrefix("progress") == true, "a clipboard written without end \(label): left alone")
      writer.cancel()
      await wait(0.1) { false }
    }
    await expectQuote("next", over: FakeApp { $0.selected = 4; $0.selectedText = "next"; $0.copies = plain("next") }, "the double tap after that")
  } else if part == "interrupted" {
    for (label, app) in [("reports its selection", reporting(after: 0.3)), ("reports nothing", FakeApp { $0.hasFocus = false; $0.copyDelay = 0.3; $0.copies = plain(answer) })] {
      start(app)
      await wait { clipboardNow() != clipboard }
      await wait(0.03) { false }
      NSPasteboard.duringRead = { NSPasteboard.general.put(manual) }
      await wait { flow.ask.shown == 1 }
      await watchEnds()
      expectEqual(clipboardNow(), manual, "a copy that lands while the answer of an app that \(label) is read: left on the clipboard")
      if app.selected != nil { expectEqual(flow.ask.model.conversation.quote, nil, "a copy that lands while the answer of an app that \(label) is read: not quoted") }
    }

    NSPasteboard.duringRead = nil
    for (label, app) in [("reports its selection", reporting(after: 0.1)), ("reports nothing", FakeApp { $0.hasFocus = false; $0.copyDelay = 0.1; $0.copies = plain(answer) })] {
      Mac.app = app
      NSPasteboard.general.put(clipboard)
      (flow.ask.shown, HUD.shown) = (0, [])
      flow.ask.model.startOver(quote: nil)
      NSPasteboard.duringRead = { NSPasteboard.general.put(manual) }
      tapCommandTwice()
      await wait { flow.ask.shown == 1 }
      expectEqual(flow.ask.model.conversation.quote?.text, answer, "a copy that lands as Ask begins over an app that \(label) does not stop the quote")
      expectEqual(clipboardNow(), manual, "and it is what goes back, over an app that \(label)")
    }
  } else if part == "rival" {
    for (label, app) in [("reports nothing", mute), ("reports its selection", reporting(after: 0) { $0.copies = nil })] {
      await opened(over: app)
      NSPasteboard.general.put(unrelated)
      await watchEnds()
      expectUntouched(unrelated, "one unrelated copy after the panel opened over an app that \(label)")
    }

    await opened(over: mute)
    let vault = unrelated.merging([PasteboardPolicy.concealedType: Data()]) { first, _ in first }
    NSPasteboard.general.put(vault)
    await watchEnds()
    expectUntouched(vault, "a password manager's copy after the panel opened")

    await opened(over: reporting(after: 1.6))
    NSPasteboard.general.put(unrelated)
    await wait { flow.ask.model.conversation.quote != nil }
    expectEqual(flow.ask.model.conversation.quote?.text, answer, "the selection that follows an unrelated copy is quoted")
    expectEqual(clipboardNow(), clipboard, "an intervening write after the panel opened does not replace the saved clipboard")
    await watchEnds()

    await opened(over: mute)
    key(.leftMouseDown, 0, 0)
    NSPasteboard.general.put(unrelated)
    await watchEnds()
    expectUntouched(unrelated, "a copy made with the mouse after the panel opened")

    start(FakeApp { $0.hasFocus = false; $0.copyDelay = 0.4; $0.copies = plain("late") })
    await wait(0.1) { false }
    key(.keyDown, 8, command)
    NSPasteboard.general.put(unrelated)
    await wait { flow.ask.shown == 1 }
    expectUntouched(unrelated, "the user's own Command-C before the panel opened")
    await wait(0.5) { false }
  } else {
    await opened(over: reporting(after: 1.3))
    Mac.app = FakeApp { $0.pid = 200 }
    await wait(0.7) { false }
    expectEqual(flow.ask.model.conversation.quote, nil, "a late copy after another app came to the front is not quoted")
    await watchEnds()

    start(FakeApp { $0.hasFocus = false })
    await wait(0.1) { false }
    Mac.app = FakeApp { $0.pid = 200 }
    NSPasteboard.general.put(unrelated)
    await wait { flow.ask.shown == 1 }
    expectUntouched(unrelated, "a copy in another app that came to the front before the panel opened")

    await opened(over: reporting(after: 1.3))
    Mac.secureInput = true
    await wait(0.7) { false }
    expectEqual(flow.ask.model.conversation.quote, nil, "a late copy after secure input came on is not quoted")
    Mac.secureInput = false
    await watchEnds()

    await opened(over: reporting(after: 1.2))
    await wait { clipboardNow() != clipboard }
    NSPasteboard.general.pasteboardItems?.first?.setData(Data(), forType: .init(PasteboardPolicy.concealedType))
    await wait(0.4) { false }
    expectEqual(flow.ask.model.conversation.quote, nil, "a late copy marked secret a moment after it arrived is not quoted")
    await watchEnds()
    expectEqual(HUD.shown, ["Not sent: marked as secret"], "and a notice says so")
    expectEqual(clipboardNow(), clipboard, "and it does not stay on the clipboard")

    start(FakeApp { $0.hasFocus = false; $0.copies = plain("hunter2") })
    await wait { clipboardNow() != clipboard }
    NSPasteboard.general.pasteboardItems?.first?.setData(Data(), forType: .init(PasteboardPolicy.concealedType))
    await wait(0.5) { false }
    expectEqual([flow.ask.shown, HUD.shown.count], [0, 1], "a copy marked secret a moment after it arrived opens nothing")
    expectEqual(clipboardNow(), clipboard, "and does not stay on the clipboard")

    let slowPage = reporting(after: 1.2) { $0.copies?["public.html"] = Data("slow:conversation one".utf8) }
    await opened(over: slowPage)
    await wait { clipboardNow() != clipboard }
    await wait { clipboardNow() == clipboard }
    await wait(0.1) { false }
    Mac.app = FakeApp { $0.selected = 3; $0.characters = 9; $0.copies = plain("two") }
    tapCommandTwice()
    await wait(1.2) { flow.ask.model.conversation.quote?.text == "two" }
    await wait(0.8) { false }
    expectEqual(flow.ask.model.conversation.quote?.text, "two", "an earlier selection converted later stays out of the next conversation")

    await opened(over: reporting(after: 1.2))
    flow.ask.isShown = false
    await watchEnds()
    expectEqual(flow.ask.model.conversation.quote, nil, "a late copy after the panel closed is not quoted")
    expectEqual(clipboardNow(), clipboard, "and the clipboard is put back")
  }

case "zero-range":
  let text = "fourteen chars"
  let secret = plain(text).merging([PasteboardPolicy.concealedType: Data()]) { first, _ in first }
  let places: [(String, Bool, Int?)] = [("a native field of 90 characters", false, 90), ("a web field of 36 characters", true, 36), ("a web page", true, nil), ("an empty web field", true, 0)]
  func reporting(_ selected: String?, in place: (String, Bool, Int?), copies: [String: Data]?) -> FakeApp {
    FakeApp { ($0.selected, $0.isWeb, $0.characters, $0.selectedText, $0.copies) = (0, place.1, place.2, selected, copies) }
  }
  @MainActor func settle() async {
    await wait { flow.ask.shown == 1 || !HUD.shown.isEmpty }
    await wait { !SelectionClipboard.isWatchingForLateCopy }
    await wait(0.1) { false }
  }

  for place in places {
    await expectQuote(text, over: reporting(text, in: place, copies: plain(text)), "\(place.0) that reports range 0 and the selected text")
    await expectQuote("a whole line", over: reporting("a whole line\n", in: place, copies: plain("a whole line\n")), "\(place.0) that reports range 0 and a selected line")

    start(reporting(text, in: place, copies: plain("fifteen chars!!")))
    await settle()
    expectEqual(flow.ask.model.conversation.quote, nil, "\(place.0) that reports range 0: a copy of other text is not quoted")
    expectEqual(clipboardNow(), plain("fifteen chars!!"), "\(place.0) that reports range 0: a copy of other text is left alone")

    start(reporting(text, in: place, copies: secret))
    await settle()
    expectEqual([flow.ask.shown, HUD.shown.count], [0, 1], "\(place.0) that reports range 0: a secret copy opens nothing and says so")
    expectEqual(clipboardNow(), clipboard, "\(place.0) that reports range 0: a secret copy does not stay on the clipboard")
  }

case "blank-report":
  let secret = plain("hunter2").merging([PasteboardPolicy.concealedType: Data()]) { first, _ in first }
  for blank in ["", "  \n", "\u{200B}\u{FFFC}"] {
    let name = blank.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    await expectQuote(nil, over: FakeApp { ($0.selected, $0.characters, $0.selectedText, $0.copies) = (0, 90, blank, plain("the line\n")) }, commandCs: 0, "a native caret with blank text [\(name)]")
    await expectQuote(nil, over: FakeApp { ($0.isWeb, $0.selected, $0.characters, $0.selectedText, $0.copies) = (true, 0, 36, blank, plain("the line")) }, commandCs: 0, "a web caret with blank text [\(name)]")
    await expectQuote("in a terminal", over: FakeApp { ($0.isWeb, $0.selected, $0.characters, $0.selectedText, $0.copies) = (true, 0, 0, blank, plain("in a terminal")) }, "an empty web field with blank text [\(name)]")
    await expectQuote(nil, over: FakeApp { ($0.isWeb, $0.selected, $0.characters, $0.selectedText, $0.copies) = (true, 0, 0, blank, plain("the line\n")) }, "the caret's line from an empty web field with blank text [\(name)]")

    NSPasteboard.general.secretReads = 0
    start(FakeApp { ($0.selected, $0.characters, $0.selectedText, $0.copies) = (3, 90, blank, secret) })
    await wait { !HUD.shown.isEmpty }
    expectEqual([flow.ask.shown, HUD.shown.count], [0, 1], "a secret copy with blank text [\(name)] is refused")
    expectEqual(NSPasteboard.general.secretReads, 0, "and its text is not read")
  }
  NSPasteboard.general.secretReads = 0
  start(FakeApp { ($0.selected, $0.characters, $0.selectedText, $0.copies) = (7, 90, "hunter2", secret) })
  await wait { !HUD.shown.isEmpty }
  check(NSPasteboard.general.secretReads > 0, "with a text to compare, a secret is read to compare it")

case "switched":
  let text = "fourteen chars"
  let source = FakeApp { ($0.name, $0.selected, $0.characters, $0.selectedText, $0.copies) = ("A", 14, 90, text, plain(text)) }
  let excluded = FakeApp {
    ($0.name, $0.bundleID, $0.pid) = ("B", "com.jetbrains.fixture", 200)
    ($0.selected, $0.characters, $0.selectedText, $0.copies) = (11, 90, "B's secrets", plain("B's secrets"))
  }
  let warning = "Capture is off while secure input is on"
  let own = plain("the user's own copy")
  /// Each is something that happens after the double tap was accepted over A. A held up main thread hears of it a turn later.
  let changes: [(label: String, notice: [String], clipboard: [String: Data], run: @MainActor () -> Void)] = [
    ("an excluded app comes to the front", [], clipboard, { Mac.app = excluded }),
    ("an excluded app comes to the front, heard of late", [], clipboard, {
      let before = Mac.frontmost
      Mac.app = excluded
      Mac.frontmost = before
      Task { Mac.frontmost = excluded }
    }),
    ("MEMO comes to the front", [], clipboard, { Mac.frontmost = FakeApp { $0.pid = getpid() } }),
    ("no app is in front", [], clipboard, { Mac.frontmost = nil }),
    ("secure input comes on", [warning], clipboard, { Mac.secureInput = true }),
    ("the user copies", [], own, {
      key(.keyDown, 8, command)
      NSPasteboard.general.put(own)
    }),
    ("the user copies, heard of late", [], own, {
      NSPasteboard.general.put(own)
      Task { key(.keyDown, 8, command) }
    }),
  ]
  let moments: [(label: String, app: FakeApp, arm: (@escaping @MainActor () -> Void) -> Void)] = [
    ("while the focused element is asked for", source, { Mac.duringAX = (kAXFocusedUIElementAttribute, $0) }),
    ("while the last attribute is asked for", source, { Mac.duringAX = (kAXSelectedTextRangeAttribute, $0) }),
    ("while the clipboard is kept", source, { NSPasteboard.duringRead = $0 }),
    ("while a caret is reported", FakeApp { ($0.selected, $0.characters) = (0, 90) }, { Mac.duringAX = (kAXNumberOfCharactersAttribute, $0) }),
  ]
  @MainActor func reset(_ app: FakeApp) {
    (Mac.secureInput, Mac.duringAX, NSPasteboard.duringRead) = (false, nil, nil)
    Mac.app = app
    (Mac.commandCs, HUD.shown) = (0, [])
    flow.ask.model.startOver(quote: Quote(text: "an earlier quote"))
    NSPasteboard.general.put(clipboard)
    (flow.ask.shown, Mac.asked) = (0, [])
  }
  @MainActor func expectRefused(_ change: (label: String, notice: [String], clipboard: [String: Data], run: @MainActor () -> Void), _ moment: String) async {
    await wait(0.15) { false }
    let label = "\(change.label) \(moment)"
    expectEqual(Mac.commandCs, 0, "\(label): no Command-C")
    expectEqual(flow.ask.shown, 0, "\(label): Ask stays closed")
    expectEqual(flow.ask.model.conversation.quote?.text, "an earlier quote", "\(label): the conversation stays")
    expectEqual(HUD.shown, change.notice, "\(label): the notice")
    expectEqual(clipboardNow(), change.clipboard, "\(label): the clipboard")
    Mac.secureInput = false
    Mac.app = source
    await wait { !SelectionClipboard.isWatchingForLateCopy }
  }

  for change in changes {
    for moment in moments {
      reset(moment.app)
      moment.arm(change.run)
      flow.askAboutSelection()
      await expectRefused(change, moment.label)
    }
    reset(source)
    flow.askAboutSelection()
    change.run()
    await expectRefused(change, "before the read begins")
  }

  reset(source)
  flow.askAboutSelection()
  Mac.app = excluded
  await expectRefused(changes[0], "as soon as the double tap is accepted")
  expectEqual(Mac.asked, [], "an app that was not asked about is not asked what it has selected")

  reset(source)
  Mac.duringAX = (kAXSelectedTextRangeAttribute, { Mac.app = excluded })
  var wasRead = false
  NSPasteboard.duringRead = { wasRead = true }
  flow.askAboutSelection()
  await wait(0.1) { false }
  check(!wasRead, "once another app is in front, the clipboard is not read")
  await expectRefused(changes[0], "with the clipboard watched")

  reset(source)
  let writer = Thread {
    while !Thread.current.isCancelled {
      DispatchQueue.main.async { NSPasteboard.general.put(own) }
      Thread.sleep(forTimeInterval: 0.002)
    }
  }
  writer.start()
  await wait(0.05) { false }
  flow.askAboutSelection()
  await wait(1) { flow.ask.shown == 1 }
  writer.cancel()
  await wait(0.05) { false }
  expectEqual([flow.ask.shown, Mac.commandCs], [1, 0], "a clipboard that never rests: Ask opens, and no Command-C is sent")
  expectEqual(flow.ask.model.conversation.quote, nil, "and nothing is quoted")
  expectEqual(clipboardNow(), own, "and the clipboard is left alone")

  // The earlier Ask still waits for a late copy when the next one begins, and A is left just then.
  reset(FakeApp { $0.hasFocus = false })
  flow.askAboutSelection()
  await wait { flow.ask.shown == 1 }
  reset(source)
  flow.askAboutSelection()
  Task { Mac.app = excluded }
  await expectRefused(changes[0], "while an earlier wait ends")

  reset(source)
  Mac.duringAX = (kAXFocusedUIElementAttribute, { Thread.sleep(forTimeInterval: 0.1) })
  flow.askAboutSelection()
  await wait { flow.ask.shown == 1 }
  expectEqual(flow.ask.model.conversation.quote, Quote(text: text, app: "A"), "a slow accessibility answer with A still in front is quoted as A's")
  expectEqual(clipboardNow(), clipboard, "and the clipboard is put back")

  var late = source
  late.copyDelay = 1.3
  reset(late)
  flow.askAboutSelection()
  await wait { flow.ask.shown == 1 }
  Mac.frontmost = FakeApp { $0.pid = getpid() }
  await wait { flow.ask.model.conversation.quote != nil }
  expectEqual(flow.ask.model.conversation.quote, Quote(text: text, app: "A"), "a late copy is quoted with MEMO in front, as Ask puts it there")
  expectEqual(clipboardNow(), clipboard, "and the clipboard is put back after it")

case "slow":
  for (label, app) in [
    ("an app that reports nothing", FakeApp { $0.hasFocus = false }),
    ("an app that reports 14 characters", FakeApp { $0.selected = 14; $0.characters = 90; $0.selectedText = "fourteen chars" }),
    ("an app that reports 0 characters", FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0 }),
  ] {
    var app = app
    (app.copyDelay, app.copies) = (0.75, plain("fourteen chars"))
    await expectQuote("fourteen chars", over: app, "a copy that takes 0.75 s from \(label)")
  }

case "capture":
  @MainActor func capture(_ app: FakeApp) async -> [String] {
    Mac.app = app
    NSPasteboard.general.put(clipboard)
    var saved: [String] = []
    _ = await Capturer().run { text in saved.append(text); return NoteID() }
    await wait { !SelectionClipboard.isWatchingForLateCopy }
    return saved
  }
  let native = await capture(FakeApp { $0.selected = 11; $0.characters = 90; $0.copies = plain("native text") })
  expectEqual(native, ["native text"], "a Shift double tap saves a reported selection")
  Mac.commandCs = 0
  let emptyInput = await capture(FakeApp { $0.isWeb = true; $0.selected = 0; $0.characters = 0; $0.copies = plain("in vscode") })
  expectEqual(emptyInput, [], "a Shift double tap still trusts an empty input that reports no selection")
  expectEqual(Mac.commandCs, 0, "and sends it no Command-C")
  let lateNote = await capture(slow)
  expectEqual(lateNote, [], "a capture does not save a late copy")
  expectEqual(clipboardNow(), clipboard, "and puts the clipboard back")

case "protected":
  let secret = ["public.utf8-plain-text": Data("hunter2".utf8), PasteboardPolicy.concealedType: Data()]
  start(FakeApp { $0.hasFocus = false; $0.copies = secret })
  await wait { !HUD.shown.isEmpty }
  expectEqual(HUD.shown, ["Not sent: marked as secret"], "a secret copy is refused with a notice")
  expectEqual(flow.ask.shown, 0, "and opens nothing")
  expectEqual(clipboardNow(), clipboard, "and does not stay on the clipboard")

  start(FakeApp { $0.selected = 7; $0.selectedText = "hunter2"; $0.copyDelay = 1.3; $0.copies = secret })
  await wait { flow.ask.shown == 1 }
  await wait { !SelectionClipboard.isWatchingForLateCopy }
  await wait(0.1) { false }
  expectEqual(flow.ask.model.conversation.quote, nil, "a late secret copy is not quoted")
  expectEqual(HUD.shown, ["Not sent: marked as secret"], "and a notice says so")
  expectEqual(clipboardNow(), clipboard, "and it does not stay on the clipboard")

  let selected = FakeApp { $0.selected = 4; $0.characters = 9; $0.copies = plain("text") }
  Mac.secureInput = true
  start(selected)
  await wait(0.1) { false }
  expectEqual([Mac.commandCs, flow.ask.shown], [0, 0], "secure input: nothing is copied or opened")
  expectEqual(HUD.shown, ["Capture is off while secure input is on"], "and a notice says why")
  Mac.secureInput = false

  start(FakeApp { $0.bundleID = "com.jetbrains.intellij"; $0.selected = 4; $0.characters = 9; $0.copies = plain("text") })
  await wait(0.1) { false }
  expectEqual([Mac.commandCs, flow.ask.shown, HUD.shown.count], [0, 0, 0], "an excluded app is left alone")

  flow.panel.isKey = true
  start(selected)
  await wait(0.1) { false }
  expectEqual([Mac.commandCs, flow.ask.shown], [0, 1], "inside MEMO the Ask panel shows and nothing is copied")
  expectEqual(flow.ask.model.conversation.quote?.text, "an earlier quote", "and keeps its conversation")
  flow.panel.isKey = false

default:
  check(false, "there is no part \(part)")
}
finishChecks()
