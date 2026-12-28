import Foundation

/// Converts clipboard HTML (Chrome, Safari, Electron) into Markdown for a note.
public enum HTMLToMarkdown {
  public static func convert(_ html: String) -> String {
    guard !html.allSatisfy(\.isWhitespace) else { return "" }
    guard let body = parseBody(html) else { return plainText(html) }
    var builder = Builder()
    builder.walk(children: body, Style())
    return renderBlocks(builder.finish(), tight: false).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// libxml2 only knows HTML 4 and drops tags it does not know, so HTML 5 block containers become `div` first.
  private static func parseBody(_ html: String) -> XMLElement? {
    let blocks = "section|article|header|footer|nav|aside|main|figure|figcaption|details|summary"
    let html = html.replacingOccurrences(of: "<(/?)(\(blocks))\\b", with: "<$1div", options: [.regularExpression, .caseInsensitive])
    let protected = PreservedWhitespace.protect(NestingLimit.apply(html))
    guard let document = try? XMLDocument(xmlString: "<body>" + protected + "</body>", options: [.documentTidyHTML]) else {
      return nil
    }
    return document.rootElement()?.elements(forName: "body").first
  }

  private static func plainText(_ html: String) -> String {
    var text = html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
    for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
      text = text.replacingOccurrences(of: entity, with: character)
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private let voidTags: Set = [
  "br", "img", "hr", "meta", "input", "link", "wbr", "col", "area", "base", "embed", "param", "source", "track",
]

/// Tidy recurses once per open element and capture converts on a detached task with a 512 KB stack, so a page nested
/// thousands deep crashes the app. Start and end tags past `maxDepth` are dropped and their text joins the last element kept.
/// A tag missing its `>` ends where the next one starts, the way tidy reads it.
private enum NestingLimit {
  static let maxDepth = 64
  private static let impliedEnd: Set = ["p", "li", "dt", "dd", "tr", "td", "th", "option"]

  static func apply(_ html: String) -> String {
    let bytes = Array(html.utf8)
    var output: [UInt8] = []
    var copied = 0
    var didDrop = false
    var open: [String] = []
    var dropped: [String] = []
    var index = 0
    while index < bytes.count - 1 {
      guard bytes[index] == UInt8(ascii: "<") else {
        index += 1
        continue
      }
      let closing = bytes[index + 1] == UInt8(ascii: "/")
      let nameStart = index + (closing ? 2 : 1)
      var nameEnd = nameStart
      while nameEnd < bytes.count, isNameByte(bytes[nameEnd]) { nameEnd += 1 }
      guard nameEnd > nameStart else {
        index += 1
        continue
      }
      var close = nameEnd
      while close < bytes.count, bytes[close] != UInt8(ascii: ">"), bytes[close] != UInt8(ascii: "<") { close += 1 }
      let terminated = close < bytes.count && bytes[close] == UInt8(ascii: ">")
      let end = terminated ? close + 1 : close
      let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self).lowercased()
      var drops = false
      if !(terminated && bytes[close - 1] == UInt8(ascii: "/")), !voidTags.contains(name) {
        if closing {
          if let top = dropped.last {
            if top == name { dropped.removeLast() }
            drops = true
          } else if let at = open.lastIndex(of: name) {
            open.removeSubrange(at...)
          }
        } else {
          if dropped.isEmpty, impliedEnd.contains(name), open.last == name { open.removeLast() }
          if dropped.isEmpty, open.count < maxDepth {
            open.append(name)
          } else {
            dropped.append(name)
            drops = true
          }
        }
      }
      if drops {
        didDrop = true
        output += bytes[copied..<index]
        if codeLineTags.contains(name) { output.append(UInt8(ascii: " ")) }
        copied = end
      }
      index = end
    }
    guard didDrop else { return html }
    output += bytes[copied...]
    return String(decoding: output, as: UTF8.self)
  }

  private static func isNameByte(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
      || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "-")
  }
}

/// Tidy collapses whitespace outside `pre` and appends a line break to the last text of a block. Spaces, tabs and line
/// breaks inside `pre` and inside elements styled `white-space: pre`, `pre-wrap` or `break-spaces` are swapped for
/// private-use stand-ins before parsing. Where a preformatted element's text is read, its raw line breaks are tidy's
/// and are dropped, and the stand-ins turn back into whitespace.
private enum PreservedWhitespace {
  private static let standIns: [Character: Character] = ["\n": "\u{E000}", "\t": "\u{E001}", " ": "\u{E002}"]

