import Foundation
import MemoEvents
import Security

/// An API key kept as one generic password in the login keychain. It uses the file keychain, not the data protection
/// keychain, which needs entitlements a self-signed app cannot have.
struct APIKey: Sendable {
  let service: String

  /// Where the app's Gemini key comes from. Tests and e2e set `MEMO_GEMINI_KEY`, even to an empty value for no key,
  /// or `MEMO_GEMINI_KEYCHAIN_SERVICE` to a keychain item of their own, and then the owner's item is never read or
  /// written.
  enum Source: Sendable {
    case environment(String)
    case keychain(APIKey)

    /// The key requests use, or nil when there is none.
    var key: String? {
      switch self {
      case .environment(let key): return APIKey.normalized(key)
      case .keychain(let item): return item.read()
      }
    }
  }

  static let environmentName = "MEMO_GEMINI_KEY"
  static let serviceEnvironmentName = "MEMO_GEMINI_KEYCHAIN_SERVICE"

  static func gemini(environment: [String: String] = ProcessInfo.processInfo.environment) -> Source {
    if let key = environment[environmentName] { return .environment(key) }
    return .keychain(APIKey(service: environment[serviceEnvironmentName] ?? "io.github.ikusaba-tohki-0415.memo.gemini"))
  }

  /// The Gemini key requests use, or nil when there is none.
  static var current: String? { gemini().key }

  struct KeychainError: Error, CustomStringConvertible {
    let status: OSStatus
    var description: String { (SecCopyErrorMessageString(status, nil) as String?) ?? "keychain error \(status)" }
  }

  fileprivate static func normalized(_ key: String) -> String? {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private var query: [CFString: Any] {
    [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "api-key"]
  }

  /// Nil also when the keychain refuses, which looks to the user like no key. The event log tells the two apart.
  func read() -> String? {
    var found: CFTypeRef?
    var match = query
    match[kSecReturnData] = true
    match[kSecMatchLimit] = kSecMatchLimitOne
    let status = SecItemCopyMatching(match as CFDictionary, &found)
    let (key, outcome) = Self.result(of: status, found as? Data)
    Events.record(.apiKeyRead, outcome)
    return key
  }

  /// What a keychain read that ended with `status` and `data` gives, and what it is recorded as: the system's number only.
  static func result(of status: OSStatus, _ data: Data?) -> (key: String?, outcome: Outcome) {
    guard status != errSecItemNotFound else { return (nil, .skipped(.notSet)) }
    guard status == errSecSuccess else { return (nil, .failed(.keychain, SystemCode(.osstatus, Int(status)))) }
    guard let data else { return (nil, .failed(.undecodable)) }
    let key = normalized(String(decoding: data, as: UTF8.self))
    return (key, key == nil ? .skipped(.notSet) : .ok)
  }

  /// Saves `key` trimmed, replacing any saved one. A blank key deletes the saved one.
  func save(_ key: String) throws {
    guard let key = Self.normalized(key) else { return try delete() }
    let data = Data(key.utf8)
    let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
    if status == errSecItemNotFound {
      var item = query
      item[kSecValueData] = data
      let added = SecItemAdd(item as CFDictionary, nil)
      guard added == errSecSuccess else { throw KeychainError(status: added) }
    } else if status != errSecSuccess {
      throw KeychainError(status: status)
    }
  }

  func delete() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
  }
}
