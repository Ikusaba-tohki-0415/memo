import Foundation
import MemoEvents

/// Where a file comes from when it is attached.
public enum AttachmentSource: Sendable {
  /// Copied into the folder. The original is never moved or changed. A folder or a package such as `Doc.rtfd` is
  /// copied whole, its symlinks as links.
  case file(URL)
  /// `name` is the file name with its extension. It is cleaned up, and made unique if the folder already has it.
  case data(Data, name: String)

  /// Image bytes under a readable, time-stamped name such as `Drawing-2026-11-18-153012.png`.
  public static func image(_ data: Data, title: String = "Image", ext: String = "png", at date: Date = Date()) -> Self {
    .data(data, name: AttachmentName.stamped(title, ext: ext, at: date))
  }
}

public struct AttachResult: Equatable, Sendable {
  public var added: [Attachment] = []
  public var failures: [AttachmentError] = []
  public init() {}
}

public enum AttachmentError: Error, Equatable, Sendable, LocalizedError {
  case tooLarge(name: String, bytes: Int)
  case holdsAttachments(name: String)
  case notFound(name: String)
  case unreadable(name: String, reason: String)
  case unwritable(reason: String)

  /// What the panel tells the user.
  public var errorDescription: String? {
    switch self {
    case .tooLarge(let name, _): "“\(name)” is over \(AttachmentFolder.maxBytes / 1_000_000) MB, so it was not attached"
    case .holdsAttachments(let name): "“\(name)” holds MEMO’s attachments folder, so it was not attached"
    case .notFound(let name): "“\(name)” was not found, so it was not attached"
    case .unreadable(let name, let reason): "Can’t read “\(name)”: \(reason)"
    case .unwritable(let reason): "Can’t save the attachment: \(reason)"
    }
  }

  /// What the event log calls it: the kind, without the name or the reason.
  public var fault: Fault {
    switch self {
    case .tooLarge: .tooLarge
    case .holdsAttachments: .holdsAttachments
    case .notFound: .notFound
    case .unreadable: .unreadable
    case .unwritable: .unwritable
    }
  }
}

/// The `attachments` folder beside the notes file. A symlinked notes file keeps its attachments beside the file it
/// points at, so a notes folder that is synced or versioned takes its attachments along.
public struct AttachmentFolder: Sendable {
  /// A file over this size is refused, so a stray drop of a video cannot fill the disk. A folder counts its files together.
  public static let maxBytes = 100_000_000

  public let url: URL

  public init(notesFile: URL) {
    url = notesFile.resolvingLinks.deletingLastPathComponent().appending(path: Attachment.directoryName)
  }

  public func fileURL(for attachment: Attachment) -> URL { url.appending(path: attachment.name) }

  public func exists(_ attachment: Attachment) -> Bool {
    FileManager.default.fileExists(atPath: fileURL(for: attachment).path)
  }

  /// Puts `source` in the folder under a clean, unused name and returns the attachment that names it.
  @discardableResult
  public func add(_ source: AttachmentSource) throws -> Attachment {
    let start = ContinuousClock.now
    do {
      let attachment = try put(source)
      Events.record(.attachmentWrite, since: start)
      return attachment
    } catch let error as AttachmentError {
      Events.record(.attachmentWrite, .failed(error.fault), since: start)
      throw error
    } catch {
      Events.record(.attachmentWrite, .failed(.unwritable, error), since: start)
      throw AttachmentError.unwritable(reason: error.localizedDescription)
    }
  }

  private func put(_ source: AttachmentSource) throws -> Attachment {
    switch source {
    case .file(let original):
      let name = original.lastPathComponent
      let file = original.resolvingSymlinksInPath()
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else { throw AttachmentError.notFound(name: name) }
      if isDirectory.boolValue { return try addFolder(file, named: name) }
      let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values?.isRegularFile == true else { throw AttachmentError.unreadable(name: name, reason: "it is not an ordinary file") }
      let bytes = values?.fileSize ?? 0
      guard bytes <= Self.maxBytes else { throw AttachmentError.tooLarge(name: name, bytes: bytes) }
      guard FileManager.default.isReadableFile(atPath: file.path) else { throw AttachmentError.unreadable(name: name, reason: "no permission") }
      return try place(named: name) { try FileManager.default.copyItem(at: file, to: $0) }
    case .data(let data, let name):
      guard data.count <= Self.maxBytes else { throw AttachmentError.tooLarge(name: name, bytes: data.count) }
      return try place(named: name) { try data.write(to: $0, options: .withoutOverwriting) }
    }
  }

