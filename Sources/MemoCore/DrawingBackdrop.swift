import CoreGraphics
import Foundation
import ImageIO

/// A picture drawn on: the image under the canvas and where it sits there, in canvas points. The saved picture is the
/// image at its own pixel size with the shapes inside `frame` drawn over it.
public struct DrawingBackdrop: @unchecked Sendable {
  /// Upright, with the file's EXIF orientation applied. A CGImage never changes, so sharing it across threads is safe.
  public let image: CGImage
  public let frame: CGRect
  /// The file's dots per inch across and down, which the saved picture keeps.
  public let dpi: CGSize

  /// The picture in the file at `url`, at its own size in points at the canvas's top left, or nil when it cannot be decoded.
  public init?(contentsOf url: URL) {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    let image: CGImage?
    if orientation == 1 {
      image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    } else {
      // The thumbnail call is ImageIO's way to apply the orientation. At the picture's longer side it is not scaled.
      let side = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: side,
      ]
      image = side > 0 ? CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) : nil
    }
    guard let image, image.width > 0, image.height > 0 else { return nil }
    func dpi(_ key: CFString) -> CGFloat { (properties[key] as? Double).flatMap { $0 > 0 ? CGFloat($0) : nil } ?? 72 }
    var dpi = CGSize(width: dpi(kCGImagePropertyDPIWidth), height: dpi(kCGImagePropertyDPIHeight))
    if (5...8).contains(orientation) { dpi = CGSize(width: dpi.height, height: dpi.width) }
    self.init(image: image, dpi: dpi, frame: .zero)
    self = fitted(in: CGRect(origin: .zero, size: pointSize))
  }

  public init(image: CGImage, dpi: CGSize = CGSize(width: 72, height: 72), frame: CGRect) {
    self.image = image
    self.dpi = dpi
    self.frame = frame
  }

  /// The picture's size as it is shown on screen: a 144 dpi screenshot is half its pixel size in points.
  public var pointSize: CGSize {
    CGSize(width: CGFloat(image.width) * 72 / dpi.width, height: CGFloat(image.height) * 72 / dpi.height)
  }

  /// The picture centered in `area` at its point size, shrunk to fit and never enlarged.
  public func fitted(in area: CGRect) -> DrawingBackdrop {
    let size = pointSize
    let scale = min(1, area.width / size.width, area.height / size.height)
    let fitted = CGSize(width: size.width * scale, height: size.height * scale)
    let origin = CGPoint(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2)
    return DrawingBackdrop(image: image, dpi: dpi, frame: CGRect(origin: origin, size: fitted))
  }
}
