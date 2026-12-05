import AVFoundation
import AppKit
import MemoCore
import SwiftUI
import WebKit

/// Renders screenshots and the demo video from the real panel views and model, without a display or screen recording:
/// `MEMO --render <out-dir> <article.html> <seed.md>`.
@MainActor
enum Snapshot {
  static let stageSize = CGSize(width: 1280, height: 760)
  static let panelFrame = CGRect(x: 914, y: 56, width: 340, height: 600)
  static let browserFrame = CGRect(x: 36, y: 40, width: 852, height: 632)
  static let titleBarHeight: CGFloat = 38

  static func run(_ arguments: [String]) -> Int32 {
    guard arguments.count >= 3 else {
      print("usage: MEMO --render <out-dir> <article.html> <seed.md> [--stills-only]")
      return 2
    }
    let out = URL(fileURLWithPath: arguments[0], isDirectory: true)
    let article = URL(fileURLWithPath: arguments[1])
    let seed = URL(fileURLWithPath: arguments[2])
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    do {
      let page = try Page(url: article)
      try stills(out: out, page: page, seed: seed)
      if !arguments.contains("--stills-only") { try Demo(page: page, seed: seed).record(to: out.appendingPathComponent("demo.mp4")) }
      return 0
    } catch {
      print("render failed: \(error)")
      return 1
    }
  }

  /// A throwaway defaults domain, so rendering never reads or writes the user's settings.
  static let defaults: UserDefaults = {
    let name = "io.github.ikusaba-tohki-0415.memo.render.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    atexit_b { UserDefaults.standard.removePersistentDomain(forName: name) }
    return defaults
  }()

  static func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