  static func protect(_ html: String) -> String {
    guard !html.unicodeScalars.contains(where: { (0xE000...0xE002).contains($0.value) }),
      html.range(
        of: "white-space\\s*:\\s*(pre|break-spaces)|<pre\\b", options: [.regularExpression, .caseInsensitive]) != nil
    else { return html }
    var output = ""
    var open: [(name: String, preformatted: Bool)] = []
    let lastClose = html.lastIndex(of: ">")
    var index = html.startIndex
    while index < html.endIndex {
      if html[index] == "<", let lastClose, index < lastClose, let close = html[index...].firstIndex(of: ">") {
        let tag = html[index...close]
        output += tag
        track(tag, in: &open)
        index = html.index(after: close)
      } else {
        let end = html[html.index(after: index)...].firstIndex(of: "<") ?? html.endIndex
        let text = html[index..<end]
        if open.last?.preformatted == true {
          output.append(contentsOf: text.map { $0.isNewline ? "\u{E000}" : standIns[$0] ?? $0 })
        } else {
          output += text
        }
        index = end
      }
    }
    return output
  }

  static func preserved(_ text: String) -> String {
    restore(text.filter { !$0.isNewline })
  }

  static func restore(_ text: String) -> String {
    guard text.utf8.contains(0xEE) else { return text }
    return String(text.map { character in
      switch character {
      case "\u{E000}": "\n"
      case "\u{E001}": "\t"
      case "\u{E002}": " "
      default: character
      }
    })
  }

  private static func track(_ tag: Substring, in open: inout [(name: String, preformatted: Bool)]) {
    guard tag.count > 2, !tag.hasPrefix("<!"), !tag.hasPrefix("<?") else { return }
    let closing = tag.hasPrefix("</")
    let name = tag.dropFirst(closing ? 2 : 1).prefix { $0.isLetter || $0.isNumber || $0 == ":" || $0 == "-" }.lowercased()
    if closing {
      if let at = open.lastIndex(where: { $0.name == name }) { open.removeSubrange(at...) }
    } else if !name.isEmpty, !voidTags.contains(name), !tag.hasSuffix("/>") {
      open.append((name, name == "pre" || (whiteSpace(in: tag) ?? open.last?.preformatted ?? false)))
    }
  }

  /// The element's own `white-space` declaration, the last one when repeated, or nil when it has none.
  private static func whiteSpace(in tag: Substring) -> Bool? {
    var result: Bool?
    var search = tag.startIndex..<tag.endIndex
    while let found = tag.range(of: "white-space", options: .caseInsensitive, range: search) {
      search = found.upperBound..<tag.endIndex
      var rest = tag[found.upperBound...].drop { $0 == " " }
      guard rest.first == ":" else { continue }
      rest = rest.dropFirst().drop { $0 == " " }
      result = ["pre", "pre-wrap", "break-spaces"].contains(rest.prefix { $0.isLetter || $0 == "-" }.lowercased())
    }
    return result
  }
}

private struct Font: Equatable {
  var bold = false
  var italic = false
  var code = false
}

private struct Style {
  var font = Font()
  var href: String?
  /// CSS `white-space` keeps spaces and line breaks: `pre`, `pre-wrap`, `break-spaces`.
  var preformatted = false
  var monospace = false

  func applying(_ tag: String, _ element: XMLElement) -> Style {
    var style = self
    switch tag {
    case "b", "strong": style.font.bold = true
    case "em", "i": style.font.italic = true
    case "code", "kbd", "samp", "tt":
      style.font.code = true
      style.monospace = true
    case "pre":
      style.preformatted = true
      style.monospace = true
    case "a":
      let href = element.attribute(forName: "href")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
      if let href, !href.isEmpty { style.href = href }
    default: break
    }
    for (property, value) in Self.declarations(element.attribute(forName: "style")?.stringValue ?? "") {
      switch property {
      case "font-weight":
        if let weight = Int(value) {
          style.font.bold = weight >= 600
        } else if value == "bold" || value == "bolder" {
          style.font.bold = true
        } else if value == "normal" || value == "lighter" {
          style.font.bold = false
        }
      case "font-style":
        if value.hasPrefix("italic") || value.hasPrefix("oblique") {
          style.font.italic = true
        } else if value == "normal" {
          style.font.italic = false
        }
      case "white-space":
        style.preformatted = ["pre", "pre-wrap", "break-spaces"].contains(value)
      case "font-family":
        style.monospace = Self.isMonospace(value)
      default: break
      }
    }
    if headingTags.contains(tag) { style.font.bold = true }
    return style
  }

