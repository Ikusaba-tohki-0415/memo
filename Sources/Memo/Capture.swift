import ApplicationServices
import Carbon.HIToolbox
import AppKit
import MemoCore
import Observation

/// idle -> reading -> added | nothingSelected | concealed -> idle.
/// The outcome states linger briefly so the panel can highlight the new card.
enum CaptureState: Equatable {
  case idle
  case reading
  case added(NoteID)
  case nothingSelected
  case concealed

  var isRunning: Bool { self == .reading }

  /// The state after a note added outside a capture, such as a drop or a drawing, is highlighted. A running capture
  /// keeps its state, or it would look finished.
  func highlighting(_ id: NoteID) -> CaptureState { isRunning ? self : .added(id) }
}

@MainActor @Observable
final class Capturer {
  private(set) var state: CaptureState = .idle

  func run(into add: (String) -> NoteID) async -> CaptureState {
    switch await SelectionReader.read(onStart: { state = .reading }) {
    case .busy: .idle
    case .nothing: settle(.nothingSelected)
    case .secret: settle(.concealed)
    case .text(let text): settle(.added(add(text)))
    }
  }

  /// Shows a note that a drop or a drawing added the way a captured one is shown.
  func highlight(_ id: NoteID) {
    let next = state.highlighting(id)
    if next != state { _ = settle(next) }
  }

  func settle(_ outcome: CaptureState) -> CaptureState {
    state = outcome
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.6))
      if self?.state == outcome { self?.state = .idle }
    }
    return outcome
  }
}

enum SelectionRead: Equatable {
  case text(String)
  case nothing
  case secret
  /// Another read is running, or the clipboard may still be rewritten by an earlier read's late copy.
  case busy
}

@MainActor
enum SelectionReader {
  private static var isReading = false

  /// The frontmost app's selection as Markdown, copied with Cmd+C, with the user's clipboard put back. `onStart` runs
  /// once the read begins, before anything is copied.
  static func read(onStart: () -> Void = {}) async -> SelectionRead {
    guard !isReading, !SelectionClipboard.isWatchingForLateCopy else { return .busy }
    isReading = true
    defer { isReading = false }
    onStart()
    switch await SelectionClipboard.copy() {
    case .nothing: return .nothing
    case .secret: return .secret
    case .clip(let clip):
      let text = await CaptureText.markdown(html: clip.html, plain: clip.plain, within: 3)
      return text.isEmpty ? .nothing : .text(text)
    }
  }
}

@MainActor
enum CaptureGate {
  static var isSecureInputOn: Bool { IsSecureEventInputEnabled() }

  /// Secure Event Input hides keyDown from taps, so typing two capitals in a password field looks like a double tap.
  static func allowsCapture(excluding prefixes: [String]) -> Bool {
    !isSecureInputOn && !frontmostIsExcluded(by: prefixes)
  }

  static func frontmostIsExcluded(by prefixes: [String]) -> Bool {
    CaptureRules.isExcluded(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, prefixes: prefixes)
  }
}

@MainActor
enum FocusedSelection {
  /// Length of the focused element's selected text, or nil when the focused app does not report one.
  static func rangeLength() -> Int? {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.25)
    var focused: CFTypeRef?
    guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
      let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return nil }
    var value: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
      let value, CFGetTypeID(value) == AXValueGetTypeID()
    else { return nil }
    var range = CFRange()
    guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    return range.length
  }
}

struct Clip {
  var html: String?
  var plain: String?
}

enum Copied {
  case clip(Clip)
  case nothing
  case secret
}

@MainActor
enum SelectionClipboard {
  /// While it holds, the clipboard may still be rewritten by the previous capture's late copy and its restore.
  private(set) static var isWatchingForLateCopy = false

  static func copy(
    changeTimeout: Duration = .milliseconds(600), contentTimeout: Duration = .milliseconds(500)
  ) async -> Copied {
    guard CaptureRules.hasSelection(rangeLength: FocusedSelection.rangeLength()) else { return .nothing }
    let pasteboard = NSPasteboard.general
    let saved = snapshot(of: pasteboard)
    let before = pasteboard.changeCount
    postCommandC()

    let clock = ContinuousClock()
    let start = clock.now
    var changes = PasteboardChanges(changeCount: before)
    while !changes.sawCopy(changeCount: pasteboard.changeCount, types: typeNames(of: pasteboard)) {
      if clock.now - start > changeTimeout {
        restoreIfLateCopyArrives(saved, after: changes.seen)
        return .nothing
      }
      try? await Task.sleep(for: .milliseconds(8))
    }
    let changed = clock.now
    while pasteboard.types?.contains(.string) != true, clock.now - changed < contentTimeout {
      try? await Task.sleep(for: .milliseconds(8))
    }
    let copied: Copied =
      PasteboardPolicy.holdsSecret(typeNames(of: pasteboard))
      ? .secret : .clip(Clip(html: pasteboard.string(forType: .html), plain: pasteboard.string(forType: .string)))

    restore(saved)
    return copied
  }

  static func typeNames(of pasteboard: NSPasteboard) -> [String] {
    (pasteboard.types ?? []).map(\.rawValue) + (pasteboard.pasteboardItems ?? []).flatMap { $0.types.map(\.rawValue) }
  }

  private static func snapshot(of pasteboard: NSPasteboard) -> PasteboardSnapshot {
    let items = pasteboard.pasteboardItems ?? []
    return PasteboardSnapshot(itemTypes: items.map { $0.types.map(\.rawValue) }) { index, type in
      items[index].data(forType: NSPasteboard.PasteboardType(type))
    }
  }

