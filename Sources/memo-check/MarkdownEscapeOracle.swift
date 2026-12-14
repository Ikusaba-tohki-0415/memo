import Foundation
import MemoCore

enum MarkdownEscapeLaw: OracleLaw {
  case rendersAsWritten, inlineSyntax, backslash, lineStart, leftAlone, eachLine

  var text: LawText {
    switch self {
    case .rendersAsWritten:
      LawText(
        statement: "Escaped text drawn by a note card reads exactly as written: one paragraph per run of non-blank lines, every character kept, no Markdown consumed. HTML converted for a capture reads as a browser shows its text.",
        authority: "The note card's parser, MarkdownBlock.parse for blocks and Apple's inlineOnlyPreservingWhitespace Markdown for each paragraph; MarkdownEscape's doc comment ('a capture reads back as it was written'); a browser shows the text of <p>, <br>, <b>, <i> and <a> as it is, a <br> as a line break and a <p> as a paragraph.",
        limits: "Text holding < or & is not drawn here: the doc comment leaves both alone, so an entity or an autolink decodes. HTML is judged only in the fixed histories, built from htmlTags with no space at either end of a line and a letter or digit just inside each <b> and <i>, since bold markers beside punctuation are another matter. Headings, setext underlines and thematic breaks are not drawn by the card; lineStart judges them.")
    case .inlineSyntax:
      LawText(
        statement: "Every *, `, [ and ] gets a backslash; an _ does unless a letter or digit stands on both sides; a ~ does when its paragraph holds two or more. lines() reads a paragraph as a run of lines with no blank line between them, and text() reads its whole text as one paragraph.",
        authority: "'asterisks are escaped', 'a lone asterisk is escaped', 'backticks are escaped', 'brackets are escaped', 'underscores that could open or close emphasis are escaped', 'a pair of tildes could strike text through and is escaped', 'a pair of tildes across a line break is escaped', 'tildes in different paragraphs stay', 'a tilde fence is escaped'; the card's parser strikes text through between two ~ of one paragraph, across a line break, bold text or a link, and never across a blank line, since the card parses each paragraph alone.",
        limits: "Counts the tildes of a whole paragraph, so a ~ that the parser would not pair, such as one inside bold text with the other outside it, is escaped too.")
    case .backslash:
      LawText(
        statement: "A backslash before ASCII punctuation, or at the end of a line, is doubled.",
        authority: "'a backslash before punctuation is doubled', 'a trailing backslash is doubled so it is not a line break'; CommonMark's list of backslash-escapable characters.",
        limits: "None.")
    case .lineStart:
      LawText(
        statement: "After any leading spaces, a line that would open a heading (one to six # then a space, a tab or the end), a quote (>), a bullet (- or + then a space, a tab or the end), a thematic break or setext underline (only - or only = and spaces), or an ordered item (one to nine digits, . or ), then a space, a tab or the end) gets a backslash before that marker, or before the . or ) of a number.",
        authority: "'a heading marker at the start is escaped', 'six hashes still make a heading', 'a lone hash is escaped', 'a quote marker at the start is escaped', 'a dash bullet ...', 'a plus bullet ...', 'a thematic break is escaped', 'a setext underline is escaped', 'an ordered list marker is escaped', 'a long ordered list number is escaped', '... with a parenthesis is escaped', 'indented markers are still escaped'.",
        limits: "Only where the text starts a line: atLineStart true, and each line of lines().")
    case .leftAlone:
      LawText(
        statement: "Every other character is written as it is: letters, digits, spaces, < and &, an _ inside a word, a ~ alone in its paragraph, a backslash before anything but ASCII punctuation, and markers that start no block.",
        authority: "'underscores inside words stay', 'a backslash before a letter stays', 'angle brackets and ampersands stay', 'a hashtag is not a heading', 'seven hashes are not a heading', 'a negative number is not a bullet', 'a lone tilde stays', 'tildes in different paragraphs stay', 'a decimal number is not a list', 'a bare number is not a list', 'markers after the start are not line starts', 'line-start markers are left alone mid-line', 'Japanese text is untouched', 'empty text is untouched'.",
        limits: "None.")
    case .eachLine:
      LawText(
        statement: "lines() turns CRLF and CR into LF and escapes every line as a line start.",
        authority: "'every line of plain text is escaped at its own start', whose text ends a line in CRLF; MarkdownEscape.lines' doc comment.",
        limits: "None.")
    }
  }
}

