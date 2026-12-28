import Foundation

/// URLSession for the driver on macOS in the modes that give up on questions: Foundation's own shared session, with each
/// handoff timed, and in interrupted mode held just before it.
struct URLSession {
  static var shared: URLSession {
    Handoffs.shared.passSession()
    return URLSession()
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    _ = Handoffs.shared.note(request)
    let received = try await Foundation.URLSession.shared.data(for: request)
    Handoffs.shared.noteReply(to: request)
    return received
  }

  func dataTask(
    with request: URLRequest, completionHandler: @escaping @Sendable (Data?, URLResponse?, (any Error)?) -> Void
  ) -> Loading {
    let started = Handoffs.shared.note(request)
    let task = Foundation.URLSession.shared.dataTask(with: request) { data, response, error in
      Handoffs.shared.noteReply(to: request)
      completionHandler(data, response, error)
    }
    return Loading(task: task, started: started)
  }

  struct Loading: Sendable {
    let task: URLSessionDataTask
    let started: @Sendable () -> Void

    func resume() {
      task.resume()
      started()
    }
    func cancel() { task.cancel() }
  }
}
