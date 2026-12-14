import Foundation
import MemoCore

extension MarkdownBlockOracle {
  enum MarkdownBlocksLaw: OracleLaw {
    case paragraphs, code, quotes, lists, nesting, spoken

    var text: LawText {
      switch self {
      case .paragraphs:
        LawText(
          statement: "Lines that open no block join into one paragraph, each line's text kept as written; a blank line ends it.",
          authority: "MarkdownBlock.parse's doc comment ('every other line belongs to a paragraph, and blank lines separate paragraphs'); 'a blank line separates paragraphs', 'a single newline stays inside the paragraph', 'inline Markdown stays in the paragraph text', 'escaped markers stay text', 'emphasis and rules at a line start are not bullets', 'an empty note has no blocks'.",
          limits: "A line indented four or more spaces is paragraph text, as the doc comment says; there is no indented code.")
      case .code:
        LawText(
          statement: "A fence of three or more backticks or tildes, indented at most three spaces, opens code that runs to a closing fence of the same character at least as long, or to the end of its container; the info string is not code, and code lines lose only the fence's own indentation.",
          authority: "CommonMark's fenced code blocks; Fence.content's doc comment; 'fenced code keeps newlines, blank lines and indentation', 'the fence's info string is not code', 'a longer fence holds a shorter one', 'tilde fences are code', 'an unclosed fence runs to the end of the note', 'code loses only the fence's own indentation', 'a fence interrupts a paragraph'.",
          limits: "A backtick in a backtick fence's info string makes it no fence, as CommonMark says.")
      case .quotes:
        LawText(
          statement: "Consecutive lines starting with > (after at most three spaces) form one quote of their text, less the > and one space after it; a line without > ends the quote.",
          authority: "'a block quote holds its own paragraphs', 'a quote can hold a list', 'a line without > ends the quote'.",
          limits: "Unlike CommonMark, a quote takes no lazy continuation lines, as its label says.")
      case .lists:
        LawText(
          statement: "A line starting with -, * or +, or one to nine digits then . or ), then a space or the end, opens a list item showing the number written; items of one kind make one list, a blank line between items keeps it, and an unindented line right after an item's paragraph continues it; only a bullet or a 1 with text interrupts a paragraph.",
          authority: "parseList's doc comment; ItemStart.canInterruptParagraph's doc comment; the card draws each item's own number; 'bullet list', 'every bullet character starts an item', 'numbered list', 'a numbered list keeps its own numbers', 'a parenthesis ends a number marker too', 'a blank line between items keeps one list', 'an unindented paragraph ends the list', 'an unindented line right after an item continues it', 'a change of marker kind starts a new list', 'a bullet list interrupts a paragraph', 'only a list starting at 1 interrupts a paragraph'.",
          limits: "Histories never give a marker five or more spaces before its text, nor follow an item that holds only spaces after a paragraph, nor put an unindented line after an item that does not end in a paragraph, nor indent such a line four or more spaces before text that would open a block; CommonMark and the code part ways there and no requirement chooses.")
      case .nesting:
        LawText(
          statement: "An item holds the lines indented at least to its text, which starts one to four spaces after the marker (one when the marker ends the line); quotes and lists nest at most eight deep, and past that their markers stay paragraph text.",
          authority: "CommonMark's list items; MarkdownBlock.maxDepth's doc comment; 'a list indented under an item nests inside it', 'nesting follows the width of a number marker', 'a two-digit marker needs four spaces to nest', 'an indented paragraph after a blank line stays in the item', 'fenced code inside a list item', 'eight nested quotes still nest', 'a ninth nested quote does not nest', 'a quote marker past the depth cap stays text', 'a ninth nested bullet marker stays text', and the deep-nesting labels.",
          limits: "The deep fixed histories are 10k markers on a line and 100 indented lines; the depth cap holds at any size, and judging the exact blocks catches a ninth level whatever the input's size.")
      case .spoken:
        LawText(
          statement: "plainText reads one line per paragraph and list item, a paragraph as the card draws it, and code as written.",
          authority: "MarkdownBlock.plainText's doc comment; the card draws a paragraph with Apple's inlineOnlyPreservingWhitespace Markdown; 'spoken text drops inline Markdown', 'spoken text unescapes escaped characters', 'spoken text reads one line per paragraph and list item', 'spoken text keeps code as written', '... keep the note's text'.",
          limits: "How Apple draws inline Markdown is Apple's; the law judges that plainText reads what the card draws.")
      }
    }
  }

  enum NoteCheckpoint: String, CustomStringConvertible {
    case blocks, spoken

    var description: String { rawValue }
  }

  enum NoteView: Equatable {
    case blocks([MarkdownBlock])
    case spoken(String)
  }