enum EscapeCall: CaseIterable {
  case line, midLine, lines, html
}

struct EscapePiece {
  let output: String
  let law: MarkdownEscapeLaw
}

struct EscapeView: Equatable {
  let text: String
  var pieces: [EscapePiece] = []

  static func == (left: EscapeView, right: EscapeView) -> Bool { left.text == right.text }
}

private let asciiPunctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

enum MarkdownEscapeOracle: Oracle {
  typealias Setup = EscapeCall
  typealias Action = Character
  typealias Value = EscapeView
  typealias Law = MarkdownEscapeLaw

  static let id = "markdown-escape"
  static let owns = ["Sources/MemoCore/MarkdownEscape.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 700

  static func text(_ history: Run) -> String { String(history.actions) }

  static func isBreak(_ character: Character) -> Bool { character == "\n" || character == "\r" || character == "\r\n" }

  static func lines(_ text: String) -> [[Character]] {
    var lines: [[Character]] = [[]]
    for character in text {
      if isBreak(character) { lines.append([]) } else { lines[lines.count - 1].append(character) }
    }
    return lines
  }

  static func lineStartMarker(_ line: [Character]) -> Int? {
    let indent = line.prefix { $0 == " " }.count
    guard indent < line.count else { return nil }
    let rest = Array(line[indent...])
    let endsMarker = { (at: Int) in at == rest.count || rest[at] == " " || rest[at] == "\t" }
    let only = { (marker: Character) in rest.allSatisfy { $0 == marker || $0 == " " } }
    switch rest[0] {
    case "#":
      let hashes = rest.prefix { $0 == "#" }.count
      return hashes <= 6 && endsMarker(hashes) ? indent : nil
    case ">": return indent
    case "-": return endsMarker(1) || only("-") ? indent : nil
    case "+": return endsMarker(1) ? indent : nil
    case "=": return only("=") ? indent : nil
    default:
      let digits = rest.prefix { ("0"..."9").contains($0) }.count
      guard (1...9).contains(digits), digits < rest.count, rest[digits] == "." || rest[digits] == ")", endsMarker(digits + 1) else { return nil }
      return indent + digits
    }
  }

  static func pairsTildes(_ paragraph: [Character]) -> Bool { paragraph.filter { $0 == "~" }.count >= 2 }

  /// For each line, the paragraph it belongs to: its run of non-blank lines, or itself when blank.
  static func paragraphs(_ lines: [[Character]]) -> [String] {
    var paragraphs: [String] = []
    var start = 0
    for end in 0...lines.count where end == lines.count || lines[end].allSatisfy(\.isWhitespace) {
      let paragraph = lines[start..<end].map { String($0) }.joined(separator: "\n")
      paragraphs += Array(repeating: paragraph, count: end - start) + (end < lines.count ? [String(lines[end])] : [])
      start = end + 1
    }
    return paragraphs
  }

  static func paragraphPairs(_ lines: [[Character]]) -> [Bool] { paragraphs(lines).map { pairsTildes(Array($0)) } }

  static func pieces(line: [Character], atStart: Bool, strikes: Bool) -> [EscapePiece] {
    let wordy = { (index: Int) in line.indices.contains(index) && (line[index].isLetter || line[index].isNumber) }
    var pieces = line.indices.map { index -> EscapePiece in
      let character = line[index]
      let plain = EscapePiece(output: String(character), law: .leftAlone)
      let escaped = EscapePiece(output: "\\\(character)", law: .inlineSyntax)
      switch character {
      case "*", "`", "[", "]": return escaped
      case "_": return wordy(index - 1) && wordy(index + 1) ? plain : escaped
      case "~": return strikes ? escaped : plain
      case "\\":
        let escapesNext = index + 1 == line.count || asciiPunctuation.contains(line[index + 1])
        return escapesNext ? EscapePiece(output: "\\\\", law: .backslash) : plain
      default: return plain
      }
    }
    if atStart, let marker = lineStartMarker(line) {
      pieces[marker] = EscapePiece(output: "\\" + pieces[marker].output, law: .lineStart)
    }
    return pieces
  }

  static func pieces(_ history: Run) -> [EscapePiece] {
    switch history.setup {
    case .line: return pieces(line: history.actions, atStart: true, strikes: pairsTildes(history.actions))
    case .midLine: return pieces(line: history.actions, atStart: false, strikes: pairsTildes(history.actions))
    case .lines:
      let all = lines(text(history))
      return zip(all, paragraphPairs(all)).enumerated().flatMap { index, line in
        (index == 0 ? [] : [EscapePiece(output: "\n", law: .eachLine)]) + pieces(line: line.0, atStart: true, strikes: line.1)
      }
    case .html: return []
    }
  }

  static func drawnByCard(_ text: String) -> Bool { !text.contains("<") && !text.contains("&") }

  static let cardPrefix = "x"

  static let htmlTags = ["<p>", "</p>", "<br>", "<b>", "</b>", "<i>", "</i>", "<a href=\"u\">", "</a>"]

  /// The text a browser shows for HTML built from htmlTags, one string per paragraph: <br> breaks the line, <p> and
  /// </p> end a paragraph, and the other tags show nothing.
  static func shown(_ html: String) -> [String] {
    var text = html
    for tag in htmlTags {
      text = text.replacingOccurrences(of: tag, with: tag == "<br>" ? "\n" : tag.hasSuffix("p>") ? "\n\n" : "")
    }
    return text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
  }

  static func card(paragraphs: [String]) -> Expected<EscapeView, MarkdownEscapeLaw> {
    Expected(checkpoint: "card", value: EscapeView(text: paragraphs.map { "¶" + $0 }.joined()), law: .rendersAsWritten)
  }

  static func model(_ history: Run) -> [Expected<EscapeView, MarkdownEscapeLaw>] {
    let written = text(history)
    if history.setup == .html { return [card(paragraphs: shown(written))] }
    let pieces = pieces(history)
    let escaped = Expected(checkpoint: "escaped", value: EscapeView(text: pieces.map(\.output).joined(), pieces: pieces), law: MarkdownEscapeLaw.leftAlone)
    guard drawnByCard(written) else { return [escaped] }
    let paragraphs: [String]
    switch history.setup {
    case .line: paragraphs = written.allSatisfy(\.isWhitespace) ? [] : [written]
    case .midLine: paragraphs = [cardPrefix + written]
    default:
      var runs: [[String]] = [[]]
      for line in lines(written).map({ String($0) }) {
        if line.allSatisfy(\.isWhitespace) { runs.append([]) } else { runs[runs.count - 1].append(line) }
      }
      paragraphs = runs.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }
    }
    return [escaped, card(paragraphs: paragraphs)]
  }

