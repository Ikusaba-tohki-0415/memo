import Foundation
import MemoCore

private final class Output: @unchecked Sendable {
  var markdown = ""
}

/// Capture converts on a detached task, and those threads have a 512 KB stack.
private func convertDetached(_ html: String) -> String {
  let output = Output()
  let done = DispatchSemaphore(value: 0)
  Task.detached {
    output.markdown = HTMLToMarkdown.convert(html)
    done.signal()
  }
  done.wait()
  return output.markdown
}

private func nested(_ open: String, _ close: String, _ count: Int, _ inner: String) -> String {
  String(repeating: open, count: count) + inner + String(repeating: close, count: count)
}

func checkHTMLHostile() {
  let hostile: [(String, String)] = [
    ("divs", nested("<div>", "</div>", 350_000, "deep end")),
    ("list items", nested("<ul><li>", "</li></ul>", 5_000, "deep end")),
    ("numbered list items", nested("<ol><li>", "</li></ol>", 5_000, "deep end")),
    ("block quotes", nested("<blockquote>", "</blockquote>", 5_000, "deep end")),
    ("bold spans", nested("<b><span>", "</span></b>", 10_000, "deep end")),
    ("tables", nested("<table><tr><td>", "</td></tr></table>", 3_000, "deep end")),
    ("spans in preformatted text", "<pre>" + nested("<span>", "</span>", 20_000, "deep end") + "</pre>"),
    ("divs in preformatted text", "<pre>" + nested("<div>", "</div>", 20_000, "deep end") + "</pre>"),
    ("preformatted divs", nested("<div style=\"white-space:pre;font-family:monospace\">", "</div>", 5_000, "deep end")),
  ]
  for (label, html) in hostile {
    check(convertDetached(html).contains("deep end"), "deeply nested \(label) convert on a detached task and keep their text")
  }

  expectEqual(
    convertDetached(nested("<ul><li>", "</li></ul>", 20, "deep end")),
    String(repeating: "- ", count: 20) + "deep end",
    "lists nested within the depth cap convert as before")
  expectEqual(
    convertDetached("<ul>" + (0..<500).map { "<li>item \($0)" }.joined()).split(separator: "\n").count, 500,
    "500 unclosed list items stay one flat list")
  expectEqual(
    convertDetached((0..<300).map { "<p>paragraph \($0)" }.joined()).split(separator: "\n").count, 300,
    "300 unclosed paragraphs stay flat paragraphs")
  check(
    convertDetached("<div>" + nested("<div>", "</div>", 100, "<p>a</p><p>b</p>") + "</div>").contains("a b"),
    "elements past the depth cap flatten into one line of text")

  for (label, html) in [
    ("bare angle brackets after a pre block", "<pre>x</pre>" + String(repeating: "<", count: 40_000)),
    ("unclosed tags after a pre block", "<pre>x</pre>" + String(repeating: "<b ", count: 40_000)),
    ("bare angle brackets between words", "<pre>x</pre>" + String(repeating: "a < b ", count: 20_000)),
    ("tildes between bold words of one paragraph", "<p>x" + String(repeating: " a~b <b>c</b>", count: 10_000) + "</p>"),
  ] {
    let clock = ContinuousClock()
    let start = clock.now
    let markdown = convertDetached(html)
    check(clock.now - start < .seconds(2), "\(label) convert in linear time")
    check(markdown.contains("x"), "\(label) keep the text before them")
  }
}