  private static let monospaceFamilies: Set = [
    "monospace", "ui-monospace", "menlo", "monaco", "consolas", "courier", "courier new", "sf mono", "lucida console",
    "andale mono", "source code pro", "fira code", "cascadia code", "inconsolata", "hack", "droid sans mono",
  ]

  /// The first family is the one the author wants, and a trailing generic `monospace` marks a code font stack.
  private static func isMonospace(_ families: String) -> Bool {
    let names = families.split(separator: ",").map { $0.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
    func isMono(_ name: String) -> Bool {
      monospaceFamilies.contains(name) || name.hasSuffix(" mono") || name.hasPrefix("sfmono")
    }
    return names.first.map(isMono) == true || names.last.map { $0 == "monospace" || $0 == "ui-monospace" } == true
  }

  private static func declarations(_ css: String) -> [(property: String, value: String)] {
    css.split(separator: ";").compactMap { declaration in
      let parts = declaration.split(separator: ":", maxSplits: 1)
      guard parts.count == 2 else { return nil }
      let value = parts[1].split(separator: "!", maxSplits: 1, omittingEmptySubsequences: false)[0]
      return (parts[0].trimmed.lowercased(), value.trimmed.lowercased())
    }
  }
}

private extension StringProtocol {
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private struct Run {
  var text: String
  var style: Style
}

private indirect enum Block {
  case paragraph([[Run]])
  case code(String)
  case quote([Block])
  case list(start: Int?, items: [[Block]])

  var isList: Bool {
    if case .list = self { return true }
    return false
  }
}

private let headingTags: Set = ["h1", "h2", "h3", "h4", "h5", "h6"]
private let ignoredTags: Set = ["head", "title", "meta", "script", "style", "noscript", "template"]
private let paragraphTags = headingTags.union(["p", "table"])
private let lineTags: Set = [
  "div", "form", "fieldset", "address", "center", "dl", "dt", "dd", "thead", "tbody", "tfoot", "tr", "caption", "hr",
]
private let codeLineTags = lineTags.union(paragraphTags).union(["ul", "ol", "li", "blockquote", "pre"])

/// Walks the DOM once. Text collects into `inline` and `flush` turns it into a paragraph.
/// `p`, headings, lists, code and quotes are separated by a blank line. `div` and friends only break the line.
private struct Builder {
  private var blocks: [Block] = []
  private var inline: [Run] = []

  mutating func finish() -> [Block] {
    flush()
    return blocks
  }

  mutating func walk(children node: XMLNode, _ style: Style) {
    for child in node.children ?? [] { walk(child, style) }
  }

  private mutating func walk(_ node: XMLNode, _ style: Style) {
    switch node.kind {
    case .text: append(node.stringValue ?? "", style)
    case .element: if let element = node as? XMLElement { walk(element, style) }
    default: break
    }
  }

  private mutating func walk(_ element: XMLElement, _ inherited: Style) {
    let tag = (element.name ?? "").lowercased()
    let style = inherited.applying(tag, element)
    if appendCodeBlock(element, tag, style, inherited) { return }
    switch tag {
    case "br":
      inline.append(Run(text: "\n", style: Style()))
    case "pre":
      flush()
      let code = Self.code(of: element)
      if !code.isEmpty { blocks.append(.code(code)) }
    case "ul", "ol":
      flush()
      let start = tag == "ol" ? Int(element.attribute(forName: "start")?.stringValue ?? "") ?? 1 : nil
      let items = Self.items(of: element, style)
      if !items.isEmpty { blocks.append(.list(start: start, items: items)) }
    case "blockquote":
      flush()
      var quoted = Builder()
      quoted.walk(children: element, style)
      let inner = quoted.finish()
      if !inner.isEmpty { blocks.append(.quote(inner)) }
    case "td", "th":
      append(" ", style)
      walk(children: element, style)
    case _ where ignoredTags.contains(tag):
      break
    case _ where paragraphTags.contains(tag):
      flush()
      walk(children: element, style)
      flush()
    case _ where lineTags.contains(tag):
      breakLine()
      walk(children: element, style)
      breakLine()
    default:
      walk(children: element, style)
    }
  }

  private static func items(of list: XMLElement, _ style: Style) -> [[Block]] {
    var items: [[Block]] = []
    for child in list.children ?? [] {
      var item = Builder()
      if let element = child as? XMLElement, element.name?.lowercased() == "li" {
        item.walk(children: element, style.applying("li", element))
      } else {
        item.walk(child, style)
      }
      let content = item.finish()
      if !content.isEmpty { items.append(content) }
    }
    return items
  }

