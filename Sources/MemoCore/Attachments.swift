import Foundation
import UniformTypeIdentifiers

/// A file a note carries. It lives in the `attachments` folder beside the notes file, and the note's text names it
/// with a line of its own: `![](attachments/name.png)` for an image, `[name.pdf](attachments/name.pdf)` for any
/// other file. Because the reference is plain Markdown in `Note.text`, the notes file, sync, merge, undo, search and
/// reordering treat an attachment like any other text.
public struct Attachment: Equatable, Hashable, Sendable {
  public static let directoryName = "attachments"

  /// The file's name inside the attachments folder. Never empty, never a path.
  public let name: String
  /// What the author wrote between the brackets. Empty for the references MEMO writes for images.
  public let alt: String

  public init?(name: String, alt: String = "") {
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0"),
      !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { return nil }
    self.name = name
    self.alt = alt
  }

  public var kind: AttachmentKind { AttachmentKind(fileName: name) }

  /// What a screen reader or a missing-file label calls it.
  public var label: String { alt.isEmpty ? name : alt }

  /// The line that references the file from a note.
  public var markdown: String {
    let wrapped = name.contains { " ()<>[]%".contains($0) }
    let destination = wrapped ? "<\(Self.directoryName)/\(name)>" : "\(Self.directoryName)/\(name)"
    let text = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
    return kind == .image ? "![](\(destination))" : "[\(text)](\(destination))"
  }

  /// A line that is nothing but a Markdown image or link into `attachments/`. Anything else, such as a link inside a
  /// sentence, text after the closing parenthesis, a line indented as code, or a path that climbs out of the folder,
  /// is ordinary text.
  init?(line: String) {
    let indent = line.prefix(while: { $0 == " " }).count
    guard indent <= 3 else { return nil }
    let unindented = line.dropFirst(indent)
    guard let first = unindented.first, !first.isWhitespace else { return nil }
    var rest = Substring(unindented.trimmingCharacters(in: .whitespaces))
    if rest.first == "!" { rest = rest.dropFirst() }
    guard rest.first == "[", let (alt, after) = Self.linkText(rest.dropFirst()), let destination = Self.destination(in: after)
    else { return nil }
    let path = destination.removingPercentEncoding ?? destination
    guard path.hasPrefix(Self.directoryName + "/"), !path.contains("?"), !path.contains("#") else { return nil }
    self.init(name: String(path.dropFirst(Self.directoryName.count + 1)), alt: alt)
  }

  /// The destination of a link whose text has just closed, when it is followed by an optional title and the closing
  /// parenthesis and nothing more. Parentheses inside the destination must balance, as in CommonMark.
  private static func destination(in text: Substring) -> String? {
    var rest = text
    let destination: String
    if rest.first == "<" {
      guard let end = rest.firstIndex(of: ">") else { return nil }
      destination = String(rest[rest.index(after: rest.startIndex)..<end])
      rest = rest[rest.index(after: end)...]
    } else {
      var depth = 0
      var end = rest.startIndex
      scan: while end < rest.endIndex {
        let character = rest[end]
        if character == "(" {
          depth += 1
        } else if character == ")" {
          if depth == 0 { break scan }
          depth -= 1
        } else if character.isWhitespace, depth == 0 {
          break scan
        }
        end = rest.index(after: end)
      }
      destination = String(rest[..<end])
      rest = rest[end...]
    }
    let tail = rest.trimmingCharacters(in: .whitespaces)
    guard tail.hasSuffix(")"), isTitle(Substring(tail.dropLast())) else { return nil }
    return destination
  }

  /// The text up to the `](` that closes it, with `\[`, `\]` and `\\` unescaped, and what follows that. Nil when a
  /// bracket opens or closes anywhere else, since the line is then more than one link.
  private static func linkText(_ text: Substring) -> (alt: String, after: Substring)? {
    var alt = ""
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      let next = text.index(after: index)
      if character == "\\", next < text.endIndex, "[]\\".contains(text[next]) {
        alt.append(text[next])
        index = text.index(after: next)
        continue
      }
      if character == "[" { return nil }
      if character == "]" {
        guard next < text.endIndex, text[next] == "(" else { return nil }
        return (alt, text[text.index(after: next)...])
      }
      alt.append(character)
      index = next
    }
    return nil
  }

  private static func isTitle(_ text: Substring) -> Bool {
    let text = text.trimmingCharacters(in: .whitespaces)
    return text.isEmpty || (text.count >= 2 && ["\"", "'"].contains(text.first!) && text.last == text.first)
  }
}

