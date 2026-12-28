import AppKit
import MemoCore
import MemoEvents
import UniformTypeIdentifiers

/// Where attachments come from outside the panel, and how a copy leaves it: the clipboard, a drag, the file picker.
@MainActor
enum AttachmentIntake {
  // MARK: Clipboard

  /// What the clipboard holds, as the pure model sees it.
  static func contents(of pasteboard: NSPasteboard) -> PasteContents {
    let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return PasteContents(
      types: SelectionClipboard.typeNames(of: pasteboard), fileURLs: files, hasImage: pasteboard.availableType(from: imageTypes) != nil,
      text: pasteboard.string(forType: .string))
  }

  /// The files on the clipboard, or else its pictures saved as new images, one per item: MEMO copies a note of
  /// several pictures as one item each. Reading a picture can mean converting it (a TIFF, or a type the pasteboard
  /// translates), most of a second for a large one, so this runs off the main thread, the pasteboard found by name.
  nonisolated static func sources(fromPasteboardNamed name: NSPasteboard.Name, contents: PasteContents) -> [AttachmentSource] {
    sources(from: NSPasteboard(name: name), contents: contents)
  }

  nonisolated private static func sources(from pasteboard: NSPasteboard, contents: PasteContents) -> [AttachmentSource] {
    if !contents.fileURLs.isEmpty { return contents.fileURLs.map { .file($0) } }
    let items = pasteboard.pasteboardItems ?? []
    let pictures = items.compactMap(image(in:))
    if !pictures.isEmpty { return pictures.map { .image($0.data, title: "Pasted image", ext: $0.ext) } }
    return image(in: pasteboard).map { [.image($0.data, title: "Pasted image", ext: $0.ext)] } ?? []
  }

  nonisolated private static func image(in item: NSPasteboardItem) -> (data: Data, ext: String)? {
    if let png = item.data(forType: .png) { return (png, "png") }
    if let data = item.data(forType: jpeg) { return (data, "jpg") }
    guard let tiff = item.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else { return nil }
    return (png, "png")
  }

  nonisolated private static let jpeg = NSPasteboard.PasteboardType("public.jpeg")
  private static let imageTypes: [NSPasteboard.PasteboardType] = [.png, jpeg, .tiff]

  /// A picture on the clipboard as the bytes of an image file: PNG and JPEG as they are, TIFF converted to PNG.
  nonisolated private static func image(in pasteboard: NSPasteboard) -> (data: Data, ext: String)? {
    if let png = pasteboard.data(forType: .png) { return (png, "png") }
    if let data = pasteboard.data(forType: jpeg) { return (data, "jpg") }
    guard let tiff = pasteboard.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else { return nil }
    return (png, "png")
  }

  /// Pictures larger than this together go as files, not as image data on the clipboard.
  private static let maxPictureBytes = 40_000_000

  /// Copied notes leave as their text with the files they carry. A copy with no files is the text alone, as it always was.
  ///
  /// Browsers and apps built on them (ChatGPT, Claude, Slack) hand a paste either the files or the text and the picture,
  /// never the text beside file URLs, but they do take text and PNG data together. So notes whose files are all PNG
  /// pictures, which is what screenshots and drawings are, leave as the text with the picture as image data on the
  /// same item, and each further picture as an item of its own. Any other file goes as a file URL after the text.
  /// Returns whether the pasteboard took it.
  static func write(text: String, files: [URL], to pasteboard: NSPasteboard) -> Bool {
    pasteboard.clearContents()
    guard !files.isEmpty else { return pasteboard.setString(text, forType: .string) }
    if let pictures = pngData(of: files) {
      let items = pictures.enumerated().map { index, data in
        let item = NSPasteboardItem()
        if index == 0, !text.isEmpty { item.setString(text, forType: .string) }
        item.setData(data, forType: .png)
        return item
      }
      return pasteboard.writeObjects(items)
    }
    var objects: [any NSPasteboardWriting] = []
    if !text.isEmpty {
      let item = NSPasteboardItem()
      item.setString(text, forType: .string)
      objects.append(item)
    }
    return pasteboard.writeObjects(objects + files.map { $0 as NSURL })
  }

