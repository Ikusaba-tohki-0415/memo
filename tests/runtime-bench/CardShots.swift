import AppKit
import MemoCore
import SwiftUI

/// Draws the real panel off screen from synthetic notes and writes a picture of each scene, so two builds can be compared
/// pixel for pixel (compare.py). Beside each picture, <name>.txt holds what a picture cannot show: what a screen reader
/// is given for every card, and its buttons, such as Expand. It never activates the app, reads the user's notes or
/// settings, or sends anything, and it is never part of the app.
///
/// recorded.txt is for reading, not for passing: times, and how many separate texts the accessibility tree holds inside
/// the cards. A collapsed card that is given only its first blocks can hold fewer of those, while its label stays whole.
///
/// SHOTS picks scenes by name, comma separated, so a run can be split: "times" should then run alone.
@MainActor
enum CardShots {
  private struct Sheet {
    let name: String
    let notes: [String]
    var arrange: @MainActor (PanelModel, [NoteID]) -> Void = { _, _ in }
  }

  /// A window that draws at the scale asked for, whatever the screen's is.
  private final class ShotWindow: NSWindow {
    var scale: CGFloat = 1
    override var backingScaleFactor: CGFloat { scale }
  }

  private static let widths: [(name: String, points: CGFloat)] = [("narrowest", 280), ("usual", 340), ("wide", 1200)]
  private static let height: CGFloat = 900
  private static var recorded: [String] = []
  private static var written = 0
  private static var problems = 0

