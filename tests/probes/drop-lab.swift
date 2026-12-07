// A lab for drag and drop with real drags. It records what a drag carries, compares ways of receiving it, and
// compares ways of sending a picture out.
//
//   swiftc -O tests/probes/drop-lab.swift -o build/drop-lab
//   build/drop-lab LOG [--allow-pid PID]... [--ref FILE]... ACTION...
//
// Actions run in order:
//   wait:SECONDS                 show the drop zones and record every drop, by hand or otherwise
//   drag:X1,Y1:X2,Y2             a synthetic drag between two screen points (top-left origin, points)
//   send:VARIANT:X,Y             the lab's source offers a picture as VARIANT and drags it to X,Y (see `variants`)
//   offer:VARIANT:SECONDS        the source alone, offered as VARIANT, for a person to drag by hand
//   (`appurl` is AppKit's own drag of the file URL, `appurl+notes` with MEMO's notes type on the same item)
// --source-only hides this lab's drop zones, so the zones of a second lab, started first and named with --allow-pid,
// receive the drag from another process, as another app receives a MEMO card.
// A point may be written `zone0` or `zone1`, the centers of the lab's drop zones, or `source`, the lab's source.
//
// Zone 0 "memo" is a SwiftUI drop target registered for the types MEMO's composer takes. On a drop it records every
// pasteboard item with each type and its byte count, then receives the picture every way it can: MEMO's own path
// before the fix (loadDataRepresentation, then NSBitmapImageRep), loadFileRepresentation, loadDataRepresentation kept
// as it is, loadDataRepresentation converted to PNG with ImageIO, NSFilePromiseReceiver, and a file URL. Every file
// it gets is decoded and its pixels compared with the pictures given with --ref and with the picture data on the
// pasteboard itself.
// Zone 1 "appkit" is an NSView registered for every type in the list below, and records the raw pasteboard only.
//
// Synthetic mouse input goes only to points that accessibility says belong to the lab, or to a pid given with
// --allow-pid (a throwaway Chrome, a MEMO started for a test). Any other point stops the lab before it posts.
// Every log line is one JSON object.
import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IOLBF, 0)
var arguments = Array(CommandLine.arguments.dropFirst())
guard !arguments.isEmpty else {
  print("usage: drop-lab LOG [--allow-pid PID]... [--ref FILE]... ACTION...")
  exit(2)
}
let logPath = arguments.removeFirst()
FileManager.default.createFile(atPath: logPath, contents: nil)
let logFile = FileHandle(forWritingAtPath: logPath)!
var allowedPids: Set<pid_t> = [getpid()]
var references: [(name: String, pixels: Pixels)] = []
var actions: [String] = []
let inbox = URL(fileURLWithPath: logPath).deletingLastPathComponent().appending(path: "drop-lab-inbox-\(getpid())")
try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)

func log(_ fields: [String: Any]) {
  var fields = fields
  fields["t"] = String(format: "%.3f", Date().timeIntervalSince1970)
  let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
  logFile.write(data + Data("\n".utf8))
  print(String(decoding: data, as: UTF8.self))
}

// MARK: Pixels

/// A decoded picture drawn into 8-bit sRGB RGBA, so two files compare by what they show, not by their bytes.
struct Pixels {
  let width: Int
  let height: Int
  let rgba: [UInt8]
  var hash: String { SHA256.hash(data: Data(rgba)).prefix(8).map { String(format: "%02x", $0) }.joined() }

  init?(data: Data) {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      return nil
    }
    width = image.width
    height = image.height
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
      guard
        let context = CGContext(
          data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    guard drawn else { return nil }
    rgba = buffer
  }

  /// The largest difference of one channel, and how many channel values differ, or nil when the sizes differ.
  func difference(from other: Pixels) -> (max: Int, count: Int)? {
    guard width == other.width, height == other.height else { return nil }
    var maximum = 0
    var count = 0
    for index in rgba.indices {
      let delta = abs(Int(rgba[index]) - Int(other.rgba[index]))
      if delta > 0 { count += 1; maximum = max(maximum, delta) }
    }
    return (maximum, count)
  }
}

func typeOf(_ data: Data) -> String {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return "" }
  return CGImageSourceGetType(source) as String? ?? ""
}

/// The pictures the pasteboard of the current drop holds as data, decoded, to compare received files with.
var pasteboardPictures: [(name: String, pixels: Pixels)] = []

/// What a received file is: its bytes, its format, its size in pixels, and which reference it matches.
func describe(file url: URL?) -> [String: Any] {
  guard let url, let data = try? Data(contentsOf: url) else { return ["file": url?.lastPathComponent ?? "", "bytes": 0, "image": false] }
  var fields: [String: Any] = ["file": url.lastPathComponent, "bytes": data.count, "format": typeOf(data)]
  fields.merge(describe(pixelsOf: data)) { a, _ in a }
  return fields
}

