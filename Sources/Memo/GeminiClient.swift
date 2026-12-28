import Foundation
import MemoCore
import MemoEvents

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
      let start = ContinuousClock.now
      do {
        let (body, response) = try await load(request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let outcome: Outcome = status == 200 ? .ok : .failed(.httpStatus, SystemCode(.http, status))
        Events.record(.askRequest, outcome, since: start)
        return (status, body, http?.value(forHTTPHeaderField: "Retry-After"))
      } catch {
        let cause = error as NSError
        let code = cause.domain == NSURLErrorDomain ? SystemCode(.url, cause.code) : SystemCode(error)
        let outcome: Outcome = Task.isCancelled ? .skipped(.cancelled) : .failed(.network, code)
        Events.record(.askRequest, outcome, since: start)
        throw error
      }
    }
  }

  /// Not `data(for:)`, which hands a request over even for a task that is already cancelled. The handover is on the main
  /// actor, where a conversation is given up on, so the two never overlap. The wait for the reply is not.
  @MainActor
  private static func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
    try await startedUnlessCancelled(isolation: MainActor.shared) { finish in
      let task = URLSession.shared.dataTask(with: request) { data, response, error in
        if let response, error == nil {
          finish(.success((data ?? Data(), response)))
        } else {
          finish(.failure(error ?? URLError(.unknown)))
        }
      }
      task.resume()
      return { task.cancel() }
    }
  }
}
