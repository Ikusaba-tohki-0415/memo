import ApplicationServices
import Carbon.HIToolbox
import AppKit
import MemoCore
import MemoEvents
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
  /// No text, and why, as the event log has it.
  case nothing(Outcome)
  case secret
  /// Another read is running, the clipboard may still be rewritten by an earlier read's late copy, or the app Ask was
  /// for is no longer the one Command-C would reach.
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
    return await markdown(from: SelectionClipboard.copy())
  }

  /// The selection for the Ask panel, waited for up to a second. `late` is set when the app has not answered by then.
  static func readForAsk(from source: AskSource) async -> (now: SelectionRead, late: Task<SelectionRead, Never>?) {
    guard !isReading else { return (.busy, nil) }
    isReading = true
    defer { isReading = false }
    await SelectionClipboard.endLateAsk()
    guard !SelectionClipboard.isWatchingForLateCopy else { return (.busy, nil) }
    guard let (copied, late) = await SelectionClipboard.copyForAsk(from: source) else {
      Events.record(.selectionCopy, .skipped(CaptureGate.isSecureInputOn ? .secureInput : .userMovedOn))
      return (.busy, nil)
    }
    return (await markdown(from: copied), late.map { late in Task { await markdown(from: late.value) } })
  }

  private static func markdown(from copied: Copied) async -> SelectionRead {
    switch copied {
    case .nothing(let why): return .nothing(why)
    case .secret: return .secret
    case .clip(let clip):
      let text = await CaptureText.markdown(html: clip.html, plain: clip.plain, within: 3)
      return text.isEmpty ? .nothing(.skipped(.nothingSelected)) : .text(text)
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

  /// What the focused element reports about its text, for the Ask panel.
  static func text() -> FocusedText {
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.25)
    guard let focused = attribute(kAXFocusedUIElementAttribute, of: system), CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return FocusedText() }
    let element = focused as! AXUIElement
    let selected = attribute(kAXSelectedTextAttribute, of: element) as? String
    guard let value = attribute(kAXSelectedTextRangeAttribute, of: element), CFGetTypeID(value) == AXValueGetTypeID()
    else { return FocusedText(selected: selected) }
    var range = CFRange()
    guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return FocusedText(selected: selected) }
    if range.length > 0 { return FocusedText(selectedLength: range.length, selected: selected) }
    // Chromium and WebKit answer AXDOMClassList for every element they draw, with an empty list when it has no class.
    return FocusedText(
      selectedLength: 0, selected: selected, length: attribute(kAXNumberOfCharactersAttribute, of: element) as? Int,
      isWeb: attribute("AXDOMClassList", of: element) != nil)
  }

  private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
  }
}

struct Clip {
  var html: String?
  var plain: String?
}

enum Copied {
  case clip(Clip)
  case nothing(Outcome)
  case secret
}

@MainActor
enum SelectionClipboard {
  /// While it holds, the clipboard may still be rewritten by the previous capture's late copy and its restore.
  private(set) static var isWatchingForLateCopy = false

