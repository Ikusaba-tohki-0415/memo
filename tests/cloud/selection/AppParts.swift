import AppKit
import MemoCore

@MainActor enum HUD {
  static var shown: [String] = []
  static func show(_ text: String, at point: CGPoint) { shown.append(text) }
}

@MainActor enum Activation { static var isFrontmost = false }

@MainActor final class FakePreferences { var excludedApps = CaptureRules.defaultExcludedApps }

@MainActor final class FakePanel { var isKey = false }

@MainActor final class FakeAskPanel {
  var isKey = false
  var shown = 0
  var isShown = false
  private(set) var asked = 0
  private(set) lazy var model = AskModel { [weak self] _ in
    self?.asked += 1
    return .failure(.busy)
  }

  func ask(about quote: Quote?) {
    model.startOver(quote: quote)
    show()
  }
  func show() {
    shown += 1
    isShown = true
  }
}

struct LogMessage: ExpressibleByStringInterpolation {
  enum Privacy { case `public`, `private` }
  struct StringInterpolation: StringInterpolationProtocol {
    init(literalCapacity: Int, interpolationCount: Int) {}
    mutating func appendLiteral(_ literal: String) {}
    mutating func appendInterpolation<T>(_ value: T, privacy: Privacy = .public) {}
  }
  init(stringLiteral value: String) {}
  init(stringInterpolation: StringInterpolation) {}
}

enum Diagnostics {
  struct Log: Sendable {
    func notice(_ message: LogMessage) {}
    func error(_ message: LogMessage) {}
    func debug(_ message: LogMessage) {}
  }
  static let input = Log()
  struct Trust {
    static let now = Trust()
    let line = ""
  }
  static func status(_ line: String, error: Bool = false) {}
}