  struct NoteExpectation {
    var view: NoteView
    var laws: [[Int]: MarkdownBlocksLaw] = [:]
  }

  struct BlockReading {
    static let maxDepth = 8

    struct ItemOpening {
      let marker: MarkdownBlock.Marker
      let textColumn: Int
      let text: String
      let blank: Bool
    }

    struct FenceOpening {
      let character: Character
      let length: Int
      let indent: Int
    }

    var laws: [[Int]: MarkdownBlocksLaw] = [:]
    var unspecified = false

    static func spaces(_ line: String) -> Int { line.prefix { $0 == " " }.count }
    static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    static func item(_ line: String) -> ItemOpening? {
      let indent = spaces(line)
      guard indent <= 3 else { return nil }
      let rest = line.dropFirst(indent)
      let digits = rest.prefix { ("0"..."9").contains($0) }
      let marker: MarkdownBlock.Marker
      let width: Int
      if let first = rest.first, first == "-" || first == "*" || first == "+" {
        (marker, width) = (.bullet, 1)
      } else if (1...9).contains(digits.count), let number = Int(digits), [".", ")"].contains(rest.dropFirst(digits.count).first) {
        (marker, width) = (.number(number), digits.count + 1)
      } else {
        return nil
      }
      let after = rest.dropFirst(width)
      guard after.isEmpty || after.first == " " else { return nil }
      let gap = after.prefix { $0 == " " }.count
      let blank = gap == after.count
      let used = blank || gap > 4 ? 1 : gap
      return ItemOpening(marker: marker, textColumn: indent + width + used, text: String(after.dropFirst(min(gap, used))), blank: blank)
    }

    static func quote(_ line: String) -> String? {
      let indent = spaces(line)
      guard indent <= 3, line.dropFirst(indent).first == ">" else { return nil }
      let rest = line.dropFirst(indent + 1)
      return String(rest.first == " " ? rest.dropFirst() : rest)
    }

    static func fence(_ line: String) -> FenceOpening? {
      let indent = spaces(line)
      let rest = line.dropFirst(indent)
      guard indent <= 3, let first = rest.first, first == "`" || first == "~" else { return nil }
      let length = rest.prefix { $0 == first }.count
      guard length >= 3, first == "~" || !rest.dropFirst(length).contains("`") else { return nil }
      return FenceOpening(character: first, length: length, indent: indent)
    }

    static func closes(_ fence: FenceOpening, _ line: String) -> Bool {
      let indent = spaces(line)
      let rest = line.dropFirst(indent)
      let run = rest.prefix { $0 == fence.character }.count
      return indent <= 3 && run >= fence.length && isBlank(String(rest.dropFirst(run)))
    }

    static func sameKind(_ a: MarkdownBlock.Marker, _ b: MarkdownBlock.Marker) -> Bool {
      switch (a, b) {
      case (.bullet, .bullet), (.number, .number): true
      default: false
      }
    }

    static func endsInParagraph(_ blocks: [MarkdownBlock]) -> Bool {
      switch blocks.last {
      case .paragraph: true
      case .list(let items): endsInParagraph(items.last?.blocks ?? [])
      default: false
      }
    }

    mutating func read(_ lines: [String], depth: Int, at path: [Int]) -> [(block: MarkdownBlock, start: Int)] {
      var blocks: [(block: MarkdownBlock, start: Int)] = []
      var paragraph: [String] = []
      var paragraphStart = 0
      var paragraphLaw = MarkdownBlocksLaw.paragraphs
      func add(_ block: MarkdownBlock, from start: Int, _ law: MarkdownBlocksLaw) {
        laws[path + [blocks.count]] = law
        blocks.append((block, start))
      }
      func endParagraph() {
        if !paragraph.isEmpty { add(.paragraph(paragraph.joined(separator: "\n")), from: paragraphStart, paragraphLaw) }
        paragraph = []
        paragraphLaw = .paragraphs
      }
      var index = 0
      while index < lines.count {
        let line = lines[index]
        let start = index
        if Self.isBlank(line) {
          endParagraph()
          index += 1
          continue
        }
        if let fence = Self.fence(line) {
          endParagraph()
          var code: [String] = []
          index += 1
          while index < lines.count, !Self.closes(fence, lines[index]) {
            code.append(String(lines[index].dropFirst(min(fence.indent, Self.spaces(lines[index])))))
            index += 1
          }
          index += 1
          add(.code(code.joined(separator: "\n")), from: start, .code)
          continue
        }
        let nests = depth < Self.maxDepth
        if let quoted = Self.quote(line) {
          if nests {
            endParagraph()
            var body = [quoted]
            index += 1
            while index < lines.count, let more = Self.quote(lines[index]) {
              body.append(more)
              index += 1
            }
            let inner = read(body, depth: depth + 1, at: path + [blocks.count]).map(\.block)
            add(.quote(inner), from: start, .quotes)
            continue
          }
          paragraphLaw = .nesting
        } else if let opening = Self.item(line) {
          let interrupts = !opening.blank && (opening.marker == .bullet || opening.marker == .number(1))
          if nests && (paragraph.isEmpty || interrupts) {
            endParagraph()
            let items = readList(from: opening, lines, index: &index, depth: depth + 1, at: path + [blocks.count])
            add(.list(items), from: start, .lists)
            continue
          }
          paragraphLaw = nests ? .lists : .nesting
        }
        if paragraph.isEmpty { paragraphStart = start }
        paragraph.append(line)
        index += 1
      }
      endParagraph()
      return blocks
    }