func describe(pixelsOf data: Data) -> [String: Any] {
  guard let pixels = Pixels(data: data) else { return ["image": false] }
  var fields: [String: Any] = ["image": true, "size": "\(pixels.width)x\(pixels.height)", "pixelHash": pixels.hash]
  var matches: [String] = []
  var nearest: [String: String] = [:]
  for reference in references + pasteboardPictures {
    guard let delta = pixels.difference(from: reference.pixels) else { continue }
    if delta.count == 0 { matches.append(reference.name) } else { nearest[reference.name] = "max \(delta.max), \(delta.count) values differ" }
  }
  fields["samePixelsAs"] = matches
  if !nearest.isEmpty { fields["differsFrom"] = nearest }
  return fields
}

// MARK: The raw pasteboard

/// Every item on the drag pasteboard, every type it offers, and how many bytes each type gives when read.
func dumpPasteboard(_ pasteboard: NSPasteboard, zone: String) {
  pasteboardPictures = []
  var items: [[String: Any]] = []
  for (index, item) in (pasteboard.pasteboardItems ?? []).enumerated() {
    var types: [[String: Any]] = []
    for type in item.types {
      let data = item.data(forType: type)
      var entry: [String: Any] = ["type": type.rawValue, "bytes": data?.count ?? -1]
      if let data, let kind = UTType(type.rawValue), kind.conforms(to: .image), let pixels = Pixels(data: data) {
        entry["pixels"] = "\(pixels.width)x\(pixels.height) \(pixels.hash)"
        pasteboardPictures.append(("pasteboard[\(index)] \(type.rawValue)", pixels))
      } else if let data, data.count < 400, let text = String(data: data, encoding: .utf8) {
        entry["text"] = text
      }
      types.append(entry)
    }
    items.append(["item": index, "types": types])
  }
  log(["zone": zone, "event": "pasteboard", "items": items, "allTypes": pasteboard.types?.map(\.rawValue) ?? []])
}

// MARK: Zone 0: the types MEMO takes, received every way

extension UTType {
  static let memoNotes = UTType(exportedAs: "io.github.ikusaba-tohki-0415.memo.notes", conformingTo: .data)
  static let promisedFile = UTType("com.apple.pasteboard.promised-file-content-type")!
  static let memoTakes: [UTType] = [.fileURL, .image, .promisedFile, .plainText]
}

func loadData(_ provider: NSItemProvider, _ type: String) async -> (Data?, Error?) {
  await withCheckedContinuation { continuation in
    _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in continuation.resume(returning: (data, error)) }
  }
}

/// loadFileRepresentation hands a file that is deleted when the handler returns, so it is copied out first.
func loadFile(_ provider: NSItemProvider, _ type: String, into folder: URL) async -> (URL?, Error?) {
  await withCheckedContinuation { continuation in
    _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
      guard let url else { return continuation.resume(returning: (nil, error)) }
      let copy = folder.appending(path: "file-" + url.lastPathComponent)
      try? FileManager.default.removeItem(at: copy)
      do { try FileManager.default.copyItem(at: url, to: copy); continuation.resume(returning: (copy, nil)) } catch {
        continuation.resume(returning: (nil, error))
      }
    }
  }
}

func pngWithImageIO(_ data: Data) -> Data? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
  let output = NSMutableData()
  guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
  CGImageDestinationAddImage(destination, image, nil)
  return CGImageDestinationFinalize(destination) ? output as Data : nil
}

func errorText(_ error: Error?) -> String {
  guard let error else { return "" }
  let ns = error as NSError
  return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
}

