import CoreGraphics
import Foundation

public enum DrawingTool: CaseIterable, Sendable {
  case select, pen, text, rectangle, ellipse, arrow, line
}

/// The state of a drawing window: the shapes, the tool and color in hand, what is selected, and what the pointer is
/// doing right now. The window forwards the pointer and keys to it and draws what it holds, so every edit is a
/// plain value change that memo-check can run without a screen.
///
/// A drag is one edit. The shape being drawn is the `draft` until the pointer lets go, a moved shape follows the
/// pointer from where it started, and the undo stack takes one step when the gesture ends.
public struct DrawingEditor: Equatable, Sendable {
  public private(set) var shapes: [DrawingShape] = []
  public private(set) var tool: DrawingTool = .pen
  public var color: DrawingColor = .ink
  public private(set) var selection: ShapeID?
  /// The shape under the pointer while it is down with a drawing tool.
  public private(set) var draft: DrawingShape?
  private var gesture: Gesture?
  private var undoStack: [[DrawingShape]] = []
  private var redoStack: [[DrawingShape]] = []

  private enum Gesture: Equatable, Sendable {
    case drawing(origin: CGPoint)
    /// `before` is every shape as the drag began, which is what undo goes back to and where `grab` was taken.
    case moving(ShapeID, grab: CGPoint, before: [DrawingShape])
  }

  public init() {}

  public var isEmpty: Bool { shapes.isEmpty }
  public var canUndo: Bool { !undoStack.isEmpty && gesture == nil }
  public var canRedo: Bool { !redoStack.isEmpty && gesture == nil }
  public var selected: DrawingShape? { shapes.first { $0.id == selection } }

  /// Shapes in the order they are drawn, the one being drawn last.
  public var visibleShapes: [DrawingShape] { shapes + (draft.map { [$0] } ?? []) }

  /// A tool picked mid-gesture ends the gesture without keeping it. A moved shape goes back where it was.
  public mutating func choose(_ next: DrawingTool) {
    cancelGesture()
    tool = next
    if next != .select { selection = nil }
  }

  // MARK: Pointer

  public mutating func pointerDown(at point: CGPoint) {
    cancelGesture()
    switch tool {
    case .select:
      selection = shape(at: point)
      if let selection { gesture = .moving(selection, grab: point, before: shapes) }
    case .pen:
      draft = DrawingShape(kind: .stroke([point]), color: color)
      gesture = .drawing(origin: point)
    case .line, .arrow, .rectangle, .ellipse:
      draft = DrawingShape(kind: Self.kind(of: tool, from: point, to: point), color: color)
      gesture = .drawing(origin: point)
    case .text:
      selection = nil
    }
  }

  public mutating func pointerDragged(to point: CGPoint) {
    switch gesture {
    case .drawing(let origin)?:
      guard var shape = draft else { return }
      if case .stroke(var points) = shape.kind {
        // Points a hair apart only add noise to the curve.
        if let last = points.last, hypot(point.x - last.x, point.y - last.y) >= Self.smallestStep {
          points.append(point)
          shape.kind = .stroke(points)
        }
      } else {
        shape.kind = Self.kind(of: tool, from: origin, to: point)
      }
      draft = shape
    case .moving(let id, let grab, let before)?:
      guard let original = before.first(where: { $0.id == id }), let index = shapes.firstIndex(where: { $0.id == id }) else { return }
      shapes[index] = original.translated(by: CGVector(dx: point.x - grab.x, dy: point.y - grab.y))
    case nil:
      break
    }
  }

  public mutating func pointerUp(at point: CGPoint) {
    guard gesture != nil else { return }
    pointerDragged(to: point)
    endGesture()
  }

  /// Ends a gesture where the pointer last was, as letting go there would, so Save in the middle of a drag keeps what
  /// the window shows.
  public mutating func endGesture() {
    guard let current = gesture else { return }
    gesture = nil
    switch current {
    case .drawing:
      if let shape = draft, shape.isSubstantial { commit(shapes + [shape], from: shapes) }
      draft = nil
    case .moving(_, _, let before):
      if shapes != before { record(before) }
    }
  }

  // MARK: Edits

  /// Adds text at `point`. Blank text adds nothing. Line endings become newlines and the end of the text loses its
  /// blank space, but the start keeps its spaces, so the text stays where it was typed.
  public mutating func addText(_ text: String, at point: CGPoint) {
    var lines = text.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    while let first = lines.first, first.allSatisfy(\.isWhitespace) { lines.removeFirst() }
    while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
    guard gesture == nil, !lines.isEmpty else { return }
    while lines[lines.count - 1].last?.isWhitespace == true { lines[lines.count - 1].removeLast() }
    commit(shapes + [DrawingShape(kind: .text(lines.joined(separator: "\n"), at: point), color: color)], from: shapes)
  }

  public mutating func deleteSelection() {
    guard gesture == nil, let selection, shapes.contains(where: { $0.id == selection }) else { return }
    commit(shapes.filter { $0.id != selection }, from: shapes)
    self.selection = nil
  }

  public mutating func undo() {
    guard gesture == nil, let previous = undoStack.popLast() else { return }
    redoStack.append(shapes)
    show(previous)
  }

  public mutating func redo() {
    guard gesture == nil, let next = redoStack.popLast() else { return }
    undoStack.append(shapes)
    show(next)
  }

  /// The topmost shape whose ink is within `tolerance` points of `point`.
  public func shape(at point: CGPoint, tolerance: CGFloat = 6) -> ShapeID? {
    shapes.last { $0.distance(to: point) <= tolerance }?.id
  }

  // MARK: Internals

  private static let smallestStep: CGFloat = 1.5

  /// A rectangle and an ellipse are the box between two corners, whichever way it was dragged.
  private static func kind(of tool: DrawingTool, from a: CGPoint, to b: CGPoint) -> DrawingShape.Kind {
    let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    switch tool {
    case .rectangle: return .rectangle(box)
    case .ellipse: return .ellipse(box)
    case .arrow: return .arrow(from: a, to: b)
    default: return .line(from: a, to: b)
    }
  }

  private mutating func cancelGesture() {
    if case .moving(_, _, let before)? = gesture { shapes = before }
    gesture = nil
    draft = nil
  }

  private mutating func commit(_ next: [DrawingShape], from before: [DrawingShape]) {
    shapes = next
    record(before)
  }

  private mutating func record(_ before: [DrawingShape]) {
    undoStack.append(before)
    redoStack.removeAll()
  }

  private mutating func show(_ restored: [DrawingShape]) {
    shapes = restored
    if let selection, !restored.contains(where: { $0.id == selection }) { self.selection = nil }
  }
}
