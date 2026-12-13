import Foundation
import MemoCore

enum HTMLShapeLaw: OracleLaw {
  case trimmed, oneBlankLine, noTrailingWhitespace, noStandIn, fencesClose

  var text: LawText {
    switch self {
    case .trimmed:
      LawText(
        statement: "The Markdown starts and ends with neither whitespace nor a line break.",
        authority: "'1500 random tag soups always convert to trimmed output', '1500 random preformatted tag soups always convert to trimmed output'; 'output is trimmed of any leading space'.",
        limits: "Judges shape only, never what the text says; the fixed examples of checkHTML and checkHTMLCode judge that.")
    case .oneBlankLine:
      LawText(
        statement: "Outside a fenced code block, no two blank lines come in a row.",
        authority: "'1500 random tag soups never leave two blank lines in a row'; 'empty paragraphs and br runs never stack blank lines'; Converter's doc comment ('keeps at most one blank line in a row').",
        limits: "Code keeps its own blank lines ('code block keeps indentation and blank lines'), so lines inside a fence are not judged.")
    case .noTrailingWhitespace:
      LawText(
        statement: "No line ends in a space or a tab, in prose or in code.",
        authority: "'1500 random tag soups never leave a line ending in a space', '1500 random preformatted tag soups never leave a line ending in whitespace'; 'trailing spaces go and nbsp becomes a space'.",
        limits: "None.")
    case .noStandIn:
      LawText(
        statement: "None of the private-use characters U+E000 to U+E002, which stand in for preformatted whitespace while tidy parses, reaches the Markdown.",
        authority: "'1500 random preformatted tag soups never leak a whitespace stand-in'; PreservedWhitespace's doc comment ('the stand-ins turn back into whitespace').",
        limits: "Soups never hold a stand-in themselves; HTML that does is converted without them.")
    case .fencesClose:
      LawText(
        statement: "Every code fence that opens is closed by a fence of the same character at least as long.",
        authority: "'1500 random preformatted tag soups always close their code fences'; CommonMark's fenced code blocks; 'backticks in code get a longer fence'.",
        limits: "None.")
    }
  }
}

enum SoupVocabulary: CaseIterable {
  case tags, preformatted

  var tokens: [String] {
    switch self {
    case .tags:
      [
        "<p>", "</p>", "<div>", "</div>", "<b>", "</b>", "<i>", "</i>", "<ul>", "</ul>", "<ol>", "</ol>", "<li>", "</li>",
        "<br>", "<a href=\"u\">", "</a>", "<span style=\"font-weight:700\">", "</span>", "<h2>", "</h2>", "<code>", "</code>",
        "<blockquote>", "</blockquote>", "<table>", "<tr>", "<td>", "</td>", "</tr>", "</table>", "<section>", "</section>",
        "text", " ", "  ", "&nbsp;", "日本語", "\n", "word ", " word",
      ]
    case .preformatted:
      [
        "<div style=\"white-space: pre\">", "<div style=\"font-family: Menlo; white-space: pre\">", "<span style=\"white-space: pre-wrap\">",
        "<span style=\"white-space: normal\">", "<p style=\"white-space: break-spaces\">", "</div>", "</span>", "</p>", "<div>", "<p>",
        "<br>", "<pre>", "</pre>", "<code>", "</code>", "<b>", "</b>", "<ul>", "<li>", "</li>", "</ul>",
        "text", " ", "  ", "\n", "\t", "&nbsp;", "{", "}", ";", "    x = 1;", "日本語", "`", "*",
      ]
    }
  }
}

enum HTMLShapeOracle: Oracle {
  typealias Setup = SoupVocabulary
  typealias Action = String
  typealias Value = [String]
  typealias Law = HTMLShapeLaw

  static let id = "html-shape"
  static let owns = ["Sources/MemoCore/HTMLToMarkdown.swift"]
  static let seeds: [UInt64] = [7, 11, 13]
  static let runs = 600