  /// The outermost element whose style keeps whitespace is a code block when it is a container of lines
  /// (a block tag, or any element holding a line break) set in a monospace font or shaped like code.
  /// Anything else stays a paragraph that keeps its line breaks.
  private mutating func appendCodeBlock(_ element: XMLElement, _ tag: String, _ style: Style, _ inherited: Style) -> Bool {
    guard style.preformatted, !inherited.preformatted, tag != "pre", !ignoredTags.contains(tag) else { return false }
    let code = Self.code(of: element)
    guard !code.isEmpty, lineTags.contains(tag) || tag == "p" || code.contains("\n") else { return false }
    guard style.monospace || Self.looksLikeCode(code) else { return false }
    flush()
    blocks.append(.code(code))
    return true
  }

  private static func looksLikeCode(_ code: String) -> Bool {
    let lines = code.split(separator: "\n", omittingEmptySubsequences: true)
    guard lines.count >= 2, lines.contains(where: { $0.hasPrefix("  ") || $0.hasPrefix("\t") }) else { return false }
    return ["{", "}", ";", "=", "()", "):", "->", "</"].contains { code.contains($0) }
  }

  /// Text of a preformatted element: each block child starts a line and `br` breaks one.
  /// Indentation stays, trailing spaces go, and blank lines at either end are dropped.
  private static func code(of element: XMLElement) -> String {
    var text = ""
    collectCode(element, into: &text)
    return text.normalizedNewlines
      .replacingOccurrences(of: "\u{00A0}", with: " ")
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { line in
        var line = Substring(line)
        while let last = line.last, last == " " || last == "\t" { line.removeLast() }
        return String(line)
      }
      .joined(separator: "\n")
      .trimmingCharacters(in: .newlines)
  }

  private static func collectCode(_ node: XMLNode, into text: inout String) {
    if node.kind == .text {
      text += PreservedWhitespace.preserved(node.stringValue ?? "")
      return
    }
    guard let element = node as? XMLElement else { return }
    let tag = (element.name ?? "").lowercased()
    if ignoredTags.contains(tag) { return }
    if tag == "br" {
      text += "\n"
      return
    }
    let isBlock = codeLineTags.contains(tag)
    if isBlock, !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
    for child in element.children ?? [] { collectCode(child, into: &text) }
    if isBlock, !text.hasSuffix("\n") { text += "\n" }
  }

  /// Collapses whitespace like a browser, across element boundaries and at line starts.
  private mutating func append(_ raw: String, _ style: Style) {
    if style.preformatted {
      let text = PreservedWhitespace.preserved(raw).map { $0 == "\u{00A0}" || $0 == "\t" ? " " : $0 }
      if !text.isEmpty { inline.append(Run(text: String(text), style: style)) }
      return
    }
    var text = ""
    for character in PreservedWhitespace.restore(raw) {
      if Self.isCollapsible(character) {
        if text.last != " " { text.append(" ") }
      } else {
        text.append(character)
      }
    }
    let atLineStart = inline.last?.text.last.map { $0 == " " || $0 == "\n" } ?? true
    if text.first == " ", atLineStart { text.removeFirst() }
    if !text.isEmpty { inline.append(Run(text: text, style: style)) }
  }

  private static func isCollapsible(_ character: Character) -> Bool {
    character == " " || character == "\t" || character == "\u{0C}" || character == "\u{00A0}" || character.isNewline
  }

  private mutating func breakLine() {
    if let last = inline.last, last.text.last != "\n" { inline.append(Run(text: "\n", style: Style())) }
  }

  private mutating func flush() {
    let lines = Self.lines(of: inline)
    inline = []
    if !lines.isEmpty { blocks.append(.paragraph(lines)) }
  }

  /// Splits at line breaks, trims each line, and keeps at most one blank line in a row.
  private static func lines(of runs: [Run]) -> [[Run]] {
    var lines: [[Run]] = [[]]
    for run in runs {
      for (index, piece) in run.text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        if index > 0 { lines.append([]) }
        if !piece.isEmpty { lines[lines.count - 1].append(Run(text: String(piece), style: run.style)) }
      }
    }
    var result: [[Run]] = []
    for line in lines.map(trimmed) {
      if line.isEmpty, result.last?.isEmpty ?? true { continue }
      result.append(line)
    }
    while result.last?.isEmpty == true { result.removeLast() }
    return result
  }

