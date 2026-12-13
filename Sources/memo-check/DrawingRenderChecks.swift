import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MemoCore

private struct Picture {
  let width: Int
  let height: Int
  private let bytes: [UInt8]

  /// Decodes PNG data to RGBA, the way any app that opens the file sees it. Row 0 is the top.
  init?(_ png: Data) {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    let (w, h) = (image.width, image.height)
    var raw = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = raw.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    width = w
    height = h
    bytes = raw
  }

  func rgba(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    guard x >= 0, x < width, y >= 0, y < height else { return (-1, -1, -1, -1) }
    let offset = (y * width + x) * 4
    return (Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2]), Int(bytes[offset + 3]))
  }

  func isWhite(_ x: Int, _ y: Int) -> Bool {
    let p = rgba(x, y)
    return p.r == 255 && p.g == 255 && p.b == 255 && p.a == 255
  }

  /// Whether the pixel is the shape color, allowing for rounding.
  func isInk(_ x: Int, _ y: Int, _ color: DrawingColor = .ink) -> Bool {
    let (r, g, b) = color.rgb
    let p = rgba(x, y)
    return abs(p.r - Int(r * 255)) <= 3 && abs(p.g - Int(g * 255)) <= 3 && abs(p.b - Int(b * 255)) <= 3 && p.a == 255
  }

  func nonWhiteCount(x: ClosedRange<Int>, y: ClosedRange<Int>) -> Int {
    var count = 0
    for row in y { for column in x where !isWhite(column, row) { count += 1 } }
    return count
  }
}

private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

private func picture(_ shapes: [DrawingShape], scale: CGFloat = 2) -> Picture? {
  DrawingRenderer.pngData(of: shapes, scale: scale).flatMap(Picture.init)
}

/// Where a point of the canvas lands in the 2x picture of `shapes`, found from the crop rather than the renderer's
/// drawing, so a check can look at the pixel a shape should have made.
private func pixel(_ canvas: CGPoint, in shapes: [DrawingShape]) -> (x: Int, y: Int) {
  let crop = DrawingRenderer.cropRect(for: shapes)!
  return (Int(((canvas.x - crop.minX) * 2).rounded()), Int(((canvas.y - crop.minY) * 2).rounded()))
}