  static let checkpoints: [(name: String, law: HTMLShapeLaw)] = [
    ("whitespace at the start", .trimmed), ("whitespace at the end", .trimmed), ("second blank lines outside code", .oneBlankLine),
    ("lines ending in whitespace", .noTrailingWhitespace), ("stand-ins", .noStandIn), ("fences left open", .fencesClose),
  ]

  static func model(_ history: Run) -> [Expected<[String], HTMLShapeLaw>] {
    checkpoints.map { Expected(checkpoint: $0.name, value: [], law: $0.law) }
  }

  /// A fence line after any indentation, quote markers and list markers, by CommonMark: three or more backticks or
  /// tildes, and no backtick in a backtick fence's info string.
  static func fence(_ line: Substring) -> (character: Character, length: Int, bare: Bool)? {
    var rest = line
    while let first = rest.first {
      let digits = rest.prefix { ("0"..."9").contains($0) }.count
      if first == " " || first == ">" {
        rest = rest.dropFirst()
      } else if "-*+".contains(first), rest.dropFirst().first == " " {
        rest = rest.dropFirst(2)
      } else if (1...9).contains(digits), [".", ")"].contains(rest.dropFirst(digits).first), rest.dropFirst(digits + 1).first == " " {
        rest = rest.dropFirst(digits + 2)
      } else {
        break
      }
    }
    guard let first = rest.first, first == "`" || first == "~" else { return nil }
    let length = rest.prefix { $0 == first }.count
    let info = rest.dropFirst(length)
    guard length >= 3, first == "~" || !info.contains("`") else { return nil }
    return (first, length, info.allSatisfy { $0 == " " || $0 == "\t" })
  }

  static func shape(_ markdown: String) -> [(String, [String])] {
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
    let numbered = { (index: Int) in "line \(index + 1): \(String(lines[index]).debugDescription)" }
    var open: (character: Character, length: Int, line: Int)?
    var secondBlanks: [String] = []
    for (index, line) in lines.enumerated() {
      if let current = open {
        if let close = fence(line), close.bare, close.character == current.character, close.length >= current.length { open = nil }
      } else if let start = fence(line) {
        open = (start.character, start.length, index)
      } else if index > 0, line.isEmpty, lines[index - 1].isEmpty {
        secondBlanks.append("line \(index + 1)")
      }
    }
    let edge = { (whitespace: Substring) in whitespace.isEmpty ? [] : [String(whitespace).debugDescription] }
    return [
      ("whitespace at the start", edge(markdown.prefix { $0.isWhitespace })),
      ("whitespace at the end", edge(Substring(markdown.reversed().prefix { $0.isWhitespace }.reversed()))),
      ("second blank lines outside code", secondBlanks),
      ("lines ending in whitespace", lines.indices.filter { lines[$0].last == " " || lines[$0].last == "\t" }.map(numbered)),
      ("stand-ins", markdown.unicodeScalars.filter { (0xE000...0xE002).contains($0.value) }.map { String(format: "U+%04X", $0.value) }),
      ("fences left open", open.map { [numbered($0.line)] } ?? []),
    ]
  }

  static func drive(_ history: Run, _ observe: (String, [String]) -> Void) {
    drive(history, convert: HTMLToMarkdown.convert, observe)
  }

  static func drive(_ history: Run, convert: (String) -> String, _ observe: (String, [String]) -> Void) {
    for (checkpoint, found) in shape(convert(history.actions.joined())) { observe(checkpoint, found) }
  }

  static func wellFormed(_ history: Run) -> Bool { history.actions.allSatisfy(history.setup.tokens.contains) }

  static func generate(_ random: inout Lcg) -> Run {
    let vocabulary = SoupVocabulary.allCases[random.next(2)]
    return History(setup: vocabulary, actions: (0..<random.next(40)).map { _ in vocabulary.tokens[random.next(vocabulary.tokens.count)] })
  }

  static var fixed: [FixedHistory<SoupVocabulary, String>] { [] }

