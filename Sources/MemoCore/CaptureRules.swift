import Foundation

/// Whether a double tap captures, and what stands in the way when it can't.
public enum CaptureStatus: Equatable, Sendable {
  case on
  case paused
  case needsAccessibility
  case needsInputMonitoring
  case blockedBySecureInput

  /// Missing access and secure input outrank a pause, since resuming would not make capture work.
  public init(paused: Bool, trusted: Bool, listening: Bool, secureInput: Bool = false) {
    self =
      if !trusted { .needsAccessibility }
      else if !listening { .needsInputMonitoring }
      else if secureInput { .blockedBySecureInput }
      else if paused { .paused }
      else { .on }
  }
}

extension CaptureStatus {
  /// The status menu's first line.
  public func menuTitle(symbol: String) -> String {
    switch self {
    case .on: "Capture: on (\(symbol)\(symbol))"
    case .blockedBySecureInput: "Capture: off while secure input is on"
    case .paused: "Capture paused"
    case .needsAccessibility: "Capture and both Shifts: off, grant Accessibility…"
    case .needsInputMonitoring: "Capture and both Shifts: off, grant Input Monitoring…"
    }
  }

  /// What the welcome window says about the access it asks for. Both Shifts are read by the same key tap as the double
  /// tap, so they wait for the same access; only the hot key works without it.
  ///
  /// macOS keeps a grant for the exact build it was given to when the app is signed ad hoc, and the switch in System
  /// Settings stays on for the old build, so "turn it on" alone misleads after a rebuild.
  public func onboardingText(modifier: String, hotKey: String) -> String {
    let ask =
      self == .needsInputMonitoring
      ? "One more step: macOS also has to let MEMO notice the keys. Turn on MEMO in Privacy & Security › Input Monitoring. This window closes by itself once it can."
      : "macOS only allows that for apps you trust. Turn on MEMO in Privacy & Security › Accessibility. This window closes by itself once access is granted.\n\nIf MEMO is already on there, that switch belongs to an earlier copy of MEMO. Select it, remove it with the minus button, then press Open Accessibility Settings again and turn on the MEMO that appears."
    return ask
      + "\n\nPressing both Shift keys together shows your notes once this is done too. Until then, \(hotKey) shows them."
  }
}

/// What a Command double tap does.
public enum AskTrigger: Equatable, Sendable {
  case paused
  case excludedApp
  case secureInput(warns: Bool)
  /// MEMO has the keyboard, so there is no other app's selection to read: the Ask panel shows as it is.
  case showPanel
  case readSelection

  /// `inMemo` is whether one of MEMO's windows has the keyboard. Secure input hides keyDown from the tap, so
  /// Command-A then Command-V in a password field, MEMO's own key field included, looks like a double tap: it is
  /// ignored even inside MEMO, and outside it the user is told why nothing happened.
  public init(paused: Bool, inMemo: Bool, secureInput: Bool, excluded: Bool) {
    self =
      if paused { .paused }
      else if secureInput { .secureInput(warns: !inMemo) }
      else if inMemo { .showPanel }
      else if excluded { .excludedApp }
      else { .readSelection }
  }
}

/// Decides when a double tap should not capture.
public enum CaptureRules {
  /// JetBrains IDEs and Android Studio open Search Everywhere on a double Shift.
  public static let defaultExcludedApps = ["com.jetbrains.", "com.google.android.studio"]

  /// `prefixes` are bundle identifier prefixes. Matching ignores case.
  public static func isExcluded(bundleID: String?, prefixes: [String]) -> Bool {
    guard let id = bundleID?.lowercased() else { return false }
    return prefixes.contains { !$0.isEmpty && id.hasPrefix($0.lowercased()) }
  }

  /// Reads a list typed with commas, spaces or line breaks between prefixes.
  public static func parsePrefixes(_ text: String) -> [String] {
    var seen = Set<String>()
    return text.split { $0 == "," || $0.isWhitespace }.map(String.init).filter { seen.insert($0).inserted }
  }

  /// `rangeLength` is the focused element's selected text range, nil when the app reports none.
  /// Editors that copy the current line when nothing is selected would otherwise produce a junk note.
  public static func hasSelection(rangeLength: Int?) -> Bool {
    rangeLength.map { $0 > 0 } ?? true
  }
}

/// What the focused element reports about the text it holds, nil where it reports nothing or was not asked.
public struct FocusedText: Equatable, Sendable {
  public var selectedLength: Int?
  /// The selected text, nil when there is none to compare a copy with: blank text counts as not reported.
  public let selected: String?
  public var length: Int?
  public var isWeb: Bool

  public init(selectedLength: Int? = nil, selected: String? = nil, length: Int? = nil, isWeb: Bool = false) {
    self.selectedLength = selectedLength; self.length = length; self.isWeb = isWeb
    self.selected = selected.flatMap { SelectedText($0).letters.isEmpty ? nil : $0 }
  }

  /// VS Code, xterm.js and other web editors draw their text themselves and keep the keyboard in a field that can be
  /// empty and report an empty selection while text is highlighted, so only a copy can tell.
  public var isStandIn: Bool { isWeb && length == 0 && selected == nil }

  /// Some apps report an empty range beside the text that is selected. The text says more than the range.
  public var reportsSelection: Bool { selected != nil || (selectedLength ?? 0) > 0 }

  public var mayHaveSelection: Bool { reportsSelection || isStandIn || selectedLength == nil }
}
