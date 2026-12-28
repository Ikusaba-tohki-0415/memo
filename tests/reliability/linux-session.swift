import Foundation

/// URLSession for the driver on Linux. The requests, sockets, TLS and certificate checks are Foundation's own. Linux
/// reports most transport failures as unknown and an empty reply as badServerResponse, so failures get the code Apple
/// documents for them, which is what MEMO goes by. Linux ignores the timeout given to URLRequest's initializer, so the
/// session has MEMO's.
struct URLSession {
  typealias Completion = @Sendable (Data?, URLResponse?, (any Error)?) -> Void

  private static let only = URLSession()
  static var shared: URLSession {
    Handoffs.shared.passSession()
    return only
  }
  private let session: FoundationNetworking.URLSession

  private init() {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 30
    session = FoundationNetworking.URLSession(configuration: configuration)
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    _ = Handoffs.shared.note(request)
    let loading = Loading()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        loading.completion = { data, response, error in
          if let response, error == nil {
            continuation.resume(returning: (data ?? Data(), response))
          } else {
            continuation.resume(throwing: error ?? URLError(.unknown))
          }
        }
        load(request, into: loading).resume()
      }
    } onCancel: {
      loading.cancel()
    }
  }

  func dataTask(with request: URLRequest, completionHandler: @escaping Completion) -> Loading {
    let started = Handoffs.shared.note(request)
    let loading = Loading()
    loading.completion = completionHandler
    loading.started = started
    return load(request, into: loading)
  }

  /// A data task that ends once: with its reply, or with the error macOS gives for a cancelled one. After a cancel the
  /// request itself runs on and its reply is dropped, since Linux's Foundation crashes when a cancel meets the end of
  /// its request.
  final class Loading: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false
    private var waiting: Completion?
    fileprivate var task: URLSessionDataTask?
    fileprivate var started: @Sendable () -> Void = {}

    fileprivate var completion: Completion? {
      get { lock.withLock { waiting } }
      set { lock.withLock { waiting = newValue } }
    }

    fileprivate func end(_ data: Data?, _ response: URLResponse?, _ error: (any Error)?) {
      let completion = lock.withLock {
        defer { waiting = nil }
        return waiting
      }
      completion?(data, response, error)
    }

    func resume() {
      task?.resume()
      started()
      if lock.withLock({ isCancelled }) { end(nil, nil, URLError(.cancelled)) }
    }

    func cancel() {
      DispatchQueue.global().async {
        self.lock.withLock { self.isCancelled = true }
        self.end(nil, nil, URLError(.cancelled))
      }
    }
  }

  private func load(_ request: URLRequest, into loading: Loading) -> Loading {
    precondition(request.timeoutInterval == 30, "MEMO's time limit is no longer the session's")
    loading.task = session.dataTask(with: request) { data, response, error in
      Handoffs.shared.noteReply(to: request)
      guard let error = error as? URLError, error.code == .unknown || error.code == .badServerResponse else {
        return loading.end(data, response, error)
      }
      let said = error.localizedDescription
      loading.end(nil, nil, URLError(code(for: said), userInfo: [NSLocalizedDescriptionKey: said]))
    }
    return loading
  }

  private func code(for said: String) -> URLError.Code {
    if said.contains("certificate has expired") { return .serverCertificateHasBadDate }
    if said.contains("certificate") { return .serverCertificateUntrusted }
    if said.contains("SSL routines") || said.contains("SSL_connect") { return .secureConnectionFailed }
    if said.contains("Connection reset") || said.contains("Empty reply") || said.contains("transfer closed") || said.contains("Send failure") {
      return .networkConnectionLost
    }
    return .unknown
  }
}