  static func preformattedText(_ history: Run) -> [String] {
    var depth = 0
    var inside: [String] = []
    for token in history.actions {
      if token == "<pre>" || token.contains("white-space: pre") || token.contains("break-spaces") {
        depth += 1
      } else if depth > 0, ["</pre>", "</div>", "</span>", "</p>"].contains(token) {
        depth -= 1
      } else if depth > 0, !token.hasPrefix("<") {
        inside.append(token)
      }
    }
    return inside
  }

  static var states: [DeclaredState<SoupVocabulary, String>] {
    func soup(_ name: String, _ vocabulary: SoupVocabulary, _ test: @escaping (Run) -> Bool) -> DeclaredState<SoupVocabulary, String> {
      DeclaredState(name: name) { $0.setup == vocabulary && test($0) }
    }
    let inARow = { (tokens: [String], history: Run) in
      zip(history.actions, history.actions.dropFirst()).contains { tokens.contains($0.0) && tokens.contains($0.1) }
    }
    return [
      soup("two <br> come in a row", .tags) { inARow(["<br>"], $0) },
      soup("a paragraph closes empty", .tags) { inARow(["<p>", "</p>"], $0) && $0.actions.joined().contains("<p></p>") },
      soup("a list item holds a paragraph", .tags) { $0.actions.joined().contains("<li><p>") },
      soup("a tag is left open at the end", .tags) { $0.actions.last?.hasPrefix("<") == true && $0.actions.last?.hasPrefix("</") == false },
      soup("an &nbsp; ends the soup", .tags) { $0.actions.last == "&nbsp;" },
      soup("a soup is only whitespace", .tags) { !$0.actions.isEmpty && $0.actions.allSatisfy { $0.allSatisfy(\.isWhitespace) } },
      soup("preformatted text holds two line breaks in a row", .preformatted) { inARow(["\n"], History(setup: $0.setup, actions: preformattedText($0))) },
      soup("preformatted text holds a tab", .preformatted) { preformattedText($0).contains("\t") },
      soup("preformatted text holds a backtick", .preformatted) { preformattedText($0).contains("`") },
      soup("preformatted text has spaces before a line break", .preformatted) {
        inARow([" ", "  ", "&nbsp;"], $0) || preformattedText($0).joined().contains(" \n")
      },
      soup("preformatted text holds indented code", .preformatted) { preformattedText($0).contains("    x = 1;") },
      soup("a <pre> sits inside a list item", .preformatted) { $0.actions.joined().contains("<li><pre>") },
    ]
  }

  static var calibrations: [Calibration<HTMLShapeOracle>] {
    let changed = { (change: @escaping (String) -> String) in
      Calibration<HTMLShapeOracle>.Wrong.driver { history, observe in drive(history, convert: { change(HTMLToMarkdown.convert($0)) }, observe) }
    }
    return [
      Calibration(law: .trimmed, wrong: "a converter that ends with a line break", answer: changed { $0 + "\n" }),
      Calibration(law: .oneBlankLine, wrong: "a converter that separates blocks by two blank lines", answer: changed {
        $0.contains("```") ? $0 : $0.replacingOccurrences(of: "\n\n", with: "\n\n\n")
      }),
      Calibration(law: .noTrailingWhitespace, wrong: "a converter that keeps a space before each line break", answer: changed {
        $0.replacingOccurrences(of: "\n", with: " \n")
      }),
      Calibration(law: .noStandIn, wrong: "a converter that forgets to turn stand-ins back into spaces", answer: changed {
        $0.replacingOccurrences(of: " ", with: "\u{E002}")
      }),
      Calibration(law: .fencesClose, wrong: "a converter that drops a code block's closing fence", answer: changed { markdown in
        var lines = markdown.components(separatedBy: "\n")
        guard let close = lines.lastIndex(where: { fence(Substring($0)) != nil }) else { return markdown }
        lines.remove(at: close)
        return lines.joined(separator: "\n")
      }),
    ]
  }

  static func describe(_ vocabulary: SoupVocabulary) -> String { "\(vocabulary) soup" }
  static func describe(_ token: String) -> String { token.debugDescription }
}
