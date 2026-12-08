import AppKit
import ApplicationServices
import Security
import os

/// What MEMO tells the system log about its own input path: who it is (its code hash and how it was signed), whether
/// macOS trusts it, and what the key tap is doing. Read it with
/// `log stream --level debug --predicate 'subsystem == "io.github.ikusaba-tohki-0415.memo"'`.
///
/// TCC ties a grant to the code's designated requirement. An ad-hoc signature's requirement is its cdhash, so every
/// rebuild is a stranger to the grant, and a MEMO started from Terminal or an agent borrows that app's grant instead.
/// These lines are how a run tells which of those it is in.
enum Diagnostics {
  static let input = Logger(subsystem: "io.github.ikusaba-tohki-0415.memo", category: "input")
  static let drop = Logger(subsystem: "io.github.ikusaba-tohki-0415.memo", category: "drop")
  /// Each step of a card drag, from the gesture to the end of AppKit's drag session, for `log show --signpost`. The
  /// verify-memo skill's drag bench lines them up with what the receiving page saw.
  static let drag = OSSignposter(subsystem: "io.github.ikusaba-tohki-0415.memo", category: "drag")

  struct Trust: Equatable {
    var accessibility: Bool
    var listenEvents: Bool
    var postEvents: Bool

    static var now: Trust {
      Trust(
        accessibility: AXIsProcessTrusted(), listenEvents: CGPreflightListenEventAccess(),
        postEvents: CGPreflightPostEventAccess())
    }

    var line: String { "accessibility=\(accessibility) listenEvents=\(listenEvents) postEvents=\(postEvents)" }
  }

  /// The signature the system judges this process by: its cdhash and whether it is ad hoc.
  static var signature: String {
    var code: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
      SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
      let dict = info as? [String: Any]
    else { return "unknown" }
    let cdhash = (dict[kSecCodeInfoUnique as String] as? Data)?.map { String(format: "%02x", $0) }.joined() ?? "none"
    let flags = (dict[kSecCodeInfoFlags as String] as? UInt32) ?? 0
    let adhoc = flags & 0x2 != 0
    let team = dict[kSecCodeInfoTeamIdentifier as String] as? String ?? "none"
    var requirement: SecRequirement?
    var text: CFString?
    if SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement {
      SecRequirementCopyString(requirement, [], &text)
    }
    return "cdhash=\(cdhash) adhoc=\(adhoc) team=\(team) designated=\((text as String?) ?? "none")"
  }

  static func logLaunch() {
    let parent = getppid()
    status("launch pid=\(getpid()) ppid=\(parent) launchedByLaunchServices=\(parent == 1) path=\(Bundle.main.bundlePath)")
    status("signature \(signature)")
    status("trust \(Trust.now.line)")
  }

  /// A line about the input path, to the system log and to stderr as `memo[pid] line`. Scripts start MEMO with
  /// `open --stderr FILE` and read the file (`scripts/launch-memo.sh`): the system log can drop a line.
  static func status(_ line: String, error: Bool = false) {
    if error { input.error("\(line, privacy: .public)") } else { input.notice("\(line, privacy: .public)") }
    try? FileHandle.standardError.write(contentsOf: Data("memo[\(getpid())] \(line)\n".utf8))
  }
}
