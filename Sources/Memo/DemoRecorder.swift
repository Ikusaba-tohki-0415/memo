import AVFoundation
import AppKit
import MemoCore
import Observation
import SwiftUI

@MainActor @Observable
final class StageModel {
  var article: NSImage?
  var panelVisible = false
  var caption: Caption?
  var highlights: [CGRect] = []
  var cursor: CGPoint?
  var toast: (text: String, at: CGPoint)?
  var fileText: String?
}

/// Plays the demo against the real panel model and writes what the panel draws, frame by frame.
@MainActor
final class Demo {
  static let fps = 30.0
  static let outputSize = CGSize(width: 1920, height: 1140)

  private let page: Page
  private let model: PanelModel
  private let notesFile: URL
  private let stage = StageModel()
  private let backdrop = Renderer(size: Snapshot.stageSize)
  private let overlay = Renderer(size: Snapshot.stageSize)
  private let panel = Renderer(size: Snapshot.panelFrame.size)
  private var backdropKey: String?
  private var backdropImage: CGImage?
  private var overlayKey: String?
  private var overlayImage: CGImage?
  private var overlayAge = 0
  private var panelAlpha = 0.0
  private let cursorImage = NSCursor.arrow.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
  private var writer: AVAssetWriter!
  private var input: AVAssetWriterInput!
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor!
  private var frames = 0
  private var start = Date()

  init(page: Page, seed: URL) throws {
    self.page = page
    (model, notesFile) = try Snapshot.scene(seed: seed)
  }