  static func scene(seed: URL, mutate: (Board) -> Board = { $0 }) throws -> (PanelModel, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("memo-render-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    atexit_b { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("notes.md")
    let board = mutate(MarkdownFile.parse(try String(contentsOf: seed, encoding: .utf8)))
    try MarkdownFile.serialize(board).write(to: file, atomically: true, encoding: .utf8)
    let model = PanelModel(store: BoardStore(fileURL: file), prefs: Preferences(defaults: defaults), capturer: Capturer())
    if let reading = model.board.sections.last { model.state.target = reading.id }
    return (model, file)
  }

  private static func stills(out: URL, page: Page, seed: URL) throws {
    let article = try page.snapshot()
    let (model, _) = try scene(seed: seed) { board in
      var board = board
      let reading = board.sections[board.sections.count - 1].id
      for text in [
        "**Plain text outlives every app.** A Markdown file written today will still open in thirty years, in tools that do not exist yet.",
        "```\nlet data = Data(markdown.utf8)\ntry data.write(to: notesURL, options: .atomic)\n```",
        "ローカルファーストの道具は、データを自分の手元に置いたまま、どのアプリからでも同じ使い心地を保てる。",
        "When you lift a passage out of a page, three things matter:\n\n- the **emphasis** the author chose\n- inline `code` and links like [CommonMark](https://commonmark.org)\n- nothing else from the page chrome",
        "> A note you cannot find again is just a slower way to forget.",
      ] {
        _ = board.add(text, to: reading)
      }
      return board
    }
    let stage = Renderer(size: stageSize)
    for dark in [false, true] {
      let suffix = dark ? "dark" : "light"
      stage.show(StageView(model: model, article: article, dark: dark, panelVisible: true))
      try stage.png(to: out.appendingPathComponent("hero-\(suffix).png"))
      let panel = Renderer(size: CGSize(width: panelFrame.width + 64, height: panelFrame.height + 64))
      panel.show(PanelOnly(model: model, dark: dark))
      try panel.png(to: out.appendingPathComponent("panel-\(suffix).png"))
    }

    let notes = model.visible.notes.filter { !$0.isDone }
    model.state.selection.select(notes[3].id)
    model.state.selection.extend(to: notes[4].id, in: model.visible)
    let panel = Renderer(size: CGSize(width: panelFrame.width + 64, height: panelFrame.height + 64))
    panel.show(PanelOnly(model: model, dark: false))
    try panel.png(to: out.appendingPathComponent("panel-selection.png"))

    model.state.selection.clear()
    model.state.query = "file"
    panel.show(PanelOnly(model: model, dark: false))
    try panel.png(to: out.appendingPathComponent("panel-search.png"))
    model.state.query = ""

    let (blocks, _) = try scene(seed: seed) { _ in
      var board = Board(sections: [Section(title: "Reading")])
      let reading = board.sections[board.sections.count - 1].id
      for text in [
        "When you lift a passage out of a page, three things matter:\n\n- the **emphasis** the author chose\n- inline `code` and links like [CommonMark](https://commonmark.org)\n- nothing else from the page chrome",
        "> A note you cannot find again is just a slower way to forget.",
        "```\nlet data = Data(markdown.utf8)\ntry data.write(to: notesURL, options: .atomic)\n```",
        "ローカルファーストの道具は、データを自分の手元に置いたまま、どのアプリからでも同じ使い心地を保てる。",
      ] {
        _ = board.add(text, to: reading)
      }
      return board
    }
    blocks.state.expanded = Set(blocks.board.allNotes.filter { $0.text.hasPrefix("When you lift") }.map(\.id))
    panel.show(PanelOnly(model: blocks, dark: false))
    try panel.png(to: out.appendingPathComponent("panel-blocks.png"))

    let attached = try attachmentsScene(seed: seed)
    for dark in [false, true] {
      panel.show(PanelOnly(model: attached, dark: dark))
      try panel.png(to: out.appendingPathComponent("panel-attachments-\(dark ? "dark" : "light").png"))
    }

    let titled = try pictureTitleScene(seed: seed)
    panel.show(PanelOnly(model: titled, dark: false))
    try panel.png(to: out.appendingPathComponent("panel-picture-title.png"))

    try drawingStills(out: out, seed: seed)
    try askStills(out: out)

    let settings = Renderer(size: CGSize(width: 480, height: 480))
    settings.show(
      SettingsView(prefs: model.prefs, fileURL: BoardStore.defaultURL(), keySource: .keychain(APIKey(service: "io.github.ikusaba-tohki-0415.memo.render")))
        .frame(width: 480, height: 480)
        .background(Color(nsColor: .windowBackgroundColor)))
    try settings.png(to: out.appendingPathComponent("settings.png"))

    let onboarding = Renderer(size: CGSize(width: 420, height: 410))
    onboarding.show(
      OnboardingView(modifier: .shift, hotKey: "⌃⌥M", step: OnboardingStep(.needsAccessibility), dismiss: {}).frame(width: 420, height: 410)
        .background(Color(nsColor: .windowBackgroundColor)))
    try onboarding.png(to: out.appendingPathComponent("onboarding.png"))
    print("stills written to \(out.path)")
  }
}

extension Snapshot {
  /// Notes with pictures and files, drawn from files made here, plus one waiting in the composer and one that is missing.
  /// A portrait photo stored turned, as an iPhone stores it, just dropped: its tile stands upright and the composer
  /// offers to title it.
  static func pictureTitleScene(seed: URL) throws -> PanelModel {
    let (model, _) = try scene(seed: seed) { _ in Board(sections: [Section(title: "Trip")]) }
    let upright = SampleImages.window(.systemTeal, .systemIndigo)
    let jpeg = NSMutableData()
    if let source = CGImageSourceCreateWithData(upright as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)
    {
      // Stored a quarter turn off, with the orientation that turns it back, so the photo shows taller than wide.
      CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
      CGImageDestinationFinalize(destination)
    }
    let photo = try model.store.attachments.add(.image(jpeg as Data, title: "Dropped image", ext: "jpg"))
    model.store.update { board in
      let section = board.sections[board.sections.count - 1].id
      board.add("Book the ferry for Saturday", to: section)
    }
    if let note = model.store.addNote(referencing: [photo], to: model.board.sections.last?.id) {
      model.state.titling = Titling(note: note, pictures: [photo], revision: model.store.revision)
    }
    return model
  }

  static func attachmentsScene(seed: URL) throws -> PanelModel {
    let (model, _) = try scene(seed: seed) { _ in Board(sections: [Section(title: "Design review")]) }
    let folder = model.store.attachments
    let settings = try folder.add(.image(SampleImages.window(.systemTeal, .systemIndigo), title: "Screenshot"))
    let list = try folder.add(.image(SampleImages.window(.systemOrange, .systemPink), title: "Screenshot"))
    let detail = try folder.add(.image(SampleImages.window(.systemGreen, .systemBlue), title: "Screenshot"))
    let pdf = try folder.add(.data(SampleImages.pdf(), name: "Quarterly report.pdf"))
    let pending = try folder.add(.image(SampleImages.window(.systemYellow, .systemRed), title: "Screenshot"))
    let missing = Attachment(name: "old-diagram.png")!
    let texts = [
      Attachments.append([settings], to: "The spacing in the header looks off on the settings page."),
      Attachments.append([list, detail, pdf], to: "Compare the list and detail views before Friday."),
      Attachments.append([missing], to: "Moved to another Mac, the diagram has not synced yet."),
    ]
    model.store.update { board in
      let section = board.sections[board.sections.count - 1].id
      for text in texts { board.add(text, to: section) }
    }
    model.state.pending = [pending]
    model.state.draft = "Ask about the empty state"
    return model
  }
}

/// Pictures drawn for the screenshots, so rendering needs no files from the user.
enum SampleImages {
  /// A 4 by 3 lossless WebP of red, green, blue and yellow. ImageIO reads WebP but cannot write it.
  static let webp = Data(base64Encoded: "UklGRjAAAABXRUJQVlA4TCQAAAAvA4AAAB8gEEjaH3qN+RcQFPk/2vwHXyRAIJBoZzDnVhH9jwY=")!

