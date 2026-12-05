import Foundation
import MemoCore

private let expectedFixtureMarkdown = """
  **Three things worth locking down**

  Plain start. **Bold part.** *Italic part.* `config resolve --print` and a [link](https://example.com/x).

  1. A `version` field on the format.
  2. An effective-config command.

  - item one
  - item **two**

  ```
  tool.toml
  [core]
  x = 1
  ```

  日本語の段落も**太字**で。
  """

private let cases: [(label: String, html: String, markdown: String)] = [
  ("bold and italic tags", "<p>a <b>b</b> <i>c</i> <strong>d</strong> <em>e</em></p>", "a **b** *c* **d** *e*"),
  ("bold italic together", "<p><b><i>x</i></b></p>", "***x***"),
  ("bold inside bold is not doubled", "<p><b><strong>x</strong></b></p>", "**x**"),
  ("adjacent bold runs merge", "<p><b>a</b><strong>b</strong></p>", "**ab**"),
  ("a space before the closing tag lands outside the markers", "<p><b>a </b>b</p>", "**a** b"),
  ("spaces move outside the markers", "<p>x<b> bold </b>y</p>", "x **bold** y"),
  ("a bold space stays a plain space", "<p>a<b> </b>b</p>", "a b"),
  ("spaces inside a wrapped bold span land outside the markers", "<p>x<b><span> bold </span></b>y</p>", "x **bold** y"),
  ("spaces inside a wrapped link span land outside the brackets", "<p>x<a href=\"u\"><span> t </span></a>y</p>", "x [t](u) y"),
  (
    "Google Docs wraps its content in a normal-weight b tag",
    "<meta charset='utf-8'><b style=\"font-weight:normal;\" id=\"docs-internal-guid-1\"><p dir=\"ltr\"><span style=\"font-size:11pt;font-weight:400\">Hello </span><span style=\"font-size:11pt;font-weight:700\">bold</span></p><ul><li dir=\"ltr\" style=\"list-style-type:disc\"><p role=\"presentation\"><span style=\"font-weight:400\">item</span></p></li></ul></b>",
    "Hello **bold**\n\n- item"
  ),
  ("font-weight 700 span", "<p>a <span style=\"font-weight: 700;\">b</span> c</p>", "a **b** c"),
  ("font-weight 600 span", "<span style=\"font-weight:600\">b</span>", "**b**"),
  ("font-weight bold span", "<span style=\"color: red; font-weight: bold\">b</span>", "**b**"),
  ("font-weight bolder span", "<span style=\"font-weight: bolder\">b</span>", "**b**"),
  ("font-weight 700 !important", "<span style=\"font-weight: 700 !important\">b</span>", "**b**"),
  ("malformed inline CSS is ignored", "<span style=\";;:!;font-weight:!;font-style:;:\">x</span>", "x"),
  ("font-weight 500 span is not bold", "<span style=\"font-weight: 500\">b</span>", "b"),
  ("font-weight 400 on a paragraph is not bold", "<p style=\"font-weight: 400\">b</p>", "b"),
  ("font-weight normal resets an inherited bold", "<b><span style=\"font-weight: normal\">x</span> y</b>", "x **y**"),
  ("explicit weight beats the b tag", "<b style=\"font-weight: 400\">x</b>", "x"),
  ("font-weight inherit keeps bold", "<b><span style=\"font-weight: inherit\">x</span></b>", "**x**"),
  ("font-style italic span", "<p>a <span style=\"font-style: italic\">b</span></p>", "a *b*"),
  ("font-style oblique span", "<span style=\"font-style: oblique 10deg\">b</span>", "*b*"),
  ("font-style normal on a paragraph", "<p style=\"font-style: normal\">b</p>", "b"),
  ("explicit font-style normal beats the i tag", "<i style=\"font-style: normal\">x</i>", "x"),
  ("inline code", "<p>run <code>config --print</code> now</p>", "run `config --print` now"),
  ("inline code with a backtick", "<code>a`b</code>", "``a`b``"),
  ("code inside bold", "<b><code>x</code></b>", "**`x`**"),
  ("code spans merge", "<code>a<span>b</span></code>", "`ab`"),
  ("link", "<a href=\"https://example.com/x\">link</a>", "[link](https://example.com/x)"),
  ("link with formatted text and unsafe url", "<a href=\"https://e.com/a b(c)\">T <b>x</b></a>", "[T **x**](https://e.com/a%20b%28c%29)"),
  ("link spaces move outside the brackets", "<p>a<a href=\"u\"> t </a>b</p>", "a [t](u) b"),
  ("link without href is plain text", "<a>t</a> <a href=\"\">u</a>", "t u"),
  ("link without text vanishes", "<p>a<a href=\"u\"></a>b</p>", "ab"),
  ("entities", "<p>&amp; &lt;b&gt; &quot;q&quot; &#39;s&#39;</p>", "& <b> \"q\" 's'"),
  ("nbsp collapses to a space and is trimmed at the edge", "<p>a&nbsp;&nbsp;b&nbsp;</p>", "a b"),
  ("whitespace collapses like a browser", "<p>  a \n\t  b  </p>", "a b"),
  ("a space span after a space collapses", "<p>a <span> </span>b</p>", "a b"),
  ("a space span at the start is dropped", "<p><span> </span>a</p>", "a"),
  ("a space after br is dropped", "<p>a<br> b</p>", "a\nb"),
  ("whitespace collapses across elements", "<p>a <b> b</b>   c</p>", "a **b** c"),
  ("an ideographic space inside text is kept", "<p>日本語　日本語</p>", "日本語　日本語"),
  ("an ideographic indent is kept after the first line", "<p>a</p><p>　b</p>", "a\n\n　b"),
  ("output is trimmed of any leading space", "<p>　a</p>", "a"),
  ("Japanese emphasis", "<p>これは<b>重要</b>です。</p>", "これは**重要**です。"),
  ("br makes a line break", "<p>a<br>b<br><br>c</p>", "a\nb\n\nc"),
  ("a trailing br is dropped", "<p>a<br></p><p>b</p>", "a\n\nb"),
  ("h1 to h6 become bold lines", "<h1>a</h1><h2>b</h2><h3>c</h3><h4>d</h4><h5>e</h5><h6>f</h6>", "**a**\n\n**b**\n\n**c**\n\n**d**\n\n**e**\n\n**f**"),
  ("heading is bold whatever its own weight", "<h2 style=\"font-weight: 400\">t</h2>", "**t**"),
  ("bold inside a heading is not doubled", "<h2>a <b>b</b></h2>", "**a b**"),
  ("paragraphs are separated by one blank line", "<p>a</p><p>b</p>", "a\n\nb"),
  ("empty paragraphs and br runs never stack blank lines", "<p>a</p><p></p><p>&nbsp;</p><br><br><br><p>b</p>", "a\n\nb"),
  ("divs break the line only", "<div>a</div><div>b</div>", "a\nb"),
  ("an empty div line is a blank line", "<div>a</div><div><br></div><div>b</div>", "a\n\nb"),
  ("paragraphs inside a div", "<div>a<p>b</p>c</div>", "a\n\nb\n\nc"),
  ("HTML 5 containers break the line like a div", "<section>a</section><article>b</article><p>c</p><figure><figcaption>d</figcaption></figure>", "a\nb\n\nc\n\nd"),
  ("definition lists break lines", "<dl><dt>a</dt><dd>b</dd></dl>", "a\nb"),
  ("nested divs stay on their lines", "<div><div>a</div><div>b</div></div><div>c</div>", "a\nb\nc"),
  ("bullet list", "<ul><li>a</li><li>b</li></ul>", "- a\n- b"),
  ("numbered list", "<ol><li>a</li><li>b</li></ol>", "1. a\n2. b"),
  ("numbered list honors start", "<ol start=\"3\"><li>a</li><li>b</li></ol>", "3. a\n4. b"),
  ("nested bullet lists", "<ul><li>a<ul><li>b</li><li>c</li></ul></li><li>d</li></ul>", "- a\n  - b\n  - c\n- d"),
  ("numbered list in a bullet list", "<ul><li>a<ol><li>x</li><li>y</li></ol></li></ul>", "- a\n  1. x\n  2. y"),
  ("bullet list in a numbered list", "<ol><li>x<ul><li>y</li></ul></li><li>z</li></ol>", "1. x\n   - y\n2. z"),
  ("two digit numbers widen the indent", "<ol start=\"10\"><li>a<ul><li>n</li></ul></li></ol>", "10. a\n    - n"),
  ("list item with two paragraphs", "<ul><li><p>a</p><p>b</p></li></ul>", "- a\n\n  b"),
  ("list items wrapped in paragraphs stay tight", "<ul><li><p>a</p></li><li><p>b</p></li></ul>", "- a\n- b"),
  ("list items keep inline formatting", "<ul><li>item <b>two</b> and <a href=\"u\">l</a></li></ul>", "- item **two** and [l](u)"),
  ("list between paragraphs", "<p>a</p><ul><li>b</li></ul><p>c</p>", "a\n\n- b\n\nc"),
  ("whitespace between list tags is ignored", "<ul>\n  <li>a</li>\n  <li>b</li>\n</ul>", "- a\n- b"),
  ("empty list items are dropped", "<ul><li>a</li><li> </li><li>b</li></ul>", "- a\n- b"),
  ("code block", "<pre><code>a = 1\nb = 2</code></pre>", "```\na = 1\nb = 2\n```"),
  ("code block keeps indentation and blank lines", "<pre>  indented\n\n\nlast</pre>", "```\n  indented\n\n\nlast\n```"),
  ("code block flattens highlighting spans", "<pre><code><span class=\"k\">let</span> a = <span>1</span></code></pre>", "```\nlet a = 1\n```"),
  ("code block decodes entities", "<pre>&lt;div&gt; &amp;</pre>", "```\n<div> &\n```"),
  ("code block turns nbsp into spaces", "<pre>a&nbsp;&nbsp;b</pre>", "```\na  b\n```"),
  ("code block with backticks gets a longer fence", "<pre>```\nx\n```</pre>", "````\n```\nx\n```\n````"),
  ("code block between paragraphs", "<p>a</p><pre>x</pre><p>b</p>", "a\n\n```\nx\n```\n\nb"),
  ("code block inside a list item", "<ul><li>a<pre>x\n\ny</pre></li></ul>", "- a\n\n  ```\n  x\n\n  y\n  ```"),
  ("blockquote", "<blockquote><p>a</p><p>b</p></blockquote>", "> a\n>\n> b"),
  ("table cells", "<table><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>", "a b\nc d"),
  ("scripts, styles, comments and the head are dropped", "<head><title>t</title></head><style>p{}</style><script>x()</script><!-- c --><p>keep</p>", "keep"),
  ("unknown and Office tags pass their text through", "<font color=\"red\">a</font> <o:p>b</o:p><section>c</section>", "a b\nc"),
  ("text without tags", "just text", "just text"),
  ("text mixed with a tag", "a <b>b</b> c", "a **b** c"),
  ("an unclosed tag is closed", "<p>a <b>bold", "a **bold**"),
  ("a full document", "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body><p>x</p></body></html>", "x"),
  ("Windows fragment markers", "<html><body><!--StartFragment--><p>x</p><!--EndFragment--></body></html>", "x"),
  ("empty input", "", ""),
  ("whitespace input", " \n\t ", ""),
  ("only empty tags", "<div></div><p> </p>", ""),
]