    mutating func readList(from first: ItemOpening, _ lines: [String], index: inout Int, depth: Int, at path: [Int]) -> [MarkdownBlock.ListItem] {
      var items: [MarkdownBlock.ListItem] = []
      var opening = first
      while true {
        var body = [opening.text]
        var indented: Set<Int> = []
        var blanks = 0
        index += 1
        while index < lines.count {
          let line = lines[index]
          if Self.isBlank(line) {
            blanks += 1
          } else if Self.spaces(line) >= opening.textColumn {
            body += Array(repeating: "", count: blanks)
            indented.insert(body.count)
            body.append(String(line.dropFirst(opening.textColumn)))
            blanks = 0
          } else if blanks == 0, Self.item(line) == nil, Self.fence(line) == nil, Self.quote(line) == nil {
            let continued = line.trimmingCharacters(in: .whitespaces)
            var probe = BlockReading()
            let opensBlock = Self.item(continued) != nil || Self.quote(continued) != nil || Self.fence(continued) != nil
            if opensBlock || !Self.endsInParagraph(probe.read(body, depth: depth, at: []).map(\.block)) { unspecified = true }
            body.append(continued)
          } else {
            break
          }
          index += 1
        }
        let itemPath = path + [items.count]
        let read = read(body, depth: depth, at: itemPath)
        for (position, child) in read.enumerated() where indented.contains(child.start) {
          if case .list = child.block { laws[itemPath + [position]] = .nesting }
        }
        items.append(MarkdownBlock.ListItem(opening.marker, read.map(\.block)))
        guard index < lines.count, let next = Self.item(lines[index]), Self.sameKind(next.marker, opening.marker) else { return items }
        opening = next
      }
    }

    static func spoken(_ blocks: [MarkdownBlock]) -> String {
      blocks.map { block in
        switch block {
        case .paragraph(let text):
          (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { String($0.characters) } ?? text
        case .code(let code): code
        case .quote(let inner): spoken(inner)
        case .list(let items): items.map { spoken($0.blocks) }.joined(separator: "\n")
        }
      }.joined(separator: "\n")
    }
  }
}

enum MarkdownBlockOracle: Oracle {
  typealias Setup = Void
  typealias Action = String
  typealias Checkpoint = NoteCheckpoint
  typealias Value = NoteView
  typealias Expectation = NoteExpectation
  typealias Law = MarkdownBlocksLaw

  static let id = "markdown-blocks"
  static let owns = ["Sources/MemoCore/MarkdownBlock.swift"]
  static let seeds: [UInt64] = [1, 2, 3]
  static let runs = 400

  static func reading(_ history: Run) -> (blocks: [MarkdownBlock], laws: [[Int]: MarkdownBlocksLaw], unspecified: Bool) {
    var reading = BlockReading()
    let blocks = reading.read(history.actions, depth: 0, at: []).map(\.block)
    return (blocks, reading.laws, reading.unspecified)
  }

  static func model(_ history: Run) -> [Expected<Self>] {
    let expected = reading(history)
    return [
      Expected(checkpoint: .blocks, value: NoteExpectation(view: .blocks(expected.blocks), laws: expected.laws), law: .paragraphs),
      Expected(checkpoint: .spoken, value: NoteExpectation(view: .spoken(BlockReading.spoken(expected.blocks))), law: .spoken),
    ]
  }

  enum Difference { case text, markers, shape }

