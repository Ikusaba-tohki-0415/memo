import Foundation
import MemoCore

/// Asks Gemini for the next answer in a conversation. `MEMO_GEMINI_URL` points it at a fake server in e2e runs.
enum GeminiClient {
  static var base: URL {
    ProcessInfo.processInfo.environment["MEMO_GEMINI_URL"].flatMap(URL.init(string:)) ?? URL(string: "https://generativelanguage.googleapis.com")!
  }

  static func send(_ conversation: Conversation, base: URL = base) async -> Result<String, ChatFailure> {
    guard let key = APIKey.current else { return .failure(.noKey) }
    var request = URLRequest(url: Gemini.endpoint(base: base), timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Gemini.requestBody(conversation)
    return await Gemini.answer {
      let (body, response) = try await URLSession.shared.data(for: request)
      let http = response as? HTTPURLResponse
      return (http?.statusCode ?? 0, body, http?.value(forHTTPHeaderField: "Retry-After"))
    }
  }
}