public enum AttachmentKind: Equatable, Sendable {
  case image, file

  /// By extension: the notes file names the file, and the file may be missing.
  public init(fileName: String) {
    let ext = (fileName as NSString).pathExtension
    self = ext.isEmpty || UTType(filenameExtension: ext)?.conforms(to: .image) != true ? .file : .image
  }
}

/// Finds attachment references in a note's text and writes new ones. Only a line of its own counts, and never one
/// inside a fenced code block, so a note that quotes the syntax stays text.
public enum Attachments {
  /// The text without its attachment lines, and the attachments in the order the text lists them. Text with none comes
  /// back exactly as it was. A line for an attachment that `carrying` turns down stays in the text.
  public static func split(_ text: String, carrying: (Attachment) -> Bool = { _ in true }) -> (body: String, attachments: [Attachment]) {
    guard text.contains(Attachment.directoryName + "/") else { return (text, []) }
    var kept: [String] = []
    var found: [Attachment] = []
    var gaps = Set<Int>()
    var fence: Fence?
    for line in text.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if let open = fence {
        kept.append(line)
        if open.isClosed(by: line) { fence = nil }
      } else if let opening = Fence(opening: line) {
        fence = opening
        kept.append(line)
      } else if let attachment = Attachment(line: line), carrying(attachment) {
        found.append(attachment)
        gaps.insert(kept.count)
      } else {
        kept.append(line)
      }
    }
    guard !found.isEmpty else { return (text, []) }
    // Taking out a paragraph of its own must not leave two blank lines where it stood.
    var body: [String] = []
    for (index, line) in kept.enumerated() {
      let isBlank = line.allSatisfy(\.isWhitespace)
      if isBlank, gaps.contains(index), body.last?.allSatisfy(\.isWhitespace) == true { continue }
      body.append(line)
    }
    while body.first?.allSatisfy(\.isWhitespace) == true { body.removeFirst() }
    while body.last?.allSatisfy(\.isWhitespace) == true { body.removeLast() }
    return (body.joined(separator: "\n"), found)
  }

  /// `text` with the references after it. A run of references that `text` already ends with grows in place, and any
  /// other text is set apart from them by a blank line. Text that ends inside a code fence would turn the references
  /// into code, so they go before it instead.
  public static func append(_ attachments: [Attachment], to text: String) -> String {
    guard !attachments.isEmpty else { return text }
    let lines = attachments.map(\.markdown).joined(separator: "\n")
    var lead = text
    while lead.last?.isWhitespace == true { lead.removeLast() }
    guard !lead.isEmpty, let last = lead.split(separator: "\n", omittingEmptySubsequences: false).last else { return lines }
    if endsInsideFence(lead) { return lines + "\n\n" + text }
    return lead + (Attachment(line: String(last)) == nil ? "\n\n" : "\n") + lines
  }

  /// `text` with the first reference to `old` rewritten as one to `new`, or nil when no line references `old`. The same
  /// lines count as for `split`: a line of its own, outside any code fence.
  public static func replacing(_ old: Attachment, with new: Attachment, in text: String) -> String? {
    var lines = text.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var fence: Fence?
    for index in lines.indices {
      if let open = fence {
        if open.isClosed(by: lines[index]) { fence = nil }
      } else if let opening = Fence(opening: lines[index]) {
        fence = opening
      } else if Attachment(line: lines[index]) == old {
        lines[index] = new.markdown
        return lines.joined(separator: "\n")
      }
    }
    return nil
  }

  private static func endsInsideFence(_ text: String) -> Bool { openFence(at: text) != nil }

  /// The line that closes a code fence `text` opens and never closes, or nil. Text joined after such a note, as a merge
  /// does, would otherwise turn into code, references to files included.
  public static func closingFence(after text: String) -> String? {
    openFence(at: text).map { String(repeating: $0.character, count: $0.length) }
  }

  private static func openFence(at text: String) -> Fence? {
    var fence: Fence?
    for line in text.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if let open = fence {
        if open.isClosed(by: line) { fence = nil }
      } else {
        fence = Fence(opening: line)
      }
    }
    return fence
  }
}