  func record(to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Self.outputSize.width,
        AVVideoHeightKey: Self.outputSize.height,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000],
      ])
    input.expectsMediaDataInRealTime = false
    adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: Self.outputSize.width,
        kCVPixelBufferHeightKey as String: Self.outputSize.height,
      ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)

    stage.article = try page.snapshot()
    stage.cursor = CGPoint(x: 640, y: 520)
    panel.show(PanelChrome(dark: false, shadow: false) { PanelView(model: model) })
    start = Date()
    try play()

    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    guard writer.status == .completed else { throw writer.error ?? RenderError("video writer failed") }
    print("wrote \(url.lastPathComponent): \(frames) frames, \(String(format: "%.1f", Double(frames) / Self.fps))s")
  }

  private func play() throws {
    say("MEMO keeps what you read, one gesture away")
    hold(2.6)

    say("Select text in any app")
    try capture("p1", through: "make.", caption: Caption(text: "Tap Shift twice", keys: "⇧ ⇧"))
    hold(1.4)

    say("Formatting stays Markdown")
    try capture("p2", through: "forgetting", caption: Caption(text: "Bold, italics and links come along", keys: "⇧ ⇧"))
    hold(1.2)

    say("Code too")
    try capture("c1", through: nil, caption: Caption(text: "Code keeps its line breaks", keys: "⇧ ⇧"))
    hold(1.4)

    say("Any language")
    try capture("p4", through: nil, caption: Caption(text: "日本語もそのまま", keys: "⇧ ⇧"))
    hold(1.4)

    say("Press both Shifts and just type", keys: "⇧ + ⇧")
    glide(to: CGPoint(x: Snapshot.panelFrame.midX + 40, y: Snapshot.panelFrame.maxY + 40), duration: 0.6)
    model.setFocus(.composer)
    hold(0.5)
    type("Ask: what breaks if two Macs edit notes.md at once?")
    hold(0.4)
    model.addFromComposer()
    model.setFocus(.list)
    hold(1.4)

    say("Mark it done", keys: "Space")
    hold(0.5)
    model.perform(.note(.toggleDone))
    hold(1.6)

    say("Search everything", keys: "⌘F")
    model.perform(.find)
    hold(0.4)
    typeQuery("file")
    hold(1.8)
    model.perform(.escape)
    hold(0.8)

    say("Select two notes and merge them", keys: "⇧↓  ⇧⌘M")
    guard let first = model.visible.notes.first(where: { $0.text.hasPrefix("**Undo") }) else {
      throw RenderError("seed note missing")
    }
    model.click(first.id, modifiers: [])
    hold(0.7)
    model.perform(.moveCursor(1, extend: true))
    hold(0.9)
    model.perform(.note(.merge))
    hold(1.8)

    say("Undo anything", keys: "⌘Z")
    hold(0.4)
    model.perform(.undo)
    hold(1.6)

    say("Drag to reorder or move between sections")
    let notes = model.visible.notes
    if let moving = notes.first(where: { $0.text.hasPrefix("Prefer") }),
      let anchor = notes.first(where: { $0.text.hasPrefix("How should") })
    {
      model.click(moving.id, modifiers: [])
      hold(0.5)
      model.state.dropTarget = .before(anchor.id)
      hold(1.0)
      model.state.dropTarget = nil
      model.store.update { $0.move([moving.id], to: .before(anchor.id)) }
      hold(1.6)
    }

    say("Close it, and you are back where you were", keys: "esc")
    hold(0.6)
    stage.panelVisible = false
    hold(1.6)

    model.store.flush()
    say("Everything lives in one Markdown file on your Mac")
    stage.fileText = (try? String(contentsOf: notesFile, encoding: .utf8)) ?? ""
    hold(4.0)
    stage.caption = nil
    hold(0.6)
  }

  private func capture(_ id: String, through: String?, caption: Caption) throws {
    let selection = try page.select(id, through: through)
    guard let first = selection.rects.first, let last = selection.rects.last else { throw RenderError("empty selection") }
    let origin = CGPoint(x: Snapshot.browserFrame.minX, y: Snapshot.browserFrame.minY + Snapshot.titleBarHeight)
    let rects = selection.rects.map { $0.offsetBy(dx: origin.x, dy: origin.y) }
    let from = CGPoint(x: first.minX + origin.x + 1, y: first.midY + origin.y)
    let to = CGPoint(x: last.maxX + origin.x, y: last.midY + origin.y)
    glide(to: from, duration: 0.6)
    hold(0.15)
    animate(duration: 1.0) { t in
      let p = Self.ease(t)
      let point = CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p)
      self.stage.cursor = point
      self.stage.highlights = Self.revealed(rects, upTo: point).map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
    }
    stage.highlights = selection.rects
    hold(0.3)
    stage.caption = caption
    hold(0.5)
    let text = CaptureText.markdown(html: selection.html, plain: selection.plain)
    let target = model.targetSection
    let added = model.store.update { $0.add(text, to: target.id) }
    model.state.query = ""
    stage.panelVisible = true
    _ = model.capturer.settle(.added(added))
    stage.toast = ("Saved to \(target.displayTitle)", to)
    hold(0.9)
    stage.toast = nil
    stage.highlights = []
  }

  private static func revealed(_ lines: [CGRect], upTo point: CGPoint) -> [CGRect] {
    lines.compactMap { line in
      if line.maxY <= point.y - line.height / 2 { return line }
      if line.minY <= point.y, point.y <= line.maxY + line.height / 2 {
        let width = min(max(point.x - line.minX, 0), line.width)
        return width > 0 ? CGRect(x: line.minX, y: line.minY, width: width, height: line.height) : nil
      }
      return nil
    }
  }

  private func say(_ text: String, keys: String = "") {
    stage.caption = Caption(text: text, keys: keys)
  }

  private func type(_ text: String) {
    for ch in text {
      model.state.draft.append(ch)
      hold(0.045 + Double((ch.unicodeScalars.first?.value ?? 0) % 3) * 0.012)
    }
  }

  private func typeQuery(_ text: String) {
    for ch in text {
      model.state.query.append(ch)
      hold(0.11)
    }
  }

  private func glide(to target: CGPoint, duration: Double) {
    let from = stage.cursor ?? target
    animate(duration: duration) { t in
      let p = Self.ease(t)
      self.stage.cursor = CGPoint(x: from.x + (target.x - from.x) * p, y: from.y + (target.y - from.y) * p)
    }
  }

  private static func ease(_ t: Double) -> Double { t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }

  private func animate(duration: Double, _ step: (Double) -> Void) {
    let count = max(Int(duration * Self.fps), 1)
    for i in 1...count {
      step(Double(i) / Double(count))
      frame()
    }
  }

  private func hold(_ seconds: Double) {
    for _ in 0..<max(Int(seconds * Self.fps), 1) { frame() }
  }

  /// SwiftUI animates on the wall clock, so each frame waits for its moment before it is drawn.
  /// Only the panel changes every frame; the backdrop and overlays are redrawn when their content changes.
  private func frame() {
    let due = start.addingTimeInterval(Double(frames) / Self.fps)
    Snapshot.spin(max(due.timeIntervalSinceNow, 0))

    let backKey = "\(stage.highlights)|\(stage.panelVisible)"
    if backKey != backdropKey {
      backdrop.show(
        StageView(
          model: model, article: stage.article, panelVisible: stage.panelVisible, highlights: stage.highlights,
          layers: [.backdrop, .panelPlaceholder]), settle: 0.02)
      backdropImage = backdrop.bitmap().cgImage
      backdropKey = backKey
    }
    let overKey = "\(String(describing: stage.caption))|\(stage.toast?.text ?? "")|\(stage.fileText ?? "")"
    if overKey != overlayKey {
      overlay.show(
        StageView(
          model: model, caption: stage.caption, toast: stage.toast, fileText: stage.fileText, layers: [.overlay]),
        settle: 0.02)
      overlayImage = overlay.bitmap().cgImage
      overlayKey = overKey
      overlayAge = 0
    }
    overlayAge += 1
    panelAlpha = stage.panelVisible ? min(panelAlpha + 1 / 7, 1) : max(panelAlpha - 1 / 7, 0)
    let panelImage = panelAlpha > 0 ? panel.bitmap().cgImage : nil

    while !input.isReadyForMoreMediaData { Snapshot.spin(0.005) }
    guard let pool = adaptor.pixelBufferPool else { return }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    guard let buffer else { return }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard
      let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: Int(Self.outputSize.width),
        height: Int(Self.outputSize.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { return }
    context.interpolationQuality = .high
    let scale = Self.outputSize.width / Snapshot.stageSize.width
    context.scaleBy(x: scale, y: scale)
    let height = Snapshot.stageSize.height
    func draw(_ image: CGImage?, _ rect: CGRect, alpha: Double = 1) {
      guard let image, alpha > 0 else { return }
      context.setAlpha(alpha)
      context.draw(image, in: CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height))
    }
    let full = CGRect(origin: .zero, size: Snapshot.stageSize)
    draw(backdropImage, full)
    draw(panelImage, Snapshot.panelFrame, alpha: panelAlpha)
    draw(overlayImage, full, alpha: min(Double(overlayAge) / 6, 1))
    if let cursor = stage.cursor, let cursorImage {
      let size = NSCursor.arrow.image.size
      let hot = NSCursor.arrow.hotSpot
      draw(cursorImage, CGRect(x: cursor.x - hot.x, y: cursor.y - hot.y, width: size.width, height: size.height))
    }
    adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(Self.fps)))
    frames += 1
  }
}
