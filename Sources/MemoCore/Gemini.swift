import Foundation

/// Gemini's generateContent call: the request a conversation makes, and what the reply means for it.
public enum Gemini {
  public static let model = "gemini-3.5-flash-lite"

  public static let system =
    "あなたは macOS のメモアプリに組み込まれた、軽い質問に答えるアシスタントです。ユーザーは画面上で選択したテキストを <selection> で渡し、それについて質問します。ユーザーの言語で、短く正確に答えてください。わからないことは推測せず、わからないと言ってください。"

  /// `base` is https://generativelanguage.googleapis.com, or a fake server in tests.
  public static func endpoint(base: URL) -> URL {
    base.appending(path: "v1beta/models/\(model):generateContent")
  }

  /// The whole conversation so far. The quote goes into the first question only.
  public static func requestBody(_ conversation: Conversation) -> Data {
    let contents = conversation.messages.enumerated().map { index, message in
      let text =
        if index == 0, let quote = conversation.quote { "<selection>\n\(quote.text)\n</selection>\n\n\(message.text)" }
        else { message.text }
      return Request.Content(role: message.role == .user ? "user" : "model", parts: [.init(text: text)])
    }
    let request = Request(
      systemInstruction: .init(role: nil, parts: [.init(text: system)]),
      contents: contents,
      generationConfig: .init(thinkingConfig: .init(thinkingLevel: "high")))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? encoder.encode(request)) ?? Data()
  }

  /// The answer in a reply with HTTP `status` and `body`, or why there is none.
  public static func parse(status: Int, body: Data) -> Result<String, ChatFailure> {
    guard status == 200 else { return .failure(failure(status: status, body: body)) }
    guard let response = try? JSONDecoder().decode(Response.self, from: body) else {
      return .failure(.network("HTTP 200: unreadable reply"))
    }
    if let reason = response.promptFeedback?.blockReason { return .failure(.blocked(reason)) }
    guard let candidate = response.candidates?.first else { return .failure(.blocked("no candidate")) }
    if let reason = candidate.finishReason, reason != "STOP", reason != "MAX_TOKENS" { return .failure(.blocked(reason)) }
    let text = (candidate.content?.parts ?? []).filter { $0.thought != true }.compactMap(\.text).joined()
    return text.isEmpty ? .failure(.blocked("no text")) : .success(text)
  }

  private static func failure(status: Int, body: Data) -> ChatFailure {
    let error = (try? JSONDecoder().decode(ErrorReply.self, from: body))?.error
    switch status {
    case 500, 503: return .busy
    case 429: return .rateLimited
    case 401, 403: return .badKey
    case 400 where error?.details?.contains { $0.reason == "API_KEY_INVALID" } == true: return .badKey
    default: return .network("HTTP \(status): \(error?.message ?? HTTPURLResponse.localizedString(forStatusCode: status))")
    }
  }

  private struct Request: Encodable {
    struct Part: Encodable { let text: String }
    struct Content: Encodable {
      let role: String?
      let parts: [Part]
    }
    struct ThinkingConfig: Encodable { let thinkingLevel: String }
    struct GenerationConfig: Encodable { let thinkingConfig: ThinkingConfig }

    let systemInstruction: Content
    let contents: [Content]
    let generationConfig: GenerationConfig
  }

  private struct Response: Decodable {
    struct Part: Decodable {
      let text: String?
      let thought: Bool?
    }
    struct Content: Decodable { let parts: [Part]? }
    struct Candidate: Decodable {
      let content: Content?
      let finishReason: String?
    }
    struct PromptFeedback: Decodable { let blockReason: String? }

    let candidates: [Candidate]?
    let promptFeedback: PromptFeedback?
  }

  struct ErrorReply: Decodable {
    struct Violation: Decodable { let quotaId: String? }
    struct Detail: Decodable {
      let reason: String?
      let retryDelay: String?
      let violations: [Violation]?
    }
    struct Body: Decodable {
      let message: String?
      let details: [Detail]?
    }
    let error: Body
  }
}
