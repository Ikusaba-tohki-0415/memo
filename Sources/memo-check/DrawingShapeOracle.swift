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

struct InkBox: CustomStringConvertible {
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

enum Ink {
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

  static func bounds(_ kind: DrawingShape.Kind) -> InkBox {
    func box(_ points: [CGPoint]) -> CGRect {
      let xs = points.map(\.x), ys = points.map(\.y)
      return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
    func between(_ inner: CGRect, _ outer: CGRect) -> InkBox {
      InkBox(minX: Within(outer.minX, inner.minX), minY: Within(outer.minY, inner.minY), maxX: Within(inner.maxX, outer.maxX), maxY: Within(inner.maxY, outer.maxY))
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
      return InkBox(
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

func quarter(_ random: inout Lcg, _ range: Int) -> CGFloat { CGFloat(random.next(range * 4)) / 4 }

func nearDelta(_ random: inout Lcg) -> CGVector {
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

func offsetNear(_ random: inout Lcg) -> CGVector {
  let sizes: [CGFloat] = [0, 1, 1.5, 3, 5.5, 6, 7.25, 7.5, 7.75, 9, 20, 50]
  let size = sizes[random.next(sizes.count)] * (random.next(2) == 0 ? 1 : -1)
  switch random.next(3) {
  case 0: return CGVector(dx: size, dy: 0)
  case 1: return CGVector(dx: 0, dy: size)
  default: return CGVector(dx: size, dy: size * (random.next(2) == 0 ? 1 : -1))
  }
}

func drawnText(_ random: inout Lcg, endings: [String] = ["\n"]) -> String {
  let pieces = ["Hello", "a", "il", "Sign in", "with email", "W", "メモ", " ", "  ", "\t", "\u{00A0}", "  x", ""]
  return (0..<(1 + random.next(3))).map { _ in
    pieces[random.next(pieces.count)] + (random.next(3) == 0 ? pieces[random.next(pieces.count)] : "")
  }.joined(separator: endings[random.next(endings.count)])
}

enum ShapeProbe {
  case reach(CGPoint)
  case bounds
  case move(CGVector)
  case worthKeeping
  case lines
}

enum ShapeReading: Equatable {
  case reach(CGFloat)
  case bounds(CGRect)
  case moved(DrawingShape.Kind, sameShape: Bool)
  case worthKeeping(Bool)
  case lines(tall: CGFloat, wider: CGFloat)
}

enum ShapeExpectation {
  case reach(Within)
  case bounds(InkBox)
  case lines(tall: Within, wider: Within)
  case exactly(ShapeReading)
}

struct ShapeSetup {
  var kind: DrawingShape.Kind
  var color: DrawingColor
}

enum ShapeLaw: OracleLaw {
  case reach, bounds, moves, worthKeeping, textLines

  var text: LawText {
    switch self {
    case .reach:
      LawText(
        statement: "A point's distance from a shape is its distance from the ink less half a line width, and zero on it: a stroke's points and the segments between them, a line's or arrow's shaft, a rectangle's or ellipse's outline and never its inside, and anywhere in a text's box.",
        authority: "DrawingShape.distance(to:)'s doc comment; DrawingStyle.lineWidth; 'a point on an outline is at distance zero', 'the middle of a box is far from its outline', 'outside a box, the distance is to its nearest edge less half a line', 'the edge of an ellipse is on its outline', 'the middle of an ellipse is far from its outline', 'a corner of an ellipse's box is off its outline', 'a point inside text is on it', 'a point beside text is not'.",
        limits: "An ellipse is held only between its true distance scaled by short over long axis and its true distance, the approximation its doc comment allows ('close to the true distance near the outline'). A text box's size is known only to OwnerDrawing's brackets.")
    case .bounds:
      LawText(
        statement: "A shape's bounds are its ink's box: a stroke's points, a line's ends and a rectangle's or ellipse's box, each half a line width out; an arrow's box holds its head and reaches no more than a head length past its ends; text's box starts at its anchor.",
        authority: "DrawingShape.bounds's doc comment ('line width and an arrow's head included'); DrawingStyle's arrowHeadLength and arrowHeadAngle; 'a stroke's bounds reach half a line width past its points', 'an arrow's bounds hold its head', 'text bounds start at its anchor', 'text has a size of its own'.",
        limits: "The doc comment says a short arrow's head is less than full length without saying how short, so an arrow shorter than two head lengths is held only to its shaft. Text size is held to OwnerDrawing's brackets.")
    case .moves:
      LawText(
        statement: "Moving a shape by a delta moves every point it is made of by that delta, and it stays the same shape in the same color.",
        authority: "DrawingShape.translated(by:)'s doc comment; 'translating a stroke moves every point', 'a moved shape is still the same shape'.",
        limits: "None.")
    case .worthKeeping:
      LawText(
        statement: "A stroke or text is always worth keeping; a line or arrow when it is at least smallestSize long; a rectangle or ellipse when either side is.",
        authority: "DrawingShape.isSubstantial's doc comment; smallestSize 3, taken as the owner's number.",
        limits: "None.")
    case .textLines:
      LawText(
        statement: "A text's box is one line height per line, and as wide as its widest line.",
        authority: "DrawingText ('measured with the same font the canvas and the picture draw it in'); 'a second line adds one line of height and no width'.",
        limits: "Each line is measured with production's own DrawingText.size, so a wrong font is not caught here; law bounds catches a wildly wrong size.")
    }
  }
}

enum DrawingShapeOracle: Oracle {
  typealias Setup = ShapeSetup
  typealias Action = ShapeProbe
  typealias Value = ShapeReading
  typealias Expectation = ShapeExpectation
  typealias Law = ShapeLaw

  static let id = "drawing-shape"
  static let owns = ["Sources/MemoCore/DrawingShape.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 200

  static func isText(_ kind: DrawingShape.Kind) -> Bool { if case .text = kind { true } else { false } }

  static func wellFormed(_ history: Run) -> Bool {
    if case .stroke(let points) = history.setup.kind, points.isEmpty { return false }
    return isText(history.setup.kind) || !history.actions.contains { if case .lines = $0 { true } else { false } }
  }

  static func model(_ history: Run) -> [Expected<Self>] {
    var kind = history.setup.kind
    return history.actions.enumerated().map { index, probe in
      let at = Step.action(index)
      switch probe {
      case .reach(let p): return Expected(checkpoint: at, value: .reach(Ink.reach(kind, from: p).within), law: .reach)
      case .bounds: return Expected(checkpoint: at, value: .bounds(Ink.bounds(kind)), law: .bounds)
      case .move(let d):
        kind = Ink.moved(kind, by: d)
        return Expected(checkpoint: at, value: .exactly(.moved(kind, sameShape: true)), law: .moves)
      case .worthKeeping: return Expected(checkpoint: at, value: .exactly(.worthKeeping(Ink.worthKeeping(kind))), law: .worthKeeping)
      case .lines:
        guard case .text(let text, _) = kind else { return Expected(checkpoint: at, value: .lines(tall: Within(0), wider: Within(0)), law: .textLines) }
        return Expected(checkpoint: at, value: .lines(tall: Within(CGFloat(TextMeasure.lines(text).count)), wider: Within(0)), law: .textLines)
      }
    }
  }

  static func verdict(_ expected: Expected<Self>, _ observed: ShapeReading) -> ShapeLaw? {
    let kept = switch (expected.value, observed) {
    case (.reach(let range), .reach(let distance)): range.contains(distance)
    case (.bounds(let box), .bounds(let bounds)): box.contains(bounds)
    case (.lines(let tall, let wider), .lines(let lines, let extra)): tall.contains(lines) && wider.contains(extra)
    case (.exactly(let reading), _): reading == observed
    default: false
    }
    return kept ? nil : expected.law
  }

  static func drive(_ history: Run, _ observe: (Step, ShapeReading) -> Void) {
    drive(history, moving: { $0.translated(by: $1) }, observe)
  }

  static func drive(_ history: Run, moving: (DrawingShape, CGVector) -> DrawingShape, _ observe: (Step, ShapeReading) -> Void) {
    var shape = DrawingShape(kind: history.setup.kind, color: history.setup.color)
    for (index, probe) in history.actions.enumerated() {
      let at = Step.action(index)
      switch probe {
      case .reach(let p): observe(at, .reach(shape.distance(to: p)))
      case .bounds: observe(at, .bounds(shape.bounds))
      case .move(let d):
        let next = moving(shape, d)
        observe(at, .moved(next.kind, sameShape: next.id == shape.id && next.color == shape.color))
        shape = next
      case .worthKeeping: observe(at, .worthKeeping(shape.isSubstantial))
      case .lines:
        guard case .text(let text, _) = shape.kind else { continue }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { DrawingText.size(of: String($0)) }
        let box = shape.bounds
        observe(at, .lines(tall: box.height / lines[0].height, wider: box.width - (lines.map(\.width).max() ?? 0)))
      }
    }
  }

  static func randomKind(_ random: inout Lcg) -> DrawingShape.Kind {
    let start = CGPoint(x: quarter(&random, 200), y: quarter(&random, 200))
    func past(_ p: CGPoint) -> CGPoint {
      let d = nearDelta(&random)
      return CGPoint(x: p.x + d.dx, y: p.y + d.dy)
    }
    func side() -> CGFloat { [0, 0.5, 2.75, 3, 10, 64, quarter(&random, 150)][random.next(7)] }
    switch random.next(6) {
    case 0:
      var points = [start]
      for _ in 0..<random.next(5) { points.append(past(points[points.count - 1])) }
      return .stroke(points)
    case 1: return .line(from: start, to: past(start))
    case 2: return .arrow(from: start, to: past(start))
    case 3: return .rectangle(CGRect(origin: start, size: CGSize(width: side(), height: side())))
    case 4: return .ellipse(CGRect(origin: start, size: CGSize(width: side(), height: side())))
    default: return .text(drawnText(&random), at: start)
    }
  }

  static func generate(_ random: inout Lcg) -> Run {
    let setup = ShapeSetup(kind: randomKind(&random), color: DrawingColor.allCases[random.next(DrawingColor.allCases.count)])
    var kind = setup.kind
    var probes: [ShapeProbe] = []
    for _ in 0..<(2 + random.next(8)) {
      switch random.next(10) {
      case 0..<5:
        let marks = Ink.marks(kind)
        let p = random.next(5) == 0 ? CGPoint(x: quarter(&random, 260) - 30, y: quarter(&random, 260) - 30) : marks[random.next(marks.count)]
        let d = offsetNear(&random)
        probes.append(.reach(CGPoint(x: p.x + d.dx, y: p.y + d.dy)))
      case 5, 6: probes.append(.bounds)
      case 7:
        let d = nearDelta(&random)
        probes.append(.move(d))
        kind = Ink.moved(kind, by: d)
      case 8: probes.append(.worthKeeping)
      default: probes.append(isText(kind) ? .lines : .bounds)
      }
    }
    return History(setup: setup, actions: probes)
  }

  static var fixed: [FixedHistory<ShapeSetup, ShapeProbe>] {
    func named(_ name: String, _ kind: DrawingShape.Kind, _ probes: [ShapeProbe]) -> FixedHistory<ShapeSetup, ShapeProbe> {
      FixedHistory(name: name, history: History(setup: ShapeSetup(kind: kind, color: .ink), actions: probes))
    }
    let p = { (x: CGFloat, y: CGFloat) in CGPoint(x: x, y: y) }
    return [
      named(
        "a stroke's bounds reach half a line width past its points; translating a stroke moves every point",
        .stroke([p(10, 10), p(30, 50)]), [.bounds, .move(CGVector(dx: 5, dy: -5))]),
      named(
        "an arrow's bounds hold its head; a moved shape is still the same shape",
        .arrow(from: p(0, 100), to: p(100, 100)), [.bounds, .move(CGVector(dx: 1, dy: 2))]),
      named(
        "a point on an outline is at distance zero; the middle of a box is far from its outline; outside a box, the distance is to its nearest edge less half a line",
        .rectangle(CGRect(x: 10, y: 10, width: 100, height: 60)), [.reach(p(10, 40)), .reach(p(60, 40)), .reach(p(10, 100))]),
      named(
        "the edge of an ellipse is on its outline; the middle of an ellipse is far from its outline; a corner of an ellipse's box is off its outline",
        .ellipse(CGRect(x: 0, y: 0, width: 100, height: 100)), [.reach(p(100, 50)), .reach(p(50, 50)), .reach(p(2, 2))]),
      named(
        "text has a size of its own; text bounds start at its anchor; a point inside text is on it; a point beside text is not",
        .text("Hello", at: p(100, 100)), [.bounds, .reach(p(105, 105)), .reach(p(100 + 5 * 30 + 1 + 50, 100)), .lines]),
      named("a second line adds one line of height and no width", .text("Hello\nHello", at: p(100, 100)), [.lines, .bounds]),
    ]
  }

  static var states: [DeclaredState<ShapeSetup, ShapeProbe>] {
    func probed(_ name: String, _ test: @escaping (DrawingShape.Kind, ShapeProbe) -> Bool) -> DeclaredState<ShapeSetup, ShapeProbe> {
      DeclaredState(name: name) { history in
        var kind = history.setup.kind
        for probe in history.actions {
          if test(kind, probe) { return true }
          if case .move(let d) = probe { kind = Ink.moved(kind, by: d) }
        }
        return false
      }
    }
    func reached(_ name: String, _ test: @escaping (DrawingShape.Kind, Reach) -> Bool) -> DeclaredState<ShapeSetup, ShapeProbe> {
      probed(name) { kind, probe in
        guard case .reach(let p) = probe else { return false }
        return test(kind, Ink.reach(kind, from: p))
      }
    }
    func flat(_ r: CGRect) -> Bool { (r.width == 0) != (r.height == 0) }
    return [
      reached("a point on a stroke of several points") { kind, reach in
        if case .stroke(let points) = kind { points.count > 2 && reach.within.hi == 0 } else { false }
      },
      reached("a point near a one-point stroke") { kind, reach in
        if case .stroke(let points) = kind { points.count == 1 && reach.within.hi < 10 } else { false }
      },
      reached("a point beside a line's shaft") { kind, reach in
        if case .line = kind { reach.exact && reach.within.hi > 0 && reach.within.hi < 10 } else { false }
      },
      reached("a point inside a rectangle, far from its outline") { kind, reach in
        if case .rectangle(let r) = kind { reach.within.lo > 5 && r.width > 20 && r.height > 20 } else { false }
      },
      reached("a point on an ellipse's outline") { kind, reach in
        if case .ellipse(let r) = kind { !flat(r) && r.width > 0 && reach.within.hi == 0 } else { false }
      },
      reached("a point near an oblong ellipse") { kind, reach in
        if case .ellipse(let r) = kind { r.width > 0 && r.height > 0 && r.width != r.height && reach.within.hi < 10 } else { false }
      },
      reached("a point near a flat ellipse") { kind, reach in
        if case .ellipse(let r) = kind { flat(r) && reach.within.hi < 10 } else { false }
      },
      reached("a point inside a text's box") { kind, reach in
        if case .text = kind { reach.within.hi == 0 } else { false }
      },
      reached("a point clear of a text's box") { kind, reach in
        if case .text = kind { reach.within.lo > 0 } else { false }
      },
      probed("the bounds of a long arrow") { kind, probe in
        if case .bounds = probe, case .arrow(let a, let b) = kind { hypot(b.x - a.x, b.y - a.y) >= 2 * DrawingStyle.arrowHeadLength } else { false }
      },
      probed("the bounds of a multi-line text") { kind, probe in
        if case .bounds = probe, case .text(let text, _) = kind { TextMeasure.lines(text).count > 1 } else { false }
      },
      probed("a multi-line text's lines") { kind, probe in
        if case .lines = probe, case .text(let text, _) = kind { TextMeasure.lines(text).count > 1 } else { false }
      },
      probed("a line exactly smallestSize long") { kind, probe in
        if case .worthKeeping = probe, case .line(let a, let b) = kind { hypot(b.x - a.x, b.y - a.y) == OwnerDrawing.smallestSize } else { false }
      },
      probed("a box just under smallestSize") { kind, probe in
        if case .worthKeeping = probe, case .rectangle(let r) = kind { max(r.width, r.height) == 2.75 } else { false }
      },
      probed("a probe after a move") { _, probe in if case .move = probe { true } else { false } },
    ]
  }

  static var calibrations: [Calibration<DrawingShapeOracle>] {
    func readings(_ change: @escaping (ShapeReading) -> ShapeReading) -> Calibration<DrawingShapeOracle>.Wrong {
      .trace { _, observed in observed.map { Observed(checkpoint: $0.checkpoint, value: change($0.value)) } }
    }
    return [
      Calibration(law: .reach, wrong: "a distance that keeps the half line width", answer: readings {
        if case .reach(let distance) = $0 { .reach(distance + OwnerDrawing.half) } else { $0 }
      }),
      Calibration(law: .bounds, wrong: "bounds without the line width", answer: readings {
        if case .bounds(let box) = $0 { .bounds(CGRect(x: box.minX + 1.5, y: box.minY + 1.5, width: box.width - 3, height: box.height - 3)) } else { $0 }
      }),
      Calibration(law: .moves, wrong: "a move that drops the vertical part of the delta", answer: .driver { history, _, observe in
        drive(history, moving: { $0.translated(by: CGVector(dx: $1.dx, dy: 0)) }, observe)
      }),
      Calibration(law: .worthKeeping, wrong: "every shape counted worth keeping", answer: readings {
        if case .worthKeeping = $0 { .worthKeeping(true) } else { $0 }
      }),
      Calibration(law: .textLines, wrong: "text one line taller than its lines", answer: readings {
        if case .lines(let tall, let wider) = $0 { .lines(tall: tall + 1, wider: wider) } else { $0 }
      }),
    ]
  }

  static func describe(_ setup: ShapeSetup) -> String { "\(setup.color) \(setup.kind)" }

  static func show(_ value: ShapeReading) -> String {
    switch value {
    case .reach(let distance): "distance \(distance)"
    case .bounds(let box): "bounds minX \(box.minX), minY \(box.minY), maxX \(box.maxX), maxY \(box.maxY)"
    case .moved(let kind, let same): "\(kind)\(same ? "" : ", another shape")"
    case .worthKeeping(let keep): keep ? "worth keeping" : "not worth keeping"
    case .lines(let tall, let wider): "\(tall) lines tall, \(wider) wider than its widest line"
    }
  }

  static func show(expected: ShapeExpectation) -> String {
    switch expected {
    case .reach(let range): "distance \(range)"
    case .bounds(let box): "bounds \(box)"
    case .lines(let tall, let wider): "\(tall) lines tall, \(wider) wider than its widest line"
    case .exactly(let reading): show(reading)
    }
  }
}