/// Receives one drop every way, each into a folder of its own, and logs one line per way. Runs off the main actor:
/// the lab's main thread is busy pumping events, and a provider answers on a queue of its own.
func receiveEveryWay(providers: [NSItemProvider], promises: [PendingPromise], drop: Int) async {
  let folder = inbox.appending(path: "drop-\(drop)")
  try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  func record(_ method: String, _ fields: [String: Any]) {
    var fields = fields
    fields["zone"] = "memo"
    fields["drop"] = drop
    fields["method"] = method
    log(fields)
  }

  for (index, provider) in providers.enumerated() {
    let registered = provider.registeredTypeIdentifiers
    record("provider", ["provider": index, "registered": registered])
    let imageTypes = registered.filter { UTType($0)?.conforms(to: .image) == true }

    // MEMO before the fix: the PNG, else the JPEG, else the first picture type, loaded as data; PNG and JPEG kept,
    // anything else converted with NSBitmapImageRep.
    let kinds = registered.compactMap(UTType.init).filter { $0.conforms(to: .image) }
    if let kind = kinds.first(where: { $0 == .png }) ?? kinds.first(where: { $0 == .jpeg }) ?? kinds.first {
      let (data, error) = await loadData(provider, kind.identifier)
      var stages: [String: Any] = ["type": kind.identifier, "loadedBytes": data?.count ?? -1, "loadError": errorText(error)]
      if let data, kind != .png, kind != .jpeg {
        let rep = NSBitmapImageRep(data: data)
        stages["bitmapRep"] = rep.map { "\($0.pixelsWide)x\($0.pixelsHigh)" } ?? "nil"
        let png = rep?.representation(using: .png, properties: [:])
        stages["pngBytes"] = png?.count ?? -1
        if let png {
          let url = folder.appending(path: "memo-before.png")
          try? png.write(to: url)
          stages.merge(describe(file: url)) { a, _ in a }
        }
      } else if let data {
        let url = folder.appending(path: "memo-before." + (kind.preferredFilenameExtension ?? "bin"))
        try? data.write(to: url)
        stages.merge(describe(file: url)) { a, _ in a }
      }
      record("memo-before-fix", stages)
    } else {
      record("memo-before-fix", ["type": "", "note": "no picture type registered"])
    }

    for type in imageTypes {
      let (url, error) = await loadFile(provider, type, into: folder)
      var fields = describe(file: url)
      fields["type"] = type
      fields["error"] = errorText(error)
      record("loadFileRepresentation", fields)

      let (data, dataError) = await loadData(provider, type)
      var kept: [String: Any] = ["type": type, "error": errorText(dataError), "loadedBytes": data?.count ?? -1]
      if let data {
        let url = folder.appending(path: "data." + (UTType(type)?.preferredFilenameExtension ?? "bin"))
        try? data.write(to: url)
        kept.merge(describe(file: url)) { a, _ in a }
      }
      record("loadDataRepresentation", kept)

      var converted: [String: Any] = ["type": type]
      if let data, let png = pngWithImageIO(data) {
        let url = folder.appending(path: "imageio.png")
        try? png.write(to: url)
        converted.merge(describe(file: url)) { a, _ in a }
      } else {
        converted["error"] = data == nil ? "no data" : "ImageIO could not decode it"
      }
      record("loadData+ImageIO-PNG", converted)
    }

    if registered.contains(UTType.fileURL.identifier) {
      let url: URL? = await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
      }
      var fields = describe(file: url?.isFileURL == true ? url : nil)
      fields["url"] = url?.absoluteString ?? ""
      record("fileURL", fields)
    }
  }

  for (index, pending) in promises.enumerated() {
    let result = await pending.result()
    var fields = describe(file: result.url)
    fields["promisedTypes"] = pending.types
    fields["error"] = result.error
    fields["ms"] = result.ms
    record("NSFilePromiseReceiver", fields)
  }
  if providers.isEmpty, promises.isEmpty { record("none", ["note": "no provider and no promise"]) }
  log(["zone": "memo", "drop": drop, "event": "received", "folder": folder.path])
}

/// A file promise asked for during the drop. AppKit raises "Could not get filename from URL" when a promise is received
/// after performDrop has returned (seen in this lab, 2026-11-18), so it is asked for at once and awaited later.
final class PendingPromise: @unchecked Sendable {
  let types: [String]
  private let lock = NSLock()
  private var outcome: (url: URL?, error: String, ms: Int)?
  private var waiters: [CheckedContinuation<(url: URL?, error: String, ms: Int), Never>] = []

  init(_ receiver: NSFilePromiseReceiver, into folder: URL) {
    types = receiver.fileTypes
    let start = Date()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: promiseQueue) { [self] url, error in
      finish((url, errorText(error), Int(Date().timeIntervalSince(start) * 1000)))
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [self] in finish((nil, "no file in 10 s", 10000)) }
  }

  private func finish(_ value: (url: URL?, error: String, ms: Int)) {
    let ready: [CheckedContinuation<(url: URL?, error: String, ms: Int), Never>] = lock.withLock {
      guard outcome == nil else { return [] }
      outcome = value
      defer { waiters = [] }
      return waiters
    }
    for waiter in ready { waiter.resume(returning: value) }
  }

  func result() async -> (url: URL?, error: String, ms: Int) {
    await withCheckedContinuation { continuation in
      let done: (url: URL?, error: String, ms: Int)? = lock.withLock {
        if outcome == nil { waiters.append(continuation) }
        return outcome
      }
      if let done { continuation.resume(returning: done) }
    }
  }
}

var dropCount = 0
var swiftUIPromises = false
/// Reads the raw pasteboard after SwiftUI's calls instead of before, to see whether reading it first changes them.
var dumpLast = false
let promiseQueue = OperationQueue()

struct MemoZone: View {
  @State private var hover = false
  var body: some View {
    Text("memo").frame(width: zoneSize.width, height: zoneSize.height)
      .background(hover ? Color.orange.opacity(0.5) : Color.gray.opacity(0.25))
      .onDrop(of: UTType.memoTakes, delegate: Delegate(hover: $hover))
  }

