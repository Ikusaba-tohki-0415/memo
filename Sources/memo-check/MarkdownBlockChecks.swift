import Foundation
import MemoCore

private typealias Block = MarkdownBlock

private func bullets(_ items: [Block]...) -> Block { .list(items.map { Block.ListItem(.bullet, $0) }) }

private func numbered(from start: Int, _ items: [Block]...) -> Block {
  .list(items.enumerated().map { Block.ListItem(.number(start + $0.offset), $0.element) })
}

private func nesting(_ blocks: [Block]) -> Int {
  blocks.map { block in
    switch block {
    case .paragraph, .code: 0
    case .quote(let inner): 1 + nesting(inner)
    case .list(let items): 1 + (items.map { nesting($0.blocks) }.max() ?? 0)
    }
  }.max() ?? 0
}

private func checkDeepNesting() {
  let hostile: [(String, String)] = [
    ("quote markers", String(repeating: "> ", count: 100_000)),
    ("bare quote markers", String(repeating: ">", count: 100_000)),
    ("bullet markers", String(repeating: "- ", count: 100_000)),
    ("numbered markers", String(repeating: "1. ", count: 100_000)),
    ("mixed markers", String(repeating: "> - ", count: 50_000)),
    ("indented items", (0..<3_000).map { String(repeating: " ", count: 2 * $0) + "- " }.joined(separator: "\n")),
    ("indented quotes", (0..<3_000).map { String(repeating: ">", count: $0 + 1) }.joined(separator: "\n")),
  ]
  for (label, marks) in hostile {
    let blocks = MarkdownBlock.parse(marks + "deep end")
    check(nesting(blocks) <= 8, "100k-deep \(label) stop nesting at a fixed depth")
    check(MarkdownBlock.plainText(blocks).contains("deep end"), "100k-deep \(label) keep the note's text")
  }

  let quotes = { (count: Int) in MarkdownBlock.parse(String(repeating: "> ", count: count) + "x") }
  expectEqual(nesting(quotes(8)), 8, "eight nested quotes still nest")
  expectEqual(nesting(quotes(9)), 8, "a ninth nested quote does not nest")
  expectEqual(MarkdownBlock.plainText(quotes(9)), "> x", "a quote marker past the depth cap stays text")
  expectEqual(
    MarkdownBlock.parse(String(repeating: "- ", count: 9) + "x"),
    [bullets([bullets([bullets([bullets([bullets([bullets([bullets([bullets([.paragraph("- x")])])])])])])])])],
    "a ninth nested bullet marker stays text")
}