private let soup = [
  "<p>", "</p>", "<div>", "</div>", "<b>", "</b>", "<i>", "</i>", "<ul>", "</ul>", "<ol>", "</ol>", "<li>", "</li>",
  "<br>", "<a href=\"u\">", "</a>", "<span style=\"font-weight:700\">", "</span>", "<h2>", "</h2>", "<code>", "</code>",
  "<blockquote>", "</blockquote>", "<table>", "<tr>", "<td>", "</td>", "</tr>", "</table>", "<section>", "</section>",
  "text", " ", "  ", "&nbsp;", "日本語", "\n", "word ", " word",
]

func checkHTMLTagSoup() {
  var random = Lcg(state: 7)
  var untrimmed = 0
  var stackedBlankLines = 0
  var trailingSpaces = 0
  for _ in 0..<1500 {
    let html = (0..<random.next(40)).map { _ in soup[random.next(soup.count)] }.joined()
    let markdown = HTMLToMarkdown.convert(html)
    if markdown != markdown.trimmingCharacters(in: .whitespacesAndNewlines) { untrimmed += 1 }
    if markdown.contains("\n\n\n") { stackedBlankLines += 1 }
    if markdown.split(separator: "\n", omittingEmptySubsequences: false).contains(where: { $0.hasSuffix(" ") }) { trailingSpaces += 1 }
  }
  expectEqual(untrimmed, 0, "1500 random tag soups always convert to trimmed output")
  expectEqual(stackedBlankLines, 0, "1500 random tag soups never leave two blank lines in a row")
  expectEqual(trailingSpaces, 0, "1500 random tag soups never leave a line ending in a space")
}