  struct Delegate: DropDelegate {
    @Binding var hover: Bool
    func validateDrop(info: DropInfo) -> Bool { true }
    func dropEntered(info: DropInfo) { hover = true }
    func dropExited(info: DropInfo) { hover = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func performDrop(info: DropInfo) -> Bool {
      hover = false
      dropCount += 1
      let drop = dropCount
      let pasteboard = NSPasteboard(name: .drag)
      if !dumpLast { dumpPasteboard(pasteboard, zone: "memo") }
      // What SwiftUI shows MEMO, one call at a time, since a call that raises cancels the drop and the log says
      // which one it was.
      log(["zone": "memo", "drop": drop, "event": "step", "step": "itemProviders(for: [.item])"])
      let items = info.itemProviders(for: [.item])
      log(["zone": "memo", "drop": drop, "event": "step", "step": "itemProviders(for: [.fileURL])", "items": items.map(\.registeredTypeIdentifiers)])
      let files = info.itemProviders(for: [.fileURL])
      log(["zone": "memo", "drop": drop, "event": "step", "step": "itemProviders(for: [.image])", "fileURLProviders": files.map(\.registeredTypeIdentifiers)])
      let images = info.itemProviders(for: [.image])
      log(["zone": "memo", "drop": drop, "event": "swiftui", "imageProviders": images.map(\.registeredTypeIdentifiers),
        "hasPromise": pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self])])
      // The same load, started inside performDrop rather than after it returns.
      for provider in images {
        for type in provider.registeredTypeIdentifiers where UTType(type)?.conforms(to: .image) == true {
          _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
            var fields: [String: Any] = ["zone": "memo", "drop": drop, "method": "loadDataRepresentation started in performDrop", "type": type,
              "loadedBytes": data?.count ?? -1, "error": errorText(error)]
            if let data { fields.merge(describe(pixelsOf: data)) { a, _ in a } }
            log(fields)
          }
        }
      }
      // The raw drag pasteboard, read inside performDrop.
      for (index, item) in (pasteboard.pasteboardItems ?? []).enumerated() {
        for type in item.types where UTType(type.rawValue)?.conforms(to: .image) == true {
          let data = item.data(forType: type)
          var fields: [String: Any] = ["zone": "memo", "drop": drop, "method": "NSPasteboardItem.data in performDrop", "item": index,
            "type": type.rawValue, "loadedBytes": data?.count ?? -1]
          if let data, let png = pngWithImageIO(data) {
            let url = inbox.appending(path: "drop-\(drop)/raw-\(index).png")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: url)
            fields.merge(describe(file: url)) { a, _ in a }
          }
          log(fields)
        }
      }
      if dumpLast { dumpPasteboard(pasteboard, zone: "memo") }
      // MEMO before the fix read only the file providers when there were any; the lab reads both.
      let providers = files + images
      // A promise received from a SwiftUI drop raises "Could not get filename from URL:" and cancels the drop (seen with
      // Chrome, 2026-11-18), so this zone leaves promises to the AppKit zone, unless --swiftui-promises asks for the crash.
      let receivers = swiftUIPromises ? pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [] : []
      let promises = receivers.enumerated().map { PendingPromise($1, into: inbox.appending(path: "drop-\(drop)/promise-\($0)")) }
      nonisolated(unsafe) let handoff = (providers, promises)
      Task.detached { await receiveEveryWay(providers: handoff.0, promises: handoff.1, drop: drop) }
      return true
    }
  }
}

// MARK: Zones 2 and 3: the types a card takes, and the notes type alone

/// Zone 2 registers what a MEMO card registers (notes, file URL, image, promise); zone 3 the notes type alone. Each
/// logs validate, entered and perform, to see which drags SwiftUI hands them within one app.
struct NotesZone: View {
  let name: String
  let types: [UTType]
  @State private var hover = false
  var body: some View {
    Text(name).frame(width: zoneSize.width, height: zoneSize.height)
      .background(hover ? Color.orange.opacity(0.5) : Color.gray.opacity(0.25))
      .onDrop(of: types, delegate: Delegate(name: name, hover: $hover))
  }
  struct Delegate: DropDelegate {
    let name: String
    @Binding var hover: Bool
    func validateDrop(info: DropInfo) -> Bool {
      log(["zone": name, "event": "validate", "notes": info.hasItemsConforming(to: [.memoNotes])])
      return true
    }
    func dropEntered(info: DropInfo) { hover = true; log(["zone": name, "event": "entered"]) }
    func dropExited(info: DropInfo) { hover = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: proposal) }
    func performDrop(info: DropInfo) -> Bool {
      hover = false
      log(["zone": name, "event": "perform", "providers": info.itemProviders(for: [.memoNotes]).count, "text": info.hasItemsConforming(to: [.plainText])])
      return true
    }
  }
}
/// The operation the notes zones propose: MEMO's cards propose a move.
var proposal: DropOperation = .move

// MARK: Zone 1: every type, raw

