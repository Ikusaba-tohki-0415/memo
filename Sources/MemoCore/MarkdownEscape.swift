import Foundation

/// Backslash-escapes what would turn literal text into Markdown, so a capture reads back as it was written.
/// `<` and `&` are left alone.
public enum MarkdownEscape {
  /// Escapes one line, or the middle of a line when `atLineStart` is false. A ~ strikes text through with another ~
  /// anywhere in its paragraph, across line breaks and styles. `canStrike` is `hasTildePair` of all the text the card
  /// parses with `text`, and of `text` alone when left out.
  public static func text(_ text: String, atLineStart: Bool = true, canStrike: Bool? = nil) -> String {
    let characters = Array(text)
    let canStrike = canStrike ?? hasTildePair(text)
    var output = ""
    for (index, character) in characters.enumerated() {
      let previous = index > 0 ? characters[index - 1] : nil
      let next = index + 1 < characters.count ? characters[index + 1] : nil
      switch character {
      case "*", "`", "[", "]":
        output += "\\\(character)"
      case "_":
        let insideWord = previous?.isLetterOrDigit == true && next?.isLetterOrDigit == true
        output += insideWord ? "_" : "\\_"
      case "~" where canStrike:
        output += "\\~"
      case "\\":
        let escapesNext = next.map { $0.isASCII && ($0.isPunctuation || $0.isSymbol) } ?? true
        output += escapesNext ? "\\\\" : "\\"
      default:
        output.append(character)
      }
    }
    return atLineStart ? escapingLineStart(output) : output
  }

  /// Escapes every line of plain text. Lines with no blank line between them are one paragraph.
  public static func lines(_ text: String) -> String {
    var output: [String] = []
    var paragraph: [String] = []
    func endParagraph() {
      let canStrike = hasTildePair(paragraph.joined(separator: "\n"))
      output += paragraph.map { Self.text($0, canStrike: canStrike) }
      paragraph = []
    }
    for line in text.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if line.allSatisfy(\.isWhitespace) {
        endParagraph()
        output.append(line)
      } else {
        paragraph.append(line)
      }
    }
    endParagraph()
    return output.joined(separator: "\n")
  }

  static func hasTildePair(_ paragraph: String) -> Bool {
    paragraph.lazy.filter { $0 == "~" }.prefix(2).count == 2
  }

  /// A line that starts a heading, quote, list, thematic break or setext underline gets its marker escaped.
  private static func escapingLineStart(_ line: String) -> String {
    let indent = line.prefix { $0 == " " }
    let rest = line.dropFirst(indent.count)
    guard let first = rest.first else { return line }
    let afterFirst = rest.dropFirst()
    let blankOrEnd = { (character: Character?) in character == nil || character == " " || character == "\t" }
    var escapedIndex = 0
    var escapes = false
    switch first {
    case "#":
      let hashes = rest.prefix { $0 == "#" }.count
      escapes = hashes <= 6 && blankOrEnd(rest.dropFirst(hashes).first)
    case ">":
      escapes = true
    case "-", "+":
      escapes = blankOrEnd(afterFirst.first) || (first == "-" && rest.allSatisfy { $0 == "-" || $0 == " " })
    case "=":
      escapes = rest.allSatisfy { $0 == "=" || $0 == " " }
    case "0"..."9":
      let digits = rest.prefix { $0.isASCII && $0.isNumber }.count
      let marker = rest.dropFirst(digits).first
      escapedIndex = digits
      escapes = digits <= 9 && (marker == "." || marker == ")") && blankOrEnd(rest.dropFirst(digits + 1).first)
    default:
      break
    }
    guard escapes else { return line }
    let at = rest.index(rest.startIndex, offsetBy: escapedIndex)
    return String(indent) + rest[..<at] + "\\" + rest[at...]
  }
}

private extension Character {
  var isLetterOrDigit: Bool { isLetter || isNumber }
}
