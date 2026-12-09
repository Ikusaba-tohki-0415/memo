import AppKit
import MemoCore
import Observation
import SwiftUI

/// What a drawing window is for: a sketch that becomes a note of its own, or a picture in a note drawn on, whose edit
/// takes the picture's place in that note.
enum DrawingTarget {
  case newNote
  case picture(Attachment, in: NoteID, backdrop: DrawingBackdrop)

  var title: String {
    switch self {
    case .newNote: "Drawing"
    case .picture(let attachment, _, _): "Edit \(attachment.label)"
    }
  }

  var backdrop: DrawingBackdrop? {
    switch self {
    case .newNote: nil
    case .picture(_, _, let backdrop): backdrop
    }
  }

  /// The picture to save, or nil when nothing is drawn.
  func png(of shapes: [DrawingShape]) -> Data? {
    switch self {
    case .newNote: DrawingRenderer.pngData(of: shapes)
    case .picture(_, _, let backdrop): shapes.isEmpty ? nil : DrawingRenderer.pngData(of: shapes, over: backdrop)
    }
  }
}

/// What one open drawing window holds, shared by its canvas and its toolbar. The editor does the drawing; the
/// callbacks are how the canvas, the toolbar and the window controller reach each other.
@MainActor @Observable
final class DrawingSession {
  let target: DrawingTarget
  private(set) var editor = DrawingEditor()
  /// A save is under way: a second press of Save does nothing, and nothing changes the drawing, which is what the
  /// window shows and what it saves.
  var isSaving = false
  /// Text is being typed and is not a shape yet, so there is something to save though the editor is empty.
  var hasTypedText = false
  /// Set by the canvas, which redraws whenever the editor changes.
  @ObservationIgnored var redraw: () -> Void = {}
  /// Set by the canvas: turns text being typed into a shape.
  @ObservationIgnored var finishTyping: () -> Void = {}
  /// Set by the canvas: takes the keyboard back after a click on the toolbar, which can leave it with the toolbar.
  @ObservationIgnored var focusCanvas: () -> Void = {}
  /// Set by the controller.
  @ObservationIgnored var save: (_ copyToClipboard: Bool) -> Void = { _ in }
  @ObservationIgnored var close: () -> Void = {}

  init(target: DrawingTarget = .newNote) { self.target = target }

  func edit(_ change: (inout DrawingEditor) -> Void) {
    guard !isSaving else { return }
    change(&editor)
    redraw()
  }

  /// A toolbar choice ends any text being typed first, so the text lands with the color and tool it was typed in.
  func choose(_ tool: DrawingTool) {
    finishTyping()
    edit { $0.choose(tool) }
    focusCanvas()
  }

  func choose(_ color: DrawingColor) {
    finishTyping()
    edit { $0.color = color }
    focusCanvas()
  }

  /// Text being typed becomes a shape first, so one press takes the text back out and redo puts it back.
  func undo() {
    finishTyping()
    edit { $0.undo() }
    focusCanvas()
  }

  func redo() {
    finishTyping()
    edit { $0.redo() }
    focusCanvas()
  }
}

extension DrawingColor {
  var nsColor: NSColor { NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1) }
  var swiftUI: Color { Color(nsColor: nsColor) }
}

extension DrawingTool {
  var title: String {
    switch self {
    case .select: "Select"
    case .pen: "Pen"
    case .text: "Text"
    case .rectangle: "Rectangle"
    case .ellipse: "Ellipse"
    case .arrow: "Arrow"
    case .line: "Line"
    }
  }

  var symbol: String {
    switch self {
    case .select: "cursorarrow"
    case .pen: "pencil.tip"
    case .text: "textformat"
    case .rectangle: "rectangle"
    case .ellipse: "circle"
    case .arrow: "arrow.up.right"
    case .line: "line.diagonal"
    }
  }

  /// The key that picks it while the canvas has the keyboard.
  var key: Character {
    switch self {
    case .select: "v"
    case .pen: "p"
    case .text: "t"
    case .rectangle: "r"
    case .ellipse: "e"
    case .arrow: "a"
    case .line: "l"
    }
  }
}