  /// Whether two image files show the same pixels, drawn into sRGB.
  static func samePixels(_ a: Data, _ b: Data) -> Bool {
    func pixels(_ data: Data) -> [UInt8]? {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
      var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
      let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
        guard
          let context = CGContext(
            data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
      }
      return drawn ? bytes + [UInt8(truncatingIfNeeded: image.width), UInt8(truncatingIfNeeded: image.height)] : nil
    }
    guard let first = pixels(a) else { return false }
    return first == pixels(b)
  }

  static func window(_ top: NSColor, _ bottom: NSColor) -> Data {
    let size = NSSize(width: 480, height: 300)
    let image = NSImage(size: size, flipped: false) { rect in
      NSGradient(starting: top.withAlphaComponent(0.55), ending: bottom.withAlphaComponent(0.75))?.draw(in: rect, angle: -45)
      NSColor.white.withAlphaComponent(0.92).setFill()
      NSBezierPath(roundedRect: rect.insetBy(dx: 44, dy: 36), xRadius: 14, yRadius: 14).fill()
      NSColor.black.withAlphaComponent(0.14).setFill()
      for (index, width) in [0.7, 0.5, 0.62].enumerated() {
        NSBezierPath(roundedRect: NSRect(x: 72, y: 196 - CGFloat(index) * 40, width: 336 * width, height: 14), xRadius: 7, yRadius: 7).fill()
      }
      return true
    }
    let tiff = image.tiffRepresentation!
    return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
  }

  static func pdf() -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 200, height: 260)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.setFillColor(NSColor.systemGray.cgColor)
    context.fill(CGRect(x: 20, y: 200, width: 120, height: 10))
    context.endPDFPage()
    context.closePDF()
    return data as Data
  }
}

/// An offscreen window that can become key, so text fields render their focus and caret.
final class RenderWindow: NSWindow {
  override var canBecomeKey: Bool { true }
}

@MainActor
final class Renderer {
  let window: RenderWindow
  let size: CGSize

  init(size: CGSize) {
    self.size = size
    window = RenderWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
  }

  func show<V: View>(_ view: V, settle: Double = 0.35) {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.sizingOptions = []
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    window.makeKey()
    host.layoutSubtreeIfNeeded()
    Snapshot.spin(settle)
  }

  func update() { Snapshot.spin(0) }

  func bitmap() -> NSBitmapImageRep {
    let view = window.contentView!
    view.layoutSubtreeIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep
  }

  func png(to url: URL) throws {
    try bitmap().representation(using: .png, properties: [:])!.write(to: url)
    print("wrote \(url.lastPathComponent)")
  }
}

extension Color {
  static let stageTop = Color(red: 0.95, green: 0.88, blue: 0.83)
  static let stageBottom = Color(red: 0.80, green: 0.84, blue: 0.92)
  static let stageTopDark = Color(red: 0.20, green: 0.17, blue: 0.20)
  static let stageBottomDark = Color(red: 0.10, green: 0.13, blue: 0.20)
}

struct PanelChrome<Content: View>: View {
  let dark: Bool
  var shadow = true
  @ViewBuilder let content: Content

  var body: some View {
    content
      .background(dark ? Color(white: 0.16).opacity(0.97) : Color(white: 0.925).opacity(0.97))
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Color.primary.opacity(dark ? 0.16 : 0.08), lineWidth: 0.5)
      )
      .shadow(color: .black.opacity(shadow ? (dark ? 0.5 : 0.22) : 0), radius: 24, y: 10)
  }
}

struct StageLayers: OptionSet {
  let rawValue: Int
  static let backdrop = StageLayers(rawValue: 1)
  static let panel = StageLayers(rawValue: 2)
  static let panelPlaceholder = StageLayers(rawValue: 4)
  static let overlay = StageLayers(rawValue: 8)
}

struct PanelOnly: View {
  let model: PanelModel
  let dark: Bool

