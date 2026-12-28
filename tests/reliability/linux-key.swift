import Foundation

/// The part of Sources/Memo/APIKey.swift a test run uses, for Linux, which has no keychain.
enum APIKey {
  static var current: String? { ProcessInfo.processInfo.environment["MEMO_GEMINI_KEY"] }
}