  static func run(_ out: URL) -> Int32 {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("memo-card-shots-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let only = (ProcessInfo.processInfo.environment["SHOTS"] ?? "").split(separator: ",").map(String.init)
    func wanted(_ name: String) -> Bool { only.isEmpty || only.contains(name) }

    // Before the accessibility tree is asked for, which SwiftUI then keeps up to date at a cost.
    if wanted("times") { times(dir) }
    // SwiftUI builds its accessibility tree only once an assistive app asks for it, as VoiceOver does with this attribute.
    _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
    for scene in scenes + expandedScenes where wanted(scene.name) {
      let model = makeModel(scene.notes, in: dir)
      scene.arrange(model, model.board.allNotes.map(\.id))
      for dark in [false, true] {
        for scale in [1, 2] {
          for width in widths {
            let window = open(model, width: width.points, dark: dark, scale: scale)
            shoot(window, "\(scene.name)-\(dark ? "dark" : "light")-\(scale)x-\(width.name)", out)
            window.orderOut(nil)
          }
        }
      }
    }
    if wanted("attachments") { attachments(dir, out) }
    if wanted("changes") { changes(dir, out) }
    if wanted("huge") {
      let model = makeModel(shapes(50_000).map(\.text), in: dir)
      let window = open(model, width: 340, dark: false, scale: 1)
      shoot(window, "huge-light-1x-usual", out)
      window.orderOut(nil)
    }
    let name = only.isEmpty ? "recorded.txt" : "recorded-\(only.joined(separator: "-")).txt"
    try? (recorded.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent(name), atomically: true, encoding: .utf8)
    print("card shots: \(written) pictures, \(problems) problems")
    return problems == 0 ? 0 : 1
  }

  // MARK: The notes

  private static func lines(_ count: Int, _ line: (Int) -> String) -> String { (1...count).map(line).joined(separator: "\n") }
  private static func paragraphs(_ count: Int, _ text: (Int) -> String) -> String { (1...count).map(text).joined(separator: "\n\n") }

  private static let nothing = "[](https://example.com)"
  /// One paragraph of 61 lines that draws nothing: an empty link with a long title.
  private static let tallNothing = "[](https://example.com \"" + lines(60) { "title \($0)" } + "\")"

  private static let scenes: [Sheet] = [
    Sheet(
      name: "short",
      notes: [
        "Buy milk", "日本語の短いメモ。会議の要点を残す。", "Two lines\nof one paragraph", "One\ntwo\nthree", "One\ntwo\nthree\nfour", "One block\n\nand another",
        "- one\n- two", "- one\n- two\n- three",
      ]),
    Sheet(
      name: "long",
      notes: [
        lines(300) { "- item \($0) of a long list" }, lines(120) { "\($0). numbered item" },
        paragraphs(60) { "Paragraph \($0) of ordinary words with **bold** and `code`, long enough to wrap onto a few lines of the card." },
        paragraphs(8) { part in lines(12) { "part \(part), line \($0) wrapped by hand" } }, paragraphs(41) { "Short \($0)" }, paragraphs(40) { "Short \($0)" },
        lines(39) { "- a\($0)" } + "\n\nAfter thirty-nine items\n\n" + lines(50) { "- b\($0)" },
      ]),
    Sheet(
      name: "code",
      notes: [
        "```\nlet a = 1\n```", "```\n" + lines(120) { "let value\($0) = compute(\($0))" } + "\n```", "```\n```", "```\n" + lines(60) { _ in "" } + "\n```",
        "```\n" + String(repeating: "one long line of code that wraps ", count: 60) + "\n```", "Before\n\n```\n" + lines(41) { "line \($0)" } + "\n```\n\nAfter",
      ]),
    Sheet(
      name: "quote",
      notes: [
        "> One line quoted", "> " + paragraphs(60) { "Quoted paragraph \($0)." }.replacingOccurrences(of: "\n", with: "\n> "),
        lines(80) { "> - quoted item \($0)" }, ">>>> Four deep\n>>>> and on", ">", "Said:\n\n> yes\n\nand then\n\n> no",
      ]),
    Sheet(
      name: "nested",
      notes: [
        lines(40) { "- outer \($0)\n  - inner\n    - innermost" }, "- first\n" + lines(70) { "  - child \($0)" } + "\n- second",
        "1. first\n\n" + paragraphs(50) { "   A paragraph \($0) in the item" }, String(repeating: "- ", count: 9) + "nine deep",
        "- first\n\n  ```\n" + lines(70) { "  code \($0)" } + "\n  ```\n- second", "- > quoted in an item\n- - a list in an item",
      ]),
    Sheet(
      name: "empty-items",
      notes: [
        lines(60) { _ in "- " }, "- \n- ", lines(60) { "\($0). " }, lines(45) { _ in "- " } + "\n- words after forty-five empty items",
        paragraphs(60) { _ in ">" }, paragraphs(45) { _ in ">" } + "\n\nWords after forty-five empty quotes", "- \n- \n\nWords",
      ]),
    Sheet(
      name: "draws-nothing",
      notes: [
        nothing, paragraphs(5) { _ in nothing }, paragraphs(60) { _ in nothing }, paragraphs(45) { _ in nothing } + "\n\nWords after forty-five empty links",
        tallNothing + "\n\nWords after one tall empty link", tallNothing + "\n\n" + lines(30) { "- item \($0) after it" },
        "> " + tallNothing.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n" + paragraphs(5) { "Paragraph \($0) after it" },
      ]),
    Sheet(
      name: "emphasis",
      notes: [
        "**Bold over " + lines(60) { "line \($0)" } + " to here**", "An open **bold that " + lines(60) { "never closes \($0)" },
        lines(39) { "- item \($0)" } + "\n\nThen *emphasis over\n" + lines(20) { "line \($0)" } + "* and [a link over\ntwo lines](https://example.com)",
        "[A link over " + lines(50) { "line \($0)" } + "](https://example.com)", "- **bold\n  over an item's lines**\n" + lines(60) { "- *item* \($0)" },
      ]),
    // The slant of an f reaches past the text's own width, where the card clips it, and a wider line comes only past the cut.
    Sheet(name: "italic-edge", notes: [lines(45) { _ in "- *fff*" } + "\n- a much wider line than any before it", lines(45) { _ in "- *fff*" }]),
    Sheet(
      name: "paragraph",
      notes: [
        String(repeating: "one paragraph that never breaks and goes on with ordinary words ", count: 80), String(repeating: "改行のない長い日本語の段落です。", count: 200),
        String(repeating: "x", count: 3_000), lines(200) { "line \($0) of one paragraph" },
      ]),
    Sheet(name: "done", notes: mixed) { model, ids in model.store.update { $0.toggleDone(Set(ids)) } },
    Sheet(name: "selected", notes: mixed) { model, ids in
      model.click(ids[0], modifiers: [])
      model.click(ids[2], modifiers: .command)
    },
    Sheet(name: "expanded", notes: ["- one\n- two\n- three\n- four", "Short", lines(60) { "- item \($0)" }]) { model, ids in
      model.perform(.expand, on: Set(ids))
    },
    Sheet(
      name: "search",
      notes: [lines(200) { $0 == 150 ? "- the needle, far past the cut" : "- hay \($0)" }, "A short needle", "Only hay", paragraphs(60) { "More hay \($0)" }]
    ) { model, _ in model.query = "needle" },
  ]

  /// Every note open, one scene per shape, each short enough to be seen.
  private static func opened(_ name: String, _ notes: [String]) -> Sheet {
    Sheet(name: "expanded-" + name, notes: notes) { model, ids in model.perform(.expand, on: Set(ids)) }
  }

  private static let expandedScenes: [Sheet] = [
    opened("numbered", [lines(110) { "\($0). numbered item" }]),
    opened("numbered-end", ["98. ninety-eight\n99. ninety-nine\n100. one hundred, with words enough to wrap onto a second line in a narrow panel\n101. on", "1) one\n2) two"]),
    opened(
      "nested",
      [
        lines(4) { "- outer \($0)\n  - inner with words enough to wrap onto a second line in a narrow panel\n    1. innermost" }, String(repeating: "- ", count: 9) + "nine deep",
        "- - a list in an item\n- > quoted in an item\n- ```\n  code in an item\n  ```", "- first\n\n  A second paragraph in the item\n- ",
      ]),
    opened("items", [lines(6) { "- 項目 \($0) は折り返すほど長い日本語の文で、**強調**と `code` と [リンク](https://example.com) を含みます。" }, "- \n- \n- 1", "* one\n+ two"]),
    opened("mixed", ["Words\n\n- one\n- two\n\n> quoted\n> - an item\n\n```\ncode\n```\n\nMore words", "One paragraph", "```\nonly code\n```", "> only a quote", ""]),
  ]

  private static let mixed = [
    lines(100) { "- item \($0) with **bold**" }, "A short note", paragraphs(50) { "Paragraph \($0)." }, "```\n" + lines(90) { "code \($0)" } + "\n```",
    String(repeating: "one long paragraph ", count: 100),
  ]

  /// The three shapes of the measurement, `characters` long.
  private static func shapes(_ characters: Int) -> [(name: String, text: String)] {
    [
      ("list", "- a short item\n"),
      ("article", "A paragraph of ordinary words with **bold** and `code`, long enough to wrap onto a few lines of the card.\n\n"),
      ("paragraph", "one paragraph that never breaks and goes on with ordinary words "),
    ].map { name, unit in
      let text = String(String(repeating: unit, count: characters / unit.count + 1).prefix(characters))
      return (name, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  // MARK: The panel

  private static func makeModel(_ texts: [String], in dir: URL) -> PanelModel {
    let folder = dir.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("notes.md")
    try? "## Shots\n".write(to: file, atomically: true, encoding: .utf8)
    let model = PanelModel(store: BoardStore(fileURL: file), prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
    // SwiftUI can report the first field as focused, which the panel ignores while it is not key.
    model.panelIsKey = { false }
    model.store.update { board in
      let section = board.sections[board.sections.count - 1].id
      for text in texts { board.add(text, to: section) }
    }
    return model
  }

  /// The panel's own view, in a window that is never key, so no caret blinks into a picture.
  private static func open(_ model: PanelModel, width: CGFloat, dark: Bool, scale: Int) -> ShotWindow {
    let window = ShotWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.scale = CGFloat(scale)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let view = PanelView(model: model).background(Color(nsColor: .windowBackgroundColor)).environment(\.displayScale, CGFloat(scale))
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    window.contentView = host
    window.orderFrontRegardless()
    return window
  }

  private static func bitmap(_ window: ShotWindow) -> NSBitmapImageRep? {
    guard let view = window.contentView else { return nil }
    view.layoutSubtreeIfNeeded()
    // A scroll bar fades by the clock.
    hideScrollers(in: view)
    let scale = Int(window.scale)
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale, pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    rep.size = view.bounds.size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
  }

  private static func hideScrollers(in view: NSView) {
    if let scroller = view as? NSScroller { scroller.isHidden = true }
    for child in view.subviews { hideScrollers(in: child) }
  }

  /// Waits until the panel has stopped changing, then writes the picture and its lines.
  private static func shoot(_ window: ShotWindow, _ name: String, _ out: URL) {
    var last: Data?
    var picture: NSBitmapImageRep?
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      Snapshot.spin(0.12)
      picture = bitmap(window)
      let pixels = picture.flatMap { rep in rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * rep.pixelsHigh) } }
      if pixels != nil, pixels == last { break }
      last = pixels
    }
    let said = spoken(window)
    if !said.lines.contains(where: { $0.contains("Mark done") || $0.contains("Mark not done") }) { problem("\(name): no card in the accessibility tree") }
    guard Date() < deadline, let png = picture?.representation(using: .png, properties: [:]) else { return problem("\(name): the panel never settled") }
    do {
      try png.write(to: out.appendingPathComponent(name + ".png"))
      try (said.lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
      written += 1
    } catch {
      problem("\(name): \(error)")
    }
    recorded.append("\(name)\tseparate texts in the accessibility tree\t\(said.texts)")
  }

  private static func problem(_ text: String) {
    problems += 1
    print("PROBLEM \(text)")
  }

  /// A line for each element that has something to say, in the tree's order, first of all whether Expand is there. The
  /// texts inside the cards are only counted.
  private static func spoken(_ window: NSWindow) -> (lines: [String], texts: Int) {
    var lines: [String] = []
    var (texts, expand, collapse) = (0, 0, 0)
    // Holds the elements, so an address is never used again while the tree is walked.
    var seen: [ObjectIdentifier: AnyObject] = [:]
    @MainActor func string(_ element: AnyObject, _ key: String) -> String {
      guard let object = element as? NSObject, object.responds(to: NSSelectorFromString(key)) else { return "" }
      return (object.value(forKey: key) as? String) ?? ""
    }
    @MainActor func isSelected(_ element: AnyObject) -> Bool {
      guard let object = element as? NSObject, object.responds(to: NSSelectorFromString("isAccessibilitySelected")) else { return false }
      return (object.value(forKey: "accessibilitySelected") as? Bool) == true
    }
    @MainActor func walk(_ element: AnyObject) {
      guard seen.updateValue(element, forKey: ObjectIdentifier(element)) == nil else { return }
      let role = (element.accessibilityRole?() ?? nil)?.rawValue ?? ""
      let said = [
        string(element, "accessibilityIdentifier"), string(element, "accessibilityLabel"), string(element, "accessibilityTitle"),
        string(element, "accessibilityValue"),
      ]
      if role == "AXStaticText" {
        texts += 1
      } else if said.contains(where: { !$0.isEmpty }) {
        if said.contains("Expand") { expand += 1 }
        if said.contains("Collapse") { collapse += 1 }
        let selected = isSelected(element)
        lines.append("\(role)\t" + said.map(\.debugDescription).joined(separator: "\t") + (selected ? "\tselected" : ""))
      }
      for child in ((element as? NSView)?.subviews ?? []) as [AnyObject] + ((element.accessibilityChildren?() ?? nil) ?? []).map({ $0 as AnyObject }) { walk(child) }
    }
    if let content = window.contentView { walk(content) }
    let list = window.contentView.flatMap { scrollView(in: $0) }
    let place = "list height \(list?.documentView?.frame.height ?? -1), scrolled to \(list?.contentView.bounds.minY ?? -1)"
    return ([place, "Expand buttons: \(expand), Collapse buttons: \(collapse)"] + lines, texts)
  }

  private static func scrollView(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
    for child in view.subviews { if let found = scrollView(in: child) { return found } }
    return nil
  }

  // MARK: Scenes with steps

  /// Pictures and files above long and short text. The thumbnails load on their own time, so the panel waits for them.
  private static func attachments(_ dir: URL, _ out: URL) {
    let model = makeModel([], in: dir)
    let folder = model.store.attachments
    // Names of their own: .image would put the time in them, and a card shows and speaks a file's name.
    guard let picture = try? folder.add(.data(SampleImages.window(.systemTeal, .systemIndigo), name: "shot.png")),
      let file = try? folder.add(.data(SampleImages.pdf(), name: "Report.pdf")), let missing = Attachment(name: "missing.png")
    else { return problem("attachments: the files could not be made") }
    let long = lines(100) { "- item \($0)" }
    model.store.update { board in
      let section = board.sections[board.sections.count - 1].id
      for text in [
        Attachments.append([picture], to: long), Attachments.append([picture, file, missing], to: "Short"), Attachments.append([missing], to: long),
        "Above\n\n" + picture.markdown + "\n\n" + long, Attachments.append([file], to: tallNothing + "\n\nWords"), Attachments.append([picture], to: ""),
      ] { board.add(text, to: section) }
    }
    for dark in [false, true] {
      for scale in [1, 2] {
        for width in widths {
          let window = open(model, width: width.points, dark: dark, scale: scale)
          Snapshot.spin(0.8)
          shoot(window, "attachments-\(dark ? "dark" : "light")-\(scale)x-\(width.name)", out)
          window.orderOut(nil)
        }
      }
    }
  }

  /// One panel that stays up while its cards change under it.
  private static func changes(_ dir: URL, _ out: URL) {
    let long = lines(100) { "- item \($0)" }
    let model = makeModel([long, "A short note", "名前は神田 and " + lines(50) { "line \($0)" }], in: dir)
    let store = model.store
    let ids = model.board.allNotes.map(\.id)
    let window = open(model, width: 340, dark: false, scale: 2)
    var count = 0
    func step(_ name: String, _ change: () -> Void) {
      change()
      count += 1
      shoot(window, "changes-" + String(format: "%02d", count) + "-" + name, out)
    }
    // The note's own editor window writes each key through updateText. Every change is a long pause after the one before,
    // so what undo takes back does not depend on how fast a build draws.
    let start = ContinuousClock.now
    func type(_ id: NoteID, _ texts: String...) {
      for text in texts { store.updateText(of: id, to: text, at: start + .seconds(60 * count)) }
    }
    step("start") {}
    step("typed-at-the-start") { type(ids[0], "- n\n" + long, "- ne\n" + long, "- new\n" + long) }
    step("typed-past-the-cut") { type(ids[0], "- new\n" + long + "\n- one more") }
    step("typed-short") { type(ids[0], "- new") }
    step("undone") { store.undo() }
    step("redone") { store.redo() }
    step("undone-again") { store.undo() }
    step("short-made-long") { type(ids[1], paragraphs(60) { "Paragraph \($0)" }) }
    step("one-paragraph") { type(ids[1], lines(60) { "Line \($0)" }) }
    step("attachment-line") { type(ids[1], "[missing.pdf](attachments/missing.pdf)\n\n" + long) }
    // The same characters to Swift, drawn differently: the compatibility form of the first letter of a name.
    step("other-spelling") {
      store.update { board in
        board.setText((board.note(ids[2])?.text ?? "").replacingOccurrences(of: "\u{795E}", with: "\u{FA19}"), of: ids[2])
        board.setText("Another note changed too", of: ids[1])
      }
    }
    step("expanded") { model.perform(.expand, on: [ids[0]]) }
    step("scrolled-while-expanded") {
      if let list = window.contentView.flatMap { scrollView(in: $0) } {
        list.contentView.scroll(to: NSPoint(x: 0, y: 700))
        list.reflectScrolledClipView(list.contentView)
      }
    }
    step("selected-another-while-expanded") { model.click(ids[1], modifiers: []) }
    step("scrolled-back") {
      if let list = window.contentView.flatMap { scrollView(in: $0) } {
        list.contentView.scroll(to: .zero)
        list.reflectScrolledClipView(list.contentView)
      }
    }
    step("typed-while-expanded") { type(ids[0], "- newer\n" + long) }
    step("shortened-while-expanded") { type(ids[0], "- only this") }
    step("collapsed-short") { model.perform(.expand, on: [ids[0]]) }
    step("long-again") { type(ids[0], long) }
    step("expanded-again") { model.perform(.expand, on: [ids[0]]) }
    step("collapsed-long") { model.perform(.expand, on: [ids[0]]) }
    step("selected") { model.click(ids[0], modifiers: []) }
    step("done") { model.perform(.toggleDone, on: [ids[0]]) }
    step("narrowest") { window.setContentSize(NSSize(width: 280, height: height)) }
    step("wide") { window.setContentSize(NSSize(width: 1200, height: height)) }
    step("usual") { window.setContentSize(NSSize(width: 340, height: height)) }
    step("editing") { model.perform(.edit, on: [ids[2]]) }
    step("edited-in-place") {
      model.perform(.edit, on: [ids[2]])
      model.state.editDraft = "Edited in place\n\n" + long
      model.setFocus(.list)
    }
    step("edited-outside") {
      store.flush()
      let marker = "changed by another app"
      let text = ((try? String(contentsOf: store.fileURL, encoding: .utf8)) ?? "").replacingOccurrences(of: "- item 1\n", with: "- \(marker)\n")
      try? text.write(to: store.fileURL, atomically: true, encoding: .utf8)
      let deadline = Date().addingTimeInterval(5)
      while !store.board.allNotes.contains(where: { $0.text.contains(marker) }), Date() < deadline { Snapshot.spin(0.05) }
      if Date() >= deadline { problem("changes: the outside edit never arrived") }
    }
    window.orderOut(nil)
  }

  // MARK: Times, recorded only

  /// Main-thread time to show a panel with one 50,000-character card, to expand that card, to select it while expanded
  /// and to collapse it. Each includes laying out, drawing once and 20 ms in which the run loop may have been idle.
  private static func times(_ dir: URL) {
    for (name, text) in shapes(50_000) {
      let model = makeModel([text] + (1...11).map { "card \($0)" }, in: dir)
      let ids = model.board.allNotes.map(\.id)
      var window: ShotWindow?
      func time(_ step: String, _ action: () -> Void) {
        let start = DispatchTime.now().uptimeNanoseconds
        action()
        Snapshot.spin(0.02)
        if let window { _ = bitmap(window) }
        recorded.append("time\t\(name)\t\(step)\t" + String(format: "%.0f ms", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6))
        Snapshot.spin(0.3)
      }
      time("show") { window = open(model, width: 340, dark: false, scale: 1) }
      time("select-collapsed") { model.click(ids[0], modifiers: []) }
      time("expand") { model.perform(.expand, on: [ids[0]]) }
      time("select-another-while-expanded") { model.click(ids[1], modifiers: []) }
      time("collapse") { model.perform(.expand, on: [ids[0]]) }
      window?.orderOut(nil)
    }
  }
}
