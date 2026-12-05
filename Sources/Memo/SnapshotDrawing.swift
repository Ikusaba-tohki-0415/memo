import AppKit
import MemoCore
import SwiftUI

/// The drawing feature's screenshots: the real drawing view with a sketch made through the editor, and a panel that
/// holds the sketch as a note.
extension Snapshot {
  /// A login screen, drawn the way a hand would: through the editor's pointer, with no window.
  static func sketch() -> DrawingSession {
    let session = DrawingSession()
    func stroke(_ tool: DrawingTool, _ color: DrawingColor, _ points: [CGPoint]) {
      session.edit { editor in
        editor.choose(tool)
        editor.color = color
        editor.pointerDown(at: points[0])
        for point in points.dropFirst() { editor.pointerDragged(to: point) }
        editor.pointerUp(at: points[points.count - 1])
      }
    }
    func label(_ text: String, at point: CGPoint, _ color: DrawingColor = .ink) {
      session.edit { editor in
        editor.choose(.text)
        editor.color = color
        editor.addText(text, at: point)
      }
    }
    stroke(.rectangle, .ink, [CGPoint(x: 80, y: 60), CGPoint(x: 330, y: 400)])
    stroke(.rectangle, .ink, [CGPoint(x: 110, y: 150), CGPoint(x: 300, y: 190)])
    stroke(.rectangle, .ink, [CGPoint(x: 110, y: 215), CGPoint(x: 300, y: 255)])
    stroke(.line, .red, [CGPoint(x: 110, y: 110), CGPoint(x: 300, y: 110)])
    stroke(.ellipse, .blue, [CGPoint(x: 150, y: 300), CGPoint(x: 260, y: 350)])
    stroke(.arrow, .red, [CGPoint(x: 480, y: 330), CGPoint(x: 305, y: 325)])
    stroke(.pen, .ink, (0...30).map { CGPoint(x: 500 + CGFloat($0) * 6, y: 120 + 30 * sin(CGFloat($0) / 3)) })
    label("Email", at: CGPoint(x: 118, y: 158))
    label("Sign in", at: CGPoint(x: 500, y: 300), .purple)
    session.edit { $0.choose(.pen) }
    return session
  }

  static func drawingStills(out: URL, seed: URL) throws {
    let size = CGSize(width: 900 + 64, height: 588 + 64)
    let stage = Renderer(size: size)
    let session = sketch()
    for dark in [false, true] {
      stage.show(DrawingStill(session: session, dark: dark))
      try stage.png(to: out.appendingPathComponent("drawing-\(dark ? "dark" : "light").png"))
    }

    let (model, _) = try scene(seed: seed) { _ in
      var board = Board(sections: [Section(title: "Ideas")])
      let ideas = board.sections[board.sections.count - 1].id
      board.add("Make the sign-in screen one step shorter.", to: ideas)
      return board
    }
    if let png = DrawingRenderer.pngData(of: session.editor.shapes), let saved = try? model.store.attachments.add(.image(png, title: "Drawing")) {
      model.store.addNote(referencing: [saved], to: model.targetSection.id)
    }
    let panel = Renderer(size: CGSize(width: panelFrame.width + 64, height: panelFrame.height + 64))
    for dark in [false, true] {
      panel.show(PanelOnly(model: model, dark: dark))
      try panel.png(to: out.appendingPathComponent("panel-drawing-\(dark ? "dark" : "light").png"))
    }
  }
}

/// The drawing window as an image: a title bar, then the canvas with its toolbar and buttons.
struct DrawingStill: View {
  let session: DrawingSession
  let dark: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.85)).frame(width: 12, height: 12) }
        Text("Drawing").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 10)
        Spacer()
      }
      .padding(.horizontal, 14)
      .frame(height: 38)
      .background(Color(nsColor: .windowBackgroundColor))
      Divider()
      DrawingView(session: session)
    }
    .frame(width: 900, height: 588)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
    .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
    .environment(\.colorScheme, dark ? .dark : .light)
  }
}
