import AppKit
import Carbon.HIToolbox
import MemoCore
import MemoEvents
import Observation

struct HotKeySpec: Codable, Equatable {
  var keyCode: UInt32
  var carbonModifiers: UInt32
  var keyName: String

  static let standard = HotKeySpec(
    keyCode: UInt32(kVK_ANSI_M), carbonModifiers: UInt32(controlKey | optionKey), keyName: "M")

  private static let symbols: [(Int, String)] = [
    (controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘"),
  ]

  var display: String {
    Self.symbols.filter { carbonModifiers & UInt32($0.0) != 0 }.map(\.1).joined() + keyName
  }

  private static let keyNames: [UInt16: String] = [
    UInt16(kVK_Space): "Space", UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥", UInt16(kVK_Delete): "⌫",
    UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→", UInt16(kVK_DownArrow): "↓", UInt16(kVK_UpArrow): "↑",
    UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3", UInt16(kVK_F4): "F4",
    UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6", UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8",
    UInt16(kVK_F9): "F9", UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
  ]

  /// A usable global shortcut needs Command, Option, or Control so it never swallows plain typing.
  init?(event: NSEvent) {
    let flags = event.modifierFlags
    guard !flags.isDisjoint(with: [.command, .option, .control]) else { return nil }
    guard let name = Self.keyNames[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased(), !name.isEmpty
    else { return nil }
    var modifiers = 0
    if flags.contains(.command) { modifiers |= cmdKey }
    if flags.contains(.option) { modifiers |= optionKey }
    if flags.contains(.control) { modifiers |= controlKey }
    if flags.contains(.shift) { modifiers |= shiftKey }
    self.init(keyCode: UInt32(event.keyCode), carbonModifiers: UInt32(modifiers), keyName: name)
  }

  init(keyCode: UInt32, carbonModifiers: UInt32, keyName: String) {
    self.keyCode = keyCode
    self.carbonModifiers = carbonModifiers
    self.keyName = keyName
  }
}

@MainActor @Observable
final class Preferences {
  @ObservationIgnored var onChange: () -> Void = {}
  @ObservationIgnored private let defaults: UserDefaults

  var captureModifier: Modifier {
    didSet {
      defaults.set(captureModifier.rawValue, forKey: "captureModifier")
      onChange()
      if captureModifier != oldValue { Events.record(.settingsChange) }
    }
  }

  var panelHotKey: HotKeySpec {
    didSet {
      defaults.set(try? JSONEncoder().encode(panelHotKey), forKey: "panelHotKey")
      onChange()
      if panelHotKey != oldValue { Events.record(.settingsChange) }
    }
  }

  /// Bundle identifier prefixes of apps where a double tap is left alone.
  var excludedApps: [String] {
    didSet { defaults.set(excludedApps, forKey: "excludedApps") }
  }

  var showDone: Bool {
    didSet { defaults.set(showDone, forKey: "showDone") }
  }

  /// The global shortcut is suspended while the recorder listens, so the current combination can be re-entered.
  var isRecordingHotKey = false {
    didSet { onChange() }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    captureModifier = Modifier(captureSetting: defaults.string(forKey: "captureModifier"))
    panelHotKey =
      defaults.data(forKey: "panelHotKey").flatMap { try? JSONDecoder().decode(HotKeySpec.self, from: $0) }
      ?? .standard
    excludedApps = defaults.stringArray(forKey: "excludedApps") ?? CaptureRules.defaultExcludedApps
    showDone = defaults.object(forKey: "showDone") as? Bool ?? true
  }
}

@MainActor
final class GlobalHotKey {
  fileprivate static var action: () -> Void = {}
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?

  func register(_ spec: HotKeySpec, action: @escaping () -> Void) {
    unregister()
    Self.action = action
    var installed = noErr
    if handler == nil {
      var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      installed = InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &type, nil, &handler)
    }
    let id = EventHotKeyID(signature: OSType(0x4D52_474E), id: 1)
    let status = RegisterEventHotKey(
      spec.keyCode, spec.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKey)
    if status != noErr { NSLog("MEMO could not register the panel shortcut: \(status)") }
    let failure = status != noErr ? status : installed
    Events.record(.hotKey, failure == noErr ? .ok : .failed(.registrationFailed, SystemCode(.osstatus, Int(failure))))
  }

  func unregister() {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    hotKey = nil
  }
}

private func hotKeyHandler(_: EventHandlerCallRef?, _: EventRef?, _: UnsafeMutableRawPointer?) -> OSStatus {
  MainActor.assumeIsolated { GlobalHotKey.action() }
  return noErr
}