  static func difference(_ want: [MarkdownBlock], _ got: [MarkdownBlock], at path: [Int]) -> (path: [Int], kind: Difference)? {
    for position in 0..<max(want.count, got.count) {
      let here = path + [position]
      guard position < want.count else { return (position > 0 ? path + [position - 1] : path, .shape) }
      guard position < got.count else { return (here, .shape) }
      switch (want[position], got[position]) {
      case (.paragraph(let a), .paragraph(let b)), (.code(let a), .code(let b)): if a != b { return (here, .text) }
      case (.quote(let a), .quote(let b)): if let found = difference(a, b, at: here) { return found }
      case (.list(let a), .list(let b)):
        guard a.count == b.count else { return (here, .shape) }
        guard a.map(\.marker) == b.map(\.marker) else { return (here, .markers) }
        for (item, pair) in zip(a, b).enumerated() {
          if let found = difference(pair.0.blocks, pair.1.blocks, at: here + [item]) { return found }
        }
      default: return (here, .shape)
      }
    }
    return nil
  }

  static func block(at path: [Int], in blocks: [MarkdownBlock]) -> MarkdownBlock? {
    guard let first = path.first, blocks.indices.contains(first) else { return nil }
    let rest = Array(path.dropFirst())
    if rest.isEmpty { return blocks[first] }
    switch blocks[first] {
    case .quote(let inner): return block(at: rest, in: inner)
    case .list(let items):
      guard items.indices.contains(rest[0]) else { return nil }
      return block(at: Array(rest.dropFirst()), in: items[rest[0]].blocks)
    default: return nil
    }
  }

  static func verdict(_ expected: Expected<Self>, _ observed: NoteView) -> MarkdownBlocksLaw? {
    guard expected.value.view != observed else { return nil }
    guard case .blocks(let want) = expected.value.view, case .blocks(let got) = observed, let found = difference(want, got, at: []) else {
      return expected.law
    }
    switch found.kind {
    case .markers: return .lists
    case .text: if case .code = block(at: found.path, in: want) { return .code } else { return .paragraphs }
    case .shape: break
    }
    var path = found.path
    while !path.isEmpty {
      if let law = expected.value.laws[path] { return law }
      path.removeLast()
    }
    return expected.law
  }

  static func drive(_ history: Run, _ observe: (NoteCheckpoint, NoteView) -> Void) {
    let blocks = MarkdownBlock.parse(history.actions.joined(separator: "\n"))
    observe(.blocks, .blocks(blocks))
    observe(.spoken, .spoken(MarkdownBlock.plainText(blocks)))
  }

  static func specified(_ line: String) -> Bool {
    var rest = line
    for _ in 0...BlockReading.maxDepth {
      if let opening = BlockReading.item(rest) {
        if opening.blank ? !opening.text.isEmpty : opening.text.hasPrefix("    ") { return false }
        rest = opening.text
      } else if let quoted = BlockReading.quote(rest) {
        rest = quoted
      } else {
        break
      }
    }
    return true
  }

  static func wellFormed(_ history: Run) -> Bool {
    history.actions.allSatisfy { !$0.contains(where: { $0 == "\t" || $0.isNewline }) && specified($0) } && !reading(history).unspecified
  }

  static let words = ["a", "b c", "日本語", "**bold**", "*em*", "`code`", "[l](u)", "2\\*3", "\\- not", "---", "2024. Then", "x  y", "deep end", "``", "~~ x", "``` a`b"]
  static let markers = ["-", "*", "+", "1.", "2.", "3)", "10.", "1)", "007."]

  static func generate(_ random: inout Lcg) -> Run {
    var history = History(setup: (), actions: [String]())
    repeat {
      history.actions = lines(&random)
    } while !wellFormed(history)
    return history
  }

  static func lines(_ random: inout Lcg) -> [String] {
    var lines: [String] = []
    var columns: [Int] = []
    func pad(_ count: Int) -> String { String(repeating: " ", count: count) }
    func word() -> String { words[random.next(words.count)] }
    func indent() -> Int {
      guard let column = columns.randomElement(using: &random), random.next(3) > 0 else { return random.next(5) == 0 ? random.next(5) : 0 }
      return max(0, column + [0, 0, 0, -1, 1][random.next(5)])
    }
    func itemLine(at indent: Int) -> String {
      let marker = markers[random.next(markers.count)]
      let text = random.next(8) == 0 ? "" : random.next(5) == 0 ? itemLine(at: 0) : word()
      let gap = text.isEmpty ? random.next(2) : 1 + random.next(4)
      columns = columns.filter { $0 <= indent } + [indent + marker.count + max(gap, 1)]
      return pad(indent) + marker + pad(gap) + text
    }
    let count = 1 + random.next(10)
    while lines.count < count {
      switch random.next(13) {
      case 0..<3: lines.append(pad(indent()) + word())
      case 3..<5: lines.append(["", "", "  "][random.next(3)])
      case 5..<8: lines.append(itemLine(at: indent()))
      case 8: lines.append(pad(random.next(4)) + (random.next(2) == 0 ? "> " : ">") + [word(), itemLine(at: 0), ""][random.next(3)])
      case 9:
        let at = indent()
        let fence = ["```", "~~~", "````", "``` swift", "~~~ a`b"][random.next(5)]
        lines.append(pad(at) + fence)
        for _ in 0..<random.next(4) { lines.append(pad(random.next(at + 4)) + ["x = 1", "- y", "> z", "```", "", "  {"][random.next(6)]) }
        if random.next(5) > 0 { lines.append(pad(min(at, 3)) + String(fence.prefix { $0 != " " })) }
      case 10: lines.append(word())
      default:
        let stack = (0..<(1 + random.next(11))).map { _ in ["> ", ">", "- ", "* ", "1. ", "7) "][random.next(6)] }
        lines.append(pad(indent()) + stack.joined() + word())
      }
    }
    return lines
  }

