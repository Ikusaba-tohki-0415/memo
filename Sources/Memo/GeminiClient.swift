import Foundation
import MemoCore

/// Asks Gemini for the next answer in a conversation. `MEMO_GEMINI_URL` points it at a fake server in e2e runs.
enum GeminiClient {
  static let base = URL(string: "https://generativelanguage.googleapis.com")!

  static func send(_ conversation: Conversation) async -> Result<String, ChatFailure> {
    guard let key = APIKey.current else { return .failure(.noKey) }
    let base = ProcessInfo.processInfo.environment["MEMO_GEMINI_URL"].flatMap(URL.init(string:)) ?? base
    var request = URLRequest(url: Gemini.endpoint(base: base), timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Gemini.requestBody(conversation)
    do {
      let (body, response) = try await URLSession.shared.data(for: request)
      return Gemini.parse(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: body)
    } catch {
      return .failure(.network(error.localizedDescription))
    }
  }
}
