import MemoCore
import SwiftUI

struct AskView: View {
  @Bindable var model: AskModel
  var openSettings: () -> Void = {}
  var close: () -> Void = {}
  @FocusState private var composerFocused: Bool

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().opacity(0.6)
      transcript
      composer
    }
    .tint(.memoAccent)
    .ignoresSafeArea(.container, edges: .top)
    .onChange(of: model.isWaiting) { _, waiting in
      if !waiting { composerFocused = true }
    }
  }

  private var header: some View {
    HStack(spacing: 6) {
      Text("Ask").font(.system(size: 13, weight: .semibold))
      Text("Gemini").font(.system(size: 11)).foregroundStyle(.secondary)
      Spacer()
      HeaderButton(symbol: "square.and.pencil", label: "New Conversation", identifier: "ask-new") {
        model.startOver(quote: nil)
        composerFocused = true
      }
      HeaderButton(symbol: "xmark", label: "Close", identifier: "ask-close", action: close)
    }
    .padding(.leading, 14)
    .padding(.trailing, 8)
    .frame(height: 36)
  }

  private var transcript: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if let quote = model.conversation.quote { QuoteCard(quote: quote) }
          ForEach(model.conversation.messages) { message in
            switch message.role {
            case .user: UserBubble(text: message.text)
            case .assistant: Answer(text: message.text)
            }
          }
          reply
          Color.clear.frame(height: 1).id(Self.bottom)
        }
        .padding(12)
      }
      .onChange(of: model.conversation) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
    }
  }

  private static let bottom = "bottom"

  @ViewBuilder private var reply: some View {
    switch model.conversation.reply {
    case .idle: EmptyView()
    case .waiting:
      HStack(spacing: 6) {
        ProgressView().controlSize(.small)
        Text("Thinking…").font(.system(size: 12)).foregroundStyle(.secondary)
      }
      .accessibilityIdentifier("ask-thinking")
    case .failed(let failure):
      FailureRow(notice: FailureNotice(failure)) { action in
        switch action {
        case .retry: model.retry()
        case .openSettings: openSettings()
        }
      }
    }
  }

  private var composer: some View {
    TextField(
      model.conversation.messages.isEmpty ? (model.conversation.quote == nil ? "Ask a question…" : "Ask about this…") : "Ask a follow-up…",
      text: $model.draft, axis: .vertical
    )
    .lineLimit(1...6)
    .textFieldStyle(.plain)
    .font(.system(size: 13))
    .focused($composerFocused)
    .disabled(model.isWaiting)
    .accessibilityIdentifier("ask-composer")
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(
      RoundedRectangle(cornerRadius: 9)
        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        .strokeBorder(composerFocused ? Color.memoAccent.opacity(0.6) : Color.primary.opacity(0.1), lineWidth: 1)
    )
    .padding(.horizontal, 12)
    .padding(.top, 6)
    .padding(.bottom, 12)
  }
}

private struct HeaderButton: View {
  let symbol: String
  let label: String
  let identifier: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .help(label)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }
}

private struct QuoteCard: View {
  let quote: Quote

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(quote.app.map { "\($0) · Selection" } ?? "Selection")
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.secondary)
      Text(quote.text)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(4)
        .lineSpacing(1.5)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 7)
    .padding(.leading, 11)
    .padding(.trailing, 9)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
    .overlay(alignment: .leading) {
      UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 7, style: .continuous)
        .fill(Color.memoAccent)
        .frame(width: 3)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("ask-quote")
  }
}

private struct UserBubble: View {
  let text: String

  var body: some View {
    Text(text)
      .font(.system(size: 13))
      .lineSpacing(1.5)
      .foregroundStyle(.white)
      .textSelection(.enabled)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(
        UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 11, bottomTrailingRadius: 3, topTrailingRadius: 11, style: .continuous)
          .fill(Color.memoAccent))
      .padding(.leading, 40)
      .frame(maxWidth: .infinity, alignment: .trailing)
  }
}

private struct Answer: View {
  let text: String

  var body: some View {
    NoteText(blocks: MarkdownBlock.parse(text), isCollapsed: false)
      .font(.system(size: 13))
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct FailureRow: View {
  let notice: FailureNotice
  let act: (FailureNotice.Action) -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 11))
        .foregroundStyle(.orange)
      Text(notice.message)
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      ForEach(notice.actions, id: \.self) { action in
        Button(action.title) { act(action) }
          .controlSize(.small)
          .accessibilityIdentifier(action == .retry ? "ask-retry" : "ask-open-settings")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.1)))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ask-failure")
  }
}
