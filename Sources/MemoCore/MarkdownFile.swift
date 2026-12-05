import Foundation

/// The on-disk format. `## Title` starts a section. `- [ ] ` or `- [x] ` starts a note.
/// Following lines indented by two spaces continue the note. Blank lines inside a note are kept.
public enum MarkdownFile {
  public static func parse(_ text: String) -> Board {
    var parser = Parser()
    var body = text
    if body.first == "\u{FEFF}" { body.removeFirst() }
    for line in body.normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false) {
      parser.feed(String(line))
    }
    return parser.finish()
  }

  public static func serialize(_ board: Board) -> String {
    let chunks = board.sections.compactMap { section -> String? in
      var lines: [String] = []
      if let title = section.title { lines.append(title.isEmpty ? "##" : "## " + title) }
      lines += section.notes.map { markdownItem(marker: $0.isDone ? "- [x] " : "- [ ] ", text: $0.text) }
      return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
    return chunks.isEmpty ? "" : chunks.joined(separator: "\n\n") + "\n"
  }
}

/// Reads line by line. Hand-edited files lose nothing: a plain `- ` bullet becomes an open note,
/// and any other line continues the previous note or starts a note of its own after a blank line.
private struct Parser {
  private var sections = [Section(title: nil)]
  private var open: (isDone: Bool, lines: [String])?
  private var pendingBlanks = 0

  mutating func feed(_ line: String) {
    if line.allSatisfy(\.isWhitespace) {
      if open != nil { pendingBlanks += 1 }
    } else if open != nil, line.hasPrefix("  ") {
      keepBlanks()
      open?.lines.append(String(line.dropFirst(2)))
    } else if let title = Self.heading(line) {
      closeNote()
      sections.append(Section(title: title))
    } else if let item = Self.item(line) {
      closeNote()
      open = (item.isDone, [item.text])
    } else if open != nil, pendingBlanks == 0 {
      open?.lines.append(line)
    } else {
      closeNote()
      open = (false, [line])
    }
  }

  mutating func finish() -> Board {
    closeNote()
    return Board(sections: sections)
  }

  private mutating func keepBlanks() {
    open?.lines += Array(repeating: "", count: pendingBlanks)
    pendingBlanks = 0
  }

  private mutating func closeNote() {
    guard let note = open else { return }
    sections[sections.count - 1].notes.append(Note(text: note.lines.joined(separator: "\n"), isDone: note.isDone))
    open = nil
    pendingBlanks = 0
  }

  private static func heading(_ line: String) -> String? {
    guard line == "##" || line.hasPrefix("## ") else { return nil }
    return line.dropFirst(2).trimmingCharacters(in: .whitespaces)
  }

  private static func item(_ line: String) -> (isDone: Bool, text: String)? {
    let boxes: [(prefix: String, isDone: Bool)] = [("- [ ]", false), ("- [x]", true), ("- [X]", true)]
    for box in boxes where line.hasPrefix(box.prefix) {
      let rest = line.dropFirst(box.prefix.count)
      if rest.isEmpty { return (box.isDone, "") }
      if rest.first == " " { return (box.isDone, String(rest.dropFirst())) }
    }
    return line.hasPrefix("- ") ? (false, String(line.dropFirst(2))) : nil
  }
}
