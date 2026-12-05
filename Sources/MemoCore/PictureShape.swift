import Foundation
import ImageIO

/// The shape of a picture as it is shown, read from its header without decoding it.
public enum PictureShape {
  /// Width over height, or nil when the header cannot be read. EXIF orientations 5 to 8 turn the stored pixels a quarter.
  public static func aspect(of source: CGImageSource) -> Double? {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double,
      width > 0, height > 0
    else { return nil }
    let turned = (properties[kCGImagePropertyOrientation] as? Int).map { (5...8).contains($0) } ?? false
    return turned ? height / width : width / height
  }
}
