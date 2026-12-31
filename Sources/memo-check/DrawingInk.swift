import CoreGraphics
import Foundation
import MemoCore

enum OwnerDrawing {
  static let half = DrawingStyle.lineWidth / 2
  static let pickTolerance: CGFloat = 6
  static let penStep: CGFloat = 1.5
  static let smallestSize: CGFloat = 3
  /// Glyph widths are the font's, which the model cannot know. These brackets, in ems, hold for every character the
  /// generators type: Latin letters, spaces, tabs, a no-break space and kana.
  static let narrowestLetter: CGFloat = 0.15
  static let widestCharacter: CGFloat = 1.5
  static let lineHeight: ClosedRange<CGFloat> = 1...2
}

enum Ink {
  struct Within: CustomStringConvertible {
    let lo: CGFloat
    let hi: CGFloat

    init(_ lo: CGFloat, _ hi: CGFloat) {
      self.lo = lo
      self.hi = hi
    }

    init(_ value: CGFloat) { self.init(value, value) }

    func contains(_ value: CGFloat) -> Bool { lo - 1e-6 <= value && value <= hi + 1e-6 }

    var description: String { lo == hi ? "\(lo)" : "\(lo)...\(hi)" }
  }

  struct Box: CustomStringConvertible {
    let minX: Within
    let minY: Within
    let maxX: Within
    let maxY: Within

    func contains(_ box: CGRect) -> Bool { minX.contains(box.minX) && minY.contains(box.minY) && maxX.contains(box.maxX) && maxY.contains(box.maxY) }

    var description: String { "minX \(minX), minY \(minY), maxX \(maxX), maxY \(maxY)" }
  }

  struct Reach {
    let within: Within
    let exact: Bool
  }

  enum TextMeasure {
    static func lines(_ text: String) -> [Substring] { text.split(separator: "\n", omittingEmptySubsequences: false) }

    static func size(_ text: String) -> (small: CGSize, big: CGSize) {
      let lines = lines(text)
      let em = DrawingStyle.fontSize
      let narrow = lines.map { CGFloat($0.filter { !$0.isWhitespace }.count) }.max() ?? 0
      let wide = lines.map { CGFloat($0.count) }.max() ?? 0
      let count = CGFloat(lines.count)
      return (
        CGSize(width: narrow * OwnerDrawing.narrowestLetter * em, height: count * OwnerDrawing.lineHeight.lowerBound * em),
        CGSize(width: wide * OwnerDrawing.widestCharacter * em + 1, height: count * OwnerDrawing.lineHeight.upperBound * em)
      )
    }
  }

  private static func length(_ dx: CGFloat, _ dy: CGFloat) -> (distance: CGFloat, exact: Bool) {
    (sqrt(dx * dx + dy * dy), dx == 0 || dy == 0)
  }

  static func toSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> (distance: CGFloat, exact: Bool) {
    let (abx, aby) = (b.x - a.x, b.y - a.y)
    let (apx, apy) = (p.x - a.x, p.y - a.y)
    if apx * abx + apy * aby <= 0 { return length(apx, apy) }
    let (bpx, bpy) = (p.x - b.x, p.y - b.y)
    if bpx * abx + bpy * aby >= 0 { return length(bpx, bpy) }
    return (abs(abx * apy - aby * apx) / sqrt(abx * abx + aby * aby), abx == 0 || aby == 0)
  }

  private static func nearest(_ pieces: [(distance: CGFloat, exact: Bool)]) -> (distance: CGFloat, exact: Bool) {
    guard let least = pieces.map(\.distance).min() else { return (.infinity, true) }
    return (least, pieces.allSatisfy { $0.distance > least + 1e-9 || $0.exact })
  }

  static func toEllipse(_ p: CGPoint, in box: CGRect) -> CGFloat {
    let (a, b) = (box.width / 2, box.height / 2)
    func gap(_ t: CGFloat) -> CGFloat { hypot(box.midX + a * cos(t) - p.x, box.midY + b * sin(t) - p.y) }
    let samples = 720
    let step = 2 * CGFloat.pi / CGFloat(samples)
    let start = (0..<samples).map { CGFloat($0) * step }.min { gap($0) < gap($1) } ?? 0
    var (lo, hi) = (start - step, start + step)
    for _ in 0..<80 {
      let (m1, m2) = (lo + (hi - lo) / 3, hi - (hi - lo) / 3)
      if gap(m1) < gap(m2) { hi = m2 } else { lo = m1 }
    }
    return gap((lo + hi) / 2)
  }

