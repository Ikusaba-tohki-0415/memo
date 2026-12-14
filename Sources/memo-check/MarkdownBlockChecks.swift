import Foundation
import MemoCore

func checkMarkdownBlocks() {
  let captured = HTMLToMarkdown.convert(
    "<p>Intro <b>bold</b></p><ol><li>one</li><li>two<ul><li>sub</li></ul></li></ol><pre>  x = 1\n\ny</pre><blockquote><p>q</p></blockquote>")
  expectEqual(
    MarkdownBlock.parse(captured),
    [
      .paragraph("Intro **bold**"),
      .list([.init(.number(1), [.paragraph("one")]), .init(.number(2), [.paragraph("two"), .list([.init(.bullet, [.paragraph("sub")])])])]),
      .code("  x = 1\n\ny"),
      .quote([.paragraph("q")]),
    ],
    "a capture with lists, code and a quote parses into those blocks")
}
