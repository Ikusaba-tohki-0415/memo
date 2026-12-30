import AppKit
import MemoCore

/// Plays the same drawing on the real canvas and writes what it shows after each step, so two builds can be compared
/// pixel for pixel. Synthetic shapes, off screen, nothing leaves the folder.
@MainActor
enum CanvasShots {
  static func run(_ out: URL) -> Int32 {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for scale in [1, 2] {
      for picture in [false, true] {
        for strokes in [5, 63, 64, 65, 200] { play(strokes, picture: picture, scale: scale, out: out) }
      }
    }
    return 0
  }

  private static func play(_ count: Int, picture: Bool, scale: Int, out: URL) {
    let size = CGSize(width: 700, height: 460)
    var target = DrawingTarget.newNote
    if picture, let image = makeImage(1501, 1003), let attachment = Attachment(name: "shot.png") {
      let backdrop = DrawingBackdrop(image: image, dpi: CGSize(width: 144, height: 144), frame: .zero)
      target = .picture(attachment, in: NoteID(), backdrop: backdrop.fitted(in: CGRect(x: 33, y: 21, width: 611, height: 401)))
    }
    let session = DrawingSession(target: target)
    let window = NSWindow(
      contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    let view = CanvasView(session: session)
    window.contentView = view
    view.frame = CGRect(origin: .zero, size: size)
    var step = 0
    func shot(_ name: String) {
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale, pixelsHigh: Int(view.bounds.height) * scale, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
      else { return }
      rep.size = view.bounds.size
      view.cacheDisplay(in: view.bounds, to: rep)
      step += 1
      let file = "canvas-\(count)-\(picture ? "picture" : "sheet")-\(scale)x-\(String(format: "%02d", step))-\(name).png"
      try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(file))
    }
    func drag(_ points: [CGPoint], midway: String? = nil) {
      session.edit { $0.pointerDown(at: points[0]) }
      for (index, point) in points.dropFirst().enumerated() {
        session.edit { $0.pointerDragged(to: point) }
        if let midway, index == points.count / 2 { shot(midway) }
      }
      session.edit { $0.pointerUp(at: points[points.count - 1]) }
    }
    func wave(_ index: Int) -> [CGPoint] {
      (0..<24).map { point in
        CGPoint(
          x: 12.3 + Double((index * 37) % 560) + Double(point) * 4.7, y: 15.6 + Double((index * 53) % 400) + 14 * sin(Double(point + index) / 3))
      }
    }
    let tools: [DrawingTool] = [.pen, .pen, .line, .arrow, .rectangle, .ellipse, .text]
    for index in 0..<count {
      let tool = tools[index % tools.count]
      session.edit { $0.color = DrawingColor.allCases[index % DrawingColor.allCases.count] }
      session.edit { $0.choose(tool) }
      if tool == .text {
        session.edit { $0.addText("Text \(index) 文字\nsecond", at: wave(index)[0]) }
      } else {
        drag(wave(index))
      }
    }
    shot("drawn")
    session.edit { $0.choose(.pen) }
    drag(wave(301), midway: "stroke-midway")
    shot("stroke-done")
    drag(wave(302))
    shot("another")
    for _ in 0..<3 { session.edit { $0.undo() } }
    shot("undone")
    session.edit { $0.redo() }
    shot("redone")
    session.edit { $0.choose(.select) }
    // Something in the middle of the pile, moved while shapes above it stay above it.
    if let middle = session.editor.shapes.dropFirst(count / 2).first {
      let grab = point(on: middle)
      drag([grab, CGPoint(x: grab.x + 3, y: grab.y + 2), CGPoint(x: grab.x + 40, y: grab.y + 25), CGPoint(x: grab.x + 61.5, y: grab.y + 33.5)], midway: "move-midway")
      shot("moved")
      session.edit { $0.undo() }
      shot("move-undone")
      session.edit { $0.pointerDown(at: grab) }
      session.edit { $0.pointerUp(at: grab) }
      session.edit { $0.deleteSelection() }
      shot("deleted")
    }
    window.setContentSize(CGSize(width: 760, height: 500))
    shot("resized")
    session.edit { $0.choose(.pen) }
    drag(wave(303), midway: "stroke-after-resize")
    shot("end")
  }

  private static func point(on shape: DrawingShape) -> CGPoint {
    switch shape.kind {
    case .stroke(let points): points[points.count / 2]
    case .line(let a, _), .arrow(let a, _): a
    case .rectangle(let rect): CGPoint(x: rect.minX, y: rect.midY)
    case .ellipse(let rect): CGPoint(x: rect.minX, y: rect.midY)
    case .text(_, let at): CGPoint(x: at.x + 4, y: at.y + 6)
    }
  }

  private static func makeImage(_ width: Int, _ height: Int) -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    for step in 0..<300 {
      context.setFillColor(CGColor(srgbRed: Double(step % 7) / 7, green: Double(step % 11) / 11, blue: Double(step % 13) / 13, alpha: 1))
      context.fill(CGRect(x: (step * 263) % width, y: (step * 149) % height, width: 157, height: 83))
    }
    return context.makeImage()
  }
}
