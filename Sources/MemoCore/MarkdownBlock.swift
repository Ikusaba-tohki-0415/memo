import Foundation

/// A note's text split into the blocks a card draws. Paragraphs and list items keep their inline Markdown.
public enum MarkdownBlock: Equatable, Sendable {
  case paragraph(String)
  case code(String)
  case quote([MarkdownBlock])
  case list([ListItem])

  public struct ListItem: Equatable, Sendable {
    public var marker: Marker
    public var blocks: [MarkdownBlock]

    public init(_ marker: Marker, _ blocks: [MarkdownBlock]) {
      self.marker = marker
      self.blocks = blocks
    }
  }

  public enum Marker: Equatable, Sendable {
    case bullet
    case number(Int)
  }

  /// Fenced code, block quotes, and bullet and numbered lists, nested by indentation as in CommonMark.
  /// Every other line belongs to a paragraph, and blank lines separate paragraphs.
  public static func parse(_ text: String) -> [MarkdownBlock] {
    parse(lines: text.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), depth: 0)
  }

  /// Quotes and lists nest this deep. Past it their markers stay paragraph text, so a hostile note can't exhaust the stack.
  static let maxDepth = 8

  /// What a screen reader speaks for these blocks: the text without Markdown syntax, a line per paragraph or item.
  public static func plainText(_ blocks: [MarkdownBlock]) -> String {
    blocks.map { block in
      switch block {
      case .paragraph(let text):
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
          .map { String($0.characters) } ?? text
      case .code(let code): code
      case .quote(let blocks): plainText(blocks)
      case .list(let items): items.map { plainText($0.blocks) }.joined(separator: "\n")
      }
    }.joined(separator: "\n")
  }

  /// The start of `blocks`, cut once it holds `lines` lines, for a card that shows only its first few. A line here takes
  /// up height whatever its Markdown draws, so a paragraph counts as one, as an empty item or quote does. A paragraph is
  /// never cut, since its emphasis can close anywhere in it.
  public static func opening(_ blocks: [MarkdownBlock], lines: Int) -> [MarkdownBlock] {
    var left = lines
    return opening(blocks, &left)
  }

  private static func opening(_ blocks: [MarkdownBlock], _ left: inout Int) -> [MarkdownBlock] {
    if blocks.isEmpty { left -= 1 }
    var kept: [MarkdownBlock] = []
    for block in blocks {
      guard left > 0 else { break }
      switch block {
      case .paragraph:
        kept.append(block)
        left -= 1
      case .code(let code):
        let start = code.split(separator: "\n", maxSplits: left, omittingEmptySubsequences: false).prefix(left)
        kept.append(.code(start.joined(separator: "\n")))
        left -= start.count
      case .quote(let blocks):
        kept.append(.quote(opening(blocks, &left)))
      case .list(let items):
        var start: [ListItem] = []
        for item in items {
          guard left > 0 else { break }
          start.append(ListItem(item.marker, opening(item.blocks, &left)))
        }
        kept.append(.list(start))
      }
    }
    return kept
  }

  private static func parse(lines: [String], depth: Int) -> [MarkdownBlock] {
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    func endParagraph() {
      if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
      paragraph = []
    }
    var index = 0
    while index < lines.count {
      let line = lines[index]
      if line.allSatisfy(\.isWhitespace) {
        endParagraph()
        index += 1
      } else if let fence = Fence(opening: line) {
        endParagraph()
        var code: [String] = []
        index += 1
        while index < lines.count, !fence.isClosed(by: lines[index]) {
          code.append(fence.content(of: lines[index]))
          index += 1
        }
        index += 1
        blocks.append(.code(code.joined(separator: "\n")))
      } else if depth < maxDepth, let quoted = quoteContent(line) {
        endParagraph()
        var body = [quoted]
        index += 1
        while index < lines.count, let next = quoteContent(lines[index]) {
          body.append(next)
          index += 1
        }
        blocks.append(.quote(parse(lines: body, depth: depth + 1)))
      } else if depth < maxDepth, let start = ItemStart(line), paragraph.isEmpty || start.canInterruptParagraph {
        endParagraph()
        blocks.append(.list(parseList(from: start, lines: lines, index: &index, depth: depth + 1)))
      } else {
        paragraph.append(line)
        index += 1
      }
    }
    endParagraph()
    return blocks
  }

  /// Items run while the next one has the same kind of marker. An item takes the lines indented past its marker,
  /// blank lines between them, and unindented lines that continue its paragraph.
  private static func parseList(from first: ItemStart, lines: [String], index: inout Int, depth: Int) -> [ListItem] {
    var items: [ListItem] = []
    var start = first
    while true {
      var body = [start.content]
      var blanks = 0
      index += 1
      while index < lines.count {
        let line = lines[index]
        if line.allSatisfy(\.isWhitespace) {
          blanks += 1
        } else if line.prefix(while: { $0 == " " }).count >= start.contentIndent {
          body += Array(repeating: "", count: blanks) + [String(line.dropFirst(start.contentIndent))]
          blanks = 0
        } else if blanks == 0, ItemStart(line) == nil, Fence(opening: line) == nil, quoteContent(line) == nil {
          body.append(line.trimmingCharacters(in: .whitespaces))
        } else {
          break
        }
        index += 1
      }
      items.append(ListItem(start.marker, parse(lines: body, depth: depth)))
      guard index < lines.count, let next = ItemStart(lines[index]), next.isSameKind(as: start) else { return items }
      start = next
    }
  }

  private static func quoteContent(_ line: String) -> String? {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3, line.dropFirst(indent).first == ">" else { return nil }
    let rest = line.dropFirst(indent + 1)
    return String(rest.first == " " ? rest.dropFirst() : rest)
  }
}

