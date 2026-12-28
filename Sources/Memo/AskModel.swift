import MemoCore
import Observation

/// The Ask panel's one conversation, and the question being typed for it. Each question the conversation starts
/// waiting on goes to `ask`, and the answer comes back to that conversation only: one that `startOver` has replaced
/// since never takes it, and the work for it stops.
@MainActor
@Observable
final class AskModel {
  private(set) var conversation = Conversation()
  var draft = ""
  @ObservationIgnored private let ask: (Conversation) async -> Result<String, ChatFailure>
  /// Counts the conversations, so what was asked for in one never reaches another.
  @ObservationIgnored private(set) var generation = 0
  @ObservationIgnored private var asking: Task<Void, Never>?

  init(send: @escaping (Conversation) async -> Result<String, ChatFailure>) {
    ask = send
  }

  var isWaiting: Bool { conversation.reply == .waiting }

  func send(_ text: String) {
    if conversation.send(text) { request() }
  }

  /// Sends the draft, and empties it once the question is asked.
  func submit() {
    guard !isWaiting else { return }
    send(draft)
    draft = ""
  }

  func retry() {
    if conversation.retry() { request() }
  }

  func startOver(quote: Quote?) {
    generation += 1
    asking?.cancel()
    conversation = Conversation(quote: quote)
    draft = ""
  }

  /// Adds the quote conversation `asked` was opened for, unless a question has gone out or another conversation began.
  @discardableResult
  func addLateQuote(_ quote: Quote, to asked: Int) -> Bool {
    guard asked == generation, conversation.quote == nil, conversation.messages.isEmpty else { return false }
    conversation = Conversation(quote: quote)
    return true
  }

  private func request() {
    let asked = conversation
    let current = generation
    asking = Task {
      let result = await ask(asked)
      guard current == generation else { return }
      conversation.receive(result)
    }
  }
}

/// What the panel tells the user about a failed answer, and what it offers to do about it.
struct FailureNotice: Equatable {
  enum Action: Equatable {
    case retry
    case openSettings

    var title: String {
      switch self {
      case .retry: "Retry"
      case .openSettings: "Open Settings"
      }
    }
  }

  let message: String
  let actions: [Action]

  init(_ failure: ChatFailure) {
    switch failure {
    case .busy: (message, actions) = ("Gemini is busy.", [.retry])
    case .rateLimited: (message, actions) = ("The free quota is used up for now. Try again later.", [])
    case .noKey: (message, actions) = ("Add a Gemini API key in Settings, then retry.", [.openSettings, .retry])
    case .badKey: (message, actions) = ("The Gemini API key was refused.", [.openSettings, .retry])
    case .blocked(let reason): (message, actions) = ("Gemini gave no answer (\(reason)).", [])
    case .network(let reason): (message, actions) = (reason, [.retry])
    }
  }
}
