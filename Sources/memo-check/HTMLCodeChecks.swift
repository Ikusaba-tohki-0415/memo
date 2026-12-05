import Foundation
import MemoCore

private func fenced(_ lines: String...) -> String { "```\n" + lines.joined(separator: "\n") + "\n```" }

private let mono = "font-family: Menlo, Monaco, 'Courier New', monospace; white-space: pre"

private let cases: [(label: String, html: String, markdown: String)] = [
  (
    "a pre-styled monospace div is one fenced block",
    "<div style=\"\(mono)\">a\n  b</div>", fenced("a", "  b")
  ),
  (
    "nested divs are lines of a fenced block",
    "<div style=\"\(mono)\"><div>a</div><div>  b</div><div>c</div></div>", fenced("a", "  b", "c")
  ),
  (
    "an empty div line and a br between divs both keep a blank line",
    "<div style=\"\(mono)\"><div>a</div><div><br></div><div>b</div><div>c</div><br><div>d</div></div>",
    fenced("a", "", "b", "c", "", "d")
  ),
  (
    "a br at the end of a line does not add a blank line",
    "<div style=\"\(mono)\"><div>a<br></div><div>b</div></div>", fenced("a", "b")
  ),
  (
    "a single monospace pre line is a fenced block",
    "<div style=\"\(mono)\">let x = 1</div>", fenced("let x = 1")
  ),
  (
    "tabs stay in a fenced block",
    "<div style=\"\(mono)\">\tx\n\t\ty</div>", fenced("\tx", "\t\ty")
  ),
  (
    "trailing spaces go and nbsp becomes a space",
    "<div style=\"\(mono)\">a  \nb&nbsp;&nbsp;c&nbsp;</div>", fenced("a", "b  c")
  ),
  (
    "entities decode inside a fenced block and markdown characters stay as written",
    "<div style=\"\(mono)\">a &lt; b &amp;&amp; c * d _ e</div>", fenced("a < b && c * d _ e")
  ),
  (
    "backticks in code get a longer fence",
    "<div style=\"\(mono)\">```\nx\n```</div>", "````\n```\nx\n```\n````"
  ),
  (
    "blank lines at the edges of a fenced block are dropped",
    "<div style=\"\(mono)\"><div><br></div><div>a</div><div><br></div></div>", fenced("a")
  ),
  (
    "a fenced block between paragraphs",
    "<p>a</p><div style=\"\(mono)\"><div>x</div><div>y</div></div><p>b</p>", "a\n\n" + fenced("x", "y") + "\n\nb"
  ),
  (
    "a fenced block in a list item",
    "<ul><li>a<div style=\"\(mono)\"><div>x</div><div>  y</div></div></li></ul>", "- a\n\n  " + fenced("x", "  y").replacingOccurrences(of: "\n", with: "\n  ")
  ),
  (
    "a non-monospace pre element with indented code is a fenced block",
    "<div style=\"white-space: pre\"><div>if x {</div><div>    y = 1;</div><div>}</div></div>", fenced("if x {", "    y = 1;", "}")
  ),
  (
    "a multi-line pre span in a non-monospace font with code shape is a fenced block",
    "<span style=\"white-space: pre-wrap\">def f(x):\n    return x</span>", fenced("def f(x):", "    return x")
  ),
  (
    "break-spaces counts as preformatted",
    "<div style=\"font-family: monospace; white-space: break-spaces\">a\n b</div>", fenced("a", " b")
  ),
  (
    "pre-wrap prose keeps its line breaks and is not fenced",
    "<div style=\"white-space: pre-wrap\">first line\nsecond line</div>", "first line\nsecond line"
  ),
  (
    "indented pre-wrap prose without code shape is not fenced",
    "<div style=\"white-space: pre-wrap\">Dear all,\n  thanks</div>", "Dear all,\nthanks"
  ),
  (
    "pre-wrap prose keeps bold, links and line breaks",
    "<p style=\"white-space: pre-wrap\">a <b>bold</b> and <a href=\"u\">link</a>\nnext</p>", "a **bold** and [link](u)\nnext"
  ),
  (
    "a single pre-wrap line in a proportional font is a plain paragraph",
    "<p style=\"font-family: Arial, sans-serif; white-space: pre-wrap\">hello  world</p>", "hello  world"
  ),
  (
    "inline code styled break-spaces stays inline code",
    "<p>Use <code style=\"font-family: ui-monospace, monospace; white-space: break-spaces\">git add</code> now</p>", "Use `git add` now"
  ),
  (
    "a paragraph that starts with break-spaces inline code stays a paragraph",
    "<p><code style=\"font-family: monospace; white-space: break-spaces\">git add</code> stages files</p>", "`git add` stages files"
  ),
  (
    "Google Docs spans with white-space pre-wrap stay one formatted paragraph",
    "<p dir=\"ltr\"><span style=\"font-weight:700;white-space:pre;white-space:pre-wrap;\">Hello </span><span style=\"white-space:pre;white-space:pre-wrap;\">world</span></p>",
    "**Hello** world"
  ),
  (
    "a pre span of spaces keeps them inside a line",
    "<p>a<span style=\"white-space: pre\">   </span>b</p>", "a   b"
  ),
  (
    "pre-line is not preformatted",
    "<div style=\"white-space: pre-line\">a\nb</div>", "a b"
  ),
  (
    "a later white-space declaration wins",
    "<div style=\"font-family: monospace; white-space: pre; white-space: normal\">a\nb</div>", "a b"
  ),
  (
    "an empty pre container gives nothing",
    "<div style=\"\(mono)\"> \n </div>", ""
  ),
  (
    "monospace without white-space pre is not code",
    "<p style=\"font-family: Menlo, monospace\">a\nb</p>", "a b"
  ),
]