  private static func pngData(of files: [URL]) -> [Data]? {
    guard files.allSatisfy({ $0.pathExtension.lowercased() == "png" }) else { return nil }
    var total = 0
    var pictures: [Data] = []
    for file in files {
      guard let data = try? Data(contentsOf: file) else { return nil }
      total += data.count
      guard total <= maxPictureBytes else { return nil }
      pictures.append(data)
    }
    return pictures
  }

  // MARK: Drag and drop

  /// How a dropped picture that is neither PNG nor JPEG is saved, such as a WebP from a web page. PNG, so a copy of the
  /// note pastes into a browser chat as text and picture together (kept by the council of 2026-11-20).
  nonisolated static let droppedPictureFormat: DroppedPictureFormat = .png

  /// Every item of the drag under way, read from its pasteboard. Called during the drop: once the drop returns, a
  /// browser no longer hands out the picture, and an item provider asked for it then fails (tests/probes/drop-lab.swift).
  static func droppedItems(from pasteboard: NSPasteboard) -> [DroppedItem] {
    (pasteboard.pasteboardItems ?? []).map { item in
      let types = item.types.map(\.rawValue)
      // Finder names a file by a file reference URL, which filePathURL turns into its path.
      let fileURL = item.string(forType: .fileURL).flatMap(URL.init(string:)).flatMap { ($0 as NSURL).filePathURL }
      let picture = fileURL == nil
        ? DroppedItem.pictureType(in: types).flatMap { type in item.data(forType: .init(type)).map { DroppedPicture(type: type, data: $0) } } : nil
      return DroppedItem(types: types, fileURL: fileURL, picture: picture)
    }
  }

  /// What the dropped items attach: their files, and their pictures saved as image files. Also the picture types whose
  /// bytes were not a picture, for the message when nothing attaches.
  /// Decodes and may re-encode pictures, which takes most of a second for a large photo, so it runs off the main thread.
  nonisolated static func sources(from items: [DroppedItem]) -> (sources: [AttachmentSource], undecodable: [String]) {
    var sources: [AttachmentSource] = []
    var undecodable: [String] = []
    for item in items {
      switch DropContents.take(item) {
      case .file(let url): sources.append(.file(url))
      case .picture(let picture):
        if let file = DropContents.pictureFile(picture, format: droppedPictureFormat) {
          sources.append(.image(file.data, title: "Dropped image", ext: file.ext))
        } else {
          undecodable.append(picture.type)
        }
      case .promise, .nothing: break
      }
    }
    return (sources, undecodable)
  }

  /// Files a source app promised, asked for during the drop: AppKit raises when a promise is received after the drop
  /// has returned, which would end MEMO. `files()` waits for them, at most `timeout` seconds, in a folder of their own
  /// that `discard` removes once they are copied in.
  final class PromisedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [URL] = []
    private var answered = 0
    private var waiter: CheckedContinuation<[URL], Never>?
    private var finished = false
    let expected: Int
    let folder: URL?

    @MainActor
    init(_ receivers: [NSFilePromiseReceiver], timeout: TimeInterval = 20) {
      expected = receivers.reduce(0) { $0 + max($1.fileTypes.count, 1) }
      guard expected > 0 else {
        folder = nil
        finished = true
        return
      }
      let folder = FileManager.default.temporaryDirectory.appending(path: "MEMO-drop-\(UUID().uuidString)", directoryHint: .isDirectory)
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      self.folder = folder
      let queue = OperationQueue()
      // The reader runs on `queue`. Written inside this main-actor init without @Sendable, it was taken as main-actor
      // code, and Swift's isolation check stopped MEMO when the queue called it (e2e attach, 2026-11-19).
      let reader: @Sendable (URL, (any Error)?) -> Void = { [self] url, error in
        // The source app chose the error's domain and text, so only its kind and number are logged.
        if let code = error.map({ SystemCode($0) }) {
          Diagnostics.drop.error("promise failed: \(code.domain.rawValue, privacy: .public) \(code.number, privacy: .public)")
        }
        add(error == nil ? url : nil)
      }
      for receiver in receivers {
        receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue, reader: reader)
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { @Sendable [self] in finish() }
    }

    private func add(_ url: URL?) {
      let done = lock.withLock { () -> Bool in
        answered += 1
        if let url { received.append(url) }
        return answered >= expected
      }
      if done { finish() }
    }

