import Foundation

public struct PasteboardEntry: Equatable, Sendable {
  public var type: String
  public var data: Data

  public init(type: String, data: Data) {
    self.type = type
    self.data = data
  }
}

public enum PasteboardPolicy {
  public static let concealedType = "org.nspasteboard.ConcealedType"
  public static let transientType = "org.nspasteboard.TransientType"
  public static let restoredType = "org.nspasteboard.RestoredType"
  public static let maxEntryBytes = 16 * 1024 * 1024

  /// Password managers mark what they copy with these types. Such content must not become a note or come back on the clipboard.
  public static func holdsSecret(_ types: some Sequence<String>) -> Bool {
    types.contains { $0 == concealedType || $0 == transientType }
  }

  /// Promised and dynamic types hand out data lazily or only to their owner, so a copy of them is not a faithful snapshot.
  static func isSnapshottable(_ type: String) -> Bool {
    !type.hasPrefix("dyn.") && !type.lowercased().contains("promise") && type != restoredType
  }
}

/// The part of the user's clipboard that is safe to put back after a capture.
/// `hadItems` tells an empty clipboard apart from one whose items were all left out.
public struct PasteboardSnapshot: Equatable, Sendable {
  public var items: [[PasteboardEntry]]
  public var hadItems: Bool

  /// `read` is only called for types that pass the policy, in order, and may return nil.
  public init(itemTypes: [[String]], read: (_ item: Int, _ type: String) -> Data?) {
    hadItems = !itemTypes.isEmpty
    items = itemTypes.enumerated().compactMap { index, types in
      guard !PasteboardPolicy.holdsSecret(types) else { return nil }
      let entries = types.compactMap { type -> PasteboardEntry? in
        guard PasteboardPolicy.isSnapshottable(type), let data = read(index, type),
          data.count <= PasteboardPolicy.maxEntryBytes
        else { return nil }
        return PasteboardEntry(type: type, data: data)
      }
      return entries.isEmpty ? nil : entries
    }
  }
}

public enum RestoreAction: Equatable, Sendable {
  case leave
  case clear
  case write
}

extension PasteboardSnapshot {
  /// What to do with the clipboard once a capture is done with it. Whatever the capture left there is not the user's
  /// clipboard, and a concealed value must never outlive it, even when there is nothing to put back.
  public func restoreAction(currentTypes: [String]) -> RestoreAction {
    if !items.isEmpty { return .write }
    return !hadItems || PasteboardPolicy.holdsSecret(currentTypes) ? .clear : .leave
  }
}

/// Tells the copy we are waiting for from other writes. A write marked as a restore is a clipboard put back, ours or a
/// clipboard tool's, so it is not the selection.
public struct PasteboardChanges: Sendable {
  public private(set) var seen: Int

  public init(changeCount: Int) { seen = changeCount }

  /// True when `changeCount` moved to content that is not a restore. `types` is only read when the count moved.
  public mutating func sawCopy(changeCount: Int, types: @autoclosure () -> [String]) -> Bool {
    guard changeCount != seen else { return false }
    seen = changeCount
    return !types().contains(PasteboardPolicy.restoredType)
  }
}

/// Identifies what the clipboard holds at one moment. Two equal fingerprints mean nothing wrote to it in between.
/// The digest covers each item's types and at most the first 64 KB of each type, so it stays cheap on large data.
public struct PasteboardFingerprint: Equatable, Sendable {
  public var changeCount: Int
  public var digest: UInt64

  public init(changeCount: Int, snapshot: PasteboardSnapshot) {
    self.changeCount = changeCount
    var hash = Fnv1a()
    hash.mix(snapshot.hadItems ? 1 : 0)
    for item in snapshot.items {
      hash.mix(0xFF)
      for entry in item {
        hash.mix(entry.type.utf8)
        hash.mix(0x00)
        hash.mix(entry.data.prefix(64 * 1024))
        hash.mix(String(entry.data.count).utf8)
      }
    }
    digest = hash.value
  }
}

private struct Fnv1a {
  var value: UInt64 = 0xcbf2_9ce4_8422_2325

  mutating func mix(_ byte: UInt8) { value = (value ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }

  mutating func mix(_ bytes: some Sequence<UInt8>) {
    for byte in bytes { mix(byte) }
  }
}

/// What a paste into the panel carries, and whether it is meant to become attachments. Files and pictures on the
/// clipboard attach. Text pastes as it always did, and so does anything marked secret.
public struct PasteContents: Equatable, Sendable {
  public var types: [String]
  public var fileURLs: [URL]
  /// Picture data that can be saved as an image file.
  public var hasImage: Bool
  public var text: String?

  public init(types: [String], fileURLs: [URL], hasImage: Bool, text: String?) {
    self.types = types
    self.fileURLs = fileURLs
    self.hasImage = hasImage
    self.text = text
  }

  public enum Intent: Equatable, Sendable {
    /// Not an attachment: the text field pastes it itself.
    case paste
    /// Attach the files, or the picture, and also insert `text` when there is some.
    case attach(text: String?)
  }

  public var intent: Intent {
    guard !PasteboardPolicy.holdsSecret(types) else { return .paste }
    let text = text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    if !fileURLs.isEmpty { return .attach(text: text.flatMap { namesTheFiles($0) ? nil : $0 }) }
    return hasImage && text == nil ? .attach(text: nil) : .paste
  }

  /// Finder puts the names of the files it copies on the clipboard as text. That text is not something to paste.
  private func namesTheFiles(_ text: String) -> Bool {
    let known = Set(fileURLs.flatMap { [$0.lastPathComponent, $0.path] }.map(\.precomposedStringWithCanonicalMapping))
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping }
    return lines.allSatisfy(known.contains)
  }
}
