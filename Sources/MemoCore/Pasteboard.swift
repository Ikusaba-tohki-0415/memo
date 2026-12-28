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

  static let maxPageBytes = 1_000_000

  public enum Answer: Equatable, Sendable {
    case original
    case text(String)
  }

  /// Keep a rich copy only if its text agrees with the selection. Some apps put Markdown source in text/plain instead.
  public static func answer(plain: String?, html: String?, webData: Data?, reported: String?, isLate: Bool) -> Answer? {
    let same = isAnswer(plain: plain, webData: webData, reported: reported, isLate: isLate)
    guard let reported, let html, let plain else { return same ? .original : nil }
    if !same, plain.rangeOfCharacter(from: CharacterSet(charactersIn: "*_[]`#|~>-")) == nil { return nil }
    let page = matchingPage(html: html, reported: reported)
    if same { return page == nil ? .text(plain) : .original }
    guard let page, page.matchesMarkdown(plain) else { return nil }
    return .text(page.text)
  }

  public static func pageText(html: String?, reported: String?) -> String? {
    matchingPage(html: html, reported: reported)?.text
  }

  private static func matchingPage(html: String?, reported: String?) -> PageText? {
    guard let reported, let html, html.utf8.count <= maxPageBytes else { return nil }
    let wanted = SelectedText(reported)
    guard !wanted.letters.isEmpty, let page = try? PageText.read(html) else { return nil }
    let text = page.text
    let invisible: Set<Unicode.Scalar> = ["\u{AD}", "\u{200B}", "\u{FEFF}", "\u{FFFC}"]
    guard text == reported || !text.unicodeScalars.contains(where: invisible.contains) else { return nil }
    return wanted.acceptsPage(SelectedText(text)) ? page : nil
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

  /// Accessibility can add list markers. A number present only in HTML must never enter the quote.
  func acceptsPage(_ page: SelectedText) -> Bool {
    matches(page, skipsMarkers: false) || matches(page, skipsMarkers: true)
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

/// Reads the text of a copied fragment without loading its links or running its scripts.
private struct PageText {
  let text: String
  let tags: Set<String>

  /// T3 Code writes the Markdown source alongside its HTML. Only unwrap syntax backed by that HTML.
  func matchesMarkdown(_ source: String) -> Bool {
    guard source.utf8.count <= CopiedSelection.maxPageBytes else { return false }
    var lines: [String] = []
    for raw in source.split(whereSeparator: \.isNewline) {
      var line = raw.trimmingCharacters(in: .whitespaces)
      if tags.contains("li"), line.hasPrefix("- ") || line.hasPrefix("* ") { line.removeFirst(2) }
      let depth = line.prefix(while: { $0 == "#" }).count
      if (1...6).contains(depth), tags.contains("h\(depth)"), line.dropFirst(depth).first == " " { line.removeFirst(depth + 1) }
      if tags.contains("blockquote"), line.hasPrefix("> ") { line.removeFirst(2) }
      if tags.contains("table"), line.first == "|", line.last == "|", line.count > 1 {
        let cells = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false).map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        if lines.count == 1, !cells.isEmpty, cells.allSatisfy({ cell in
          let rule = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
          return rule.count >= 3 && rule.allSatisfy { $0 == "-" }
        }) { continue }
        line = cells.joined(separator: "\t")
      }
      lines.append(line)
    }
    let visible = Array(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    let raw = Array(lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " "))
    var next = 0
    var wrappers: [String] = []
    var index = 0
    while index < raw.count {
      let symbol = raw[index]
      index += 1
      if next < visible.count, visible[next] == symbol { next += 1; continue }
      if symbol == "[", tags.contains("a") { wrappers.append("["); continue }
      if symbol == "]", wrappers.last == "[", index < raw.count, raw[index] == "(" {
        wrappers.removeLast()
        index += 1
        var depth = 1
        while index < raw.count, depth > 0 {
          if raw[index] == "(" { depth += 1 }
          if raw[index] == ")" { depth -= 1 }
          index += 1
        }
        if depth > 0 { return false }
        continue
      }
      let doubled = index < raw.count && raw[index] == symbol
      switch symbol {
      case "*", "_":
        guard !tags.isDisjoint(with: doubled ? ["strong", "b"] : ["em", "i"]) else { return false }
      case "`" where tags.contains("code"): break
      case "~" where doubled && !tags.isDisjoint(with: ["del", "s"]): break
      default: return false
      }
      if doubled { index += 1 }
      let delimiter = String(repeating: String(symbol), count: doubled ? 2 : 1)
      if wrappers.last == delimiter { wrappers.removeLast() } else { wrappers.append(delimiter) }
    }
    return next == visible.count && wrappers.isEmpty
  }

  private struct BrokenTag: Error {}

  /// Tags that do not break the line they are in.
  private static let inline: Set = [
    "a", "abbr", "b", "bdi", "bdo", "cite", "code", "data", "del", "dfn", "em", "font", "i", "img", "ins", "kbd", "label", "mark", "meta",
    "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "time", "tt", "u", "var", "wbr",
  ]
  private static let unseen: Set = ["script", "style", "title"]
  private static let entities: [String: Unicode.Scalar] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]

  static func read(_ html: String) throws -> Self {
    var tags = Set<String>()
    let html = Array(html.unicodeScalars)
    var text: [Unicode.Scalar] = []
    var index = 0
    var skipping: String?
    var preDepth = 0
    while index < html.count {
      try Task.checkCancellation()
      let scalar = html[index]
      if scalar == "<", let end = try commentEnd(html, at: index) {
        index = end
      } else if scalar == "<", let tag = try tag(html, at: index) {
        index = tag.end
        if skipping != nil {
          if tag.closes, tag.name == skipping { skipping = nil }
          continue
        }
        if !tag.closes, unseen.contains(tag.name) { skipping = tag.name }
        if tag.name == "pre" { preDepth = max(0, preDepth + (tag.closes ? -1 : 1)) }
        if !tag.closes { tags.insert(tag.name) }
        if inline.contains(tag.name) { continue }
        let isCell = tag.name == "td" || tag.name == "th"
        if preDepth == 0, text.last == " " || !isCell && text.last == "\t" { text.removeLast() }
        if let last = text.last, last != "\n", !(isCell && last == "\t") { text.append(isCell ? "\t" : "\n") }
      } else if skipping != nil {
        index += 1
      } else if scalar == "&", let (character, end) = entity(html, after: index) {
        text.append(character)
        index = end
      } else {
        index += 1
        // Outside `pre`, white space in the source, line breaks included, is one space on the page.
        guard preDepth == 0, ["\n", "\r", "\t", " "].contains(scalar) else { text.append(scalar); continue }
        if let last = text.last, ![" ", "\n", "\t"].contains(last) { text.append(" ") }
      }
    }
    var kept = String.UnicodeScalarView()
    kept.append(contentsOf: text)
    return Self(text: String(kept).trimmingCharacters(in: .whitespacesAndNewlines), tags: tags)
  }

  private static func commentEnd(_ html: [Unicode.Scalar], at start: Int) throws -> Int? {
    guard html[start...].starts(with: "<!--".unicodeScalars) else { return nil }
    var index = start + 4
    while index < html.count, !html[index...].starts(with: "-->".unicodeScalars) { index += 1 }
    guard index < html.count else { throw BrokenTag() }
    return index + 3
  }

  /// nil when the "<" at `start` begins no tag. A ">" inside a quoted attribute does not end one.
  private static func tag(_ html: [Unicode.Scalar], at start: Int) throws -> (name: String, closes: Bool, end: Int)? {
    var index = start + 1
    let closes = index < html.count && html[index] == "/"
    if closes { index += 1 }
    var name = ""
    while index < html.count, html[index].isASCII, Character(html[index]).isLetter || Character(html[index]).isNumber {
      name.unicodeScalars.append(html[index])
      index += 1
    }
    guard name.first?.isLetter == true else { return nil }
    while index < html.count, !html[index].properties.isWhitespace, html[index] != "/", html[index] != ">" {
      if html[index] == "<" { throw BrokenTag() }
      name.unicodeScalars.append(html[index])
      index += 1
    }
    var quote: Unicode.Scalar?
    while index < html.count, quote != nil || html[index] != ">" {
      if quote == nil, html[index] == "<" { throw BrokenTag() }
      if quote == html[index] { quote = nil } else if quote == nil, ["\"", "'"].contains(html[index]) { quote = html[index] }
      index += 1
    }
    guard index < html.count else { throw BrokenTag() }
    return (name.lowercased(), closes, index + 1)
  }

  private static func entity(_ html: [Unicode.Scalar], after start: Int) -> (Unicode.Scalar, end: Int)? {
    guard let stop = html[start...].prefix(10).firstIndex(of: ";") else { return nil }
    var name = String.UnicodeScalarView()
    name.append(contentsOf: html[(start + 1)..<stop])
    if let known = entities[String(name)] { return (known, stop + 1) }
    guard name.first == "#" else { return nil }
    let digits = String(name).dropFirst().lowercased()
    let number = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
    return number.flatMap(Unicode.Scalar.init).map { ($0, stop + 1) }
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
