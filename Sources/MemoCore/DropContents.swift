import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One item of a drag, as the panel read it from the drag pasteboard during the drop.
///
/// Measured with tests/probes/drop-lab.swift on 2026-11-18: Chrome drags a picture out of a page (an ordinary `<img>`, a
/// `data:` URL, a Google Images result) as one item holding the picture's own bytes (`public.png`, `public.jpeg`,
/// `org.webmproject.webp`), the page's URL, and a file promise. The bytes are the same pixels as the file the page
/// loaded. SwiftUI turns the promise into a file URL provider with no types, which is what MEMO picked, and the
/// picture provider answers NSItemProviderErrorDomain -1000 whether it is asked inside performDrop or after. Chrome's
/// promise cannot be received: NSFilePromiseReceiver raises "Could not get filename from URL:". So the panel reads the
/// pasteboard while the drop is under way, and takes a file first, then picture bytes, and a promise only when an item
/// has neither and does not come from Chrome.
public struct DroppedItem: Equatable, Sendable {
  /// Every type the item offers, in its order.
  public var types: [String]
  /// The file the item names, when it names one.
  public var fileURL: URL?
  /// The picture type chosen by `pictureType(in:)` and its bytes, when the item had some.
  public var picture: DroppedPicture?

  public init(types: [String], fileURL: URL? = nil, picture: DroppedPicture? = nil) {
    self.types = types
    self.fileURL = fileURL
    self.picture = picture
  }

  /// The type the panel reads picture bytes from: PNG, then JPEG, then any other picture type the item offers.
  public static func pictureType(in types: [String]) -> String? {
    let pictures = types.filter { UTType($0)?.conforms(to: .image) == true }
    return pictures.first { $0 == UTType.png.identifier } ?? pictures.first { $0 == UTType.jpeg.identifier } ?? pictures.first
  }

  /// A file a source app writes only once it is dropped. Chrome offers one beside the picture bytes.
  public static let promiseTypes: Set<String> = [
    "com.apple.pasteboard.promised-file-url", "com.apple.pasteboard.promised-file-content-type", "Apple files promise pasteboard type",
    "NSPromiseContentsPboardType",
  ]

  /// Chrome marks its drags with this type. Its promise raises when received, so it is never asked for.
  public static let chromeDrag = "org.chromium.chromium-initiated-drag"

  public var hasPromise: Bool { types.contains(where: Self.promiseTypes.contains) }
  public var fromChrome: Bool { types.contains(Self.chromeDrag) }
}

public struct DroppedPicture: Equatable, Sendable {
  public var type: String
  public var data: Data
  public init(type: String, data: Data) {
    self.type = type
    self.data = data
  }
}

/// What the panel does with one dropped item.
public enum DropTake: Equatable, Sendable {
  case file(URL)
  case picture(DroppedPicture)
  /// Neither a file nor picture bytes, but a promised file the source may write.
  case promise
  case nothing
}

/// How a dropped picture that is neither PNG nor JPEG is kept. The owner chooses.
public enum DroppedPictureFormat: Sendable {
  /// Converted to PNG with ImageIO: every app that takes pictures takes it, and a copy goes out as picture data.
  case png
  /// Kept as the bytes the source gave, under the type's own extension.
  case original
}

public enum DropContents {
  public static func take(_ item: DroppedItem) -> DropTake {
    if let url = item.fileURL, url.isFileURL { return .file(url) }
    if let picture = item.picture, !picture.data.isEmpty { return .picture(picture) }
    return item.hasPromise && !item.fromChrome ? .promise : .nothing
  }

  /// A dropped picture as the bytes and extension of the file saved for it. PNG and JPEG stay as they are, and so does
  /// an animated picture, which PNG would cut to its first frame; any other picture follows `format`. A conversion
  /// keeps the source's properties, its orientation among them. Nil when the bytes do not decode as a picture.
  public static func pictureFile(_ picture: DroppedPicture, format: DroppedPictureFormat) -> (data: Data, ext: String)? {
    guard let source = CGImageSourceCreateWithData(picture.data as CFData, nil), CGImageSourceGetCount(source) > 0,
      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    else { return nil }
    let kind = UTType(picture.type)
    if kind == .png { return (picture.data, "png") }
    if kind == .jpeg { return (picture.data, "jpg") }
    let ext = kind?.preferredFilenameExtension ?? CGImageSourceGetType(source).flatMap { UTType($0 as String)?.preferredFilenameExtension }
    if format == .original || CGImageSourceGetCount(source) > 1, let ext { return (picture.data, ext) }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImageFromSource(destination, source, 0, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return (output as Data, "png")
  }

  /// Why nothing was attached, naming what the drag carried. `undecodable` lists picture types whose bytes did not decode,
  /// and `promiseFailed` says a promised file never arrived.
  public static func refusal(_ items: [DroppedItem], undecodable: [String] = [], promiseFailed: Bool = false) -> String {
    let types = items.flatMap(\.types)
    let shown = Array(NSOrderedSet(array: types.filter { !$0.hasPrefix("dyn.") && !$0.hasPrefix("org.chromium.") && !$0.hasPrefix("CorePasteboardFlavorType") })) as? [String] ?? []
    let carried = shown.isEmpty ? "nothing MEMO knows" : shown.prefix(6).joined(separator: ", ") + (shown.count > 6 ? ", …" : "")
    let reason: String
    if !undecodable.isEmpty {
      reason = "the picture data (\(undecodable.joined(separator: ", "))) could not be read as a picture"
    } else if promiseFailed {
      reason = "the app offered to write a file but none arrived"
    } else if items.contains(where: { $0.fileURL == nil && DroppedItem.pictureType(in: $0.types) != nil && ($0.picture?.data.isEmpty ?? true) }) {
      reason = "its picture data was empty"
    } else {
      reason = "it held no file and no picture"
    }
    return "Nothing attached: \(reason). The drag carried \(carried)."
  }
}