final class AppKitZone: NSView {
  var hover = false { didSet { needsDisplay = true } }
  override init(frame: NSRect) {
    super.init(frame: frame)
    let types = [
      "public.file-url", "public.url", "public.png", "public.jpeg", "public.tiff", "org.webmproject.webp", "com.compuserve.gif",
      "public.heic", "public.image", "public.utf8-plain-text", "public.html", "io.github.ikusaba-tohki-0415.memo.notes",
      "com.apple.pasteboard.promised-file-content-type", "com.apple.pasteboard.promised-file-url", "com.apple.NSFilePromiseItemMetaData",
      "NSFilenamesPboardType", "NSPromiseContentsPboardType", "Apple files promise pasteboard type",
    ]
    registerForDraggedTypes(types.map { NSPasteboard.PasteboardType($0) } + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ dirtyRect: NSRect) {
    (hover ? NSColor.orange.withAlphaComponent(0.5) : NSColor.gray.withAlphaComponent(0.25)).setFill()
    bounds.fill()
    ("appkit" as NSString).draw(at: NSPoint(x: 10, y: 10), withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    hover = true
    return .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { hover = false }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    hover = false
    dropCount += 1
    let drop = dropCount
    let pasteboard = sender.draggingPasteboard
    dumpPasteboard(pasteboard, zone: "appkit")
    // What the source allows: a Finder folder on the same volume moves a file when the source allows a move.
    log(["zone": "appkit", "drop": drop, "event": "operations", "sourceMask": sender.draggingSourceOperationMask.rawValue,
      "copy": sender.draggingSourceOperationMask.contains(.copy), "move": sender.draggingSourceOperationMask.contains(.move),
      "generic": sender.draggingSourceOperationMask.contains(.generic)])
    let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
    let promises = receivers.enumerated().map { PendingPromise($1, into: inbox.appending(path: "drop-\(drop)/promise-\($0)")) }
    let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    Task.detached {
      for url in urls {
        var fields = describe(file: url)
        fields.merge(["zone": "appkit", "drop": drop, "method": "fileURL (AppKit)", "url": url.path]) { _, b in b }
        log(fields)
      }
      for (index, pending) in promises.enumerated() {
        let result = await pending.result()
        var fields = describe(file: result.url)
        fields.merge(["zone": "appkit", "drop": drop, "method": "NSFilePromiseReceiver (AppKit)", "promise": index,
          "promisedTypes": pending.types, "error": result.error, "ms": result.ms]) { _, b in b }
        log(fields)
      }
      log(["zone": "appkit", "drop": drop, "event": "received"])
    }
    return true
  }
}

// MARK: The source: a picture sent out every way

/// What the lab's source offers, built from the PNG at `sendFile`.
///   url          the file's URL, as an NSURL object
///   png          PNG data
///   filerep      NSItemProvider.registerFileRepresentation for public.png
///   contents     NSItemProvider(contentsOf:)
///   promise      an AppKit NSFilePromiseProvider for public.png
/// `+notes` adds MEMO's own io.github.ikusaba-tohki-0415.memo.notes data, as a card drag carries (`+ownnotes` with .ownProcess visibility);
/// `+text` a plain-text string; `png+url` both on one provider.
/// With more than one --send-file: `filenames` puts every path under the legacy NSFilenamesPboardType on the one
/// provider; `append` writes the other files' URLs onto the drag pasteboard as items of their own once SwiftUI's drag
/// has begun; `appurls` is AppKit's own drag of one item per file URL, the first item with the notes and text if asked;
/// `promises` one NSFilePromiseProvider per file, written only when a receiver asks, the first with the notes and text if
/// asked; `lazyurls` like `appurls`, but each file URL handed out only when a receiver asks for it
/// (NSPasteboardItemDataProvider), as a source that copies its files late would.
var variant = "png"
var sendFiles: [URL] = []
var sendFile: URL? { sendFiles.first }

func notesData() -> Data { Data(#"["00000000-0000-0000-0000-000000000000"]"#.utf8) }

func makeProvider(for variant: String, file: URL) -> NSItemProvider {
  let parts = Set(variant.split(separator: "+").map(String.init))
  let provider = parts.contains("contents") ? (NSItemProvider(contentsOf: file) ?? NSItemProvider()) : NSItemProvider()
  if parts.contains("notes") || parts.contains("ownnotes") {
    provider.registerDataRepresentation(for: .memoNotes, visibility: parts.contains("ownnotes") ? .ownProcess : .all) { completion in
      completion(notesData(), nil)
      return nil
    }
  }
  if parts.contains("png") {
    provider.registerDataRepresentation(for: .png, visibility: .all) { completion in
      completion(try? Data(contentsOf: file), nil)
      return nil
    }
  }
  if parts.contains("filerep") {
    provider.registerFileRepresentation(for: .png, visibility: .all, openInPlace: false) { completion in
      completion(file, false, nil)
      return nil
    }
  }
  if parts.contains("url") { provider.registerObject(file as NSURL, visibility: .all) }
  if parts.contains("text") { provider.registerObject("lab note text\nsecond line" as NSString, visibility: .all) }
  if parts.contains("filenames") {
    provider.registerDataRepresentation(forTypeIdentifier: "NSFilenamesPboardType", visibility: .all) { completion in
      completion(try? PropertyListSerialization.data(fromPropertyList: sendFiles.map(\.path), format: .xml, options: 0), nil)
      return nil
    }
  }
  if parts.contains("append") {
    DispatchQueue.main.async {
      let added = NSPasteboard(name: .drag).writeObjects(sendFiles.dropFirst().map { $0 as NSURL })
      log(["event": "appended", "ok": added, "items": NSPasteboard(name: .drag).pasteboardItems?.count ?? 0])
    }
  }
  provider.suggestedName = file.deletingPathExtension().lastPathComponent
  return provider
}

struct ProviderSource: View {
  var body: some View {
    Text("source").frame(width: sourceSize.width, height: sourceSize.height)
      .background(Color.pink.opacity(0.6))
      .onDrag {
        log(["event": "onDrag", "variant": variant])
        return makeProvider(for: variant, file: sendFile!)
      }
  }
}

/// Writes a promise's file: the provider's userInfo when it names one, else the first file.
final class PromiseWriter: NSObject, NSFilePromiseProviderDelegate {
  func file(of provider: NSFilePromiseProvider) -> URL { provider.userInfo as? URL ?? sendFile! }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { file(of: provider).lastPathComponent }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
    log(["event": "promise written", "to": url.path])
    do { try FileManager.default.copyItem(at: file(of: provider), to: url); completionHandler(nil) } catch { completionHandler(error) }
  }
}
let promiseWriter = PromiseWriter()

/// A promise of the PNG, with the notes type on the same item when asked.
final class PromiseWithNotes: NSFilePromiseProvider {
  var withNotes = false
  var withPNG = false
  var withText = false
  override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    var types = super.writableTypes(for: pasteboard)
    if withNotes { types.append(.init("io.github.ikusaba-tohki-0415.memo.notes")) }
    if withPNG { types.append(.png) }
    if withText { types.append(.string) }
    return types
  }
  override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
    if type.rawValue == "io.github.ikusaba-tohki-0415.memo.notes" { return notesData() }
    if type == .string { return "lab note text\nsecond line" }
    if type == .png { return try? Data(contentsOf: sendFile!) }
    return super.pasteboardPropertyList(forType: type)
  }
}

/// One file's URL, handed to the pasteboard only when a receiver asks for it.
final class LazyURL: NSObject, NSPasteboardItemDataProvider {
  let file: URL
  init(_ file: URL) { self.file = file }
  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
    log(["event": "url provided", "file": file.lastPathComponent, "type": type.rawValue])
    item.setString(file.absoluteString, forType: type)
  }
}
var lazyURLs: [LazyURL] = []

