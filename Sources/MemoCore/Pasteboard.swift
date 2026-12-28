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

/// What a copy says about the selection it was asked for.
public enum CopiedSelection {
  /// Chromium's type for what a page puts on the clipboard under names of its own.
  public static let webDataType = "org.chromium.web-custom-data"

  /// Whether a copy is the app's answer. When the app reported the selected text, the copy has to be that text. When it
  /// did not, a copy in time counts and a late one needs the mark of VS Code's editor.
  public static func isAnswer(plain: String?, webData: Data?, reported: String?, isLate: Bool) -> Bool {
    let wanted = SelectedText(reported ?? "")
    guard !wanted.letters.isEmpty else { return !isLate || webData.flatMap(vscodeMark) != nil }
    return plain.map { SelectedText($0).isSameSelection(as: wanted) } ?? false
  }

  /// Whether the copy is only the line the caret is on, which some editors copy when nothing is selected.
  /// `fromStandIn` is whether the focused element could not tell if anything was selected. Only then does an
  /// unmarked single line that ends in a line break count: CodeMirror 5 copies the caret's line that way.
  public static func isCaretLine(plain: String?, webData: Data?, fromStandIn: Bool) -> Bool {
    if let marked = webData.flatMap(vscodeMark) { return marked }
    guard fromStandIn, let plain, plain.last?.isNewline == true else { return false }
    return !plain.dropLast().contains(where: \.isNewline)
  }

  /// VS Code's editor says with each copy whether it came from an empty selection.
  private static func vscodeMark(_ webData: Data) -> Bool? {
    [true, false].first { webData.range(of: utf16("\"isFromEmptySelection\":\($0)")) != nil }
  }

  private static func utf16(_ text: String) -> Data {
    Data(text.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] })
  }
}

/// Selected text as an app reports it or copies it, to tell whether two are the same selection. Every letter, number and
/// sign counts, in order. What Chrome reported and copied on 2026-12-27 differed in capitals, in the kind of white space,
/// in breaks between paragraphs and table cells, which one side leaves out, and in list markers, which one side has.
struct SelectedText {
  enum Gap { case none, space, block }
  private(set) var letters: [Unicode.Scalar] = []
  /// What stands before each letter.
  private(set) var gaps: [Gap] = []

  init(_ text: String) {
    var gap = Gap.none
    for scalar in text.lowercased().precomposedStringWithCanonicalMapping.unicodeScalars {
      switch scalar {
      case "\u{AD}", "\u{200B}", "\u{FEFF}": continue
      case "\t", "\u{FFFC}": gap = .block
      case _ where CharacterSet.newlines.contains(scalar): gap = .block
      case _ where scalar.properties.isWhitespace: if gap == .none { gap = .space }
      default:
        letters.append(scalar)
        gaps.append(gap)
        gap = .none
      }
    }
  }

  func isSameSelection(as other: SelectedText) -> Bool {
    matches(other, skipsMarkers: false) || matches(other, skipsMarkers: true) || other.matches(self, skipsMarkers: true)
  }

  /// `skipsMarkers` lets this text have list markers that `other` has not.
  private func matches(_ other: SelectedText, skipsMarkers: Bool) -> Bool {
    var (mine, theirs) = (0, 0)
    var numbers = Set<Int>()
    while mine < letters.count, theirs < other.letters.count {
      var gap = gaps[mine]
      if skipsMarkers, theirs == 0 || gap == .block || other.gaps[theirs] == .block, let marker = marker(at: mine),
        marker.number.map({ $0 == 1 || numbers.isEmpty || numbers.contains($0 - 1) }) ?? true
      {
        marker.number.map { _ = numbers.insert($0) }
        mine = marker.end
        gap = .block
      }
      guard letters[mine] == other.letters[theirs], theirs == 0 || Self.agree(gap, other.gaps[theirs]) else { return false }
      (mine, theirs) = (mine + 1, theirs + 1)
    }
    return mine == letters.count && theirs == other.letters.count
  }

  private static func agree(_ one: Gap, _ two: Gap) -> Bool { one == two || one == .block || two == .block }

  /// A bullet, or a number with a point or a bracket, with a space and more text after it. A dash before a number is a sign.
  private func marker(at start: Int) -> (end: Int, number: Int?)? {
    var end = start
    var number: Int?
    while end < letters.count, end - start < 3, let digit = Int(String(letters[end])), end == start || gaps[end] == .none {
      number = (number ?? 0) * 10 + digit
      end += 1
    }
    let signs: [Unicode.Scalar] = number == nil ? ["•", "◦", "▪", "■", "●", "○", "‣", "-", "*"] : [".", ")"]
    guard end + 1 < letters.count, signs.contains(letters[end]), number == nil || gaps[end] == .none, gaps[end + 1] == .space
    else { return nil }
    if ["-", "*"].contains(letters[end]), letters[end + 1].properties.numericType != nil { return nil }
    return (end + 1, number)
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