    private func finish() {
      let (waiter, files) = lock.withLock { () -> (CheckedContinuation<[URL], Never>?, [URL]) in
        finished = true
        defer { self.waiter = nil }
        return (self.waiter, received)
      }
      waiter?.resume(returning: files)
    }

    func files() async -> [URL] {
      await withCheckedContinuation { continuation in
        let ready: [URL]? = lock.withLock {
          if finished { return received }
          waiter = continuation
          return nil
        }
        if let ready { continuation.resume(returning: ready) }
      }
    }

    func discard() {
      if let folder { try? FileManager.default.removeItem(at: folder) }
    }
  }

  static func text(from provider: NSItemProvider) async -> String? {
    await withCheckedContinuation { continuation in
      _ = provider.loadObject(ofClass: NSString.self) { text, _ in continuation.resume(returning: (text as? NSString).map { $0 as String }) }
    }
  }

  /// Copies of attachments for a drag out of the panel, each in a folder of its own. An app that opens a dropped file in
  /// place, such as Preview from the Dock, gets the copy, so its autosave, Rename or Move To cannot change or take the
  /// note's own file. On APFS a copy is a clone, so it is instant at any size. Each copy is a signpost
  /// (`Diagnostics.drag`).
  ///
  /// Copies from earlier drags that are over an hour old are then removed, once per drag and off the main thread: a
  /// receiving app has read its copy by then. On the main thread, once per file, listing a temporary folder of 8,800
  /// entries put 100 ms or more between the gesture and the drag session, and a quick drag whose session began less than
  /// 20 ms before the button came up almost never reached the page (drag bench, 2026-12-07).
  static func dragCopies(of files: [URL]) -> [URL] {
    guard !files.isEmpty else { return [] }
    let start = ContinuousClock.now
    var copies: [URL] = []
    var outcome = Outcome.ok
    for file in files {
      do { copies.append(try dragCopy(of: file)) } catch {
        let code = SystemCode(error)
        Diagnostics.drop.error("drag copy failed: \(code.domain.rawValue, privacy: .public) \(code.number, privacy: .public)")
        outcome = .failed(.unwritable, error)
      }
    }
    Events.record(.dragCopy, outcome, since: start, count: copies.count)
    sweepQueue.async(execute: sweepDragCopies)
    return copies
  }

  private static func dragCopy(of file: URL) throws -> URL {
    let fileManager = FileManager.default
    let folder = dragFolder.appending(path: "MEMO-drag-\(UUID().uuidString)", directoryHint: .isDirectory)
    let copy = folder.appending(path: file.lastPathComponent)
    try Diagnostics.drag.withIntervalSignpost("copy") {
      try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
      try fileManager.copyItem(at: file, to: copy)
    }
    return copy
  }

  nonisolated private static let sweepQueue = DispatchQueue(label: "io.github.ikusaba-tohki-0415.memo.drag-sweep", qos: .utility)

  nonisolated private static func sweepDragCopies() {
    let fileManager = FileManager.default
    Diagnostics.drag.withIntervalSignpost("sweep") {
      let old = (try? fileManager.contentsOfDirectory(at: dragFolder, includingPropertiesForKeys: [.creationDateKey])) ?? []
      for folder in old where folder.lastPathComponent.hasPrefix("MEMO-drag-") {
        let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        if created < Date(timeIntervalSinceNow: -3600) { try? fileManager.removeItem(at: folder) }
      }
    }
  }

  /// Where drag copies go: the temporary folder, or MEMO_DRAG_DIR when a test run gives one, so the run's copies and
  /// the sweep above stay out of the temporary folder the owner's MEMO shares.
  nonisolated static let dragFolder = ProcessInfo.processInfo.environment["MEMO_DRAG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.temporaryDirectory

  // MARK: File picker

  /// Shows the open panel above the floating notes panel, and returns what the user chose.
  static func chooseFiles() async -> [URL] {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.prompt = "Attach"
    panel.message = "Choose files to attach to your note"
    panel.level = .floating + 1
    NSApp.activate()
    return await withCheckedContinuation { continuation in
      panel.begin { response in
        MainActor.assumeIsolated { continuation.resume(returning: response == .OK ? panel.urls : []) }
      }
    }
  }
}