  var body: some View {
    ZStack {
      Color.clear
      PanelChrome(dark: dark) { PanelView(model: model) }
        .frame(width: Snapshot.panelFrame.width, height: Snapshot.panelFrame.height)
    }
    .environment(\.colorScheme, dark ? .dark : .light)
  }
}

struct Caption: Hashable {
  var text: String
  var keys: String = ""
}

struct StageView: View {
  let model: PanelModel
  var article: NSImage?
  var dark = false
  var panelVisible = true
  var caption: Caption?
  var highlights: [CGRect] = []
  var cursor: CGPoint?
  var toast: (text: String, at: CGPoint)?
  var fileText: String?
  var layers: StageLayers = [.backdrop, .panel, .overlay]

  var body: some View {
    ZStack(alignment: .topLeading) {
      if layers.contains(.backdrop) {
        LinearGradient(
          colors: dark ? [.stageTopDark, .stageBottomDark] : [.stageTop, .stageBottom], startPoint: .topLeading,
          endPoint: .bottomTrailing)
        if let article { browser(article) }
      } else {
        Color.clear
      }
      if panelVisible, layers.contains(.panel) {
        PanelChrome(dark: dark) { PanelView(model: model) }
          .frame(width: Snapshot.panelFrame.width, height: Snapshot.panelFrame.height)
          .offset(x: Snapshot.panelFrame.minX, y: Snapshot.panelFrame.minY)
      }
      if panelVisible, layers.contains(.panelPlaceholder) {
        PanelChrome(dark: dark) { Color.clear }
          .frame(width: Snapshot.panelFrame.width, height: Snapshot.panelFrame.height)
          .offset(x: Snapshot.panelFrame.minX, y: Snapshot.panelFrame.minY)
      }
      if layers.contains(.overlay) { overlayLayer }
    }
    .frame(width: Snapshot.stageSize.width, height: Snapshot.stageSize.height, alignment: .topLeading)
    .environment(\.colorScheme, dark ? .dark : .light)
  }

  @ViewBuilder private var overlayLayer: some View {
    ZStack(alignment: .topLeading) {
      Color.clear
      if let fileText { file(fileText) }
      if let toast {
        Text(toast.text)
          .font(.system(size: 13, weight: .medium))
          .padding(.horizontal, 14)
          .padding(.vertical, 7)
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
          .background(Color(white: dark ? 0.2 : 0.97).opacity(0.9), in: RoundedRectangle(cornerRadius: 9))
          .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
          .fixedSize()
          .position(x: toast.at.x, y: toast.at.y + 34)
      }
      if let caption { captionView(caption) }
      if let cursor {
        Image(nsImage: NSCursor.arrow.image)
          .offset(x: cursor.x - NSCursor.arrow.hotSpot.x, y: cursor.y - NSCursor.arrow.hotSpot.y)
      }
    }
    .frame(width: Snapshot.stageSize.width, height: Snapshot.stageSize.height, alignment: .topLeading)
  }

  private func browser(_ image: NSImage) -> some View {
    let frame = Snapshot.browserFrame
    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) {
          Circle().fill($0).frame(width: 12, height: 12)
        }
        Spacer()
        Text("Keep your notes in a file you own")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Color(white: 0.3))
        Spacer()
        Color.clear.frame(width: 52, height: 1)
      }
      .padding(.horizontal, 14)
      .frame(height: Snapshot.titleBarHeight)
      .background(Color(white: 0.965))
      ZStack(alignment: .topLeading) {
        Image(nsImage: image).resizable().frame(width: frame.width, height: frame.height - Snapshot.titleBarHeight)
        ForEach(Array(highlights.enumerated()), id: \.offset) { _, rect in
          Rectangle()
            .fill(Color(red: 0.96, green: 0.80, blue: 0.70))
            .blendMode(.multiply)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
        }
      }
      .frame(width: frame.width, height: frame.height - Snapshot.titleBarHeight, alignment: .topLeading)
      .clipped()
    }
    .frame(width: frame.width, height: frame.height)
    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
    .shadow(color: .black.opacity(0.2), radius: 28, y: 12)
    .environment(\.colorScheme, .light)
    .offset(x: frame.minX, y: frame.minY)
  }

  private func file(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("~/Library/Application Support/MEMO/notes.md")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary)
        Spacer()
      }
      .padding(.horizontal, 16)
      .frame(height: 34)
      .background(Color(white: 0.95))
      Text(text)
        .font(.system(size: 12.5, design: .monospaced))
        .lineSpacing(3)
        .foregroundStyle(Color(white: 0.15))
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white)
    }
    .frame(width: 760, height: 560)
    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    .shadow(color: .black.opacity(0.25), radius: 30, y: 14)
    .environment(\.colorScheme, .light)
    .offset(x: 110, y: 90)
    .transition(.opacity)
  }

  private func captionView(_ caption: Caption) -> some View {
    HStack(spacing: 14) {
      Text(caption.text)
        .font(.system(size: 19, weight: .semibold))
        .foregroundStyle(.white)
      if !caption.keys.isEmpty {
        Text(caption.keys)
          .font(.system(size: 17, weight: .semibold, design: .rounded))
          .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.66))
      }
    }
    .padding(.horizontal, 26)
    .frame(height: 54)
    .background(Color.black.opacity(0.72), in: Capsule())
    .frame(width: Snapshot.stageSize.width)
    .offset(y: Snapshot.stageSize.height - 74)
    .id(caption)
    .transition(.opacity)
  }
}