private struct ItemStart: Equatable {
  let marker: MarkdownBlock.Marker
  let contentIndent: Int
  let content: String

  init?(_ line: String) {
    let indent = line.prefix { $0 == " " }.count
    guard indent <= 3 else { return nil }
    let rest = line.dropFirst(indent)
    let digits = rest.prefix { $0.isASCII && $0.isNumber }
    let markerWidth: Int
    if let first = rest.first, "-*+".contains(first) {
      marker = .bullet
      markerWidth = 1
    } else if (1...9).contains(digits.count), let number = Int(digits),
      let delimiter = rest.dropFirst(digits.count).first, delimiter == "." || delimiter == ")"
    {
      marker = .number(number)
      markerWidth = digits.count + 1
    } else {
      return nil
    }
    let afterMarker = rest.dropFirst(markerWidth)
    guard afterMarker.isEmpty || afterMarker.first == " " else { return nil }
    let spaces = afterMarker.prefix { $0 == " " }.count
    let padding = afterMarker.count == spaces || spaces > 4 ? 1 : spaces
    contentIndent = indent + markerWidth + padding
    content = String(afterMarker.dropFirst(min(spaces, padding)))
  }

  /// A numbered list breaks into a paragraph only from 1, so a wrapped line starting "2024. " stays text.
  var canInterruptParagraph: Bool {
    switch marker {
    case .bullet: !content.isEmpty
    case .number(let number): number == 1 && !content.isEmpty
    }
  }

  func isSameKind(as other: ItemStart) -> Bool {
    switch (marker, other.marker) {
    case (.bullet, .bullet), (.number, .number): true
    default: false
    }
  }
}

struct Fence {
  let character: Character
  let length: Int
  let indent: Int

  init?(opening line: String) {
    indent = line.prefix { $0 == " " }.count
    let rest = line.dropFirst(indent)
    guard indent <= 3, let first = rest.first, first == "`" || first == "~" else { return nil }
    length = rest.prefix { $0 == first }.count
    guard length >= 3, first == "~" || !rest.dropFirst(length).contains("`") else { return nil }
    character = first
  }

  func isClosed(by line: String) -> Bool {
    let indent = line.prefix { $0 == " " }.count
    let rest = line.dropFirst(indent)
    let run = rest.prefix { $0 == character }.count
    return indent <= 3 && run >= length && rest.dropFirst(run).allSatisfy(\.isWhitespace)
  }

  /// Code lines lose only the fence's own indentation.
  func content(of line: String) -> String {
    String(line.dropFirst(min(indent, line.prefix { $0 == " " }.count)))
  }
}