  static func corners(_ r: CGRect) -> [CGPoint] {
    [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
  }

  static func gap(_ p: CGPoint, toBox r: CGRect) -> CGFloat {
    let dx = max(r.minX - p.x, 0, p.x - r.maxX)
    let dy = max(r.minY - p.y, 0, p.y - r.maxY)
    return sqrt(dx * dx + dy * dy)
  }

  static func reach(_ kind: DrawingShape.Kind, from p: CGPoint) -> Reach {
    func ink(_ found: (distance: CGFloat, exact: Bool)) -> Reach {
      let value = max(0, found.distance - OwnerDrawing.half)
      return Reach(within: Within(value), exact: found.exact)
    }
    switch kind {
    case .stroke(let points):
      guard let first = points.first else { return Reach(within: Within(.infinity), exact: true) }
      return ink(nearest(points.count == 1 ? [toSegment(p, first, first)] : zip(points, points.dropFirst()).map { toSegment(p, $0, $1) }))
    case .line(let a, let b), .arrow(let a, let b):
      return ink(toSegment(p, a, b))
    case .rectangle(let r):
      let c = corners(r)
      return ink(nearest((0..<4).map { toSegment(p, c[$0], c[($0 + 1) % 4]) }))
    case .ellipse(let r):
      if r.width == 0 || r.height == 0 { return ink(toSegment(p, CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY))) }
      let truth = toEllipse(p, in: r)
      let squash = min(r.width, r.height) / max(r.width, r.height)
      return Reach(within: Within(max(0, truth * squash - OwnerDrawing.half), max(0, truth - OwnerDrawing.half)), exact: false)
    case .text(let text, let origin):
      let (small, big) = TextMeasure.size(text)
      return Reach(within: Within(gap(p, toBox: CGRect(origin: origin, size: big)), gap(p, toBox: CGRect(origin: origin, size: small))), exact: false)
    }
  }