func checkDrawingRender() {
  check(DrawingRenderer.pngData(of: []) == nil, "a blank drawing has no picture")

  // A box from (100,100) to (300,200). With its line width and 24 points of padding, the crop runs from 74 to 326
  // across and from 74 to 226 down once rounded out to whole points, which is 504 by 304 pixels at 2x.
  let box = DrawingShape(kind: .rectangle(CGRect(x: 100, y: 100, width: 200, height: 100)))
  guard let framed = picture([box]) else { return check(false, "a rectangle renders to a PNG that decodes") }
  expectEqual([framed.width, framed.height], [504, 304], "the picture is the drawing's size plus its padding, at 2x")
  check(framed.isWhite(0, 0) && framed.isWhite(503, 303), "the picture is white where nothing is drawn")
  check(framed.isInk(52, 152), "the box's left side is drawn in ink where it sits")
  check(framed.isInk(252, 52) && framed.isInk(252, 252), "the box's top and bottom are drawn where they sit, so the picture is not upside down")
  check(framed.isWhite(252, 152), "the inside of a box is not filled")
  check(framed.rgba(0, 0).a == 255 && framed.rgba(252, 152).a == 255, "every pixel is opaque")

  let onePerPoint = picture([box], scale: 1)
  expectEqual([onePerPoint?.width, onePerPoint?.height] as [Int?], [252, 152], "scale 1 gives one pixel per point")

  let moved = box.translated(by: CGVector(dx: 1000, dy: 700))
  check(
    picture([moved]).map { $0.width == 504 && $0.height == 304 && $0.isInk(52, 152) && $0.isWhite(252, 152) } == true,
    "the same box far down the canvas gives the same picture, since the crop follows it")

  let props = DrawingRenderer.pngData(of: [box]).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
  expectEqual(props?[kCGImagePropertyDPIWidth] as? Double, 144, "the picture says it is 144 dpi, so it opens at the size it was drawn")

  // A dot at (500,500) is far smaller than the smallest picture, 160 by 120 points, so the crop grows around it to
  // run from 420 to 580 across and 440 to 560 down.
  if let small = picture([DrawingShape(kind: .stroke([point(500, 500)]), color: .red)]) {
    expectEqual([small.width, small.height], [320, 240], "a lone dot still gets the smallest picture, at 2x")
    check(small.isInk(160, 120, .red), "and it sits in the middle of it, in its own color")
    check(small.isWhite(160, 190), "with white around it")
  } else {
    check(false, "a dot renders to a PNG that decodes")
  }

  // A pen stroke along y = 10 from x = 10 to 190: the crop runs from -16 to 216 across and from -50 to 70 down.
  if let stroked = picture([DrawingShape(kind: .stroke([point(10, 10), point(90, 10), point(190, 10)]), color: .blue)]) {
    expectEqual([stroked.width, stroked.height], [464, 240], "a stroke's picture is its length plus padding, at 2x")
    check(stroked.isInk(72, 120, .blue) && stroked.isInk(372, 120, .blue), "a pen stroke is drawn along its points, in its color")
    check(stroked.isWhite(72, 90) && stroked.isWhite(72, 150), "and not off to the side of them")
  } else {
    check(false, "a stroke renders to a PNG that decodes")
  }

  // Points (0,0), (100,0), (100,100) are smoothed into a curve from (0,0) that bends toward (100,50), staying inside the
  // corner at (100,0). The crop is 160 across, grown from 152 to the smallest picture, and runs from -30 across and -26 down, so
  // a canvas point (x, y) is the pixel (2x+60, 2y+52).
  if let bend = picture([DrawingShape(kind: .stroke([point(0, 0), point(100, 0), point(100, 100)]))]) {
    check(bend.isWhite(260, 52), "a freehand corner is rounded off, not drawn as a sharp point")
    check(bend.isInk(210, 77), "while the curve runs through the bend")
    check(bend.isInk(260, 232), "and on to the last segment")
  } else {
    check(false, "a bent stroke renders to a PNG that decodes")
  }

  // The box (0,0)-(100,60) grows to 160 by 120 points, from -30 across and down, so a canvas point (x, y) is the pixel (2x+60, 2y+60).
  if let oval = picture([DrawingShape(kind: .ellipse(CGRect(x: 0, y: 0, width: 100, height: 60)), color: .green)]) {
    check(oval.isInk(60, 120, .green) && oval.isInk(260, 120, .green), "an ellipse is drawn through the sides of its box")
    check(oval.isInk(160, 60, .green) && oval.isInk(160, 180, .green), "and through its top and bottom")
    check(oval.isWhite(160, 120), "and is not filled")
    check(oval.isWhite(60, 60), "and leaves the corners of its box empty")
  } else {
    check(false, "an ellipse renders to a PNG that decodes")
  }

  // An arrow along y = 100 from x = 0 to 200 pointing right. The crop runs from -42 across and from 40 down, so a canvas
  // point (x, y) is the pixel (2x+84, 2y-80). Its head's barbs leave the tip at about 29 degrees to the shaft.
  if let pointing = picture([DrawingShape(kind: .arrow(from: point(0, 100), to: point(200, 100)), color: .orange)]) {
    check(pointing.isInk(184, 120, .orange) && pointing.isInk(484, 120, .orange), "an arrow's shaft runs from tail to tip")
    check(pointing.isInk(470, 112, .orange) && pointing.isInk(470, 128, .orange), "and its head has a barb on each side, behind the tip")
    check(pointing.isWhite(444, 100) && pointing.isWhite(444, 140), "with nothing beside the shaft before the head")
    check(pointing.isWhite(380, 112), "and no head at the tail end")
  } else {
    check(false, "an arrow renders to a PNG that decodes")
  }

  checkDrawingText()
  checkDrawingOrder()
  checkSketchGolden()
}