/// The demo article, loaded in WebKit so selections are real DOM ranges and captures go through the real converter.
@MainActor
final class Page: NSObject, WKNavigationDelegate {
  let view: WKWebView
  private var loaded = false

  var contentSize: CGSize {
    CGSize(width: Snapshot.browserFrame.width, height: Snapshot.browserFrame.height - Snapshot.titleBarHeight)
  }

  init(url: URL) throws {
    view = WKWebView(frame: .zero)
    super.init()
    view.frame = NSRect(origin: .zero, size: contentSize)
    view.navigationDelegate = self
    let window = NSWindow(
      contentRect: NSRect(x: -30000, y: -30000, width: contentSize.width, height: contentSize.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    let deadline = Date().addingTimeInterval(10)
    while !loaded, Date() < deadline { Snapshot.spin(0.05) }
    guard loaded else { throw RenderError("article did not load") }
    Snapshot.spin(0.3)
  }

  nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    MainActor.assumeIsolated { loaded = true }
  }

  func snapshot() throws -> NSImage {
    var image: NSImage?
    var failure: Error?
    let config = WKSnapshotConfiguration()
    config.rect = CGRect(origin: .zero, size: contentSize)
    view.takeSnapshot(with: config) { result, error in
      image = result
      failure = error
    }
    let deadline = Date().addingTimeInterval(10)
    while image == nil, failure == nil, Date() < deadline { Snapshot.spin(0.05) }
    guard let image else { throw failure ?? RenderError("snapshot timed out") }
    return image
  }

  struct Selection {
    var html: String
    var plain: String
    var rects: [CGRect]
  }

  /// Selects from the start of the element `id` through the end of `through`, or the whole element.
  func select(_ id: String, through: String?) throws -> Selection {
    let script = """
      (() => {
        const root = document.getElementById(\(literal(id)));
        const range = document.createRange();
        range.selectNode(root);
        const target = \(through.map(literal) ?? "null");
        if (target) {
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          while (walker.nextNode()) {
            const i = walker.currentNode.data.indexOf(target);
            if (i >= 0) { range.setStart(root, 0); range.setEnd(walker.currentNode, i + target.length); break; }
          }
        }
        const box = document.createElement('div');
        box.appendChild(range.cloneContents());
        const rects = Array.from(range.getClientRects()).filter(r => r.width > 1)
          .map(r => [r.left, r.top, r.width, r.height]);
        return JSON.stringify({ html: box.innerHTML, plain: range.toString(), rects });
      })()
      """
    var result: Any?
    var failure: Error?
    view.evaluateJavaScript(script) { value, error in
      result = value
      failure = error
    }
    let deadline = Date().addingTimeInterval(10)
    while result == nil, failure == nil, Date() < deadline { Snapshot.spin(0.02) }
    guard let json = result as? String, let data = json.data(using: .utf8),
      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let html = object["html"] as? String, let plain = object["plain"] as? String,
      let rects = object["rects"] as? [[Double]]
    else { throw failure ?? RenderError("selection script failed for #\(id)") }
    return Selection(
      html: "<html><body>\(html)</body></html>", plain: plain,
      rects: Self.lines(rects.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }))
  }

  /// Inline boxes on one line come back separately; one highlight per line reads like a real selection.
  private static func lines(_ rects: [CGRect]) -> [CGRect] {
    var lines: [CGRect] = []
    for rect in rects.sorted(by: { ($0.midY, $0.minX) < ($1.midY, $1.minX) }) {
      if let last = lines.last, abs(last.midY - rect.midY) < rect.height / 2 {
        lines[lines.count - 1] = last.union(rect)
      } else {
        lines.append(rect)
      }
    }
    return lines
  }

  private func literal(_ s: String) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description
  }
}

struct RenderError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}
