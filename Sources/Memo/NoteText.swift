import AppKit
import MemoCore
import SwiftUI

/// A note's Markdown as a card shows it. A single paragraph clamps by lines like plain text. Anything with blocks
/// clamps to the same height and fades out, since a line limit only applies within one Text.
struct NoteText: View {
  static let collapsedHeight = 3 * NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 13)) + 2 * 1.5

  let blocks: [MarkdownBlock]
  let isCollapsed: Bool
  var fades = false

  var body: some View {
    Group {
      if blocks.count == 1, let text = blocks[0].paragraphText {
        Text(inlineMarkdown(text))
          .lineSpacing(1.5)
          .lineLimit(isCollapsed ? 3 : nil)
      } else {
        Blocks(blocks: blocks)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxHeight: isCollapsed ? Self.collapsedHeight : nil, alignment: .top)
          .clipped()
          .mask {
            LinearGradient(
              stops: [.init(color: .black, location: fades ? 0.6 : 1), .init(color: fades ? .clear : .black, location: 1)],
              startPoint: .top, endPoint: .bottom)
          }
      }
    }
    // Links open in the browser. Other schemes, such as a file URL a capture could carry, do nothing.
    .environment(
      \.openURL,
      OpenURLAction { url in ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded })
  }
}

private struct Blocks: View {
  let blocks: [MarkdownBlock]

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(blocks.indices, id: \.self) { index in
        BlockView(block: blocks[index])
      }
    }
  }
}

private struct BlockView: View {
  let block: MarkdownBlock

  var body: some View {
    switch block {
    case .paragraph(let text):
      Text(inlineMarkdown(text))
        .lineSpacing(1.5)
    case .code(let code):
      Text(verbatim: code)
        .font(.system(size: 12, design: .monospaced))
        .lineSpacing(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.05)))
    case .quote(let blocks):
      Blocks(blocks: blocks)
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
          Capsule().fill(Color.primary.opacity(0.2)).frame(width: 2)
        }
    case .list(let items):
      VStack(alignment: .leading, spacing: 3) {
        ForEach(items.indices, id: \.self) { index in
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(items[index].marker.symbol)
              .monospacedDigit()
              .foregroundStyle(.secondary)
              .frame(minWidth: 12, alignment: .trailing)
            Blocks(blocks: items[index].blocks)
          }
        }
      }
    }
  }
}

/// `Text` ignores the code presentation intent, so code runs get their monospaced font and background here.
private func inlineMarkdown(_ text: String) -> AttributedString {
  var result =
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
    ?? AttributedString(text)
  for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
    result[run.range].font = .system(size: 12, design: .monospaced)
    result[run.range].backgroundColor = Color.primary.opacity(0.08)
  }
  return result
}

private extension MarkdownBlock {
  var paragraphText: String? {
    if case .paragraph(let text) = self { text } else { nil }
  }
}

private extension MarkdownBlock.Marker {
  var symbol: String {
    switch self {
    case .bullet: "•"
    case .number(let number): "\(number)."
    }
  }
}