  static func broken(_ expected: Expected<EscapeView, MarkdownEscapeLaw>, observed: EscapeView) -> MarkdownEscapeLaw {
    let got = Array(observed.text)
    var at = 0
    for piece in expected.value.pieces {
      let want = Array(piece.output)
      if Array(got.dropFirst(at).prefix(want.count)) != want { return piece.law }
      at += want.count
    }
    return expected.law
  }

  static func production(_ call: EscapeCall, _ text: String) -> String {
    switch call {
    case .line: MarkdownEscape.text(text)
    case .midLine: MarkdownEscape.text(text, atLineStart: false)
    case .lines: MarkdownEscape.lines(text)
    case .html: HTMLToMarkdown.convert(text)
    }
  }

  static func card(_ markdown: String) -> String {
    MarkdownBlock.parse(markdown).map { block in
      guard case .paragraph(let text) = block else { return "¶[\(block)]" }
      let drawn = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
      return "¶" + (drawn.map { String($0.characters) } ?? "[unparsed \(text)]")
    }.joined()
  }

  static func drive(_ history: Run, _ observe: (String, EscapeView) -> Void) { drive(history, escape: production, observe) }

  static func drive(
    _ history: Run, escape: (EscapeCall, String) -> String, drawn: ((String) -> String)? = nil, _ observe: (String, EscapeView) -> Void
  ) {
    let written = text(history)
    if history.setup == .html { return observe("card", EscapeView(text: card(production(.html, written)))) }
    let escaped = escape(history.setup, written)
    observe("escaped", EscapeView(text: escaped))
    guard drawnByCard(written) else { return }
    let shown = drawn?(written) ?? escaped
    observe("card", EscapeView(text: card(history.setup == .midLine ? cardPrefix + shown : shown)))
  }