  static func copy(
    changeTimeout: Duration = .milliseconds(600), contentTimeout: Duration = .milliseconds(500)
  ) async -> Copied {
    let began = ContinuousClock.now
    let selectedLength = FocusedSelection.rangeLength()
    guard CaptureRules.hasSelection(rangeLength: selectedLength) else {
      return recorded(.nothing(.skipped(.nothingSelected)), since: began)
    }
    let pasteboard = NSPasteboard.general
    let saved = snapshot(of: pasteboard)
    let before = pasteboard.changeCount
    postCommandC()

    let clock = ContinuousClock()
    let start = clock.now
    var changes = PasteboardChanges(changeCount: before)
    while !changes.sawCopy(changeCount: pasteboard.changeCount, types: typeNames(of: pasteboard)) {
      if clock.now - start > changeTimeout {
        restoreIfLateCopyArrives(saved, after: changes.seen, hadSelection: selectedLength != nil, since: began)
        // What became of the copy is recorded once the late one has had its time.
        return .nothing(.failed(.copyTimedOut))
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
    return recorded(copied, since: began)
  }

  private static func recorded(_ result: Copied, since start: ContinuousClock.Instant) -> Copied {
    switch result {
    case .secret: Events.record(.selectionCopy, .skipped(.markedSecret), since: start)
    case .nothing(let why): Events.record(.selectionCopy, why, since: start)
    case .clip: Events.record(.selectionCopy, since: start)
    }
    return result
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

  /// Puts the user's clipboard back once. A refusal is only recorded: by then the selection has been read, and another
  /// try could take away what did go back.
  private static func restore(_ saved: PasteboardSnapshot) {
    let pasteboard = NSPasteboard.general
    switch saved.restoreAction(currentTypes: typeNames(of: pasteboard)) {
    case .leave:
      return
    case .clear:
      pasteboard.clearContents()
      Events.record(.clipboardRestore)
    case .write:
      pasteboard.clearContents()
      var refused = 0
      let items = saved.items.map { entries in
        let item = NSPasteboardItem()
        for entry in entries where !item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.type)) { refused += 1 }
        return item
      }
      if !items[0].setData(Data(), forType: NSPasteboard.PasteboardType(PasteboardPolicy.restoredType)) { refused += 1 }
      if !pasteboard.writeObjects(items) {
        Events.record(.clipboardRestore, .failed(.clipboardRefused))
      } else if refused > 0 {
        Events.record(.clipboardRestore, .failed(.clipboardIncomplete), count: refused)
      } else {
        Events.record(.clipboardRestore)
      }
    }
  }

  /// A slow app can answer Cmd+C after we gave up. Put the user's clipboard back only if the pasteboard still holds
  /// exactly what that late copy wrote. Anything that wrote since, such as the user's own Cmd+C, is left alone.
  ///
  /// `hadSelection` and `since` are for the event log: an app that reported no selection range and never copied most
  /// likely had nothing selected, and any other copy that missed its time failed.
  private static func restoreIfLateCopyArrives(
    _ saved: PasteboardSnapshot, after before: Int, hadSelection: Bool, since began: ContinuousClock.Instant
  ) {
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
      let hadNothing = arrived == nil && !hadSelection
      Events.record(.selectionCopy, hadNothing ? .skipped(.nothingSelected) : .failed(.copyTimedOut), since: began)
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

/// The app Ask reads a selection from, taken as the double tap is accepted. Once the user does anything that could copy something else, what reaches the
/// clipboard may be theirs, so it is neither quoted nor replaced.
@MainActor
struct AskSource {
  static var possibleCopies = 0
  private let app = NSWorkspace.shared.frontmostApplication
  private let copiesBefore = possibleCopies

  var name: String? { app?.localizedName }
  private var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

  /// Ask comes to the front once it opens, and a late copy still counts then.
  var isUndisturbed: Bool {
    Self.possibleCopies == copiesBefore && !CaptureGate.isSecureInputOn
      && (front == nil || front == app?.processIdentifier || front == getpid())
  }

  /// Command-C goes to whatever app is in front.
  var wouldGetCommandC: Bool { app != nil && front == app?.processIdentifier && isUndisturbed }
}

/// What one look at the clipboard found.
private struct Look: Equatable, Sendable {
  var changeCount: Int
  var types: [String]
  var plain: String?
  var html: String?
  var webData: Data?

  var isSecret: Bool { PasteboardPolicy.holdsSecret(types) }
  var isRestore: Bool { types.contains(PasteboardPolicy.restoredType) }
}

/// Ask's Command-C to one app, and the clipboard to put back once that app has answered.
@MainActor
private struct AskCopy {
  let focused: FocusedText
  let source: AskSource
  var saved = PasteboardSnapshot(itemTypes: []) { _, _ in nil }
  var savedCount = 0
  var seen = 0
  /// Something was copied, and it was not the selection.
  var sawOther = false
  /// Some apps add HTML to their own plain text without another change of ownership.
  var pendingTypes: [String]?
}

extension SelectionClipboard {
  private static var askLate: Task<Copied, Never>?

  /// Ends the wait for a late copy that an earlier Ask left behind. A capture's wait is not Ask's to end.
  static func endLateAsk() async {
    guard let askLate else { return }
    askLate.cancel()
    _ = await askLate.value
  }

  /// Copies the selection for the Ask panel. macOS does not say which app wrote to the clipboard, so a copy that does not
  /// match the text the app reported as selected is neither quoted nor replaced, and the wait goes on. nil when `source`
  /// is no longer there to copy from, and then no Command-C has been sent.
  static func copyForAsk(from source: AskSource) async -> (now: Copied, late: Task<Copied, Never>?)? {
    let began = ContinuousClock.now
    guard source.wouldGetCommandC else { return nil }
    let focused = FocusedSelection.text()
    var copy = AskCopy(focused: focused, source: source)
    var isKept = false
    for _ in 0..<3 where !isKept {
      guard source.wouldGetCommandC else { return nil }
      if focused.mayHaveSelection { keepClipboard(for: &copy) }
      // Asking the app and the clipboard holds up the main thread, which hears of another app in front, or of a key,
      // only when it next runs.
      try? await Task.sleep(for: .milliseconds(8))
      guard source.wouldGetCommandC else { return nil }
      isKept = !focused.mayHaveSelection || NSPasteboard.general.changeCount == copy.seen
    }
    guard isKept, focused.mayHaveSelection else {
      return (recorded(.nothing(.skipped(isKept ? .nothingSelected : .busy)), since: began), nil)
    }
    postCommandC()
    let clock = ContinuousClock()
    if let copied = await answer(to: &copy, until: clock.now + .seconds(1), unchangedFor: .milliseconds(50), isLate: false) {
      return (recorded(copied, since: began), nil)
    }
    guard copy.source.isUndisturbed else {
      return (recorded(.nothing(.skipped(.userMovedOn)), since: began), nil)
    }

    isWatchingForLateCopy = true
    let late = Task { @MainActor [copy] in
      var copy = copy
      let copied = await answer(to: &copy, until: clock.now + .milliseconds(1500), unchangedFor: .milliseconds(150), isLate: true)
      isWatchingForLateCopy = false
      askLate = nil
      if let copied { return recorded(copied, since: began) }
      let outcome: Outcome
      if Task.isCancelled { outcome = .skipped(.cancelled) }
      else if !copy.source.isUndisturbed { outcome = .skipped(.userMovedOn) }
      else if focused.reportsSelection { outcome = .failed(copy.sawOther ? .copyMismatched : .copyTimedOut) }
      else { outcome = .skipped(.nothingSelected) }
      return recorded(.nothing(outcome), since: began)
    }
    askLate = late
    return (.nothing(.skipped(.busy)), late)
  }

  /// The app's answer with the clipboard put back, or nil when none came. A copy is judged once it has not changed for
  /// `pause`, because some apps add the mark of a secret just after the text. The clipboard may never come to rest, so
  /// this ends half a second after `end` at the latest.
  private static func answer(
    to copy: inout AskCopy, until end: ContinuousClock.Instant, unchangedFor pause: Duration, isLate: Bool
  ) async -> Copied? {
    let pasteboard = NSPasteboard.general
    let clock = ContinuousClock()
    let reported = copy.focused.selected
    var arrived: (look: Look, answer: CopiedSelection.Answer?, at: ContinuousClock.Instant)?
    while copy.source.isUndisturbed, !Task.isCancelled, clock.now < (arrived == nil ? end : end + .milliseconds(500)) {
      // A clipboard owner can add a secret mark without changing the count. Once seen, it rules
      // out the whole saved copy, even if the selection arrives after the Ask panel opens.
      if !copy.saved.items.isEmpty, pasteboard.changeCount == copy.savedCount,
         PasteboardPolicy.holdsSecret(typeNames(of: pasteboard)), pasteboard.changeCount == copy.savedCount {
        copy.saved.items.removeAll()
      }
      let isDue = arrived.map { clock.now - $0.at >= ($0.look.plain != nil || $0.look.isSecret ? pause : .milliseconds(500)) } ?? false
      // An app that empties the clipboard before it writes does not change the count again, so an empty one is not seen.
      let seenTypes = arrived?.look.types ?? copy.pendingTypes
      let addedType = seenTypes.map { $0 != typeNames(of: pasteboard) } ?? false
      if isDue || addedType || pasteboard.changeCount != copy.seen, let look = look(readsSecrets: reported != nil), !look.types.isEmpty {
        if let known = arrived, known.look == look {
          if let answer = known.answer {
            restore(copy.saved)
            return contents(of: look, answer: answer, from: copy.focused)
          }
          if look.isSecret { return .nothing(.skipped(.markedSecret)) }
          arrived = nil
        } else if look.isRestore {
          (arrived, copy.seen) = (nil, look.changeCount)
        } else {
          let isSecondCopy = arrived.map { $0.look.plain != nil && $0.look.plain != look.plain } ?? false
          if isSecondCopy, !isLate, reported == nil, !look.isSecret { return .nothing(.skipped(.busy)) }
          let received = clock.now
          guard pasteboard.changeCount == look.changeCount else { continue }
          copy.seen = look.changeCount
          copy.pendingTypes = nil

          let answer: CopiedSelection.Answer?
          switch await compare(look, from: copy.source, reported: reported, isLate: isLate, until: end + .milliseconds(500)) {
          case .movedOn: return .nothing(.skipped(Task.isCancelled ? .cancelled : .userMovedOn))
          case .marked:
            // Read the marked item again. Only a confirmed copy may be removed from the clipboard.
            arrived = (look, nil, received)
            continue
          case .checked(let value): answer = value
          }
          if answer == nil, reported != nil {
            copy.sawOther = true
            // Track added types, never the other writer's data. A secret mark can arrive just before
            // another owner replaces it, even after a second read. Only restore the pre-Ask snapshot.
            if !look.isSecret { copy.pendingTypes = look.types }
          }
          arrived = (look, answer, received)
        }
      }
      try? await Task.sleep(for: .milliseconds(8))
    }
    return nil
  }

  private enum Comparison {
    case checked(CopiedSelection.Answer?)
    case marked
    case movedOn
  }

  /// A brief switch to secure input during a long comparison is enough to abandon this copy.
  private static func compare(
    _ look: Look, from source: AskSource, reported: String?, isLate: Bool, until end: ContinuousClock.Instant
  ) async -> Comparison {
    let board = NSPasteboard.general
    let parser = Task.detached(priority: .userInitiated) {
      CopiedSelection.answer(plain: look.plain, html: look.html, webData: look.webData, reported: reported, isLate: isLate)
    }
    var result: Comparison?
    let delivery = Task { @MainActor in result = .checked(await parser.value) }
    defer { parser.cancel(); delivery.cancel() }
    while source.isUndisturbed, !Task.isCancelled {
      if !look.isSecret, board.changeCount == look.changeCount, PasteboardPolicy.holdsSecret(typeNames(of: board)) { return .marked }
      if let result { return result }
      if ContinuousClock.now >= end { return .checked(nil) }
      try? await Task.sleep(for: .milliseconds(8))
    }
    return .movedOn
  }

  /// Keeps what is on the clipboard now as what to put back. A write that lands meanwhile is kept instead.
  private static func keepClipboard(for copy: inout AskCopy) {
    let pasteboard = NSPasteboard.general
    for _ in 0..<3 {
      let count = pasteboard.changeCount
      copy.saved = snapshot(of: pasteboard)
      copy.savedCount = count
      copy.seen = count
      if pasteboard.changeCount == count { return }
    }
  }

  /// What the clipboard holds, or nil when something wrote to it meanwhile. A secret's text is read only to compare it
  /// with the text the app reported.
  private static func look(readsSecrets: Bool) -> Look? {
    let pasteboard = NSPasteboard.general
    var look = Look(changeCount: pasteboard.changeCount, types: typeNames(of: pasteboard))
    if !look.isSecret || readsSecrets { look.plain = pasteboard.string(forType: .string) }
    if !look.isSecret {
      if pasteboard.pasteboardItems?.count == 1 { look.html = pasteboard.string(forType: .html) }
      look.webData = pasteboard.data(forType: NSPasteboard.PasteboardType(CopiedSelection.webDataType))
    }
    return pasteboard.changeCount == look.changeCount ? look : nil
  }

  private static func contents(of look: Look, answer: CopiedSelection.Answer, from focused: FocusedText) -> Copied {
    guard !look.isSecret else { return .secret }
    guard !CopiedSelection.isCaretLine(plain: look.plain, webData: look.webData, fromStandIn: focused.isStandIn) else { return .nothing(.skipped(.nothingSelected)) }
    switch answer {
    case .original: return .clip(Clip(html: look.html, plain: look.plain))
    case .text(let text): return .clip(Clip(html: nil, plain: text))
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
  /// The last try to make the tap failed. The trust poll tries every second, and only the first failure is an event.
  private var reportedFailure = false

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
      if !reportedFailure { Events.record(.keyTap, .failed(.tapCreateFailed)) }
      reportedFailure = true
      return false
    }
    let source = CFMachPortCreateRunLoopSource(nil, port, 0)
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    self.port = port
    Diagnostics.status("tap created enabled=\(CGEvent.tapIsEnabled(tap: port))")
    Events.record(.keyTap, CGEvent.tapIsEnabled(tap: port) ? .ok : .failed(.tapCreateFailed))
    return true
  }

  /// `timestamp` is when the key moved, in uptime nanoseconds. The callback can run late when the main
  /// thread is busy, so timing by delivery would distort holds and gaps.
  fileprivate func receive(_ type: CGEventType, keyCode: Int64, flags: CGEventFlags, timestamp: CGEventTimestamp, isOwn: Bool) {
    let isClick = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type)
    if !isOwn, isClick || type == .keyDown && flags.contains(.maskCommand) { AskSource.possibleCopies += 1 }
    let now = timestamp > 0 ? TimeInterval(timestamp) / 1e9 : ProcessInfo.processInfo.systemUptime
    let gesture: KeyGesture?
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      if let port { CGEvent.tapEnable(tap: port, enable: true) }
      Diagnostics.input.error(
        "tap disabled by \(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public), re-enabled=\(self.port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false, privacy: .public)"
      )
      Events.record(.keyTap, .failed(type == .tapDisabledByTimeout ? .tapDisabledByTimeout : .tapDisabledByUserInput))
      return
    case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
      gesture = gestures.otherInput(at: now)
    case .flagsChanged:
      Diagnostics.input.debug(
        "flagsChanged keyCode=\(keyCode, privacy: .private) flags=0x\(String(flags.rawValue, radix: 16), privacy: .private) t=\(timestamp, privacy: .public)"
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
    let isOwn = event.getIntegerValueField(.eventSourceUnixProcessID) == getpid()
    MainActor.assumeIsolated { tap.receive(type, keyCode: keyCode, flags: flags, timestamp: timestamp, isOwn: isOwn) }
  }
  return Unmanaged.passUnretained(event)
}
