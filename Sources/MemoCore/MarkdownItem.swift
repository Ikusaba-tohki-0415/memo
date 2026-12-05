import Foundation

extension String {
  var normalizedNewlines: String {
    replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
  }
}

/// One Markdown list item. Continuation lines are indented two spaces and blank lines stay empty.
func markdownItem(marker: String, text: String) -> String {
  var lines = text.normalizedNewlines
    .split(separator: "\n", omittingEmptySubsequences: false)
    .map { $0.allSatisfy(\.isWhitespace) ? "" : String($0) }
  while lines.count > 1, lines.last == "" { lines.removeLast() }
  let head = lines[0].isEmpty ? marker.trimmingCharacters(in: .whitespaces) : marker + lines[0]
  return ([head] + lines.dropFirst().map { $0.isEmpty ? "" : "  " + $0 }).joined(separator: "\n")
}