  static func wellFormed(_ history: Run) -> Bool {
    guard history.setup == .html else { return history.setup == .lines || !history.actions.contains(where: isBreak) }
    let html = text(history)
    let bare = htmlTags.reduce(html) { $0.replacingOccurrences(of: $1, with: "") }
    let lines = shown(html).flatMap { $0.components(separatedBy: "\n") }
    let hugsWord = html.range(of: "<[bi]>(?![\\p{L}\\p{N}])|(?<![\\p{L}\\p{N}])</[bi]>", options: .regularExpression) == nil
    return drawnByCard(bare) && hugsWord && !bare.contains(where: { $0.isNewline || $0 == "\t" })
      && lines.allSatisfy { !$0.isEmpty && $0.first != " " && $0.last != " " && !$0.contains("  ") }
  }

  static let alphabet = Array("*_`[]\\#>-+=~. 1a(b)!:|09日\t<&")
  static let openings = [
    "#", "###", "######", "#######", ">", "-", "+", "=", "1.", "9)", "2024.", "123456789.", "1234567890.", "- -", "---", "==", "-5",
    "3.14", "\t", " \t",
  ]

  static func line(_ random: inout Lcg) -> [Character] {
    let indent = Array(repeating: Character(" "), count: [0, 0, 0, 1, 2, 4][random.next(6)])
    let opening = random.next(3) == 0 ? [] : Array(openings[random.next(openings.count)] + (random.next(3) == 0 ? "" : " "))
    return indent + opening + (0..<random.next(8)).map { _ in alphabet[random.next(alphabet.count)] }
  }

  static func generate(_ random: inout Lcg) -> Run {
    let call = EscapeCall.allCases[random.next(3)]
    guard call == .lines else { return History(setup: call, actions: line(&random)) }
    let breaks: [Character] = ["\n", "\n", "\r\n", "\r"]
    var characters = line(&random)
    for _ in 0..<random.next(4) {
      characters += [breaks[random.next(breaks.count)]] + (random.next(4) == 0 ? [] : line(&random))
    }
    return History(setup: call, actions: characters)
  }

  static var fixed: [FixedHistory<EscapeCall, Character>] {
    func named(_ name: String, _ text: String, _ call: EscapeCall = .line) -> FixedHistory<EscapeCall, Character> {
      FixedHistory(name: name, history: History(setup: call, actions: Array(text)))
    }
    return [
      named("asterisks are escaped so 2*3*4 reads as written", "2*3*4"),
      named("a lone asterisk is escaped", "a * b"),
      named("backticks are escaped", "run `x` now"),
      named("brackets are escaped", "see [1] and [x](y)"),
      named("underscores inside words stay", "snake_case_name and https://e.com/a_b_c"),
      named("underscores that could open or close emphasis are escaped", "_x_ and a _b and c_ d"),
      named("a backslash before punctuation is doubled", "\\* and \\_"),
      named("a backslash before a letter stays", "C:\\Users\\me"),
      named("a trailing backslash is doubled so it is not a line break", "a\\"),
      named("angle brackets and ampersands stay", "<b> &amp; x"),
      named("a heading marker at the start is escaped", "# Title"),
      named("six hashes still make a heading", "###### six"),
      named("a lone hash is escaped", "#"),
      named("a hashtag is not a heading", "#swift is fun"),
      named("seven hashes are not a heading", "####### seven"),
      named("a quote marker at the start is escaped", "> quoted"),
      named("a dash bullet at the start is escaped", "- item"),
      named("a plus bullet at the start is escaped", "+ item"),
      named("a negative number is not a bullet", "-5 degrees"),
      named("a thematic break is escaped", "---"),
      named("a setext underline is escaped", "==="),
      named("a pair of tildes could strike text through and is escaped", "a~b~c and ~/x ~/y"),
      named("a lone tilde stays", "cd ~/notes"),
      named("a tilde fence is escaped", "~~~"),
      named("an ordered list marker is escaped", "1. one"),
      named("a long ordered list number is escaped", "2024. year in review"),
      named("an ordered list marker with a parenthesis is escaped", "1) one"),
      named("a decimal number is not a list", "3.14 is pi"),
      named("a bare number is not a list", "1.5"),
      named("markers after the start are not line starts", "a # b - c > d 1. e"),
      named("indented markers are still escaped", "  # x"),
      named("Japanese text is untouched", "日本語の段落"),
      named("empty text is untouched", ""),
      named("line-start markers are left alone mid-line", "# x", .midLine),
      named("every line of plain text is escaped at its own start", "a*b\n# c\n\n- d\r\n1. e", .lines),
      named("a pair of tildes across a line break is escaped", "会議は10~12時\n昼食は12~13時", .lines),
      named("a pair of tildes across a CRLF and a line with none is escaped", "a~b\r\nc\nd~e\n\nf", .lines),
      named("tildes in different paragraphs stay", "10~12時\n\n12~13時\n \n~/notes", .lines),
      named("a pair of tildes across a br reads as written", "<p>10~12時<br>12~13時</p>", .html),
      named("a pair of tildes around bold text reads as written", "<p>a~b <b>c</b> d~e</p>", .html),
      named("a pair of tildes around a link reads as written", "<p>a~b <a href=\"u\">x</a> c~d</p>", .html),
      named("a tilde before bold text and one inside it read as written", "<p>a~b <b>c~d</b></p>", .html),
      named("a pair of tildes across italic text and a br reads as written", "<p>a~b <i>c</i><br>d~e</p>", .html),
      named("tildes in different HTML paragraphs read as written", "<p>a~b</p><p>c~d</p>", .html),
    ]
  }

