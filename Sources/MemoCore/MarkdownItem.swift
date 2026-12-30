import Foundation

extension String {
  var normalizedNewlines: String {
    guard utf8.contains(0x0D) else { return self }
    return replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
  }
}

/// One Markdown list item. Continuation lines are indented two spaces and blank lines stay empty.
func markdownItem(marker: String, text: String) -> String {
  let text = text.normalizedNewlines
  // Splitting bytes is faster. A newline byte is a character of its own unless a return is left before it.
  let pieces = text.utf8.contains(0x0D)
    ? text.split(separator: "\n", omittingEmptySubsequences: false)
    : text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map(Substring.init)
  var lines = pieces.map { $0.allSatisfy(\.isWhitespace) ? "" : String($0) }
  while lines.count > 1, lines.last == "" { lines.removeLast() }
  let head = lines[0].isEmpty ? marker.trimmingCharacters(in: .whitespaces) : marker + lines[0]
  return ([head] + lines.dropFirst().map { $0.isEmpty ? "" : "  " + $0 }).joined(separator: "\n")
}
