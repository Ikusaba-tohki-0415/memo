import AppKit
import MemoCore
import SwiftUI

/// Times the real panel and canvas off screen on synthetic notes in a temporary folder. It never activates the app,
/// reads the user's notes or settings, or sends anything. run.sh adds it to a temporary copy of the sources on a
/// GitHub-hosted runner; it is never part of the app.
@MainActor
enum RuntimeBench {
  private static var busyFrom: Double?
  private static var total = 0.0
  private static var longest = 0.0

  private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

  private static func endBusy() {
    guard let from = busyFrom else { return }
    let took = now() - from
    total += took
    longest = max(longest, took)
    busyFrom = nil
  }

  /// Main-thread milliseconds `action` costs: its own time and all the work it leaves for the run loop, until the loop
  /// has been idle for a moment. Core Animation commits as the loop goes to sleep, so the end is read after that.
  private static func busy(_ action: () -> Void) -> (total: Double, longest: Double) {
    (total, longest) = (0, 0)
    let activities: CFRunLoopActivity = [.entry, .afterWaiting, .beforeWaiting, .exit]
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, CFIndex.max) { _, activity in
      MainActor.assumeIsolated {
        if activity == .beforeWaiting || activity == .exit { endBusy() } else if busyFrom == nil { busyFrom = now() }
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    busyFrom = now()
    action()
    let limit = now() + 60_000
    while now() < limit {
      let before = total
      RunLoop.main.run(until: Date().addingTimeInterval(0.15))
      if total - before < 3 { break }
    }
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    busyFrom = nil
    return (total, longest)
  }

  private static func line(_ name: String, _ size: String, _ runs: [(total: Double, longest: Double)]) {
    let totals = runs.map(\.total).sorted(), stalls = runs.map(\.longest).sorted()
    print(
      String(
        format: "%@\t%@\truns=%d\tmedian=%.2fms\tmin=%.2f\tmax=%.2f\tlongestStall=%.2fms", name, size, runs.count, totals[totals.count / 2],
        totals[0], totals[totals.count - 1], stalls[stalls.count / 2]))
    fflush(stdout)
  }

  private static func timed(_ body: () -> Void) -> (total: Double, longest: Double) {
    let start = now()
    body()
    let took = now() - start
    return (took, took)
  }

  private static func makeModel(_ texts: [String], in dir: URL) -> PanelModel {
    let folder = dir.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("notes.md")
    let board = Board(sections: [MemoCore.Section(title: "Bench", notes: texts.map { Note(text: $0) })])
    try? MarkdownFile.serialize(board).write(to: file, atomically: true, encoding: .utf8)
    return PanelModel(store: BoardStore(fileURL: file), prefs: Preferences(defaults: Snapshot.defaults), capturer: Capturer())
  }

  private static func open(_ model: PanelModel) -> (PanelController, (total: Double, longest: Double)) {
    var controller: PanelController?
    let cost = busy {
      let made = PanelController(model: model, remembersFrame: false)
      made.window.setFrame(NSRect(x: -20000, y: -20000, width: 340, height: 700), display: true)
      made.window.orderFrontRegardless()
      controller = made
    }
    return (controller!, cost)
  }

  private static func long(_ shape: String, _ characters: Int) -> String {
    let unit: String =
      switch shape {
      case "list": "- a short item\n"
      case "article": "A paragraph of ordinary words with **bold** and `code`, long enough to wrap onto a few lines of the card.\n\n"
      default: "one paragraph that never breaks and goes on with ordinary words "
      }
    return String(String(repeating: unit, count: characters / unit.count + 1).prefix(characters)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func run() -> Int32 {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("memo-runtime-bench-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let only = ProcessInfo.processInfo.environment["BENCH"] ?? "store,cards,list,canvas,picture"
    print("screen scale \(NSScreen.main?.backingScaleFactor ?? 0), \(NSScreen.screens.count) screens")
    if only.contains("store") { store(dir) }
    if only.contains("cards") { cards(dir) }
    if only.contains("expanded") { expanded(dir) }
    if only.contains("list") { list(dir) }
    if only.contains("canvas") { canvas() }
    if only.contains("picture") { picture(dir) }
    return 0
  }

  /// The notes file without any window: opening it, one edit with its save, a save with nothing to do, and merging notes.
  private static func store(_ dir: URL) {
    func texts(_ count: Int) -> [String] {
      (0..<count).map { index in
        switch index % 4 {
        case 0: "Note \(index) a short line with **bold** and `code`"
        case 1: "メモ \(index) 日本語の短い文章です。会議の要点を残す。"
        case 2: "List \(index)\n- first item with some words\n- second item with some words\n  - nested child\n\nA closing paragraph."
        default: "Code \(index)\n```\nlet value = compute(\(index))\n```\n終わり"
        }
      }
    }
    for count in [200, 2_000, 10_000] {
      let store = makeModel(texts(count), in: dir).store
      let (url, id) = (store.fileURL, store.board.allNotes[count / 2].id)
      line("store-open", "notes=\(count)", (0..<3).map { _ in timed { _ = BoardStore(fileURL: url) } })
      line("store-edit-save", "notes=\(count)", (0..<5).map { round in timed { store.updateText(of: id, to: "edited \(round)"); store.flush() } })
      line("store-save-unchanged", "notes=\(count)", (0..<5).map { _ in timed { store.flush() } })
    }
    // The sync a file watcher starts when the file was written but says the same, as after each of MEMO's own saves.
    for count in [200, 2_000, 10_000] {
      let store = makeModel(texts(count), in: dir).store
      let id = store.board.allNotes[0].id
      store.updateText(of: id, to: "saved once")
      store.flush()
      _ = busy {}
      let same = (try? Data(contentsOf: store.fileURL)) ?? Data()
      line("sync-unchanged", "notes=\(count)", (0..<5).map { _ in busy { try? same.write(to: store.fileURL) } })
      line("sync-idle-loop", "notes=\(count)", (0..<5).map { _ in busy {} })
    }
    for count in [100, 200, 400, 800] {
      let store = makeModel(texts(count), in: dir).store
      line("store-merge-notes", "notes=\(count)", [timed { store.update { _ = $0.merge(Set($0.allNotes.map(\.id))) } }])
    }
  }

  /// One long collapsed card among eleven short ones: showing the panel, then selecting the long card and leaving it.
  private static func cards(_ dir: URL) {
    for shape in ["list", "article", "paragraph"] {
      for size in [500, 5_000, 50_000] {
        let model = makeModel([long(shape, size)] + (1...11).map { "card \($0)" }, in: dir)
        let (controller, shown) = open(model)
        line("card-show-\(shape)", "chars=\(size)", [shown])
        let ids = model.board.allNotes.map(\.id)
        var select: [(total: Double, longest: Double)] = [], other: [(total: Double, longest: Double)] = []
        for _ in 0..<(size > 5_000 ? 3 : 5) {
          select.append(busy { model.click(ids[0], modifiers: []) })
          _ = busy { model.click(ids[1], modifiers: []) }
          other.append(busy { model.click(ids[2], modifiers: []) })
        }
        line("card-select-\(shape)", "chars=\(size)", select)
        line("card-select-short-\(shape)", "chars=\(size)", other)
        controller.window.orderOut(nil)
      }
    }
  }

  /// One long card among eleven short ones, expanded: each round on a panel of its own, so no layout is left over from
  /// the round before. Only the main thread's work is timed, with no picture taken.
  private static func expanded(_ dir: URL) {
    for (shape, size) in [("list", 5_000), ("list", 50_000), ("article", 50_000), ("paragraph", 50_000)] {
      var times: [String: [(total: Double, longest: Double)]] = [:]
      let steps = ["show", "expand", "select-another", "select-itself", "scroll", "collapse", "expand-again"]
      for _ in 0..<3 {
        let model = makeModel([long(shape, size)] + (1...11).map { "card \($0)" }, in: dir)
        let (controller, shown) = open(model)
        let ids = model.board.allNotes.map(\.id)
        times["show", default: []].append(shown)
        times["expand", default: []].append(busy { model.perform(.expand, on: [ids[0]]) })
        model.click(ids[0], modifiers: [])
        _ = busy {}
        times["select-another", default: []].append(busy { model.click(ids[1], modifiers: []) })
        times["select-itself", default: []].append(busy { model.click(ids[0], modifiers: []) })
        if let scroll = scrollView(in: controller.window.contentView) {
          times["scroll", default: []].append(
            busy {
              scroll.contentView.scroll(to: NSPoint(x: 0, y: 2_000))
              scroll.reflectScrolledClipView(scroll.contentView)
            })
        }
        times["collapse", default: []].append(busy { model.perform(.expand, on: [ids[0]]) })
        times["expand-again", default: []].append(busy { model.perform(.expand, on: [ids[0]]) })
        controller.window.orderOut(nil)
      }
      for step in steps { if let runs = times[step] { line("expanded-\(step)-\(shape)", "chars=\(size)", runs) } }
    }
  }

  private static func scrollView(in view: NSView?) -> NSScrollView? {
    guard let view else { return nil }
    if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
    for child in view.subviews { if let found = scrollView(in: child) { return found } }
    return nil
  }

  /// Short cards only: opening, one composer key, one arrow key, one search key.
  private static func list(_ dir: URL) {
    for count in [200, 2_000, 10_000] {
      let model = makeModel((0..<count).map { "note \($0) with a few words" }, in: dir)
      let (controller, shown) = open(model)
      line("list-show", "notes=\(count)", [shown])
      model.click(model.board.allNotes[0].id, modifiers: [])
      _ = busy {}
      line("list-composer-key", "notes=\(count)", (0..<5).map { _ in busy { model.state.draft += "a" } })
      line("list-arrow", "notes=\(count)", (0..<5).map { _ in busy { model.perform(.moveCursor(1, extend: false)) } })
      line("list-toggle-done", "notes=\(count)", (0..<3).map { _ in busy { model.perform(.note(.toggleDone)) } })
      line("list-search-key", "notes=\(count)", ["n", "no", "note 1"].map { query in busy { model.query = query } })
      line("list-search-clear", "notes=\(count)", [busy { model.query = "" }])
      controller.window.orderOut(nil)
    }
  }

  /// One pointer move of a new stroke over a drawing that already holds `strokes`, drawn at 2x.
  private static func canvas() {
    for picture in [false, true] {
      for strokes in [0, 100, 500, 2_000] {
        let frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
        var target = DrawingTarget.newNote
        if picture, let image = makeImage(5120, 2880), let attachment = Attachment(name: "bench.png") {
          let backdrop = DrawingBackdrop(image: image, dpi: CGSize(width: 144, height: 144), frame: .zero).fitted(in: frame)
          target = .picture(attachment, in: NoteID(), backdrop: backdrop)
        }
        let session = DrawingSession(target: target)
        let view = CanvasView(session: session)
        view.frame = frame
        func at(_ stroke: Int, _ point: Int) -> CGPoint {
          CGPoint(x: 20 + Double((stroke * 37) % 1000) + Double(point) * 3, y: 20 + Double((stroke * 53) % 700) + 20 * sin(Double(point) / 4))
        }
        for stroke in 0..<strokes {
          session.edit { $0.pointerDown(at: at(stroke, 0)) }
          for point in 1..<40 { session.edit { $0.pointerDragged(to: at(stroke, point)) } }
          session.edit { $0.pointerUp(at: at(stroke, 40)) }
        }
        guard
          let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2400, pixelsHigh: 1600, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return print("canvas: no bitmap") }
        rep.size = frame.size
        session.edit { $0.pointerDown(at: CGPoint(x: 100, y: 100)) }
        let moves = (1...7).map { step in
          timed {
            session.edit { $0.pointerDragged(to: CGPoint(x: 100 + Double(step) * 10, y: 100 + Double(step) * 6)) }
            view.cacheDisplay(in: frame, to: rep)
          }
        }
        session.edit { $0.pointerUp(at: CGPoint(x: 180, y: 150)) }
        if strokes >= 500 {
          // Moving the top shape, then the bottom one, which has every other shape over it.
          session.edit { $0.choose(.select) }
          for (name, shape) in [("top", session.editor.shapes.last), ("bottom", session.editor.shapes.first)] {
            guard let shape, case .stroke(let points) = shape.kind, let grab = points.first else { continue }
            session.edit { $0.pointerDown(at: grab) }
            let drags = (1...7).map { step in
              timed {
                session.edit { $0.pointerDragged(to: CGPoint(x: grab.x + Double(step) * 4, y: grab.y + Double(step) * 3)) }
                view.cacheDisplay(in: frame, to: rep)
              }
            }
            session.edit { $0.pointerUp(at: CGPoint(x: grab.x + 28, y: grab.y + 21)) }
            line("canvas-drag-\(name)\(picture ? "-over-5K" : "")", "strokes=\(strokes)", Array(drags.dropFirst(2)))
          }
        }
        // The first move of a gesture settles what was drawn before it, so it is told apart from the rest.
        line("canvas-first-move\(picture ? "-over-5K" : "")", "strokes=\(strokes)", [moves[0]])
        line("canvas-move\(picture ? "-over-5K" : "")", "strokes=\(strokes)", Array(moves.dropFirst()))
      }
    }
  }

  private static func picture(_ dir: URL) {
    guard let image = makeImage(5120, 2880) else { return }
    let url = dir.appendingPathComponent("p.png")
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    line("picture-aspect-first", "5120x2880", [timed { _ = Thumbnails.aspect(of: url) }])
    line("picture-aspect-again", "5120x2880", (0..<5).map { _ in timed { _ = Thumbnails.aspect(of: url) } })
    line("picture-open-for-drawing", "5120x2880", (0..<3).map { _ in timed { _ = DrawingBackdrop(contentsOf: url) } })
  }

  private static func makeImage(_ width: Int, _ height: Int) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    for step in 0..<400 {
      context.setFillColor(CGColor(srgbRed: Double(step % 7) / 7, green: Double(step % 11) / 11, blue: Double(step % 13) / 13, alpha: 1))
      context.fill(CGRect(x: (step * 263) % width, y: (step * 149) % height, width: 300, height: 180))
    }
    return context.makeImage()
  }
}
