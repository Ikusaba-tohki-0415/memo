import Foundation
import MemoCore

private let escapeCases: [(label: String, text: String, escaped: String)] = [
  ("asterisks are escaped so 2*3*4 reads as written", "2*3*4", "2\\*3\\*4"),
  ("a lone asterisk is escaped", "a * b", "a \\* b"),
  ("backticks are escaped", "run `x` now", "run \\`x\\` now"),
  ("brackets are escaped", "see [1] and [x](y)", "see \\[1\\] and \\[x\\](y)"),
  ("underscores inside words stay", "snake_case_name and https://e.com/a_b_c", "snake_case_name and https://e.com/a_b_c"),
  ("underscores that could open or close emphasis are escaped", "_x_ and a _b and c_ d", "\\_x\\_ and a \\_b and c\\_ d"),
  ("a backslash before punctuation is doubled", "\\* and \\_", "\\\\\\* and \\\\\\_"),
  ("a backslash before a letter stays", "C:\\Users\\me", "C:\\Users\\me"),
  ("a trailing backslash is doubled so it is not a line break", "a\\", "a\\\\"),
  ("angle brackets and ampersands stay", "<b> &amp; x", "<b> &amp; x"),
  ("a heading marker at the start is escaped", "# Title", "\\# Title"),
  ("six hashes still make a heading", "###### six", "\\###### six"),
  ("a lone hash is escaped", "#", "\\#"),
  ("a hashtag is not a heading", "#swift is fun", "#swift is fun"),
  ("seven hashes are not a heading", "####### seven", "####### seven"),
  ("a quote marker at the start is escaped", "> quoted", "\\> quoted"),
  ("a dash bullet at the start is escaped", "- item", "\\- item"),
  ("a plus bullet at the start is escaped", "+ item", "\\+ item"),
  ("a negative number is not a bullet", "-5 degrees", "-5 degrees"),
  ("a thematic break is escaped", "---", "\\---"),
  ("a setext underline is escaped", "===", "\\==="),
  ("a pair of tildes could strike text through and is escaped", "a~b~c and ~/x ~/y", "a\\~b\\~c and \\~/x \\~/y"),
  ("a lone tilde stays", "cd ~/notes", "cd ~/notes"),
  ("a tilde fence is escaped", "~~~", "\\~\\~\\~"),
  ("an ordered list marker is escaped", "1. one", "1\\. one"),
  ("a long ordered list number is escaped", "2024. year in review", "2024\\. year in review"),
  ("an ordered list marker with a parenthesis is escaped", "1) one", "1\\) one"),
  ("a decimal number is not a list", "3.14 is pi", "3.14 is pi"),
  ("a bare number is not a list", "1.5", "1.5"),
  ("markers after the start are not line starts", "a # b - c > d 1. e", "a # b - c > d 1. e"),
  ("indented markers are still escaped", "  # x", "  \\# x"),
  ("Japanese text is untouched", "日本語の段落", "日本語の段落"),
  ("empty text is untouched", "", ""),
]

private func rendered(_ markdown: String) -> String? {
  (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
    .map { String($0.characters) }
}

func checkMarkdownEscape() {
  for testCase in escapeCases {
    expectEqual(MarkdownEscape.text(testCase.text), testCase.escaped, testCase.label)
  }
  expectEqual(MarkdownEscape.text("# x", atLineStart: false), "# x", "line-start markers are left alone mid-line")
  expectEqual(MarkdownEscape.lines("a*b\n# c\n\n- d\r\n1. e"), "a\\*b\n\\# c\n\n\\- d\n1\\. e", "every line of plain text is escaped at its own start")

  let htmlCases: [(label: String, html: String, markdown: String)] = [
    ("html text keeps asterisks as written", "<p>2*3*4</p>", "2\\*3\\*4"),
    ("escapes sit inside bold markers", "<p><b>2*3</b></p>", "**2\\*3**"),
    ("a paragraph that looks like a heading is escaped", "<p># not a heading</p>", "\\# not a heading"),
    ("a paragraph that looks like a list is escaped", "<p>1. not a list</p><p>- nor this</p>", "1\\. not a list\n\n\\- nor this"),
    ("every line after a br is escaped at its start", "<p>a<br>- b<br>&gt; c</p>", "a\n\\- b\n\\> c"),
    ("a list item that looks like a nested list is escaped", "<ul><li>- x</li></ul>", "- \\- x"),
    ("bold text does not need a line-start escape", "<p><b># x</b></p>", "**# x**"),
    ("link text is escaped so brackets cannot end the link", "<p><a href=\"u\">[1]</a></p>", "[\\[1\\]](u)"),
    ("inline code is not escaped", "<p><code>a*b_c</code> and a*b</p>", "`a*b_c` and a\\*b"),
    ("a code block is not escaped", "<pre>a*b_c\n# x\n- y</pre>", "```\na*b_c\n# x\n- y\n```"),
    ("underscores inside identifiers stay", "<p>call snake_case_fn()</p>", "call snake_case_fn()"),
  ]
  for testCase in htmlCases {
    expectEqual(HTMLToMarkdown.convert(testCase.html), testCase.markdown, testCase.label)
  }
  expectEqual(CaptureText.markdown(html: nil, plain: "2*3*4\n# c"), "2\\*3\\*4\n\\# c", "plain-text captures are escaped too")

  var random = Lcg(state: 3)
  let alphabet = Array("*_`[]\\#>-+=~. 1a(b)!:|")
  var mismatches: [String] = []
  for _ in 0..<4000 {
    let text = String((0..<(1 + random.next(12))).map { _ in alphabet[random.next(alphabet.count)] })
    guard text == text.trimmingCharacters(in: .whitespaces) else { continue }
    if rendered(MarkdownEscape.text(text)) != text { mismatches.append(text) }
  }
  expectEqual(Array(mismatches.prefix(5)), [], "4000 random strings of Markdown characters render back as written through the note card's parser")
}
