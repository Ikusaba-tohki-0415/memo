import CoreGraphics
import CoreText
import Foundation

/// What a drawing is made of. Coordinates are points with the origin at the top left and y growing downward, which
/// is how a flipped view reports the pointer, so the canvas and the saved picture use the same numbers.
public struct ShapeID: Hashable, Sendable {
  public let raw: UUID
  public init() { raw = UUID() }
}

/// A closed set, so a shape can never hold a color the toolbar does not offer.
public enum DrawingColor: CaseIterable, Sendable {
  case ink, red, orange, green, blue, purple

  public var rgb: (red: Double, green: Double, blue: Double) {
    switch self {
    case .ink: (0.10, 0.10, 0.12)
    case .red: (0.90, 0.22, 0.20)
    case .orange: (0.96, 0.55, 0.13)
    case .green: (0.18, 0.66, 0.36)
    case .blue: (0.16, 0.45, 0.93)
    case .purple: (0.58, 0.34, 0.85)
    }
  }

  public var name: String {
    switch self {
    case .ink: "Black"
    case .red: "Red"
    case .orange: "Orange"
    case .green: "Green"
    case .blue: "Blue"
    case .purple: "Purple"
    }
  }
}

public enum DrawingStyle {
  /// Every line, outline and arrow is this thick.
  public static let lineWidth: CGFloat = 3
  public static let fontSize: CGFloat = 20
  /// An arrow's head is this long, or less on a short arrow.
  public static let arrowHeadLength: CGFloat = 16
  /// Where the head's two barbs sit, each this far from the shaft, in radians.
  public static let arrowHeadAngle: CGFloat = 0.5
}