final class PromiseSource: NSView, NSDraggingSource {
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move] }
  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    log(["event": "drag ended", "operation": operation.rawValue])
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {
    if variant.hasPrefix("promises") {
      let items = sendFiles.enumerated().map { index, file in
        let promise = PromiseWithNotes(fileType: UTType.png.identifier, delegate: promiseWriter)
        promise.userInfo = file
        promise.withNotes = index == 0 && variant.contains("notes")
        promise.withText = index == 0 && variant.contains("text")
        let item = NSDraggingItem(pasteboardWriter: promise)
        item.setDraggingFrame(bounds, contents: NSImage(contentsOf: file))
        return item
      }
      log(["event": "beginDraggingSession", "variant": variant, "items": items.count])
      beginDraggingSession(with: items, event: event, source: self)
      return
    }
    if variant.hasPrefix("lazyurls") {
      lazyURLs = sendFiles.map(LazyURL.init)
      let items = sendFiles.enumerated().map { index, file in
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setDataProvider(lazyURLs[index], forTypes: [.fileURL])
        if index == 0, variant.contains("notes") { pasteboardItem.setData(notesData(), forType: .init("io.github.ikusaba-tohki-0415.memo.notes")) }
        if index == 0, variant.contains("text") { pasteboardItem.setString("lab note text\nsecond line", forType: .string) }
        let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
        item.setDraggingFrame(bounds, contents: NSImage(contentsOf: file))
        return item
      }
      log(["event": "beginDraggingSession", "variant": variant, "items": items.count])
      beginDraggingSession(with: items, event: event, source: self)
      return
    }
    if variant.hasPrefix("appurls") {
      // One item per file, as Finder drags several files; the first also carries the notes and text if asked.
      let items = sendFiles.enumerated().map { index, file in
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(file.absoluteString, forType: .fileURL)
        if index == 0, variant.contains("notes") { pasteboardItem.setData(notesData(), forType: .init("io.github.ikusaba-tohki-0415.memo.notes")) }
        if index == 0, variant.contains("text") { pasteboardItem.setString("lab note text\nsecond line", forType: .string) }
        let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
        item.setDraggingFrame(bounds, contents: NSImage(contentsOf: file))
        return item
      }
      log(["event": "beginDraggingSession", "variant": variant, "items": items.count])
      beginDraggingSession(with: items, event: event, source: self)
      return
    }
    if variant.hasPrefix("appurl") {
      // AppKit's own drag of a file URL, the way Finder drags a file, with MEMO's notes type on the same item if asked.
      let pasteboardItem = NSPasteboardItem()
      pasteboardItem.setString(sendFile!.absoluteString, forType: .fileURL)
      if variant.contains("notes") { pasteboardItem.setData(notesData(), forType: .init("io.github.ikusaba-tohki-0415.memo.notes")) }
      log(["event": "beginDraggingSession", "variant": variant])
      let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
      item.setDraggingFrame(bounds, contents: NSImage(contentsOf: sendFile!))
      beginDraggingSession(with: [item], event: event, source: self)
      return
    }
    let promise = PromiseWithNotes(fileType: UTType.png.identifier, delegate: promiseWriter)
    promise.withNotes = variant.contains("notes")
    promise.withPNG = variant.contains("png")
    log(["event": "beginDraggingSession", "variant": variant])
    let item = NSDraggingItem(pasteboardWriter: promise)
    item.setDraggingFrame(bounds, contents: NSImage(contentsOf: sendFile!))
    beginDraggingSession(with: [item], event: event, source: self)
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemPurple.withAlphaComponent(0.6).setFill()
    bounds.fill()
  }
}