  static func bounds(_ kind: DrawingShape.Kind) -> Box {
    func box(_ points: [CGPoint]) -> CGRect {
      let xs = points.map(\.x), ys = points.map(\.y)
      return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
    func between(_ inner: CGRect, _ outer: CGRect) -> Box {
      Box(minX: Within(outer.minX, inner.minX), minY: Within(outer.minY, inner.minY), maxX: Within(inner.maxX, outer.maxX), maxY: Within(inner.maxY, outer.maxY))
    }
    let half = OwnerDrawing.half
    switch kind {
    case .stroke(let points):
      let ink = box(points).insetBy(dx: -half, dy: -half)
      return between(ink, ink)
    case .line(let a, let b):
      let ink = box([a, b]).insetBy(dx: -half, dy: -half)
      return between(ink, ink)
    case .arrow(let a, let b):
      let length = hypot(b.x - a.x, b.y - a.y)
      var held = [a, b]
      if length >= 2 * DrawingStyle.arrowHeadLength {
        let (ux, uy) = ((b.x - a.x) / length, (b.y - a.y) / length)
        for turn in [-DrawingStyle.arrowHeadAngle, DrawingStyle.arrowHeadAngle] {
          let (bx, by) = (ux * cos(turn) - uy * sin(turn), ux * sin(turn) + uy * cos(turn))
          held.append(CGPoint(x: b.x - DrawingStyle.arrowHeadLength * bx, y: b.y - DrawingStyle.arrowHeadLength * by))
        }
      }
      let reach = DrawingStyle.arrowHeadLength + half
      return between(box(held), box([a, b]).insetBy(dx: -reach, dy: -reach))
    case .rectangle(let r), .ellipse(let r):
      let ink = r.insetBy(dx: -half, dy: -half)
      return between(ink, ink)
    case .text(let text, let origin):
      let (small, big) = TextMeasure.size(text)
      return Box(
        minX: Within(origin.x), minY: Within(origin.y), maxX: Within(origin.x + small.width, origin.x + big.width),
        maxY: Within(origin.y + small.height, origin.y + big.height))
    }
  }

  static func moved(_ kind: DrawingShape.Kind, by d: CGVector) -> DrawingShape.Kind {
    func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + d.dx, y: p.y + d.dy) }
    switch kind {
    case .stroke(let points): return .stroke(points.map(shift))
    case .line(let a, let b): return .line(from: shift(a), to: shift(b))
    case .arrow(let a, let b): return .arrow(from: shift(a), to: shift(b))
    case .rectangle(let r): return .rectangle(CGRect(origin: shift(r.origin), size: r.size))
    case .ellipse(let r): return .ellipse(CGRect(origin: shift(r.origin), size: r.size))
    case .text(let text, let origin): return .text(text, at: shift(origin))
    }
  }

  static func worthKeeping(_ kind: DrawingShape.Kind) -> Bool {
    let least = OwnerDrawing.smallestSize
    switch kind {
    case .stroke, .text: return true
    case .line(let a, let b), .arrow(let a, let b): return (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y) >= least * least
    case .rectangle(let r), .ellipse(let r): return r.width >= least || r.height >= least
    }
  }

  static func marks(_ kind: DrawingShape.Kind) -> [CGPoint] {
    func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    switch kind {
    case .stroke(let points): return points + zip(points, points.dropFirst()).map(mid)
    case .line(let a, let b), .arrow(let a, let b): return [a, b, mid(a, b), mid(a, mid(a, b))]
    case .rectangle(let r):
      let c = corners(r)
      return c + (0..<4).map { mid(c[$0], c[($0 + 1) % 4]) }
    case .ellipse(let r):
      return [CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.midX, y: r.maxY)]
    case .text(let text, let origin):
      let small = TextMeasure.size(text).small
      return [origin, CGPoint(x: origin.x + small.width / 2, y: origin.y + small.height / 2), CGPoint(x: origin.x + small.width, y: origin.y + small.height)]
    }
  }

  static func quarter(_ random: inout Lcg, _ range: Int) -> CGFloat { CGFloat(random.next(range * 4)) / 4 }

  static func nearDelta(_ random: inout Lcg) -> CGVector {
    let edges: [CGVector] = [
      CGVector(dx: 0, dy: 0), CGVector(dx: 3, dy: 0), CGVector(dx: 0, dy: -3), CGVector(dx: 2, dy: 2), CGVector(dx: -2.25, dy: 2),
      CGVector(dx: 2.75, dy: 0), CGVector(dx: 0, dy: 2.75), CGVector(dx: 1.5, dy: 0), CGVector(dx: 1, dy: 1),
    ]
    switch random.next(3) {
    case 0: return edges[random.next(edges.count)]
    case 1: return CGVector(dx: quarter(&random, 80) - 40, dy: quarter(&random, 80) - 40)
    default: return CGVector(dx: quarter(&random, 300) - 150, dy: quarter(&random, 300) - 150)
    }
  }

  static func offsetNear(_ random: inout Lcg) -> CGVector {
    let sizes: [CGFloat] = [0, 1, 1.5, 3, 5.5, 6, 7.25, 7.5, 7.75, 9, 20, 50]
    let size = sizes[random.next(sizes.count)] * (random.next(2) == 0 ? 1 : -1)
    switch random.next(3) {
    case 0: return CGVector(dx: size, dy: 0)
    case 1: return CGVector(dx: 0, dy: size)
    default: return CGVector(dx: size, dy: size * (random.next(2) == 0 ? 1 : -1))
    }
  }

  static func drawnText(_ random: inout Lcg, endings: [String] = ["\n"]) -> String {
    let pieces = ["Hello", "a", "il", "Sign in", "with email", "W", "メモ", " ", "  ", "\t", "\u{00A0}", "  x", ""]
    return (0..<(1 + random.next(3))).map { _ in
      pieces[random.next(pieces.count)] + (random.next(3) == 0 ? pieces[random.next(pieces.count)] : "")
    }.joined(separator: endings[random.next(endings.count)])
  }
}