  static var states: [DeclaredState<EscapeCall, Character>] {
    typealias Test = (_ source: [Character], _ index: Int, _ piece: EscapePiece) -> Bool
    func some(_ name: String, _ test: @escaping Test) -> DeclaredState<EscapeCall, Character> {
      DeclaredState(name: name) { history in
        history.setup != .lines && pieces(history).enumerated().contains { test(history.actions, $0.offset, $0.element) }
      }
    }
    func line(_ name: String, _ call: EscapeCall = .line, matching pattern: String) -> DeclaredState<EscapeCall, Character> {
      DeclaredState(name: name) { history in history.setup == call && text(history).range(of: pattern, options: .regularExpression) != nil }
    }
    let escapedAt = { (character: Character) -> Test in { source, index, piece in source[index] == character && piece.output.count > 1 } }
    let keptAt = { (character: Character) -> Test in { source, index, piece in source[index] == character && piece.output.count == 1 } }
    return [
      some("an _ between letters or digits stays", keptAt("_")),
      some("an _ beside a non-word character is escaped", escapedAt("_")),
      some("a lone ~ stays", keptAt("~")),
      some("a ~ on a line with another is escaped", escapedAt("~")),
      some("a backslash before ASCII punctuation is doubled") { source, index, piece in
        source[index] == "\\" && index + 1 < source.count && piece.output.count == 2
      },
      some("a backslash at the end is doubled") { source, index, piece in source[index] == "\\" && index + 1 == source.count && piece.output.count == 2 },
      some("a backslash before a letter, digit or space stays", keptAt("\\")),
      line("a heading marker opens a line", matching: "^ *#{1,6}([ \t]|$)"),
      line("a run of seven or more # then a space stays", matching: "^ *#{7,} "),
      line("a # then a word stays", matching: "^ *#+[^# \t]"),
      line("a quote marker opens an indented line", matching: "^ +>"),
      line("a - then a space opens a line", matching: "^ *-[ \t]"),
      line("a + at the end of a line is a bullet", matching: "^ *\\+$"),
      line("a - then a digit stays", matching: "^ *-[0-9]"),
      line("a line of dashes with a space inside is a break", matching: "^ *-[- ]* -[- ]*$"),
      line("a line of = signs is an underline", matching: "^ *=+ *$"),
      line("a number then . then a space opens a line", matching: "^ *[0-9]{1,9}\\.[ \t]"),
      line("a number then ) ends a line", matching: "^ *[0-9]{1,9}\\)$"),
      line("a number then . then a digit stays", matching: "^ *[0-9]+\\.[0-9]"),
      line("a marker mid-line stays", matching: "[^ ] +([#>]|[-+] |[0-9]\\. )"),
      line("a line-start marker is left alone mid-line", .midLine, matching: "^ *([#>]|[-+]( |$)|[0-9]\\.( |$))"),
      line("a link is written", matching: "\\]\\("),
      line("a line starts with spaces then a tab", matching: "^ +\t"),
      DeclaredState(name: "lines() reads CRLF, CR and LF") { history in
        history.setup == .lines && ["\r\n", "\r", "\n"].allSatisfy { history.actions.contains(Character($0)) }
      },
      DeclaredState(name: "lines() escapes a marker on a later line") { history in
        history.setup == .lines && lines(text(history)).dropFirst().contains { lineStartMarker($0) != nil }
      },
      DeclaredState(name: "lines() holds a pair of ~ split by a line break") { history in
        let all = lines(text(history))
        return history.setup == .lines && zip(all, paragraphPairs(all)).contains { line, pairs in pairs && line.filter { $0 == "~" }.count == 1 }
      },
      DeclaredState(name: "lines() holds a ~ alone in its paragraph and another ~ in another paragraph") { history in
        let all = lines(text(history))
        return history.setup == .lines && pairsTildes(Array(all.joined()))
          && zip(all, paragraphPairs(all)).contains { line, pairs in !pairs && line.contains("~") }
      },
      DeclaredState(name: "lines() splits paragraphs at a blank line") { history in
        history.setup == .lines && lines(text(history)).dropFirst().dropLast().contains { $0.allSatisfy(\.isWhitespace) }
      },
    ]
  }

