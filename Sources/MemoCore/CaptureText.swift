import Foundation

/// Turns what a capture copied into the text of one note.
public enum CaptureText {
  public static let maxCharacters = 50_000
  /// Conversion takes about 0.25 s per MB of HTML. Past this size the plain text is used instead.
  static let maxHTMLBytes = 4_000_000

  /// A page can stall the converter, so past `seconds` the escaped plain text stands in for the conversion.
  public static func markdown(html: String?, plain: String?, within seconds: TimeInterval) async -> String {
    await firstResult(
      within: seconds, fallback: { markdown(html: nil, plain: plain) }, work: { markdown(html: html, plain: plain) })
  }

  public static func markdown(html: String?, plain: String?) -> String {
    var text = ""
    if let html, html.utf8.count <= maxHTMLBytes {
      text = HTMLToMarkdown.convert(html).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if text.isEmpty { text = MarkdownEscape.lines(plain?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") }
    return truncated(text)
  }

  static func truncated(_ text: String) -> String {
    let total = text.count
    guard total > maxCharacters else { return text }
    var kept = String(text.prefix(maxCharacters))
    if let lastLine = kept.lastIndex(of: "\n"), kept.distance(from: lastLine, to: kept.endIndex) <= 1_000 {
      kept = String(kept[..<lastLine])
    }
    kept = kept.trimmingCharacters(in: .whitespacesAndNewlines)
    if let fence = openFence(in: kept) { kept += "\n" + fence }
    let count = { (value: Int) in value.formatted(.number.locale(Locale(identifier: "en_US"))) }
    return kept + "\n\n*Truncated: kept the first \(count(maxCharacters)) of \(count(total)) characters.*"
  }

  /// The line that closes a fenced code block the text ends inside, or nil when no block is open.
  private static func openFence(in text: String) -> String? {
    var open: (prefix: String, ticks: Int)?
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let body = line.drop { " >-+*.)0123456789".contains($0) }
      let prefix = String(line.prefix(line.count - body.count).map { $0 == ">" ? ">" : " " })
      let ticks = body.prefix { $0 == "`" }.count
      let rest = body.dropFirst(ticks)
      if let current = open {
        if ticks >= current.ticks, rest.allSatisfy({ $0 == " " }) { open = nil }
      } else if ticks >= 3, !rest.contains("`") {
        open = (prefix, ticks)
      }
    }
    return open.map { $0.prefix + String(repeating: "`", count: $0.ticks) }
  }
}