func checkMarkdownBlocks() {
  let cases: [(String, [Block], String)] = [
    ("a\n\nb", [.paragraph("a"), .paragraph("b")], "a blank line separates paragraphs"),
    ("a\nb", [.paragraph("a\nb")], "a single newline stays inside the paragraph"),
    ("**bold** and [link](https://e.com)", [.paragraph("**bold** and [link](https://e.com)")], "inline Markdown stays in the paragraph text"),
    ("```\nlet a = 1\n  indented\n\n\nlast\n```", [.code("let a = 1\n  indented\n\n\nlast")], "fenced code keeps newlines, blank lines and indentation"),
    ("```swift\nx\n```", [.code("x")], "the fence's info string is not code"),
    ("````\n```\nx\n```\n````", [.code("```\nx\n```")], "a longer fence holds a shorter one"),
    ("~~~\na\n~~~", [.code("a")], "tilde fences are code"),
    ("```\n- not a list\n> nor a quote", [.code("- not a list\n> nor a quote")], "an unclosed fence runs to the end of the note"),
    ("  ```\n  a\n    b\n  ```", [.code("a\n  b")], "code loses only the fence's own indentation"),
    ("a\n\n```\nx\n```\n\nb", [.paragraph("a"), .code("x"), .paragraph("b")], "code between paragraphs"),
    ("before\n```\nx\n```\nafter", [.paragraph("before"), .code("x"), .paragraph("after")], "a fence interrupts a paragraph"),
    ("- a\n- b", [bullets([.paragraph("a")], [.paragraph("b")])], "bullet list"),
    ("* a\n+ b", [bullets([.paragraph("a")], [.paragraph("b")])], "every bullet character starts an item"),
    ("1. a\n2. b", [numbered(from: 1, [.paragraph("a")], [.paragraph("b")])], "numbered list"),
    ("3. a\n4. b", [numbered(from: 3, [.paragraph("a")], [.paragraph("b")])], "a numbered list keeps its own numbers"),
    ("1) a", [numbered(from: 1, [.paragraph("a")])], "a parenthesis ends a number marker too"),
    (
      "- a\n  - b\n  - c\n- d",
      [bullets([.paragraph("a"), bullets([.paragraph("b")], [.paragraph("c")])], [.paragraph("d")])],
      "a list indented under an item nests inside it"
    ),
    (
      "1. x\n   - y\n2. z",
      [numbered(from: 1, [.paragraph("x"), bullets([.paragraph("y")])], [.paragraph("z")])],
      "nesting follows the width of a number marker"
    ),
    (
      "10. a\n    - n",
      [numbered(from: 10, [.paragraph("a"), bullets([.paragraph("n")])])],
      "a two-digit marker needs four spaces to nest"
    ),
    ("- a\n\n  b", [bullets([.paragraph("a"), .paragraph("b")])], "an indented paragraph after a blank line stays in the item"),
    (
      "- a\n\n  ```\n  x\n\n  y\n  ```",
      [bullets([.paragraph("a"), .code("x\n\ny")])],
      "fenced code inside a list item"
    ),
    ("- a\n\n- b", [bullets([.paragraph("a")], [.paragraph("b")])], "a blank line between items keeps one list"),
    ("- a\n- b\n\nafter", [bullets([.paragraph("a")], [.paragraph("b")]), .paragraph("after")], "an unindented paragraph ends the list"),
    ("- a\nlazy", [bullets([.paragraph("a\nlazy")])], "an unindented line right after an item continues it"),
    ("- a\n1. b", [bullets([.paragraph("a")]), numbered(from: 1, [.paragraph("b")])], "a change of marker kind starts a new list"),
    ("Things:\n- a", [.paragraph("Things:"), bullets([.paragraph("a")])], "a bullet list interrupts a paragraph"),
    ("It rained in\n2024. Then", [.paragraph("It rained in\n2024. Then")], "only a list starting at 1 interrupts a paragraph"),
    ("> a\n>\n> b", [.quote([.paragraph("a"), .paragraph("b")])], "a block quote holds its own paragraphs"),
    ("> - a\n> - b", [.quote([bullets([.paragraph("a")], [.paragraph("b")])])], "a quote can hold a list"),
    ("> a\nb", [.quote([.paragraph("a")]), .paragraph("b")], "a line without > ends the quote"),
    ("\\- not a list\n\\> nor a quote\n1\\. nor a number", [.paragraph("\\- not a list\n\\> nor a quote\n1\\. nor a number")], "escaped markers stay text"),
    ("**bold** start\n*em* start\n---", [.paragraph("**bold** start\n*em* start\n---")], "emphasis and rules at a line start are not bullets"),
    ("", [], "an empty note has no blocks"),
  ]
  for (text, blocks, label) in cases {
    expectEqual(MarkdownBlock.parse(text), blocks, label)
  }

  let captured = HTMLToMarkdown.convert(
    "<p>Intro <b>bold</b></p><ol><li>one</li><li>two<ul><li>sub</li></ul></li></ol><pre>  x = 1\n\ny</pre><blockquote><p>q</p></blockquote>")
  expectEqual(
    MarkdownBlock.parse(captured),
    [
      .paragraph("Intro **bold**"),
      numbered(from: 1, [.paragraph("one")], [.paragraph("two"), bullets([.paragraph("sub")])]),
      .code("  x = 1\n\ny"),
      .quote([.paragraph("q")]),
    ],
    "a capture with lists, code and a quote parses into those blocks")

  let spoken = { (text: String) in MarkdownBlock.plainText(MarkdownBlock.parse(text)) }
  expectEqual(spoken("**bold**, *em*, `code` and [a link](https://e.com)"), "bold, em, code and a link", "spoken text drops inline Markdown")
  expectEqual(spoken("2\\*3\\*4"), "2*3*4", "spoken text unescapes escaped characters")
  expectEqual(spoken("Steps:\n\n1. **one**\n2. two\n\n> quoted"), "Steps:\none\ntwo\nquoted", "spoken text reads one line per paragraph and list item")
  expectEqual(spoken("```\nlet *x* = 1\n```"), "let *x* = 1", "spoken text keeps code as written")

  checkDeepNesting()
}