  static var fixed: [FixedHistory<Void, String>] {
    func named(_ name: String, _ text: String) -> FixedHistory<Void, String> {
      FixedHistory(name: name, history: History(setup: (), actions: text.components(separatedBy: "\n")))
    }
    let deep = { (marks: String) in marks + "deep end" }
    return [
      named("a blank line separates paragraphs", "a\n\nb"),
      named("a single newline stays inside the paragraph", "a\nb"),
      named("inline Markdown stays in the paragraph text", "**bold** and [link](https://e.com)"),
      named("fenced code keeps newlines, blank lines and indentation", "```\nlet a = 1\n  indented\n\n\nlast\n```"),
      named("the fence's info string is not code", "```swift\nx\n```"),
      named("a longer fence holds a shorter one", "````\n```\nx\n```\n````"),
      named("tilde fences are code", "~~~\na\n~~~"),
      named("an unclosed fence runs to the end of the note", "```\n- not a list\n> nor a quote"),
      named("code loses only the fence's own indentation", "  ```\n  a\n    b\n  ```"),
      named("code between paragraphs", "a\n\n```\nx\n```\n\nb"),
      named("a fence interrupts a paragraph", "before\n```\nx\n```\nafter"),
      named("bullet list", "- a\n- b"),
      named("every bullet character starts an item", "* a\n+ b"),
      named("numbered list", "1. a\n2. b"),
      named("a numbered list keeps its own numbers", "3. a\n4. b"),
      named("a parenthesis ends a number marker too", "1) a"),
      named("a list indented under an item nests inside it", "- a\n  - b\n  - c\n- d"),
      named("nesting follows the width of a number marker", "1. x\n   - y\n2. z"),
      named("a two-digit marker needs four spaces to nest", "10. a\n    - n"),
      named("an indented paragraph after a blank line stays in the item", "- a\n\n  b"),
      named("fenced code inside a list item", "- a\n\n  ```\n  x\n\n  y\n  ```"),
      named("a blank line between items keeps one list", "- a\n\n- b"),
      named("an unindented paragraph ends the list", "- a\n- b\n\nafter"),
      named("an unindented line right after an item continues it", "- a\nlazy"),
      named("a change of marker kind starts a new list", "- a\n1. b"),
      named("a bullet list interrupts a paragraph", "Things:\n- a"),
      named("only a list starting at 1 interrupts a paragraph", "It rained in\n2024. Then"),
      named("a block quote holds its own paragraphs", "> a\n>\n> b"),
      named("a quote can hold a list", "> - a\n> - b"),
      named("a line without > ends the quote", "> a\nb"),
      named("escaped markers stay text", "\\- not a list\n\\> nor a quote\n1\\. nor a number"),
      named("emphasis and rules at a line start are not bullets", "**bold** start\n*em* start\n---"),
      named("an empty note has no blocks", ""),
      named("spoken text drops inline Markdown", "**bold**, *em*, `code` and [a link](https://e.com)"),
      named("spoken text unescapes escaped characters", "2\\*3\\*4"),
      named("spoken text reads one line per paragraph and list item", "Steps:\n\n1. **one**\n2. two\n\n> quoted"),
      named("spoken text keeps code as written", "```\nlet *x* = 1\n```"),
      named("eight nested quotes still nest", String(repeating: "> ", count: 8) + "x"),
      named("a ninth nested quote does not nest, and its marker stays text", String(repeating: "> ", count: 9) + "x"),
      named("a ninth nested bullet marker stays text", String(repeating: "- ", count: 9) + "x"),
      named("10k-deep quote markers stop nesting at a fixed depth and keep the note's text", deep(String(repeating: "> ", count: 10_000))),
      named("10k-deep bare quote markers stop nesting at a fixed depth and keep the note's text", deep(String(repeating: ">", count: 10_000))),
      named("10k-deep bullet markers stop nesting at a fixed depth and keep the note's text", deep(String(repeating: "- ", count: 10_000))),
      named("10k-deep numbered markers stop nesting at a fixed depth and keep the note's text", deep(String(repeating: "1. ", count: 10_000))),
      named("10k-deep mixed markers stop nesting at a fixed depth and keep the note's text", deep(String(repeating: "> - ", count: 5_000))),
      named(
        "100 indented items stop nesting at a fixed depth and keep the note's text",
        deep((0..<100).map { String(repeating: " ", count: 2 * $0) + "- " }.joined(separator: "\n"))),
      named(
        "100 indented quotes stop nesting at a fixed depth and keep the note's text",
        deep((0..<100).map { String(repeating: ">", count: $0 + 1) }.joined(separator: "\n"))),
    ]
  }

