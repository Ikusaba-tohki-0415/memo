import Foundation
import ImageIO
import MemoCore
import UniformTypeIdentifiers

/// A 4 by 3 lossless WebP of red, green, blue and yellow (Pillow, 2026-11-18). ImageIO reads WebP but cannot write it.
let sampleWebP = Data(base64Encoded: "UklGRjAAAABXRUJQVlA4TCQAAAAvA4AAAB8gEEjaH3qN+RcQFPk/2vwHXyRAIJBoZzDnVhH9jwY=")!

/// A 2 by 2 lossless WebP of two frames, red then blue (Pillow, 2026-11-19).
let sampleAnimatedWebP = Data(
  base64Encoded:
    "UklGRoQAAABXRUJQVlA4WAoAAAACAAAAAQAAAQAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAAEAAAEAAGQAAAJWUDhMDwAAAC8BQAAABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAAEAAAEAAGQAAABWUDhMDwAAAC8BQAAABxDR//4HIqL/AQA="
)!

/// The types Chrome put on the drag pasteboard for a WebP picture dragged out of a page (tests/probes/drop-lab.swift).
let chromeWebPTypes = [
  "org.chromium.chromium-initiated-drag", "org.chromium.chromium-renderer-initiated-drag", "org.chromium.drag-id", "public.url",
  "public.url-name", "org.webmproject.webp", "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type",
  "org.chromium.image-html",
]

/// Each pixel as RGBA in sRGB, to compare two encodings of one picture.
func rgba(_ data: Data) -> (width: Int, height: Int, bytes: [UInt8])? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
  var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
    guard
      let context = CGContext(
        data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return true
  }
  return drawn ? (image.width, image.height, bytes) : nil
}