private func checkDrawingText() {
  let word = DrawingShape(kind: .text("Hello", at: point(0, 0)))
  let size = DrawingText.size(of: "Hello")
  guard let written = picture([word]) else { return check(false, "text renders to a PNG that decodes") }
  let origin = pixel(point(0, 0), in: [word])
  let (boxWidth, boxHeight) = (Int(size.width) * 2, Int(size.height) * 2)
  let box = (x: origin.x...origin.x + boxWidth, y: origin.y...origin.y + boxHeight)
  check(written.nonWhiteCount(x: box.x, y: box.y) > 150, "text puts ink inside its box")
  check(written.nonWhiteCount(x: 0...written.width - 1, y: 0...origin.y - 2) == 0, "and none above it")
  check(written.nonWhiteCount(x: 0...origin.x - 2, y: 0...written.height - 1) == 0, "and none left of it")

  // A T has a wide bar on top of a thin stem, so more of its ink sits in the upper half of its height when upright.
  let tee = DrawingShape(kind: .text("T", at: point(0, 0)))
  if let letter = picture([tee]) {
    let corner = pixel(point(0, 0), in: [tee])
    let teeSize = DrawingText.size(of: "T")
    var rows: [Int] = []
    for row in corner.y...corner.y + Int(teeSize.height) * 2 {
      rows.append(letter.nonWhiteCount(x: corner.x...corner.x + Int(teeSize.width) * 2, y: row...row))
    }
    let inked = rows.indices.filter { rows[$0] > 0 }
    if let first = inked.first, let last = inked.last {
      let middle = (first + last) / 2
      let upper = rows[first...middle].reduce(0, +)
      let lower = rows[(middle + 1)...last].reduce(0, +)
      check(upper > lower * 2, "letters stand upright, the bar of a T on top")
    } else {
      check(false, "a T draws some ink")
    }
  } else {
    check(false, "a T renders to a PNG that decodes")
  }

  let twoLines = DrawingShape(kind: .text("Hello\nHello", at: point(0, 0)))
  if let tall = picture([twoLines]) {
    let start = pixel(point(0, 0), in: [twoLines])
    let lineHeight = Int(DrawingText.lineHeight) * 2
    check(tall.nonWhiteCount(x: start.x...start.x + boxWidth, y: start.y...start.y + lineHeight - 2) > 150, "the first line is drawn at the text's top")
    check(tall.nonWhiteCount(x: start.x...start.x + boxWidth, y: start.y + lineHeight...start.y + 2 * lineHeight - 2) > 150, "a second line is drawn one line height below the first")
  } else {
    check(false, "two lines of text render to a PNG that decodes")
  }

  let japanese = DrawingShape(kind: .text("日本語", at: point(0, 0)))
  if let kana = picture([japanese]) {
    let start = pixel(point(0, 0), in: [japanese])
    let japaneseSize = DrawingText.size(of: "日本語")
    check(kana.nonWhiteCount(x: start.x...start.x + Int(japaneseSize.width) * 2, y: start.y...start.y + Int(japaneseSize.height) * 2) > 150, "Japanese text draws in a font that has it")
  } else {
    check(false, "Japanese text renders to a PNG that decodes")
  }
}

private func checkDrawingOrder() {
  // A blue line laid over the top edge of a red box.
  let box = DrawingShape(kind: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 100)), color: .red)
  let line = DrawingShape(kind: .line(from: point(-20, 0), to: point(120, 0)), color: .blue)
  guard let stacked = picture([box, line]), let reversed = picture([line, box]) else { return check(false, "stacked shapes render") }
  let (onTop, underneath) = (pixel(point(50, 0), in: [box, line]), pixel(point(50, 0), in: [line, box]))
  check(stacked.isInk(onTop.x, onTop.y, .blue), "a shape drawn later covers one drawn earlier")
  check(reversed.isInk(underneath.x, underneath.y, .red), "and the other way round when the order is swapped")
}

/// The sketch picture as Save writes it, pinned byte for byte, so a change to drawing pictures over images cannot change
/// what a new drawing saves. The hash was taken from the renderer before pictures could be edited.
func checkSketchGolden() {
  let shapes = [
    DrawingShape(kind: .stroke([point(20, 30), point(60, 50), point(110, 40), point(150, 80)]), color: .blue),
    DrawingShape(kind: .rectangle(CGRect(x: 40, y: 100, width: 120, height: 70)), color: .red),
    DrawingShape(kind: .arrow(from: point(200, 60), to: point(300, 150)), color: .green),
    DrawingShape(kind: .text("Golden", at: point(180, 180))),
  ]
  let digest = DrawingRenderer.pngData(of: shapes).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
  expectEqual(digest, "9e94fa972c3e3a54722107b9cf6eb1f66cd883df3b2a23b11b2610115f07cb97", "a new drawing saves the same PNG bytes it always did")
}