// MARK: Windows

let zoneSize = CGSize(width: 170, height: 170)
let sourceSize = CGSize(width: 120, height: 120)
/// Top left of the zones and of the source, in screen points from the top of the main screen.
let zonesOrigin = CGPoint(x: 560, y: 110)
let sourceOrigin = CGPoint(x: 560, y: 310)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screenHeight = NSScreen.screens[0].frame.height

func panel(_ origin: CGPoint, _ size: CGSize, _ view: NSView) -> NSPanel {
  let window = NSPanel(
    contentRect: NSRect(x: origin.x, y: screenHeight - origin.y - size.height, width: size.width, height: size.height),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  window.level = .floating + 3
  window.contentView = view
  window.orderFrontRegardless()
  return window
}

let row = NSStackView(views: [
  NSHostingView(rootView: MemoZone()), AppKitZone(frame: NSRect(origin: .zero, size: zoneSize)),
  NSHostingView(rootView: NotesZone(name: "card", types: [.memoNotes, .fileURL, .image, .promisedFile])),
  NSHostingView(rootView: NotesZone(name: "notes", types: [.memoNotes])),
])
row.spacing = 10
for view in row.views { view.widthAnchor.constraint(equalToConstant: zoneSize.width).isActive = true }
let zonesWindow = panel(zonesOrigin, CGSize(width: zoneSize.width * 4 + 30, height: zoneSize.height), row)
var sourceWindow: NSPanel?

func point(_ text: Substring) -> CGPoint {
  switch text {
  case "zone0": return CGPoint(x: zonesOrigin.x + zoneSize.width / 2, y: zonesOrigin.y + zoneSize.height / 2)
  case "zone1": return CGPoint(x: zonesOrigin.x + zoneSize.width * 1.5 + 10, y: zonesOrigin.y + zoneSize.height / 2)
  case "zone2": return CGPoint(x: zonesOrigin.x + zoneSize.width * 2.5 + 20, y: zonesOrigin.y + zoneSize.height / 2)
  case "zone3": return CGPoint(x: zonesOrigin.x + zoneSize.width * 3.5 + 30, y: zonesOrigin.y + zoneSize.height / 2)
  case "source": return CGPoint(x: sourceOrigin.x + sourceSize.width / 2, y: sourceOrigin.y + sourceSize.height / 2)
  default:
    let xy = text.split(separator: ",").map { Double($0)! }
    return CGPoint(x: xy[0], y: xy[1])
  }
}

// MARK: Driving a drag

/// The pid of the app that owns the screen point, as accessibility reports it, else the frontmost window there, since
/// accessibility does not list an accessory app's borderless panels (a second lab's zones).
func owner(of point: CGPoint) -> pid_t? {
  var element: AXUIElement?
  if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success, let element {
    var pid: pid_t = 0
    if AXUIElementGetPid(element, &pid) == .success { return pid }
  }
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  let top = windows.first { info in
    guard let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
    return rect.contains(point) && (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
  }
  return top?[kCGWindowOwnerPID as String] as? pid_t
}

func guardPoint(_ point: CGPoint, _ role: String) -> Bool {
  // The lab's own windows are known by frame; accessibility does not list an accessory app's borderless panels.
  let flipped = CGPoint(x: point.x, y: screenHeight - point.y)
  if NSApp.windows.contains(where: { $0.isVisible && $0.frame.contains(flipped) }) { return true }
  let pid = owner(of: point)
  guard let pid, allowedPids.contains(pid) else {
    log(["event": "refused", "role": role, "point": "\(point.x),\(point.y)", "owner": pid.map { Int($0) } ?? -1])
    return false
  }
  return true
}

func post(_ type: CGEventType, _ point: CGPoint) {
  let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)
  event?.flags = []
  event?.post(tap: .cghidEventTap)
}

func pump(_ seconds: Double) {
  let deadline = Date().addingTimeInterval(seconds)
  repeat {
    for mode in [RunLoop.Mode.default, .eventTracking] {
      RunLoop.current.run(mode: mode, before: Date().addingTimeInterval(0.004))
      while let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: mode, dequeue: true) { NSApp.sendEvent(event) }
    }
  } while Date() < deadline
}

/// Seconds since the last keyboard or mouse event of any kind, the owner's included.
func idleSeconds() -> Double {
  CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
}

/// The owner may be using the Mac. A drag starts only after `minIdle` seconds without input, and stops if the
/// pointer is moved away from where the lab last put it.
var minIdle = 30.0
/// An app of the lab's to bring forward before each drag, such as the throwaway Chrome a drag starts in.
var activatePid: pid_t?

func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

