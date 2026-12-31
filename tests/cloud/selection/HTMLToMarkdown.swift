import Foundation

/// On Linux, XMLElement is in FoundationXML and not in Foundation, so MEMO's converter does not build there.
/// "slow:text" takes 0.6 s to convert, as a large page can.
enum HTMLToMarkdown {
  static func read(_ html: String) -> (markdown: String, parsed: Bool) { (convert(html), true) }

  static func convert(_ html: String) -> String {
    guard html.hasPrefix("slow:") else { return "" }
    Thread.sleep(forTimeInterval: 0.6)
    return String(html.dropFirst(5))
  }
}