func checkDrops() {
  expectEqual(DroppedItem.pictureType(in: chromeWebPTypes), "org.webmproject.webp", "Chrome's WebP drag offers its picture as WebP data")
  expectEqual(DroppedItem.pictureType(in: ["public.tiff", "public.jpeg", "public.png"]), "public.png", "PNG is read before any other picture type")
  expectEqual(DroppedItem.pictureType(in: ["public.tiff", "public.jpeg"]), "public.jpeg", "then JPEG")
  expectEqual(DroppedItem.pictureType(in: ["public.url", "public.utf8-plain-text"]), nil, "a link and text are not a picture")

  let webp = DroppedPicture(type: "org.webmproject.webp", data: sampleWebP)
  let chrome = DroppedItem(types: chromeWebPTypes, picture: webp)
  expectEqual(DropContents.take(chrome), .picture(webp), "a Chrome picture is taken from its bytes, not from its promise")
  let file = URL(fileURLWithPath: "/tmp/a.png")
  expectEqual(DropContents.take(DroppedItem(types: ["public.file-url", "public.png"], fileURL: file, picture: webp)), .file(file), "a file is taken as the file")
  expectEqual(DropContents.take(DroppedItem(types: chromeWebPTypes)), .nothing, "Chrome's promise is never asked for: receiving it raises")
  let promiseTypes = ["public.url", "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type"]
  expectEqual(DropContents.take(DroppedItem(types: promiseTypes)), .promise, "another app's promise, with no file and no bytes, is asked for")
  expectEqual(DropContents.take(DroppedItem(types: ["public.url"])), .nothing, "a bare link is nothing to attach")
  expectEqual(
    DropContents.take(DroppedItem(types: promiseTypes + ["public.png"], picture: DroppedPicture(type: "public.png", data: Data()))), .promise,
    "empty picture bytes do not count")

  let png = DropContents.pictureFile(webp, format: .png)
  expectEqual(png?.ext, "png", "a WebP is kept as PNG when the owner chooses PNG")
  check(png.map { typeOfImage($0.data) == UTType.png.identifier } == true, "and its bytes are a PNG")
  let original = rgba(sampleWebP)
  let converted = png.flatMap { rgba($0.data) }
  check(original != nil && converted?.width == 4 && converted?.height == 3, "the PNG has the WebP's size, 4 by 3")
  check(original?.bytes == converted?.bytes, "and the same pixels")
  let kept = DropContents.pictureFile(webp, format: .original)
  check(kept?.data == sampleWebP && kept?.ext == "webp", "a WebP is kept as its own bytes when the owner chooses the original")
  let jpeg = DroppedPicture(type: "public.jpeg", data: tinyJPEG())
  check(DropContents.pictureFile(jpeg, format: .png).map { $0.data == jpeg.data && $0.ext == "jpg" } == true, "a JPEG is kept as it is")
  expectEqual(
    DropContents.pictureFile(DroppedPicture(type: "org.webmproject.webp", data: Data("not a picture".utf8)), format: .png)?.ext, nil,
    "bytes that are not a picture make no file")

  let refusal = DropContents.refusal([DroppedItem(types: chromeWebPTypes)], undecodable: ["org.webmproject.webp"])
  check(refusal.contains("org.webmproject.webp") && refusal.contains("could not be read as a picture"), "a refusal names the type and why: \(refusal)")
  check(!refusal.contains("org.chromium"), "and leaves out Chrome's private types")
  let promise = DropContents.refusal([DroppedItem(types: ["public.url", "com.apple.pasteboard.promised-file-url"])], promiseFailed: true)
  check(promise.contains("offered to write a file but none arrived"), "a promise that never came says so: \(promise)")
  let empty = DropContents.refusal([DroppedItem(types: chromeWebPTypes, picture: DroppedPicture(type: "org.webmproject.webp", data: Data()))])
  check(empty.contains("its picture data was empty"), "empty picture bytes say so: \(empty)")
  let absent = DropContents.refusal([DroppedItem(types: chromeWebPTypes)])
  check(absent.contains("its picture data was empty"), "and so do picture bytes that could not be read: \(absent)")
  let animated = encoded(.gif, frames: [(1, 0, 0), (0, 0, 1)])
  let movingGIF = DropContents.pictureFile(DroppedPicture(type: "com.compuserve.gif", data: animated), format: .png)
  check(movingGIF.map { $0.data == animated && $0.ext == "gif" } == true, "an animated picture keeps its own bytes, so it keeps moving")
  let movingWebP = DropContents.pictureFile(DroppedPicture(type: "org.webmproject.webp", data: sampleAnimatedWebP), format: .png)
  check(movingWebP.map { $0.data == sampleAnimatedWebP && $0.ext == "webp" } == true, "and so does an animated WebP")
  let generic = DropContents.pictureFile(DroppedPicture(type: "public.image", data: animated), format: .png)
  check(generic.map { $0.data == animated && $0.ext == "gif" } == true, "an animated picture under a generic type is named by its contents")
  let still = DropContents.pictureFile(DroppedPicture(type: "com.compuserve.gif", data: encoded(.gif, frames: [(1, 0, 0)])), format: .png)
  expectEqual(still?.ext, "png", "a still GIF is kept as PNG")
  let turned = encoded(.tiff, frames: [(1, 0, 0)], orientation: 6)
  let upright = DropContents.pictureFile(DroppedPicture(type: "public.tiff", data: turned), format: .png).flatMap { orientation(of: $0.data) }
  expectEqual(upright, 6, "a converted picture keeps its orientation, so a turned photo is not saved sideways")
  // A tile takes the picture's shape as shown: orientations 5 to 8 turn it a quarter, so a portrait photo stored
  // landscape, as an iPhone stores it, gets a portrait tile.
  for exif in 1...8 {
    let wide = encoded(.jpeg, frames: [(0, 0, 1)], orientation: exif, width: 4)
    let aspect = CGImageSourceCreateWithData(wide as CFData, nil).flatMap(PictureShape.aspect)
    expectEqual(aspect, exif >= 5 ? 0.5 : 2, "a 4 by 2 picture with EXIF orientation \(exif) shows \(exif >= 5 ? "upright, half as wide as tall" : "twice as wide as tall")")
  }

  let link = DropContents.refusal([DroppedItem(types: ["public.url"])])
  check(link.contains("no file and no picture") && link.contains("public.url"), "a bare link says it held no file and no picture: \(link)")
}

private func typeOfImage(_ data: Data) -> String? {
  CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
}

/// A 2 by 2 picture of `type` (or `width` by 2), one frame per color, with an EXIF orientation when given.
private func encoded(_ type: UTType, frames: [(CGFloat, CGFloat, CGFloat)], orientation: Int? = nil, width: Int = 2) -> Data {
  let output = NSMutableData()
  let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, frames.count, nil)!
  for (red, green, blue) in frames {
    let context = CGContext(
      data: nil, width: width, height: 2, bitsPerComponent: 8, bytesPerRow: 4 * width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: 2))
    CGImageDestinationAddImage(destination, context.makeImage()!, orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary })
  }
  CGImageDestinationFinalize(destination)
  return output as Data
}

private func orientation(of data: Data) -> Int? {
  CGImageSourceCreateWithData(data as CFData, nil)
    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
    .flatMap { $0[kCGImagePropertyOrientation] as? Int }
}

private func tinyJPEG() -> Data {
  let context = CGContext(
    data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
  let output = NSMutableData()
  let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(destination, context.makeImage()!, nil)
  CGImageDestinationFinalize(destination)
  return output as Data
}
