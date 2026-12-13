import CoreGraphics
import Foundation
import ImageIO
import MemoCore
import UniformTypeIdentifiers

/// A test picture: the left half one color, the right half another, in Display P3 as a Retina screenshot is.
private func twoTone(width: Int, height: Int) -> CGImage? {
  guard let space = CGColorSpace(name: CGColorSpace.displayP3),
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
  else { return nil }
  context.setFillColor(CGColor(colorSpace: space, components: [0.8, 0.2, 0.1, 1])!)
  context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
  context.setFillColor(CGColor(colorSpace: space, components: [0.3, 0.7, 0.9, 1])!)
  context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
  return context.makeImage()
}

private func write(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any]) -> Bool {
  guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return false }
  CGImageDestinationAddImage(destination, image, properties as CFDictionary)
  return CGImageDestinationFinalize(destination)
}

/// Every pixel as RGBA in the picture's own color space, so a value that changed by one shows.
private func pixels(_ data: Data) -> (width: Int, height: Int, rgba: [UInt8])? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
    let space = image.colorSpace
  else { return nil }
  var raw = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let drawn = raw.withUnsafeMutableBytes { buffer -> Bool in
    guard let context = CGContext(
      data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return true
  }
  return drawn ? (image.width, image.height, raw) : nil
}

private func rgba(_ picture: (width: Int, height: Int, rgba: [UInt8]), _ x: Int, _ y: Int) -> [UInt8] {
  let offset = (y * picture.width + x) * 4
  return Array(picture.rgba[offset..<offset + 4])
}

func checkDrawingBackdrop() {
  let dir = FileManager.default.temporaryDirectory.appending(path: "memo-check-backdrop-\(getpid())")
  try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  guard let image = twoTone(width: 400, height: 300) else { return check(false, "a test picture can be made") }

  // A Retina screenshot: 400 by 300 pixels at 144 dpi is 200 by 150 points on screen.
  let shot = dir.appending(path: "shot.png")
  let retina: [CFString: Any] = [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144]
  guard write(image, to: shot, type: .png, properties: retina), let opened = DrawingBackdrop(contentsOf: shot)
  else { return check(false, "a PNG screenshot opens as a backdrop") }
  expectEqual(opened.pointSize, CGSize(width: 200, height: 150), "a 144 dpi picture opens at its on-screen size, half its pixels")
  expectEqual(opened.frame, CGRect(x: 0, y: 0, width: 200, height: 150), "and sits at the canvas's top left at that size")
  expectEqual(opened.fitted(in: CGRect(x: 10, y: 20, width: 100, height: 100)).frame, CGRect(x: 10, y: 32.5, width: 100, height: 75),
    "a picture larger than the room is shrunk to fit and centered, keeping its shape")
  expectEqual(opened.fitted(in: CGRect(x: 0, y: 0, width: 1000, height: 800)).frame, CGRect(x: 400, y: 325, width: 200, height: 150),
    "a picture smaller than the room is centered and never enlarged")

  // A TIFF stored 40 by 20 whose EXIF orientation 6 turns it a quarter: upright it is 20 across and 40 down.
  let turned = dir.appending(path: "turned.tiff")
  if let small = twoTone(width: 40, height: 20), write(small, to: turned, type: .tiff, properties: [kCGImagePropertyOrientation: 6]),
    let upright = DrawingBackdrop(contentsOf: turned)
  {
    expectEqual([upright.image.width, upright.image.height], [20, 40], "a picture's EXIF orientation is applied when it opens")
  } else {
    check(false, "a turned TIFF opens as a backdrop")
  }
  let junk = dir.appending(path: "junk.png")
  try? Data("not a picture".utf8).write(to: junk)
  check(DrawingBackdrop(contentsOf: junk) == nil, "a file that is not a picture gives no backdrop")

  // The picture sits at (50,40) on the canvas, 200 by 150 points over its 400 by 300 pixels, so a canvas point (x, y) is
  // the pixel (2(x-50), 2(y-40)).
  let backdrop = opened.fitted(in: CGRect(x: 50, y: 40, width: 200, height: 150))
  guard let original = try? Data(contentsOf: shot), let before = pixels(original) else { return check(false, "the screenshot decodes") }
  let line = DrawingShape(kind: .line(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 240, y: 60)), color: .blue)
  guard let inked = DrawingRenderer.pngData(of: [line], over: backdrop).flatMap(pixels)
  else { return check(false, "a line over a picture renders to a PNG that decodes") }
  expectEqual([inked.width, inked.height], [400, 300], "the edited picture keeps the picture's pixel size, not the window's")
  check(rgba(inked, 200, 40) != rgba(before, 200, 40) && rgba(inked, 200, 40) == rgba(inked, 300, 40),
    "a pixel under the line is inked, the same on both halves of the picture")
  expectEqual(rgba(inked, 100, 200), rgba(before, 100, 200), "a pixel no shape touches keeps its color exactly, on the left")
  expectEqual(rgba(inked, 300, 200), rgba(before, 300, 200), "and on the right")
  let dpi = DrawingRenderer.pngData(of: [line], over: backdrop).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyDPIWidth] as? Double
  expectEqual(dpi, 144, "the edited picture keeps the original's dpi")

  // A stroke left of the frame, and one that starts there and ends inside it.
  let outside = DrawingShape(kind: .stroke([CGPoint(x: 5, y: 100), CGPoint(x: 40, y: 120)]), color: .red)
  let untouched = DrawingRenderer.pngData(of: [outside], over: backdrop).flatMap(pixels)
  check(untouched.map { $0.rgba == before.rgba } == true, "a stroke outside the picture leaves every pixel of it as it was")
  let crossing = DrawingShape(kind: .line(from: CGPoint(x: 0, y: 100), to: CGPoint(x: 100, y: 100)), color: .red)
  if let cut = DrawingRenderer.pngData(of: [crossing], over: backdrop).flatMap(pixels) {
    expectEqual([cut.width, cut.height], [400, 300], "a stroke running off the picture does not grow it")
    check(rgba(cut, 50, 120) != rgba(before, 50, 120), "and the part inside the picture is drawn")
  } else {
    check(false, "a stroke crossing the picture's edge renders")
  }
}