  private static func trimmed(_ line: [Run]) -> [Run] {
    var line = line
    while let first = line.first {
      let rest = first.text.drop { $0 == " " }
      if rest.isEmpty { line.removeFirst() } else { line[0].text = String(rest); break }
    }
    while let last = line.last {
      var text = last.text
      while text.last == " " { text.removeLast() }
      if text.isEmpty { line.removeLast() } else { line[line.count - 1].text = text; break }
    }
    return line
  }
}

private func renderBlocks(_ blocks: [Block], tight: Bool) -> String {
  var output = ""
  for (index, block) in blocks.enumerated() {
    if index > 0 { output += tight && block.isList ? "\n" : "\n\n" }
    output += renderBlock(block)
  }
  return output
}

private func renderBlock(_ block: Block) -> String {
  switch block {
  case .paragraph(let lines):
    let canStrike = MarkdownEscape.hasTildePair(lines.joined().map(\.text).joined())
    return lines.map { renderLine($0, canStrike: canStrike) }.joined(separator: "\n")
  case .code(let text):
    let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: text) + 1))
    return "\(fence)\n\(text)\n\(fence)"
  case .quote(let inner):
    return renderBlocks(inner, tight: false)
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? ">" : "> " + $0 }
      .joined(separator: "\n")
  case .list(let start, let items):
    return items.enumerated()
      .map { index, item in renderListItem(item, marker: start.map { "\($0 + index). " } ?? "- ") }
      .joined(separator: "\n")
  }
}

private func renderListItem(_ blocks: [Block], marker: String) -> String {
  let indent = String(repeating: " ", count: marker.count)
  return renderBlocks(blocks, tight: true)
    .split(separator: "\n", omittingEmptySubsequences: false)
    .enumerated()
    .map { index, line in index == 0 ? marker + line : line.isEmpty ? "" : indent + line }
    .joined(separator: "\n")
}

private func renderLine(_ line: [Run], canStrike: Bool) -> String {
  var output = ""
  var index = 0
  while index < line.count {
    let href = line[index].style.href
    var end = index
    while end < line.count, line[end].style.href == href { end += 1 }
    let text = renderFonts(line[index..<end], atLineStart: index == 0 && href == nil, canStrike: canStrike)
    output += href.map { enclose(text, "[", "](\(destination($0)))") } ?? text
    index = end
  }
  return output
}

private func renderFonts(_ runs: ArraySlice<Run>, atLineStart: Bool, canStrike: Bool) -> String {
  var output = ""
  var index = runs.startIndex
  while index < runs.endIndex {
    let font = runs[index].style.font
    var text = ""
    while index < runs.endIndex, runs[index].style.font == font {
      text += runs[index].text
      index += 1
    }
    output += renderText(text, font, atLineStart: atLineStart && output.isEmpty, canStrike: canStrike)
  }
  return output
}

private func renderText(_ text: String, _ font: Font, atLineStart: Bool, canStrike: Bool) -> String {
  let marker = (font.bold ? "**" : "") + (font.italic ? "*" : "")
  let styled = font.code ? codeSpan(text) : MarkdownEscape.text(text, atLineStart: atLineStart && marker.isEmpty, canStrike: canStrike)
  return marker.isEmpty ? styled : enclose(styled, marker, marker)
}

private func codeSpan(_ text: String) -> String {
  let core = text.trimmingCharacters(in: .whitespaces)
  let fence = String(repeating: "`", count: longestBacktickRun(in: core) + 1)
  let pad = core.hasPrefix("`") || core.hasSuffix("`") ? " " : ""
  return enclose(text, fence + pad, pad + fence)
}

/// Markers must hug the text, so spaces at the edges move outside them.
private func enclose(_ text: String, _ open: String, _ close: String) -> String {
  guard let start = text.firstIndex(where: { !$0.isWhitespace }), let end = text.lastIndex(where: { !$0.isWhitespace }) else {
    return text
  }
  return String(text[..<start]) + open + String(text[start...end]) + close + String(text[text.index(after: end)...])
}

private func destination(_ href: String) -> String {
  href.replacingOccurrences(of: " ", with: "%20")
    .replacingOccurrences(of: "(", with: "%28")
    .replacingOccurrences(of: ")", with: "%29")
}

private func longestBacktickRun(in text: String) -> Int {
  var longest = 0
  var current = 0
  for character in text {
    current = character == "`" ? current + 1 : 0
    longest = max(longest, current)
  }
  return longest
}