  private func addFolder(_ folder: URL, named name: String) throws -> Attachment {
    // Copied into itself, it would nest copies until the path got too long. The parent exists, so it resolves as `folder` did.
    let attachments = url.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: url.lastPathComponent).path
    guard attachments != folder.path, !attachments.hasPrefix(folder.path + "/") else { throw AttachmentError.holdsAttachments(name: name) }
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
    var bytes = 0
    while bytes <= Self.maxBytes, let file = files?.nextObject() as? URL {
      let values = try? file.resourceValues(forKeys: Set(keys))
      if values?.isRegularFile == true { bytes += values?.fileSize ?? 0 }
    }
    guard bytes <= Self.maxBytes else { throw AttachmentError.tooLarge(name: name, bytes: bytes) }
    return try place(named: name) { destination in
      // A taken name is another attachment, which `place` numbers around. Any other failure may leave half a copy.
      do {
        try FileManager.default.copyItem(at: folder, to: destination)
      } catch let error as CocoaError where error.code == .fileWriteFileExists {
        throw error
      } catch {
        try? FileManager.default.removeItem(at: destination)
        throw error
      }
    }
  }

  /// Adds each source in turn. One that cannot be attached is reported and skipped, and the rest still go in.
  public func addAll(_ sources: [AttachmentSource]) -> AttachResult {
    var result = AttachResult()
    for source in sources {
      do { result.added.append(try add(source)) } catch let error as AttachmentError { result.failures.append(error) } catch {
        result.failures.append(.unwritable(reason: error.localizedDescription))
      }
    }
    return result
  }

  /// Deletes an attachment MEMO has just added and the user has taken back. MEMO never deletes one on its own.
  public func discard(_ attachment: Attachment) {
    do {
      try FileManager.default.removeItem(at: fileURL(for: attachment))
      Events.record(.attachmentRemove)
    } catch {
      Events.record(.attachmentRemove, .failed(.unwritable, error))
    }
  }

  /// Tries `name`, then `name-2`, `name-3`, and so on, until `write` creates a file that was not there. The system's own
  /// error comes out as it is, for `add` to record its number.
  private func place(named name: String, write: (URL) throws -> Void) throws -> Attachment {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let clean = AttachmentName.sanitized(name)
    for attempt in 1... {
      let candidate = AttachmentName.numbered(clean, attempt)
      do {
        try write(url.appending(path: candidate))
        guard let attachment = Attachment(name: candidate) else { throw AttachmentError.unwritable(reason: "bad file name") }
        return attachment
      } catch CocoaError.fileWriteFileExists where attempt < 1000 {
        continue
      }
    }
    preconditionFailure("unreachable")
  }
}

/// File names that read well in Markdown and need no escaping: spaces and punctuation become `-`, letters of any
/// script stay, and names are kept in composed form so a Japanese name matches however the file system stores it.
public enum AttachmentName {
  private static let replaced = Set(" /\\:*?\"<>|()[]{}#%&'`^!$,;=@~")
  private static let maxStemBytes = 100

  public static func sanitized(_ fileName: String) -> String {
    let composed = fileName.precomposedStringWithCanonicalMapping
    let ext = (composed as NSString).pathExtension
    let stem = ext.isEmpty ? composed : (composed as NSString).deletingPathExtension
    var cleaned = ""
    for character in stem {
      let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
      let bad = isControl || character.isWhitespace || (character.unicodeScalars.count == 1 && replaced.contains(character))
      if bad {
        if cleaned.last != "-" { cleaned.append("-") }
      } else {
        cleaned.append(character)
      }
    }
    while let first = cleaned.first, first == "-" || first == "." { cleaned.removeFirst() }
    while cleaned.utf8.count > maxStemBytes { cleaned.removeLast() }
    while let last = cleaned.last, last == "-" || last == "." { cleaned.removeLast() }
    if cleaned.isEmpty { cleaned = "file" }
    let cleanExt = String(ext.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(20))
    return cleanExt.isEmpty ? cleaned : cleaned + "." + cleanExt
  }

  /// `Title-2026-11-18-153012.png`.
  public static func stamped(_ title: String, ext: String, at date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
    let now = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let stamp = String(
      format: "%04ld-%02ld-%02ld-%02ld%02ld%02ld", now.year ?? 0, now.month ?? 0, now.day ?? 0, now.hour ?? 0,
      now.minute ?? 0, now.second ?? 0)
    return sanitized("\(title)-\(stamp).\(ext)")
  }

  /// The name for an edited copy of the picture `name`, beside it: `Shot.png` becomes `Shot-edited.png`, and editing
  /// that again asks for the same name, which `add` numbers `Shot-edited-2.png`, rather than `Shot-edited-edited.png`.
  public static func edited(_ name: String) -> String {
    let stem = (name as NSString).deletingPathExtension
    let base = stem.replacing(/-edited(-\d+)?$/, with: "")
    return sanitized("\(base)-edited.png")
  }

  /// The name for the `attempt`th try: the name itself, then `name-2.ext`, `name-3.ext`.
  public static func numbered(_ name: String, _ attempt: Int) -> String {
    guard attempt > 1 else { return name }
    let ext = (name as NSString).pathExtension
    let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
    return ext.isEmpty ? "\(stem)-\(attempt)" : "\(stem)-\(attempt).\(ext)"
  }
}