  private static func restore(_ saved: PasteboardSnapshot) {
    let pasteboard = NSPasteboard.general
    switch saved.restoreAction(currentTypes: typeNames(of: pasteboard)) {
    case .leave:
      return
    case .clear:
      pasteboard.clearContents()
    case .write:
      pasteboard.clearContents()
      let items = saved.items.map { entries in
        let item = NSPasteboardItem()
        for entry in entries { item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.type)) }
        return item
      }
      items[0].setData(Data(), forType: NSPasteboard.PasteboardType(PasteboardPolicy.restoredType))
      pasteboard.writeObjects(items)
    }
  }

  /// A slow app can answer Cmd+C after we gave up. Put the user's clipboard back only if the pasteboard still holds
  /// exactly what that late copy wrote. Anything that wrote since, such as the user's own Cmd+C, is left alone.
  private static func restoreIfLateCopyArrives(_ saved: PasteboardSnapshot, after before: Int) {
    isWatchingForLateCopy = true
    Task { @MainActor in
      defer { isWatchingForLateCopy = false }
      let pasteboard = NSPasteboard.general
      var changes = PasteboardChanges(changeCount: before)
      var arrived: PasteboardFingerprint?
      for _ in 0..<30 {
        try? await Task.sleep(for: .milliseconds(50))
        if changes.sawCopy(changeCount: pasteboard.changeCount, types: typeNames(of: pasteboard)) {
          arrived = fingerprint(of: pasteboard)
          break
        }
      }
      guard let arrived else { return }
      try? await Task.sleep(for: .milliseconds(150))
      if fingerprint(of: pasteboard) == arrived { restore(saved) }
    }
  }

  private static func fingerprint(of pasteboard: NSPasteboard) -> PasteboardFingerprint {
    PasteboardFingerprint(changeCount: pasteboard.changeCount, snapshot: snapshot(of: pasteboard))
  }

  /// Cmd shortcuts follow the active layout on Dvorak, AZERTY and similar, so find the key that types "c" with Command held.
  private static func keyCodeForC() -> CGKeyCode {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return 8 }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    return data.withUnsafeBytes { bytes -> CGKeyCode in
      guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return 8 }
      for code in UInt16(0)..<128 {
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
          layout, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8) & 0xFF, UInt32(LMGetKbdType()),
          OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        if status == noErr, length == 1, chars[0] == UniChar(UInt8(ascii: "c")) { return code }
      }
      return 8
    }
  }

  private static func postCommandC() {
    let source = CGEventSource(stateID: .combinedSessionState)
    let keyCode = keyCodeForC()
    for isDown in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown)
      event?.flags = .maskCommand
      event?.post(tap: .cghidEventTap)
    }
  }
}

extension Modifier {

  var symbol: String {
    switch self {
    case .shift: "⇧"
    case .option: "⌥"
    case .command: "⌘"
    case .control: "⌃"
    }
  }

  var name: String { rawValue.capitalized }
}

@MainActor
final class KeyTap {
  var onDoubleTap: () -> Void = {}
  var onCommandDoubleTap: () -> Void = {}
  var onBothShifts: () -> Void = {}
  var onCommandBothShifts: () -> Void = {}
  private var port: CFMachPort?
  private var gestures = KeyGestures()

  var modifier: Modifier {
    get { gestures.doubleTap.modifier }
    set { if newValue != gestures.doubleTap.modifier { gestures.doubleTap = DoubleTapDetector(modifier: newValue) } }
  }

  var isRunning: Bool { port != nil }

  func start() -> Bool {
    if port != nil { return true }
    let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: mask, callback: keyTapCallback,
        userInfo: Unmanaged.passUnretained(self).toOpaque())
    else {
      Diagnostics.status("tap create failed \(Diagnostics.Trust.now.line)", error: true)
      return false
    }
    let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    self.port = port
    Diagnostics.status("tap created enabled=\(CGEvent.tapIsEnabled(tap: port))")
    return true
  }

  /// `timestamp` is when the key moved, in uptime nanoseconds. The callback can run late when the main
  /// thread is busy, so timing by delivery would distort holds and gaps.
  fileprivate func receive(_ type: CGEventType, keyCode: Int64, flags: CGEventFlags, timestamp: CGEventTimestamp) {
    let now = timestamp > 0 ? TimeInterval(timestamp) / 1e9 : ProcessInfo.processInfo.systemUptime
    let gesture: KeyGesture?
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      Diagnostics.input.error(
        "tap disabled by \(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public), re-enabled=\(self.port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false, privacy: .public)"
      )
      return
    case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
      gesture = gestures.otherInput(at: now)
    case .flagsChanged:
      Diagnostics.input.debug(
        "flagsChanged keyCode=\(keyCode, privacy: .public) flags=0x\(String(flags.rawValue, radix: 16), privacy: .public) t=\(timestamp, privacy: .public)"
      )
      gesture = gestures.flagsChanged(keyCode: keyCode, flags: flags.rawValue, at: now)
    default:
      return
    }
    if let gesture { Diagnostics.input.notice("gesture \(String(describing: gesture), privacy: .public)") }
    switch gesture {
    case .doubleTap: Task { [weak self] in self?.onDoubleTap() }
    case .commandDoubleTap: Task { [weak self] in self?.onCommandDoubleTap() }
    case .bothShifts: Task { [weak self] in self?.onBothShifts() }
    case .commandBothShifts: Task { [weak self] in self?.onCommandBothShifts() }
    case nil: break
    }
  }
}

private func keyTapCallback(
  proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
  if let refcon {
    let tap = Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue()
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    let flags = event.flags
    let timestamp = event.timestamp
    MainActor.assumeIsolated { tap.receive(type, keyCode: keyCode, flags: flags, timestamp: timestamp) }
  }
  return Unmanaged.passUnretained(event)
}
