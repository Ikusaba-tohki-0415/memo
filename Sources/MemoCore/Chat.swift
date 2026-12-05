import Foundation

/// Text the user selected in another app, and the app it came from when known.
public struct Quote: Equatable, Sendable {
  public var text: String
  public var app: String?

  public init(text: String, app: String? = nil) {
    self.text = text
    self.app = app
  }
}

public enum ChatRole: Equatable, Sendable {
  case user
  case assistant
}

public struct ChatMessage: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let role: ChatRole
  public let text: String
}

/// Why a question got no answer.
public enum ChatFailure: Error, Equatable, Sendable {
  case noKey
  case badKey
  /// The model is overloaded; the same question can be sent again shortly.
  case busy
  /// The key's free quota is used up for now.
  case rateLimited
  /// The model answered with no text, with the reason it gave.
  case blocked(String)
  case network(String)
}

/// Where the conversation stands with the model.
public enum Reply: Equatable, Sendable {
  case idle
  case waiting
  case failed(ChatFailure)
}

/// One conversation about at most one quote. Each Command double tap makes a new one.
public struct Conversation: Equatable, Sendable {
  /// What an empty question asks.
  public static let defaultQuestion = "これを説明して"

  public let quote: Quote?
  public private(set) var messages: [ChatMessage] = []
  public private(set) var reply: Reply = .idle

  public init(quote: Quote? = nil) { self.quote = quote }

  /// Asks `text`, or `defaultQuestion` when it is blank. Returns false, and changes nothing, while an answer is awaited.
  /// A question asked after a failure replaces the one that failed, so questions and answers keep taking turns.
  public mutating func send(_ text: String) -> Bool {
    guard reply != .waiting else { return false }
    if case .failed = reply { messages.removeLast() }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    messages.append(ChatMessage(id: UUID(), role: .user, text: trimmed.isEmpty ? Self.defaultQuestion : trimmed))
    reply = .waiting
    return true
  }

  /// Takes the model's answer to the last question. A failure keeps the question so that `retry` can ask it again.
  /// A result that arrives while no answer is awaited is dropped.
  public mutating func receive(_ result: Result<String, ChatFailure>) {
    guard reply == .waiting else { return }
    switch result {
    case .success(let text):
      messages.append(ChatMessage(id: UUID(), role: .assistant, text: text))
      reply = .idle
    case .failure(let failure):
      reply = .failed(failure)
    }
  }

  /// Awaits a new answer to the question that failed. Returns false, and changes nothing, unless the last answer failed.
  public mutating func retry() -> Bool {
    guard case .failed = reply else { return false }
    reply = .waiting
    return true
  }
}