  static var calibrations: [Calibration<MarkdownEscapeOracle>] {
    [
      Calibration(law: .rendersAsWritten, wrong: "a card shown the text before it is escaped", answer: .driver { history, observe in
        drive(history, escape: production, drawn: { $0 }, observe)
      }),
      Calibration(law: .inlineSyntax, wrong: "an escape that leaves * alone", answer: .trace { _, observed in
        observed.map { $0.checkpoint == "escaped" ? Observed(checkpoint: $0.checkpoint, value: EscapeView(text: $0.value.text.replacingOccurrences(of: "\\*", with: "*"))) : $0 }
      }),
      Calibration(law: .backslash, wrong: "an escape that leaves a trailing backslash single", answer: .driver { history, observe in
        drive(history, escape: { call, text in
          let escaped = production(call, text)
          return call != .lines && text.hasSuffix("\\") ? String(escaped.dropLast()) : escaped
        }, observe)
      }),
      Calibration(law: .lineStart, wrong: "an escape that ignores where a line starts", answer: .driver { history, observe in
        drive(history, escape: { _, text in
          let all = lines(text)
          return zip(all, paragraphs(all)).map { MarkdownEscape.text(String($0), atLineStart: false, paragraph: $1) }.joined(separator: "\n")
        }, observe)
      }),
      Calibration(law: .leftAlone, wrong: "an escape that backslashes every ASCII punctuation character", answer: .driver { history, observe in
        drive(history, escape: { call, text in
          let all = text.map { asciiPunctuation.contains($0) ? "\\\($0)" : String($0) }.joined()
          return call == .lines ? lines(all).map { String($0) }.joined(separator: "\n") : all
        }, observe)
      }),
      Calibration(law: .inlineSyntax, wrong: "lines() that counts the tildes of each line alone", answer: .driver { history, observe in
        drive(history, escape: { call, text in
          call == .lines ? lines(text).map { MarkdownEscape.text(String($0)) }.joined(separator: "\n") : production(call, text)
        }, observe)
      }),
      Calibration(law: .eachLine, wrong: "lines() that keeps each line's own CR or CRLF", answer: .driver { history, observe in
        drive(history, escape: { call, text in
          guard call == .lines else { return production(call, text) }
          let all = lines(text)
          let breaks = [""] + Array(text).filter(isBreak).map { String($0) }
          return zip(all, paragraphs(all)).enumerated().map { index, line in
            breaks[index] + MarkdownEscape.text(String(line.0), paragraph: line.1)
          }.joined()
        }, observe)
      }),
    ]
  }

  static func describe(_ call: EscapeCall) -> String {
    switch call {
    case .line: "MarkdownEscape.text(_:)"
    case .midLine: "MarkdownEscape.text(_:atLineStart: false)"
    case .lines: "MarkdownEscape.lines(_:)"
    case .html: "HTMLToMarkdown.convert(_:)"
    }
  }

  static func describe(_ character: Character) -> String { String(character).debugDescription }
  static func show(_ value: EscapeView) -> String { value.text.debugDescription }
}
