import Foundation
import MemoCore

func checkMarkdownEscape() {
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

  let clock = ContinuousClock()
  let start = clock.now
  let escaped = MarkdownEscape.lines(Array(repeating: "10~12", count: 20_000).joined(separator: "\n"))
  check(clock.now - start < .seconds(2), "a paragraph of 20,000 lines is escaped within two seconds")
  check(escaped.hasSuffix("\n10\\~12"), "the last of 20,000 lines still sees the tildes of its paragraph")
}
