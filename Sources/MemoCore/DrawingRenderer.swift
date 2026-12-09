import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws a drawing. The canvas and the saved picture call the same `draw`, so what the window shows is what the
/// picture holds.
public enum DrawingRenderer {
  /// Room kept around the shapes in the saved picture.
  public static let padding: CGFloat = 24
  /// A lone dot or a short word still gets a picture this big, with the shapes in the middle.
  public static let smallestPicture = CGSize(width: 160, height: 120)
  /// The picture's longer side never passes this many pixels, however large the window was.
  private static let longestSide: CGFloat = 8192

  static func cgColor(_ color: DrawingColor) -> CGColor {
    let (red, green, blue) = color.rgb
    return CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
  }

  /// Draws into a context whose y axis points down, as a flipped view's does.
  public static func draw(_ shapes: [DrawingShape], in context: CGContext) {
    for shape in shapes {
      context.saveGState()
      let color = cgColor(shape.color)
      context.setStrokeColor(color)
      context.setFillColor(color)
      context.setLineWidth(DrawingStyle.lineWidth)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      switch shape.kind {
      case .stroke(let points):
        draw(stroke: points, in: context)
      case .line(let a, let b):
        context.move(to: a)
        context.addLine(to: b)
        context.strokePath()
      case .arrow(let a, let b):
        draw(arrowFrom: a, to: b, in: context)
      case .rectangle(let rect):
        context.setLineJoin(.miter)
        context.stroke(rect)
      case .ellipse(let rect):
        context.strokeEllipse(in: rect)
      case .text(let string, let origin):
        draw(text: string, at: origin, color: color, in: context)
      }
      context.restoreGState()
    }
  }

  /// A curve through the middle of each pair of neighbors, with each point steering it. A hand-drawn line of dense
  /// mouse points comes out smooth, and the curve still starts and ends on the first and last point.
  private static func draw(stroke points: [CGPoint], in context: CGContext) {
    guard let first = points.first else { return }
    guard points.count > 1 else {
      let radius = DrawingStyle.lineWidth / 2
      context.fillEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
      return
    }
    context.move(to: first)
    if points.count == 2 {
      context.addLine(to: points[1])
    } else {
      for index in 1..<points.count - 1 {
        let (control, next) = (points[index], points[index + 1])
        context.addQuadCurve(to: CGPoint(x: (control.x + next.x) / 2, y: (control.y + next.y) / 2), control: control)
      }
      context.addLine(to: points[points.count - 1])
    }
    context.strokePath()
  }

  private static func draw(arrowFrom a: CGPoint, to b: CGPoint, in context: CGContext) {
    context.move(to: a)
    context.addLine(to: b)
    let length = hypot(b.x - a.x, b.y - a.y)
    if length > 0 {
      let head = min(DrawingStyle.arrowHeadLength, length / 2)
      let back = atan2(a.y - b.y, a.x - b.x)
      for side in [-DrawingStyle.arrowHeadAngle, DrawingStyle.arrowHeadAngle] {
        context.move(to: b)
        context.addLine(to: CGPoint(x: b.x + head * cos(back + side), y: b.y + head * sin(back + side)))
      }
    }
    context.strokePath()
  }

  private static func draw(text: String, at origin: CGPoint, color: CGColor, in context: CGContext) {
    let font = DrawingText.font()
    // The y axis points down, so the glyphs are flipped back upright.
    context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    for (index, line) in DrawingText.lines(text).enumerated() {
      context.textPosition = CGPoint(x: origin.x, y: origin.y + CTFontGetAscent(font) + DrawingText.lineHeight * CGFloat(index))
      CTLineDraw(DrawingText.line(line, color: color), context)
    }
  }

  /// The part of the canvas the picture shows: everything drawn, with `padding` around it, and never smaller than
  /// `smallestPicture`. The picture is cropped to its content rather than the window's size, because a note's
  /// thumbnail is small and a sketch in the corner of a big white canvas would be a speck on it.
  public static func cropRect(for shapes: [DrawingShape]) -> CGRect? {
    let content = shapes.reduce(CGRect.null) { $0.union($1.bounds) }
    guard !content.isNull else { return nil }
    var crop = content.insetBy(dx: -padding, dy: -padding)
    crop = crop.insetBy(dx: min(0, (crop.width - smallestPicture.width) / 2), dy: min(0, (crop.height - smallestPicture.height) / 2))
    return crop.integral
  }

  /// The drawing as PNG data on white, at `scale` pixels per point and cropped to its content, or nil when nothing is
  /// drawn. The picture says it is 72 × `scale` dpi, so an app that reads that shows it at the size it was drawn.
  public static func pngData(of shapes: [DrawingShape], scale: CGFloat = 2) -> Data? {
    guard let crop = cropRect(for: shapes) else { return nil }
    let scale = min(scale, longestSide / max(crop.width, crop.height))
    let (width, height) = (Int((crop.width * scale).rounded()), Int((crop.height * scale).rounded()))
    guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // Flip to y down, then show the crop from its corner.
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)
    context.translateBy(x: -crop.minX, y: -crop.minY)
    draw(shapes, in: context)
    guard let image = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    let dpi = 72 * scale
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  /// The picture with the shapes drawn over it, as PNG data at the picture's own pixel size and dpi. The shapes are
  /// placed as the canvas shows them over `backdrop.frame`, and anything outside the frame is cut off. A pixel no shape
  /// touches keeps its color, since the picture is copied pixel for pixel in its own color space.
  public static func pngData(of shapes: [DrawingShape], over backdrop: DrawingBackdrop) -> Data? {
    let picture = backdrop.image
    let (width, height) = (picture.width, picture.height)
    let own = picture.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
    let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(picture.alphaInfo)
    guard backdrop.frame.width > 0, backdrop.frame.height > 0, let space = own ?? CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)
    else { return nil }
    context.interpolationQuality = .none
    context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
    // Flip to y down, then map the frame onto the whole picture.
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: CGFloat(width) / backdrop.frame.width, y: -CGFloat(height) / backdrop.frame.height)
    context.translateBy(x: -backdrop.frame.minX, y: -backdrop.frame.minY)
    draw(shapes, in: context)
    guard let image = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
    let properties = [kCGImagePropertyDPIWidth: backdrop.dpi.width, kCGImagePropertyDPIHeight: backdrop.dpi.height]
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }
}
