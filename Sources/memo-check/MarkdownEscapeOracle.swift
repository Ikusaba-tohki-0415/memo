import Foundation
import MemoCore

enum MarkdownEscapeLaw: OracleLaw {
  case rendersAsWritten, inlineSyntax, backslash, lineStart, leftAlone, eachLine

  var text: LawText {
    switch self {
    case .rendersAsWritten:
      LawText(
        statement: "Escaped text drawn by a note card reads exactly as written: one paragraph per run of non-blank lines, every character kept, no Markdown consumed.",
        authority: "The note card's parser, MarkdownBlock.parse for blocks and Apple's inlineOnlyPreservingWhitespace Markdown for each paragraph; MarkdownEscape's doc comment ('a capture reads back as it was written').",
        limits: "Text holding < or & is not drawn here: the doc comment leaves both alone, so an entity or an autolink decodes. Nor is lines() text with a lone ~ on one line and another ~ on another: each line is escaped alone, so the card can strike through across the line break. Headings, setext underlines and thematic breaks are not drawn by the card; lineStart judges them.")
    case .inlineSyntax:
      LawText(
        statement: "Every *, `, [ and ] gets a backslash; an _ does unless a letter or digit stands on both sides; a ~ does when its line holds two or more.",
        authority: "'asterisks are escaped', 'a lone asterisk is escaped', 'backticks are escaped', 'brackets are escaped', 'underscores that could open or close emphasis are escaped', 'a pair of tildes could strike text through and is escaped', 'a tilde fence is escaped'.",
        limits: "Counts the tildes of one line, as the escape does.")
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
        statement: "Every other character is written as it is: letters, digits, spaces, < and &, an _ inside a word, a lone ~, a backslash before anything but ASCII punctuation, and markers that start no block.",
        authority: "'underscores inside words stay', 'a backslash before a letter stays', 'angle brackets and ampersands stay', 'a hashtag is not a heading', 'seven hashes are not a heading', 'a negative number is not a bullet', 'a lone tilde stays', 'a decimal number is not a list', 'a bare number is not a list', 'markers after the start are not line starts', 'line-start markers are left alone mid-line', 'Japanese text is untouched', 'empty text is untouched'.",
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
  case line, midLine, lines
}

struct EscapePiece {
  let output: String
  let law: MarkdownEscapeLaw
}

/// What the escape wrote, or what the card drew. The model also says which law each piece of its text comes from, so a
/// difference can be pinned on one law; equality reads the text alone.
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

  /// Where a backslash goes so the line opens no block, from the line-start rules of lineStart's statement.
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

  static func pieces(line: [Character], atStart: Bool) -> [EscapePiece] {
    let strikes = line.filter { $0 == "~" }.count >= 2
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
    case .line: return pieces(line: history.actions, atStart: true)
    case .midLine: return pieces(line: history.actions, atStart: false)
    case .lines:
      return lines(text(history)).enumerated().flatMap { index, line in
        (index == 0 ? [] : [EscapePiece(output: "\n", law: .eachLine)]) + pieces(line: line, atStart: true)
      }
    }
  }

  static func drawnByCard(_ call: EscapeCall, _ text: String) -> Bool {
    let tildes = lines(text).map { $0.filter { $0 == "~" }.count }
    let splitPair = tildes.contains(1) && tildes.reduce(0, +) >= 2
    return !text.contains("<") && !text.contains("&") && !(call == .lines && splitPair)
  }

  static let cardPrefix = "x"

  static func model(_ history: Run) -> [Expected<EscapeView, MarkdownEscapeLaw>] {
    let pieces = pieces(history)
    let escaped = Expected(checkpoint: "escaped", value: EscapeView(text: pieces.map(\.output).joined(), pieces: pieces), law: MarkdownEscapeLaw.leftAlone)
    let written = text(history)
    guard drawnByCard(history.setup, written) else { return [escaped] }
    let paragraphs: [String]
    switch history.setup {
    case .line: paragraphs = written.allSatisfy(\.isWhitespace) ? [] : [written]
    case .midLine: paragraphs = [cardPrefix + written]
    case .lines:
      var runs: [[String]] = [[]]
      for line in lines(written).map({ String($0) }) {
        if line.allSatisfy(\.isWhitespace) { runs.append([]) } else { runs[runs.count - 1].append(line) }
      }
      paragraphs = runs.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }
    }
    return [escaped, Expected(checkpoint: "card", value: EscapeView(text: paragraphs.map { "¶" + $0 }.joined()), law: .rendersAsWritten)]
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
    let escaped = escape(history.setup, written)
    observe("escaped", EscapeView(text: escaped))
    guard drawnByCard(history.setup, written) else { return }
    let shown = drawn?(written) ?? escaped
    observe("card", EscapeView(text: card(history.setup == .midLine ? cardPrefix + shown : shown)))
  }

  static func wellFormed(_ history: Run) -> Bool { history.setup == .lines || !history.actions.contains(where: isBreak) }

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
        drive(history, escape: { _, text in lines(text).map { MarkdownEscape.text(String($0), atLineStart: false) }.joined(separator: "\n") }, observe)
      }),
      Calibration(law: .leftAlone, wrong: "an escape that backslashes every ASCII punctuation character", answer: .driver { history, observe in
        drive(history, escape: { call, text in
          let all = text.map { asciiPunctuation.contains($0) ? "\\\($0)" : String($0) }.joined()
          return call == .lines ? lines(all).map { String($0) }.joined(separator: "\n") : all
        }, observe)
      }),
      Calibration(law: .eachLine, wrong: "lines() that keeps each line's own CR or CRLF", answer: .driver { history, observe in
        drive(history, escape: { call, text in
          guard call == .lines else { return production(call, text) }
          var escaped = ""
          var line = ""
          for character in text {
            if isBreak(character) {
              escaped += MarkdownEscape.text(line) + String(character)
              line = ""
            } else {
              line.append(character)
            }
          }
          return escaped + MarkdownEscape.text(line)
        }, observe)
      }),
    ]
  }

  static func describe(_ call: EscapeCall) -> String {
    switch call {
    case .line: "MarkdownEscape.text(_:)"
    case .midLine: "MarkdownEscape.text(_:atLineStart: false)"
    case .lines: "MarkdownEscape.lines(_:)"
    }
  }

  static func describe(_ character: Character) -> String { String(character).debugDescription }
  static func show(_ value: EscapeView) -> String { value.text.debugDescription }
}