func checkHTML() {
  for testCase in cases {
    expectEqual(HTMLToMarkdown.convert(testCase.html), testCase.markdown, testCase.label)
  }

  var outputs: [String: String] = [:]
  for name in ["chrome", "safari"] {
    let markdown = HTMLToMarkdown.convert(repoFile("tests/fixtures/\(name).html"))
    outputs[name] = markdown
    print("---- tests/fixtures/\(name).html as Markdown ----")
    print(markdown)
    print("---- end ----")

    expectEqual(markdown, expectedFixtureMarkdown, "\(name) fixture converts to the expected Markdown")
    for fragment in [
      "**Bold part.**", "*Italic part.*", "`config resolve --print`", "[link](https://example.com/x)",
      "1. A `version` field", "2. An effective-config command.", "- item one", "- item **two**",
      "```\ntool.toml\n[core]\nx = 1\n```", "**太字**", "**Three things worth locking down**",
    ] {
      check(markdown.contains(fragment), "\(name) fixture contains \(fragment.debugDescription)")
    }
    check(!markdown.contains("\n\n\n"), "\(name) fixture never has two blank lines in a row")
    check(markdown == markdown.trimmingCharacters(in: .whitespacesAndNewlines), "\(name) fixture output is trimmed")
    check(!markdown.contains("<") && !markdown.contains("font-"), "\(name) fixture output carries no HTML or style residue")
  }
  expectEqual(outputs["chrome"], outputs["safari"], "Chrome and Safari copies of the same page give identical Markdown")
  checkHTMLHostile()
}