/// Posted from another thread, because AppKit runs a drag the lab starts inside the call that starts it.
func drag(from start: CGPoint, to target: CGPoint) {
  var waited = 0.0
  while idleSeconds() < minIdle {
    if waited == 0 { log(["event": "waiting for idle", "idle": idleSeconds(), "need": minIdle]) }
    pump(1)
    waited += 1
  }
  if let activatePid {
    // NSRunningApplication.activate from this background lab is refused while another app is in front; System Events
    // brings the app forward.
    let script = Process()
    script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    script.arguments = ["-e", "tell application \"System Events\" to set frontmost of (first process whose unix id is \(activatePid)) to true"]
    try? script.run()
    script.waitUntilExit()
    pump(0.8)
  }
  guard guardPoint(start, "start"), guardPoint(target, "target") else { return }
  log(["event": "drag", "from": "\(start.x),\(start.y)", "to": "\(target.x),\(target.y)", "fromOwner": Int(owner(of: start) ?? -1)])
  let finished = DispatchSemaphore(value: 0)
  let interrupted = Locked(false)
  Thread.detachNewThread {
    var last = start
    func move(_ type: CGEventType, _ point: CGPoint) -> Bool {
      let now = cursor()
      if hypot(now.x - last.x, now.y - last.y) > 4 {
        interrupted.set(true)
        post(.leftMouseUp, start)  // dropped back on its source, which cancels the drag
        return false
      }
      post(type, point)
      last = point
      return true
    }
    post(.mouseMoved, start)
    Thread.sleep(forTimeInterval: 0.3)
    post(.leftMouseDown, start)
    Thread.sleep(forTimeInterval: 0.35)
    var steps: [CGPoint] = (1...30).map { step in
      let f = CGFloat(step) / 30
      return CGPoint(x: start.x + (target.x - start.x) * f, y: start.y + (target.y - start.y) * f)
    }
    for _ in 0..<6 { steps += [CGPoint(x: target.x + 1, y: target.y), target] }
    var ok = true
    for point in steps where ok {
      ok = move(.leftMouseDragged, point)
      Thread.sleep(forTimeInterval: 0.04)
    }
    if ok { _ = move(.leftMouseUp, target) }
    finished.signal()
  }
  while finished.wait(timeout: .now()) == .timedOut { pump(0.03) }
  if interrupted.get() { log(["event": "interrupted", "note": "the pointer moved during the drag; dropped back on the source"]) }
}

final class Locked<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value
  init(_ value: Value) { self.value = value }
  func get() -> Value { lock.withLock { value } }
  func set(_ new: Value) { lock.withLock { value = new } }
  func swap(_ new: Value) -> Value { lock.withLock { let old = value; value = new; return old } }
}

// MARK: Arguments and actions

while let first = arguments.first {
  arguments.removeFirst()
  switch first {
  case "--allow-pid": allowedPids.insert(pid_t(arguments.removeFirst())!)
  case "--ref":
    let url = URL(fileURLWithPath: arguments.removeFirst())
    guard let data = try? Data(contentsOf: url), let pixels = Pixels(data: data) else {
      print("cannot decode \(url.path)")
      exit(2)
    }
    references.append(("ref " + url.lastPathComponent, pixels))
    log(["event": "reference", "file": url.path, "bytes": data.count, "size": "\(pixels.width)x\(pixels.height)", "pixelHash": pixels.hash])
  case "--swiftui-promises": swiftUIPromises = true
  case "--propose-copy": proposal = .copy
  case "--dump-last": dumpLast = true
  case "--activate": activatePid = pid_t(arguments.removeFirst())!
  case "--min-idle": minIdle = Double(arguments.removeFirst())!
  case "--source-only": zonesWindow.orderOut(nil)
  case "--send-file": sendFiles.append(URL(fileURLWithPath: arguments.removeFirst()))
  default: actions.append(first)
  }
}

pump(0.5)
for action in actions {
  let parts = action.split(separator: ":")
  switch parts[0] {
  case "wait": pump(Double(parts[1]) ?? 30)
  case "drag":
    drag(from: point(parts[1]), to: point(parts[2]))
    pump(3)
  case "send":
    variant = String(parts[1])
    precondition(sendFile != nil, "send needs --send-file PNG")
    sourceWindow?.orderOut(nil)
    let view: NSView = variant.hasPrefix("promise") || variant.hasPrefix("appurl") || variant.hasPrefix("lazyurls") ? PromiseSource(frame: NSRect(origin: .zero, size: sourceSize)) : NSHostingView(rootView: ProviderSource())
    sourceWindow = panel(sourceOrigin, sourceSize, view)
    pump(0.4)
    drag(from: point("source"), to: point(parts[2]))
    pump(3)
  case "offer":
    // The source alone, for a person to drag by hand, for SECONDS.
    variant = String(parts[1])
    precondition(sendFile != nil, "offer needs --send-file PNG")
    sourceWindow?.orderOut(nil)
    let view: NSView = variant.hasPrefix("promise") || variant.hasPrefix("appurl") || variant.hasPrefix("lazyurls") ? PromiseSource(frame: NSRect(origin: .zero, size: sourceSize)) : NSHostingView(rootView: ProviderSource())
    sourceWindow = panel(sourceOrigin, sourceSize, view)
    pump(Double(parts[2]) ?? 20)
  default:
    print("unknown action \(action)")
    exit(2)
  }
}
pump(1)
log(["event": "done"])