func checkHTMLCode() {
  for testCase in cases {
    expectEqual(HTMLToMarkdown.convert(testCase.html), testCase.markdown, testCase.label)
  }

  expectEqual(
    HTMLToMarkdown.convert(repoFile("tests/fixtures/vscode.html")),
    fenced("func greet(name: String) -> String {", "    let message = \"Hello, \\(name)\"", "", "    return message", "}"),
    "a VS Code copy keeps indentation, blank lines and highlighting-free text in a fenced block")

  expectEqual(
    HTMLToMarkdown.convert(repoFile("tests/fixtures/chrome-code-selection.html")),
    fenced(
      "def total(items):", "    result = 0", "    for item in items:", "        result += item.price * item.count", "",
      "    return result"),
    "a Chrome selection inside a code block keeps its layout in a fenced block")

  expectEqual(
    HTMLToMarkdown.convert(repoFile("tests/fixtures/editor-span.html")),
    fenced("if count > 0 {", "    print(\"items: \\(count)\")", "}"),
    "a pre-styled span copied from an editor with no font information is a fenced block")
}

private let preSoup = [
  "<div style=\"white-space: pre\">", "<div style=\"font-family: Menlo; white-space: pre\">", "<span style=\"white-space: pre-wrap\">",
  "<span style=\"white-space: normal\">", "<p style=\"white-space: break-spaces\">", "</div>", "</span>", "</p>", "<div>", "<p>",
  "<br>", "<pre>", "</pre>", "<code>", "</code>", "<b>", "</b>", "<ul>", "<li>", "</li>", "</ul>",
  "text", " ", "  ", "\n", "\t", "&nbsp;", "{", "}", ";", "    x = 1;", "日本語", "`", "*",
]

func checkHTMLCodeSoup() {
  var random = Lcg(state: 11)
  var untrimmed = 0
  var trailingSpaces = 0
  var leaked = 0
  var unbalancedFences = 0
  for _ in 0..<1500 {
    let html = (0..<random.next(40)).map { _ in preSoup[random.next(preSoup.count)] }.joined()
    let markdown = HTMLToMarkdown.convert(html)
    if markdown != markdown.trimmingCharacters(in: .whitespacesAndNewlines) { untrimmed += 1 }
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
    if lines.contains(where: { $0.hasSuffix(" ") || $0.hasSuffix("\t") }) { trailingSpaces += 1 }
    if markdown.unicodeScalars.contains(where: { (0xE000...0xE002).contains($0.value) }) { leaked += 1 }
    let fenceLines = lines.filter { $0.count >= 3 && $0.allSatisfy { $0 == "`" } }
    if fenceLines.count % 2 != 0 { unbalancedFences += 1 }
  }
  expectEqual(untrimmed, 0, "1500 random preformatted tag soups always convert to trimmed output")
  expectEqual(trailingSpaces, 0, "1500 random preformatted tag soups never leave a line ending in whitespace")
  expectEqual(leaked, 0, "1500 random preformatted tag soups never leak a whitespace stand-in")
  expectEqual(unbalancedFences, 0, "1500 random preformatted tag soups always close their code fences")
}