  static func nesting(_ blocks: [MarkdownBlock]) -> Int {
    blocks.map { block in
      switch block {
      case .paragraph, .code: 0
      case .quote(let inner): 1 + nesting(inner)
      case .list(let items): 1 + (items.map { nesting($0.blocks) }.max() ?? 0)
      }
    }.max() ?? 0
  }

  static func paragraph(under law: MarkdownBlocksLaw, _ blocks: [MarkdownBlock], _ laws: [[Int]: MarkdownBlocksLaw]) -> Bool {
    laws.contains { path, named in
      guard named == law, case .paragraph = block(at: path, in: blocks) else { return false }
      return true
    }
  }

  static var states: [DeclaredState<Void, String>] {
    func expects(_ name: String, _ test: @escaping (_ blocks: [MarkdownBlock], _ laws: [[Int]: MarkdownBlocksLaw], _ lines: [String]) -> Bool) -> DeclaredState<Void, String> {
      DeclaredState(name: name) { history in
        let expected = reading(history)
        return test(expected.blocks, expected.laws, history.actions)
      }
    }
    func anyBlock(_ blocks: [MarkdownBlock], _ test: (MarkdownBlock) -> Bool) -> Bool {
      blocks.contains { block in
        if test(block) { return true }
        switch block {
        case .quote(let inner): return anyBlock(inner, test)
        case .list(let items): return items.contains { anyBlock($0.blocks, test) }
        default: return false
        }
      }
    }
    let lists = { (blocks: [MarkdownBlock]) -> [[MarkdownBlock.ListItem]] in
      var found: [[MarkdownBlock.ListItem]] = []
      _ = anyBlock(blocks) { if case .list(let items) = $0 { found.append(items) }; return false }
      return found
    }
    return [
      expects("two paragraphs") { blocks, _, _ in blocks.filter { if case .paragraph = $0 { true } else { false } }.count >= 2 },
      expects("a paragraph spans lines") { blocks, _, _ in anyBlock(blocks) { if case .paragraph(let text) = $0 { text.contains("\n") } else { false } } },
      expects("a fence opens code with an info string") { _, _, lines in lines.contains { BlockReading.fence($0) != nil && $0.contains("swift") } },
      expects("a tilde fence opens code") { _, _, lines in lines.contains { BlockReading.fence($0)?.character == "~" } },
      expects("a tilde fence's info string holds a backtick") { _, _, lines in lines.contains { BlockReading.fence($0)?.character == "~" && $0.contains("`") } },
      expects("a backtick in a backtick fence's info string opens nothing") { _, _, lines in
        lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") && $0.dropFirst(3).contains("`") && BlockReading.fence($0) == nil }
      },
      expects("two backticks or tildes open nothing") { _, _, lines in
        lines.contains { ["``", "~~"].contains(String($0.drop { $0 == " " }.prefix(2))) && BlockReading.fence($0) == nil }
      },
      expects("code holds a shorter fence") { blocks, _, _ in anyBlock(blocks) { if case .code(let code) = $0 { code.contains("```") } else { false } } },
      expects("code is never closed") { _, _, lines in
        guard let open = lines.firstIndex(where: { BlockReading.fence($0) != nil && BlockReading.spaces($0) == 0 }), let fence = BlockReading.fence(lines[open]) else { return false }
        return !lines[(open + 1)...].contains { BlockReading.closes(fence, $0) }
      },
      expects("code keeps indentation past its fence's") { blocks, _, lines in
        lines.contains { (BlockReading.fence($0)?.indent ?? 0) > 0 } && anyBlock(blocks) { if case .code(let code) = $0 { code.contains("  ") } else { false } }
      },
      expects("a fence interrupts a paragraph") { _, _, lines in
        zip(lines, lines.dropFirst()).contains { !BlockReading.isBlank($0.0) && BlockReading.fence($0.0) == nil && BlockReading.fence($0.1) != nil && BlockReading.spaces($0.0) == 0 && BlockReading.item($0.0) == nil }
      },
      expects("a quote holds two paragraphs") { blocks, _, _ in anyBlock(blocks) { if case .quote(let inner) = $0 { inner.count >= 2 } else { false } } },
      expects("a quote holds a list") { blocks, _, _ in anyBlock(blocks) { if case .quote(let inner) = $0 { inner.contains { if case .list = $0 { true } else { false } } } else { false } } },
      expects("a quote is followed by a paragraph") { blocks, _, _ in
        zip(blocks, blocks.dropFirst()).contains { if case .quote = $0.0, case .paragraph = $0.1 { true } else { false } }
      },
      expects("a list mixes bullet characters") { _, _, lines in
        let bullets = Set(lines.compactMap { line -> Character? in BlockReading.item(line)?.marker == .bullet ? line.dropFirst(BlockReading.spaces(line)).first : nil })
        return bullets.count >= 2
      },
      expects("a numbered list starts past 1") { blocks, _, _ in lists(blocks).contains { $0.first?.marker != .bullet && $0.first?.marker != .number(1) } },
      expects("a numbered list skips a number") { blocks, _, _ in
        lists(blocks).contains { items in
          zip(items, items.dropFirst()).contains { if case .number(let a) = $0.0.marker, case .number(let b) = $0.1.marker { b != a + 1 } else { false } }
        }
      },
      expects("a two-digit number nests a list") { blocks, _, _ in
        lists(blocks).contains { items in
          items.contains { item in
            guard case .number(let number) = item.marker, number >= 10 else { return false }
            return item.blocks.dropFirst().contains { if case .list = $0 { true } else { false } }
          }
        }
      },
      expects("an item's text starts four spaces after its marker") { _, _, lines in
        lines.contains { $0.range(of: "^ *([-*+]|[0-9]+[.)])    [^ ]", options: .regularExpression) != nil }
      },
      expects("a line indented one space short of an item's text") { _, _, lines in
        zip(lines, lines.dropFirst()).contains { pair in
          guard let opening = BlockReading.item(pair.0), !BlockReading.isBlank(pair.1) else { return false }
          return BlockReading.spaces(pair.1) == opening.textColumn - 1
        }
      },
      expects("an indented list nests in an item") { _, laws, _ in laws.values.contains(.nesting) },
      expects("an item holds a paragraph after a blank line") { blocks, _, _ in
        lists(blocks).contains { $0.contains { $0.blocks.filter { if case .paragraph = $0 { true } else { false } }.count >= 2 } }
      },
      expects("an item holds code") { blocks, _, _ in lists(blocks).contains { $0.contains { $0.blocks.contains { if case .code = $0 { true } else { false } } } } },
      expects("a blank line between items keeps one list") { blocks, _, lines in
        lists(blocks).contains { $0.count >= 2 } && zip(lines, lines.dropFirst()).contains { BlockReading.isBlank($0.0) && BlockReading.item($0.1) != nil }
      },
      expects("a line continues an item lazily") { _, _, lines in
        zip(lines, lines.dropFirst()).contains { BlockReading.item($0.0).map { !$0.blank } == true && BlockReading.spaces($0.1) == 0 && !BlockReading.isBlank($0.1) && BlockReading.item($0.1) == nil && BlockReading.fence($0.1) == nil && BlockReading.quote($0.1) == nil }
      },
      expects("a change of marker kind starts a new list") { blocks, _, _ in
        zip(blocks, blocks.dropFirst()).contains { if case .list = $0.0, case .list = $0.1 { true } else { false } }
      },
      expects("a bullet interrupts a paragraph") { blocks, _, _ in
        zip(blocks, blocks.dropFirst()).contains { if case .paragraph = $0.0, case .list(let items) = $0.1 { items.first?.marker == .bullet } else { false } }
      },
      expects("a number past 1 cannot interrupt a paragraph") { blocks, laws, _ in
        paragraph(under: .lists, blocks, laws)
      },
      expects("quotes and lists nest exactly eight deep") { blocks, _, _ in nesting(blocks) == BlockReading.maxDepth },
      expects("a marker past the depth cap stays text") { blocks, laws, _ in
        paragraph(under: .nesting, blocks, laws)
      },
      expects("a paragraph holds inline Markdown") { blocks, _, _ in
        anyBlock(blocks) { if case .paragraph(let text) = $0 { text.contains("**") || text.contains("`") || text.contains("](") } else { false } }
      },
    ]
  }

  static func flattened(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
    blocks.flatMap { block -> [MarkdownBlock] in
      switch block {
      case .quote(let inner): return [.quote(flattened(inner))]
      case .list(let items):
        var hoisted: [MarkdownBlock] = []
        let kept = items.map { item -> MarkdownBlock.ListItem in
          let blocks = flattened(item.blocks)
          var stays: [MarkdownBlock] = []
          for (position, child) in blocks.enumerated() {
            if position > 0, case .list = child { hoisted.append(child) } else { stays.append(child) }
          }
          return MarkdownBlock.ListItem(item.marker, stays)
        }
        return [.list(kept)] + hoisted
      default: return [block]
      }
    }
  }

  static func uncapped(_ blocks: [MarkdownBlock], depth: Int = 0) -> [MarkdownBlock] {
    blocks.map { block in
      switch block {
      case .paragraph(let text) where depth == BlockReading.maxDepth:
        let deeper = MarkdownBlock.parse(text)
        return deeper.count == 1 && nesting(deeper) > 0 ? deeper[0] : block
      case .quote(let inner): return .quote(uncapped(inner, depth: depth + 1))
      case .list(let items): return .list(items.map { MarkdownBlock.ListItem($0.marker, uncapped($0.blocks, depth: depth + 1)) })
      default: return block
      }
    }
  }

  static func mapped(_ blocks: [MarkdownBlock], _ change: (MarkdownBlock) -> [MarkdownBlock]) -> [MarkdownBlock] {
    blocks.flatMap { block -> [MarkdownBlock] in
      switch block {
      case .quote(let inner): return change(.quote(mapped(inner, change)))
      case .list(let items): return change(.list(items.map { MarkdownBlock.ListItem($0.marker, mapped($0.blocks, change)) }))
      default: return change(block)
      }
    }
  }

  static var calibrations: [Calibration<MarkdownBlockOracle>] {
    let blocks = { (change: @escaping ([MarkdownBlock]) -> [MarkdownBlock]) in
      Calibration<MarkdownBlockOracle>.Wrong.trace { _, observed in
        observed.map { point in
          guard case .blocks(let parsed) = point.value else { return point }
          return Observed(checkpoint: point.checkpoint, value: .blocks(change(parsed)))
        }
      }
    }
    return [
      Calibration(law: .paragraphs, wrong: "a parser that trims the spaces off each paragraph line", answer: blocks { parsed in
        mapped(parsed) { block in
          guard case .paragraph(let text) = block else { return [block] }
          return [.paragraph(text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))]
        }
      }),
      Calibration(law: .code, wrong: "a parser that drops each code line's indentation", answer: blocks { parsed in
        mapped(parsed) { block in
          guard case .code(let code) = block else { return [block] }
          return [.code(code.components(separatedBy: "\n").map { String($0.drop { $0 == " " }) }.joined(separator: "\n"))]
        }
      }),
      Calibration(law: .quotes, wrong: "a card that draws a quote's blocks without the quote", answer: blocks { parsed in
        mapped(parsed) { block in if case .quote(let inner) = block { inner } else { [block] } }
      }),
      Calibration(law: .lists, wrong: "a parser that numbers every list from 1", answer: blocks { parsed in
        mapped(parsed) { block in
          guard case .list(let items) = block else { return [block] }
          return [.list(items.enumerated().map { MarkdownBlock.ListItem($0.element.marker == .bullet ? .bullet : .number($0.offset + 1), $0.element.blocks) })]
        }
      }),
      Calibration(law: .nesting, wrong: "a parser that ends an item at an indented list", answer: blocks(flattened)),
      Calibration(law: .nesting, wrong: "a parser with no depth cap", answer: blocks { uncapped($0) }),
      Calibration(law: .spoken, wrong: "a reader that skips code", answer: .driver { history, _, observe in
        let parsed = MarkdownBlock.parse(history.actions.joined(separator: "\n"))
        observe(.blocks, .blocks(parsed))
        observe(.spoken, .spoken(MarkdownBlock.plainText(mapped(parsed) { if case .code = $0 { [] } else { [$0] } })))
      }),
    ]
  }

  static func describe(_ setup: Void) -> String { "a note" }
  static func describe(_ line: String) -> String { line.count > 120 ? "\(line.prefix(120).debugDescription)... (\(line.count) characters)" : line.debugDescription }

  static func show(_ value: NoteView) -> String {
    let shown: String
    switch value {
    case .blocks(let blocks): shown = "\(blocks)"
    case .spoken(let text): shown = text.debugDescription
    }
    return shown.count > 400 ? shown.prefix(400) + "... (\(shown.count) characters)" : shown
  }

  static func show(expected: NoteExpectation) -> String { show(expected.view) }
}