public struct DrawingShape: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Freehand points, drawn as a smooth curve through them. One point is a dot.
    case stroke([CGPoint])
    case line(from: CGPoint, to: CGPoint)
    case arrow(from: CGPoint, to: CGPoint)
    /// Outlines only. The rectangle has a positive size.
    case rectangle(CGRect)
    case ellipse(CGRect)
    /// `at` is the top left of the first line. Lines are separated by newlines.
    case text(String, at: CGPoint)
  }

  public let id: ShapeID
  public var kind: Kind
  public var color: DrawingColor

  public init(id: ShapeID = ShapeID(), kind: Kind, color: DrawingColor = .ink) {
    self.id = id
    self.kind = kind
    self.color = color
  }

  /// Whether it is worth keeping. A click that barely moved leaves a zero-size box or a line of no length, which
  /// is no drawing at all. A freehand stroke always counts, since one point is a dot.
  public var isSubstantial: Bool {
    switch kind {
    case .stroke, .text: true
    case .line(let a, let b), .arrow(let a, let b): hypot(b.x - a.x, b.y - a.y) >= Self.smallestSize
    case .rectangle(let rect), .ellipse(let rect): max(rect.width, rect.height) >= Self.smallestSize
    }
  }

  private static let smallestSize: CGFloat = 3

  /// The same shape moved by `delta`.
  public func translated(by delta: CGVector) -> DrawingShape {
    func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + delta.dx, y: point.y + delta.dy) }
    var copy = self
    switch kind {
    case .stroke(let points): copy.kind = .stroke(points.map(moved))
    case .line(let a, let b): copy.kind = .line(from: moved(a), to: moved(b))
    case .arrow(let a, let b): copy.kind = .arrow(from: moved(a), to: moved(b))
    case .rectangle(let rect): copy.kind = .rectangle(rect.offsetBy(dx: delta.dx, dy: delta.dy))
    case .ellipse(let rect): copy.kind = .ellipse(rect.offsetBy(dx: delta.dx, dy: delta.dy))
    case .text(let string, let point): copy.kind = .text(string, at: moved(point))
    }
    return copy
  }

  /// The box the shape's ink fills, line width and an arrow's head included.
  public var bounds: CGRect {
    let half = DrawingStyle.lineWidth / 2
    switch kind {
    case .stroke(let points):
      guard let first = points.first else { return .null }
      let xs = points.map(\.x)
      let ys = points.map(\.y)
      return CGRect(x: xs.min() ?? first.x, y: ys.min() ?? first.y, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
        .insetBy(dx: -half, dy: -half)
    case .line(let a, let b):
      return Self.box(a, b).insetBy(dx: -half, dy: -half)
    case .arrow(let a, let b):
      let reach = DrawingStyle.arrowHeadLength + half
      return Self.box(a, b).insetBy(dx: -reach, dy: -reach)
    case .rectangle(let rect), .ellipse(let rect):
      return rect.insetBy(dx: -half, dy: -half)
    case .text(let string, let point):
      return CGRect(origin: point, size: DrawingText.size(of: string))
    }
  }

  /// How far `point` is from the shape's ink, and zero on it. An outline is reached at its line, not inside it, and
  /// text anywhere in its box.
  public func distance(to point: CGPoint) -> CGFloat {
    let half = DrawingStyle.lineWidth / 2
    let outline: CGFloat
    switch kind {
    case .stroke(let points):
      guard var previous = points.first else { return .infinity }
      var nearest = Self.distance(from: point, toSegment: (previous, previous))
      for next in points.dropFirst() {
        nearest = min(nearest, Self.distance(from: point, toSegment: (previous, next)))
        previous = next
      }
      outline = nearest
    case .line(let a, let b), .arrow(let a, let b):
      outline = Self.distance(from: point, toSegment: (a, b))
    case .rectangle(let rect):
      outline = Self.distanceToOutline(of: rect, from: point)
    case .ellipse(let rect):
      outline = Self.distanceToOutline(ofEllipseIn: rect, from: point)
    case .text:
      let box = bounds
      return max(0, hypot(max(box.minX - point.x, 0, point.x - box.maxX), max(box.minY - point.y, 0, point.y - box.maxY)))
    }
    return max(0, outline - half)
  }

  private static func box(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
  }

  private static func distance(from point: CGPoint, toSegment segment: (CGPoint, CGPoint)) -> CGFloat {
    let (a, b) = segment
    let (dx, dy) = (b.x - a.x, b.y - a.y)
    let lengthSquared = dx * dx + dy * dy
    guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
    let along = min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared, 0), 1)
    return hypot(point.x - (a.x + along * dx), point.y - (a.y + along * dy))
  }

  private static func distanceToOutline(of rect: CGRect, from point: CGPoint) -> CGFloat {
    let outsideX = max(rect.minX - point.x, 0, point.x - rect.maxX)
    let outsideY = max(rect.minY - point.y, 0, point.y - rect.maxY)
    if outsideX > 0 || outsideY > 0 { return hypot(outsideX, outsideY) }
    return min(point.x - rect.minX, rect.maxX - point.x, point.y - rect.minY, rect.maxY - point.y)
  }

  /// Close to the true distance near the outline, which is all a click needs.
  private static func distanceToOutline(ofEllipseIn rect: CGRect, from point: CGPoint) -> CGFloat {
    let (a, b) = (rect.width / 2, rect.height / 2)
    guard a > 0, b > 0 else { return distance(from: point, toSegment: (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY))) }
    let (dx, dy) = ((point.x - rect.midX) / a, (point.y - rect.midY) / b)
    return abs(hypot(dx, dy) - 1) * min(a, b)
  }
}

/// Text is measured with the same font the canvas and the picture draw it in.
public enum DrawingText {
  public static func font() -> CTFont {
    CTFontCreateUIFontForLanguage(.system, DrawingStyle.fontSize, nil)
      ?? CTFontCreateWithName("Helvetica" as CFString, DrawingStyle.fontSize, nil)
  }

  public static func lines(_ text: String) -> [String] {
    text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  public static var lineHeight: CGFloat {
    let font = font()
    return ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
  }

  public static func line(_ text: String, color: CGColor? = nil) -> CTLine {
    var attributes: [CFString: Any] = [kCTFontAttributeName: font()]
    if let color { attributes[kCTForegroundColorAttributeName] = color }
    return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
  }

  public static func size(of text: String) -> CGSize {
    let lines = lines(text)
    let width = lines.map { CTLineGetTypographicBounds(line($0), nil, nil, nil) }.max() ?? 0
    return CGSize(width: ceil(width), height: lineHeight * CGFloat(lines.count))
  }
}
