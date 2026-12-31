import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit
import ImageIO

setvbuf(stdout, nil, _IOLBF, 0)

/// The clipboard, or a private pasteboard of that name for `scripts/check-clipboard-restore.sh`.
func pasteboard(_ name: String?) -> NSPasteboard { name.map { NSPasteboard(name: NSPasteboard.Name($0)) } ?? .general }

func snapshotClipboard(to path: String, from pasteboard: NSPasteboard = .general) throws {
  let items = pasteboard.pasteboardItems ?? []
  let plist: [[String: Data]] = items.map { item in
    Dictionary(
      uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } })
  }
  try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    .write(to: URL(fileURLWithPath: path))
}

/// False when the snapshot cannot be read or written back, so a script keeps the snapshot rather than deleting it.
func restoreClipboard(from path: String, to pasteboard: NSPasteboard = .general) -> Bool {
  guard let data = FileManager.default.contents(atPath: path),
    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Data]]
  else { return false }
  pasteboard.clearContents()
  let items = plist.map { entry -> NSPasteboardItem in
    let item = NSPasteboardItem()
    for (type, bytes) in entry { item.setData(bytes, forType: NSPasteboard.PasteboardType(type)) }
    return item
  }
  return items.isEmpty || pasteboard.writeObjects(items)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "snapshot-clipboard" where (2...3).contains(arguments.count):
  do { try snapshotClipboard(to: arguments[1], from: pasteboard(arguments.dropFirst(2).first)) } catch {
    print("FAIL: clipboard snapshot: \(error)")
    exit(1)
  }
  exit(0)
case "restore-clipboard" where (2...3).contains(arguments.count):
  exit(restoreClipboard(from: arguments[1], to: pasteboard(arguments.dropFirst(2).first)) ? 0 : 1)
case "snapshot-input-source" where arguments.count == 2:
  let id = TISGetInputSourceProperty(TISCopyCurrentKeyboardInputSource().takeRetainedValue(), kTISPropertyInputSourceID)
    .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
  // A run that cannot remember the owner's input source cannot put it back, so it does not start.
  guard !id.isEmpty, (try? id.write(toFile: arguments[1], atomically: true, encoding: .utf8)) != nil else {
    print("FAIL: could not keep the input source in \(arguments[1])")
    exit(1)
  }
  exit(0)
case "restore-input-source" where arguments.count == 2:
  guard let id = try? String(contentsOfFile: arguments[1], encoding: .utf8), !id.isEmpty,
    let source = (TISCreateInputSourceList([kTISPropertyInputSourceID: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource])?.first,
    TISSelectInputSource(source) == noErr
  else {
    print("FAIL: the input source in \(arguments[1]) was not put back")
    exit(1)
  }
  exit(0)
case "doctor" where arguments.count == 1:
  // Read only: what an on-screen run needs from this session, one line each, for scripts/doctor.sh.
  for check in sessionChecks() { print("\(check.ok ? "OK" : "FAIL") \(check.name) (\(check.detail))") }
  // The scenarios type through ABC, switching to it when it is enabled; U.S. already selected types the same letters.
  let id = { (source: TISInputSource) in
    TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
  }
  let current = id(TISCopyCurrentKeyboardInputSource().takeRetainedValue())
  let abcEnabled = (TISCreateInputSourceList([kTISPropertyInputSourceID: "com.apple.keylayout.ABC"] as CFDictionary, false)?
    .takeRetainedValue() as? [TISInputSource])?.isEmpty == false
  let typing = ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(current) || abcEnabled
  print("\(typing ? "OK" : "FAIL") the run can type through ABC or U.S. (current \(current), ABC enabled \(abcEnabled))")
  exit(0)
case "run" where arguments.count == 3 && pid_t(arguments[2]) != nil, "run-quit" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-attach" where arguments.count == 3 && pid_t(arguments[2]) != nil, "run-plus" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-draw" where arguments.count == 3 && pid_t(arguments[2]) != nil, "run-dragout" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-dragdemo" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-trash" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-cardlab" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-ask" where arguments.count == 3 && pid_t(arguments[2]) != nil, "run-ask-nokey" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-ask-keychain" where arguments.count == 3 && pid_t(arguments[2]) != nil, "run-menu" where arguments.count == 3 && pid_t(arguments[2]) != nil,
  "run-refuse" where arguments.count == 3 && pid_t(arguments[2]) != nil:
  break
default:
  print("usage: e2e-panel-helper doctor | snapshot-clipboard FILE [PASTEBOARD] | restore-clipboard FILE [PASTEBOARD] | snapshot-input-source FILE | restore-input-source FILE | run|run-quit|run-attach|run-plus|run-draw|run-dragout|run-trash|run-ask|run-ask-nokey|run-ask-keychain|run-menu|run-refuse NOTES_FILE MEMO_PID")
  exit(2)
}

let notesPath = arguments[1]
let memoPID = pid_t(arguments[2])!
let axApp = AXUIElementCreateApplication(memoPID)

var outcomes: [(name: String, ok: Bool)] = []
var restorePointer: CGPoint?
/// The owner's input source while a step types through ABC, so the run puts it back however it ends.
var ownInputSource: TISInputSource?
var previousPID: pid_t = 0

func record(_ name: String, _ ok: Bool, _ reason: String) {
  outcomes.append((name, ok))
  print("\(ok ? "PASS" : "FAIL"): \(name) (\(reason))")
}

/// NSWorkspace only refreshes its frontmost app while a run loop spins, so every delay spins one.
func pause(_ seconds: Double) {
  let deadline = Date().addingTimeInterval(seconds)
  repeat {
    if !RunLoop.current.run(mode: .default, before: deadline) {
      Thread.sleep(forTimeInterval: min(0.01, max(0, deadline.timeIntervalSinceNow)))
    }
  } while Date() < deadline
}

func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while Date() < deadline {
    if condition() { return true }
    pause(0.025)
  }
  return condition()
}

@discardableResult
func expect(_ name: String, timeout: Double = 3, _ observe: () -> (ok: Bool, saw: String)) -> Bool {
  var last: (ok: Bool, saw: String) = (false, "nothing observed")
  let ok = wait(timeout) {
    last = observe()
    return last.ok
  }
  record(name, ok, last.saw)
  return ok
}

/// Stops the run when the panel is not key, recording why, since every later step types into the panel.
/// Key status can drop for about 0.1 s while activation finishes after the panel opens, so it gets a second to settle.
func requirePanelKey() {
  guard !wait(1, until: { panelIsKey() }) else { return }
  record("the panel is still the key window before the next step", false, "on screen \(panelBounds() != nil), front pid \(frontmostPID().map(String.init) ?? "none")")
  finish()
}

/// What a step acts on, or the end of the run when it is not on screen, so the step's checks cannot pass by being
/// skipped (the drag-out step, and the attach steps before 2026-11-21).
func require<T>(_ what: String, _ value: T?) -> T {
  guard let value else {
    record("\(what) is on screen", false, "not found")
    finish()
  }
  return value
}

func finish() -> Never {
  if let point = restorePointer { CGWarpMouseCursorPosition(point) }
  restoreInputSource()
  unlockNotesFolder()
  DisableSecureEventInput()
  let failed = outcomes.filter { !$0.ok }
  print("---")
  print("\(outcomes.count - failed.count) passed, \(failed.count) failed")
  exit(failed.isEmpty ? 0 : 1)
}

func bail(_ reason: String) -> Never {
  record("input safety", false, reason)
  if let window = panelWindow() { print("--- panel accessibility tree\n" + axTree(window)) }
  finish()
}

func axTree(_ element: AXUIElement, depth: Int = 0) -> String {
  let label = [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute, "AXIdentifier"]
    .compactMap { attr(element, $0 as String).map { "\($0)" } }.filter { !$0.isEmpty }
  let line = String(repeating: "  ", count: depth) + role(element) + " " + label.joined(separator: " | ")
  return ([line] + children(element).map { axTree($0, depth: depth + 1) }).joined(separator: "\n")
}

struct Item: Equatable {
  var text: String
  var done: Bool
}

struct Sec {
  var title: String?
  var items: [Item]
}

func parseNotes(_ text: String) -> [Sec] {
  var sections = [Sec(title: nil, items: [])]
  var open: (done: Bool, lines: [String])?
  var blanks = 0
  func close() {
    if let note = open {
      sections[sections.count - 1].items.append(Item(text: note.lines.joined(separator: "\n"), done: note.done))
    }
    open = nil
    blanks = 0
  }
  for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
    if line.hasPrefix("## ") {
      close()
      sections.append(Sec(title: String(line.dropFirst(3)), items: []))
    } else if line.hasPrefix("- [ ] ") {
      close()
      open = (false, [String(line.dropFirst(6))])
    } else if line.hasPrefix("- [x] ") {
      close()
      open = (true, [String(line.dropFirst(6))])
    } else if open != nil, line.hasPrefix("  ") {
      open?.lines += Array(repeating: "", count: blanks) + [String(line.dropFirst(2))]
      blanks = 0
    } else if line.isEmpty {
      blanks += 1
    }
  }
  close()
  return sections
}

func readFile() -> String? { try? String(contentsOfFile: notesPath, encoding: .utf8) }

func readSections() -> [Sec]? { readFile().map(parseNotes) }

func describe(_ sections: [Sec]?) -> String {
  guard let sections else { return "notes file unreadable" }
  return sections.filter { !$0.items.isEmpty }.map { section in
    (section.title ?? "-") + ": "
      + section.items.map { ($0.done ? "[x] " : "[ ] ") + $0.text.replacingOccurrences(of: "\n", with: "\\n") }
      .joined(separator: " | ")
  }.joined(separator: " ; ")
}

func items(_ title: String, _ sections: [Sec]?) -> [Item] {
  sections?.first { $0.title == title }?.items ?? []
}

func texts(_ title: String, _ sections: [Sec]?) -> [String] { items(title, sections).map(\.text) }

func expectFile(_ name: String, timeout: Double = 3, _ check: @escaping ([Sec]) -> Bool) {
  expect(name, timeout: timeout) {
    let sections = readSections()
    return (sections.map(check) ?? false, describe(sections))
  }
}

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func elementAttr(_ element: AXUIElement, _ name: String) -> AXUIElement? {
  attr(element, name).map { $0 as! AXUIElement }
}

func children(_ element: AXUIElement) -> [AXUIElement] {
  attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
}

func role(_ element: AXUIElement) -> String { attr(element, kAXRoleAttribute) as? String ?? "" }

func frame(_ element: AXUIElement) -> CGRect? {
  var origin = CGPoint.zero
  var size = CGSize.zero
  guard let position = attr(element, kAXPositionAttribute), let extent = attr(element, kAXSizeAttribute),
    AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size)
  else { return nil }
  return CGRect(origin: origin, size: size)
}

func walk(_ element: AXUIElement, _ visit: (AXUIElement) -> Void) {
  visit(element)
  for child in children(element) { walk(child, visit) }
}

func appIsResponsive() -> Bool {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success
}

/// The drawing window and the Ask panel float at the panel's level too, so they are left out by their own frames.
func panelBounds() -> CGRect? {
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  let drawings = (drawingWindows() + askWindows()).compactMap(frame)
  for window in windows where window[kCGWindowOwnerPID as String] as? Int32 == memoPID {
    guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.floatingWindow)),
      let bounds = window[kCGWindowBounds as String] as? [String: Double]
    else { continue }
    let box = CGRect(x: bounds["X"]!, y: bounds["Y"]!, width: bounds["Width"]!, height: bounds["Height"]!)
    if drawings.contains(where: { abs($0.minX - box.minX) < 2 && abs($0.minY - box.minY) < 2 && abs($0.width - box.width) < 2 && abs($0.height - box.height) < 2 }) { continue }
    return box
  }
  return nil
}

/// The "Copied" HUD is a panel too, so the real one is the window that sits where the floating-level window is.
func panelWindow() -> AXUIElement? {
  guard let bounds = panelBounds() else { return nil }
  let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []
  return windows.first { window in
    guard let box = frame(window) else { return false }
    return abs(box.minX - bounds.minX) < 2 && abs(box.minY - bounds.minY) < 2 && abs(box.width - bounds.width) < 2
      && abs(box.height - bounds.height) < 2
  }
}

func frontmostPID() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

func screenIsLocked() -> Bool {
  (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
}

func panelIsKey() -> Bool {
  guard frontmostPID() == memoPID, panelBounds() != nil, let window = panelWindow(),
    let focused = elementAttr(axApp, kAXFocusedWindowAttribute)
  else { return false }
  return CFEqual(focused, window)
}

enum Field: Equatable, CustomStringConvertible {
  case list, search(String), composer(String), editor(String), unknown

  var description: String {
    switch self {
    case .list: "list"
    case .search(let value): "search \(value.debugDescription)"
    case .composer(let value): "composer \(value.debugDescription)"
    case .editor(let value): "note editor \(value.debugDescription)"
    case .unknown: "unknown"
    }
  }
}

func focusField() -> Field {
  guard let window = panelWindow(), let focused = elementAttr(axApp, kAXFocusedUIElementAttribute) else { return .unknown }
  if CFEqual(focused, window) { return .list }
  guard ["AXTextField", "AXTextArea"].contains(role(focused)) else { return .unknown }
  var fields: [AXUIElement] = []
  walk(window) { if ["AXTextField", "AXTextArea"].contains(role($0)) { fields.append($0) } }
  fields.sort { (frame($0)?.minY ?? 0) < (frame($1)?.minY ?? 0) }
  guard let index = fields.firstIndex(where: { CFEqual($0, focused) }) else { return .unknown }
  let value = attr(focused, kAXValueAttribute) as? String ?? ""
  if index == 0 { return .search(value) }
  return index == fields.count - 1 ? .composer(value) : .editor(value)
}

struct Row {
  var text: String
  var done: Bool
  var frame: CGRect
  var toggle: CGRect
}

let doneIdentifiers: [String: Bool] = ["circle": false, "checkmark.circle.fill": true]

func rows() -> [Row] {
  guard let window = panelWindow() else { return [] }
  var scroll: AXUIElement?
  walk(window) { if scroll == nil, role($0) == "AXScrollArea" { scroll = $0 } }
  guard let scroll else { return [] }
  var found: [Row] = []
  walk(scroll) { card in
    guard
      let button = children(card).first(where: { role($0) == "AXButton" && doneIdentifiers[attr($0, "AXIdentifier") as? String ?? ""] != nil }),
      let id = attr(button, "AXIdentifier") as? String, let done = doneIdentifiers[id], let toggle = frame(button)
    else { return }
    var text: AXUIElement?
    walk(card) { if text == nil, ["AXStaticText", "AXTextField", "AXTextArea"].contains(role($0)) { text = $0 } }
    guard let text, let box = frame(text) else { return }
    found.append(Row(text: attr(text, kAXValueAttribute) as? String ?? "", done: done, frame: box, toggle: toggle))
  }
  return found
}

func rowTexts() -> [String] { rows().map(\.text) }

func doneStates() -> [Bool] {
  guard let window = panelWindow() else { return [] }
  var states: [Bool] = []
  walk(window) { element in
    if role(element) == "AXButton", let id = attr(element, "AXIdentifier") as? String, let done = doneIdentifiers[id] {
      states.append(done)
    }
  }
  return states
}

enum Code {
  static let returnKey: CGKeyCode = 36
  static let space: CGKeyCode = 49
  static let delete: CGKeyCode = 51
  static let escape: CGKeyCode = 53
  static let down: CGKeyCode = 125
  static let up: CGKeyCode = 126
  static let hotkeyM: CGKeyCode = 46
  static let hotkeyK: CGKeyCode = 40
}

var layoutCache: [String: CGKeyCode] = [:]

/// MEMO matches shortcuts on the characters the active layout produces, so find the key that produces `character`.
func keyCode(for character: Character, command: Bool = false) -> CGKeyCode {
  let cacheKey = "\(character)\(command)"
  if let cached = layoutCache[cacheKey] { return cached }
  guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
    let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
  else { bail("no keyboard layout data to find the key for \(character)") }
  let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
  let found: CGKeyCode? = data.withUnsafeBytes { bytes in
    guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
    for code in UInt16(0)..<128 {
      var deadKeys: UInt32 = 0
      var length = 0
      var chars = [UniChar](repeating: 0, count: 4)
      let status = UCKeyTranslate(
        layout, code, UInt16(kUCKeyActionDown), command ? UInt32(cmdKey >> 8) & 0xFF : 0, UInt32(LMGetKbdType()),
        OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
      if status == noErr, length == 1, String(utf16CodeUnits: chars, count: 1) == String(character) { return code }
    }
    return nil
  }
  guard let found else { bail("the active keyboard layout has no key for \(character)") }
  layoutCache[cacheKey] = found
  return found
}

func requireLive() {
  if kill(memoPID, 0) != 0 { bail("MEMO is no longer running") }
  if screenIsLocked() { bail("the screen is locked, so input would reach the login window") }
}

func requireKeyPanel(_ action: String) {
  requireLive()
  guard panelIsKey() || wait(0.6, until: panelIsKey) else {
    bail("refused \(action): the MEMO panel was not the frontmost key window (front pid \(frontmostPID().map(String.init) ?? "none"))")
  }
}

/// Keys go straight to MEMO's process, so even a focus change mid-run cannot route them to another app.
func press(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: String? = nil) {
  requireKeyPanel("key \(code)")
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
    event.flags = flags
    if let text, isDown {
      var units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
    }
    event.postToPid(memoPID)
    pause(0.012)
  }
}

func press(_ character: Character, _ flags: CGEventFlags = []) {
  press(keyCode(for: character, command: flags.contains(.maskCommand)), flags)
}

func type(_ text: String) {
  for character in text {
    let key = Character(character.lowercased())
    press(keyCode(for: key), character.isUppercase ? .maskShift : [], text: String(character))
  }
}

func hotkey(_ code: CGKeyCode = Code.hotkeyM) {
  if screenIsLocked() { bail("refused the panel hotkey: the screen is locked") }
  guard frontmostPID() == previousPID || frontmostPID() == memoPID else {
    bail("refused the panel hotkey: front pid \(frontmostPID().map(String.init) ?? "none") is neither the starting app \(previousPID) nor MEMO")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
    event?.flags = [.maskControl, .maskAlternate]
    event?.post(tap: .cghidEventTap)
    pause(0.03)
  }
}

/// Presses left Shift, then right Shift, then lets go, with the device bits a real keyboard sets, `step` apart.
func bothShifts(step: TimeInterval = 0.04) {
  if screenIsLocked() { bail("refused both Shifts: the screen is locked") }
  guard frontmostPID() == previousPID || frontmostPID() == memoPID else {
    bail("refused both Shifts: front pid \(frontmostPID().map(String.init) ?? "none") is neither the starting app \(previousPID) nor MEMO")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for (code, device) in [(CGKeyCode(56), UInt64(0x2)), (60, 0x6), (56, 0x4), (60, 0)] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: device != 0)
    event?.type = .flagsChanged
    event?.flags = device == 0 ? [] : CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | device)
    event?.post(tap: .cghidEventTap)
    pause(step)
  }
}

func topWindow(at point: CGPoint, ignoring ignored: pid_t? = nil) -> [String: Any]? {
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  return windows.first { window in
    guard let bounds = window[kCGWindowBounds as String] as? [String: Double] else { return false }
    return CGRect(x: bounds["X"]!, y: bounds["Y"]!, width: bounds["Width"]!, height: bounds["Height"]!).contains(point)
      && window[kCGWindowAlpha as String] as? Double ?? 1 > 0 && window[kCGWindowOwnerPID as String] as? pid_t != ignored
  }
}

/// Asks accessibility what a click at `point` would land on, since window lists include transparent overlays such as the Dock's.
func topWindowOwner(at point: CGPoint) -> pid_t? {
  var element: AXUIElement?
  guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
    let element
  else {
    // Accessibility does not list an accessory app's borderless panels, such as a drop lab's zones. The Dock's own
    // icons answer through accessibility, so here the Dock can only be its transparent window over the whole screen,
    // which a GitHub runner's window list puts above the lab (2026-11-26).
    let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    return topWindow(at: point, ignoring: dock)?[kCGWindowOwnerPID as String] as? pid_t
  }
  var pid: pid_t = 0
  return AXUIElementGetPid(element, &pid) == .success ? pid : nil
}

func click(_ point: CGPoint, _ flags: CGEventFlags = [], count: Int = 1) {
  requireKeyPanel("click")
  guard let bounds = panelBounds(), bounds.contains(point) else { bail("refused click at \(point): outside the panel") }
  guard topWindowOwner(at: point) == memoPID else { bail("refused click at \(point): \(topWindowOwner(at: point).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "?") owns that point, top window \(topWindow(at: point).map { "\($0[kCGWindowOwnerName as String] ?? "?") \"\($0[kCGWindowName as String] ?? "")\" layer \($0[kCGWindowLayer as String] ?? "?")" } ?? "?") is on top") }
  let source = CGEventSource(stateID: .hidSystemState)
  CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
    .post(tap: .cghidEventTap)
  pause(0.05)
  for state in 1...count {
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
      event?.flags = flags
      event?.setIntegerValueField(.mouseEventClickState, value: Int64(state))
      event?.post(tap: .cghidEventTap)
      pause(0.03)
    }
  }
}

func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

let sentinel = "memo-e2e-sentinel"

func expectCopy(_ name: String, _ expected: String, flags: CGEventFlags = .maskCommand) {
  let pasteboard = NSPasteboard.general
  pasteboard.clearContents()
  pasteboard.setString(sentinel, forType: .string)
  press("c", flags)
  expect(name) {
    let value = pasteboard.string(forType: .string)
    return (value == expected, "clipboard \(value.map { $0.debugDescription } ?? "nil")")
  }
}

func expectField(_ name: String, _ matches: @escaping (Field) -> Bool) {
  expect(name) {
    let field = focusField()
    return (matches(field), "focus is \(field)")
  }
}

func expectRows(_ name: String, _ matches: @escaping ([String]) -> Bool) {
  expect(name) {
    let texts = rowTexts()
    return (matches(texts), "panel shows \(texts)")
  }
}

func row(_ text: String) -> Row? { rows().first { $0.text == text } }

func rowFrame(_ text: String) -> CGRect {
  var found: Row?
  _ = wait(2) {
    found = row(text)
    return found != nil
  }
  guard let found else { bail("the panel shows no note \(text.debugDescription) to click") }
  return found.frame
}

func backToList() {
  for _ in 0..<3 {
    switch focusField() {
    case .search, .composer, .editor: press(Code.escape)
    default: return
    }
    _ = wait(1) { focusField() == .list }
  }
}

func openWithHotkey() -> Bool {
  if panelIsKey() { return true }
  for _ in 0..<4 {
    if panelBounds() == nil { hotkey() }
    if wait(1.5, until: { panelIsKey() }) { return true }
    if panelBounds() != nil { return false }
  }
  return false
}

func chooseFromPanelMenu(_ title: String) -> Bool {
  var button: AXUIElement?
  if let window = panelWindow() { walk(window) { if button == nil, role($0) == "AXMenuButton" { button = $0 } } }
  guard let button else { return false }
  func findItem() -> AXUIElement? {
    var item: AXUIElement?
    walk(axApp) { if item == nil, role($0) == "AXMenuItem", attr($0, kAXTitleAttribute) as? String == title { item = $0 } }
    return item
  }
  _ = AXUIElementPerformAction(button, kAXPressAction as CFString)
  if !wait(1, until: { findItem() != nil }), let box = frame(button) {
    click(center(box))
    _ = wait(1.5) { findItem() != nil }
  }
  guard let item = findItem() else { return false }
  return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
}

func processGone(_ pid: pid_t) -> Bool {
  if kill(pid, 0) != 0 { return true }
  var info = kinfo_proc()
  var size = MemoryLayout<kinfo_proc>.stride
  var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
  guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return true }
  return info.kp_proc.p_stat == SZOMB
}

/// What this login session must offer before synthetic input is sent. Shared by `preflight` and `doctor`.
func sessionChecks() -> [(name: String, ok: Bool, detail: String)] {
  let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
  let front = frontmostPID().flatMap(NSRunningApplication.init(processIdentifier:))
  let usable = front.map { $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.loginwindow" } ?? false
  return [
    ("Accessibility is trusted for this shell", AXIsProcessTrusted(), "AXIsProcessTrusted"),
    ("the screen is unlocked", !screenIsLocked(), "CGSSessionScreenIsLocked \(screenIsLocked())"),
    ("the display is awake", !asleep, "main display asleep \(asleep)"),
    ("a regular app is frontmost to hand focus back to", usable, "front app \(front?.bundleIdentifier ?? "none")"),
  ]
}

func preflight() {
  restorePointer = CGEvent(source: nil)?.location

  for check in sessionChecks() {
    record(check.name, check.ok, check.detail)
    guard check.ok else { finish() }
  }
  let rivals = NSWorkspace.shared.runningApplications.filter {
    ($0.localizedName == "MEMO" || $0.bundleIdentifier == "io.github.ikusaba-tohki-0415.memo") && $0.processIdentifier != memoPID
  }
  record("no other MEMO instance holds the panel hotkey", rivals.isEmpty, "other pids \(rivals.map(\.processIdentifier))")
  guard rivals.isEmpty, kill(memoPID, 0) == 0, let starting = frontmostPID() else { finish() }
  previousPID = starting
  guard wait(10, until: appIsResponsive) else { bail("MEMO never answered Accessibility requests") }
  record("panel stays hidden at launch with an existing notes file", !wait(0.6) { panelBounds() != nil }, "panel on screen: \(panelBounds() != nil)")

  record("hotkey opens the panel and it becomes the key window", openWithHotkey(), "front pid \(frontmostPID().map(String.init) ?? "none"), key \(panelIsKey())")
  requirePanelKey()
  expectField("the panel opens with the caret in the composer") { $0 == .composer("") }
  // Every scenario starts from the list.
  press(Code.escape)
  expectField("Escape in the composer gives the list the keyboard") { $0 == .list }
}

func scenario() {
  preflight()

  bothShifts()
  record("both Shift keys together hide the open panel", wait(1.5) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
  bothShifts()
  record("both Shift keys together open the panel as the key window", wait(1.5) { panelIsKey() }, "key \(panelIsKey()), on screen \(panelBounds() != nil), front pid \(frontmostPID().map(String.init) ?? "none"), MEMO's focused window is the panel \(panelWindow().map { window in elementAttr(axApp, kAXFocusedWindowAttribute).map { CFEqual($0, window) } ?? false } ?? false)")
  requirePanelKey()
  expectField("the panel opened with both Shift keys has the caret in the composer") { $0 == .composer("") }
  press(Code.escape)
  // Hidden and shown again at once: the focus handed back on hide lands after the show.
  bothShifts()
  pause(0.05)
  bothShifts()
  let quicklyKey = wait(2.5) { panelIsKey() }
  pause(1)
  record("both Shifts twice in quick succession leave the panel open as the key window, still after a second", quicklyKey && panelIsKey(), "key \(panelIsKey()), on screen \(panelBounds() != nil), front pid \(frontmostPID().map(String.init) ?? "none")")
  requirePanelKey()
  // Faster still: a hide and a show whose first keys are 100, 75 and 50 ms apart, as a quick double press would be.
  for gap in [0.1, 0.075, 0.05] {
    bothShifts(step: gap / 4)
    bothShifts(step: gap / 4)
    let key = wait(2.5) { panelIsKey() }
    pause(1)
    record("both Shifts twice \(Int(gap * 1000)) ms apart leave the panel open as the key window, still after a second", key && panelIsKey(), "key \(panelIsKey()), on screen \(panelBounds() != nil), front pid \(frontmostPID().map(String.init) ?? "none")")
    requirePanelKey()
  }
  press(Code.escape)

  type("first typed note")
  expectField("typing in the list moves to the composer and keeps every key in order") { $0 == .composer("first typed note") }
  press(Code.returnKey)
  expectFile("Return in the composer saves the note at the end of the last section") {
    texts("Beta", $0) == ["beta one", "first typed note"]
  }
  expectField("the composer is empty after saving") { $0 == .composer("") }
  type("line a")
  press(Code.returnKey, .maskShift)
  type("line b")
  press(Code.returnKey)
  expectFile("Shift+Return breaks the line and Return saves one multi-line note") {
    texts("Beta", $0) == ["beta one", "first typed note", "line a\nline b"]
  }

  press(Code.escape)
  expectField("Escape in the composer returns to the list") { $0 == .list }
  record("Escape in the composer keeps the panel open", panelIsKey(), "panel key \(panelIsKey())")

  press(Code.up)
  expectCopy("Up selects the previous note", "first typed note")
  press(Code.down)
  expectCopy("Down selects the next note", "line a\nline b")
  for _ in 0..<4 { press(Code.up) }
  expectCopy("four Ups walk back across the section header to alpha two", "alpha two")

  press(Code.space)
  expectFile("Space marks the selected note done in the file") {
    items("Alpha", $0).map(\.done) == [false, true, false] && !($0.flatMap(\.items).contains { $0.done && $0.text != "alpha two" })
  }
  record("the panel shows the note done", wait(2) { doneStates().filter { $0 }.count == 1 }, "done toggles \(doneStates())")
  press(Code.space)
  expectFile("Space again marks it not done") { items("Alpha", $0).map(\.done) == [false, false, false] }

  press(Code.returnKey)
  expectField("Return edits the selected note with its text in the field") { $0 == .editor("alpha two") }
  press("a", .maskCommand)
  type("alpha two edited")
  expectField("typing replaces the note text in the editor") { $0 == .editor("alpha two edited") }
  press(Code.returnKey)
  expectFile("Return commits the edit to the file") { texts("Alpha", $0) == ["alpha one", "alpha two edited", "alpha three"] }
  expectField("Return in the editor hands focus back to the list") { $0 == .list }
  press(Code.returnKey)
  expectField("a second edit of the same note opens the editor again") { $0 == .editor("alpha two edited") }
  press(Code.returnKey)
  expectField("Return without changes hands focus back to the list") { $0 == .list }

  expectCopy("Cmd+C copies the selected note", "alpha two edited")
  expectCopy("Shift+Cmd+C copies the selection as a Markdown list", "- alpha two edited", flags: [.maskCommand, .maskShift])

  press(Code.down, .maskShift)
  expectCopy("Shift+Down extends the selection", "alpha two edited\n\nalpha three")
  press("m", [.maskCommand, .maskShift])
  expectFile("Shift+Cmd+M merges the selected notes into the first one") {
    texts("Alpha", $0) == ["alpha one", "alpha two edited\n\nalpha three"]
  }

  press(Code.delete)
  expectFile("Delete removes the selected note") { texts("Alpha", $0) == ["alpha one"] }
  press("z", .maskCommand)
  expectFile("Cmd+Z brings the deleted note back") { texts("Alpha", $0) == ["alpha one", "alpha two edited\n\nalpha three"] }
  press("z", [.maskCommand, .maskShift])
  expectFile("Shift+Cmd+Z deletes it again") { texts("Alpha", $0) == ["alpha one"] }
  press("z", .maskCommand)
  press("z", .maskCommand)
  expectFile("two Cmd+Z walk back through the delete and the merge") {
    texts("Alpha", $0) == ["alpha one", "alpha two edited", "alpha three"]
  }

  click(center(rowFrame("alpha one")))
  expectCopy("clicking a note selects it", "alpha one")
  click(center(rowFrame("alpha three")), .maskCommand)
  expectCopy("Cmd-click adds a note to the selection", "alpha one\n\nalpha three")
  click(center(rowFrame("beta one")), .maskShift)
  expectCopy("Shift-click extends the selection to the clicked note", "alpha one\n\nalpha three\n\nbeta one")
  click(center(rowFrame("alpha one")))
  pause(NSEvent.doubleClickInterval + 0.15)
  if let toggle = row("alpha one")?.toggle { click(center(toggle)) }
  expectFile("clicking the circle marks the note done") { items("Alpha", $0).first?.done == true }
  pause(NSEvent.doubleClickInterval + 0.15)
  if let toggle = row("alpha one")?.toggle { click(center(toggle)) }
  expectFile("clicking the circle again marks it not done") { items("Alpha", $0).first?.done == false }
  click(center(rowFrame("beta one")), count: 2)
  expectField("double-clicking a note edits it") { $0 == .editor("beta one") }
  press(Code.escape)
  expectField("Escape leaves the note editor for the list") { $0 == .list }
  record("Escape in the note editor keeps the panel open", panelIsKey(), "panel key \(panelIsKey())")

  press("f", .maskCommand)
  expectField("Cmd+F focuses the search field") { $0 == .search("") }
  type("beta")
  expectRows("typing in search filters the list to matching notes") { $0 == ["beta one"] }
  type("zzz")
  expectRows("a query with no match leaves no notes") { $0.isEmpty }
  press(Code.escape)
  expectField("Escape in search returns to the list") { $0 == .list }
  expectRows("Escape in search clears the query and shows every note") { $0.count == 6 }

  clickingTheListTakesTheKeyboard()

  press(Code.escape)
  record("Escape closes the panel", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
  record("focus returns to the app that was frontmost before", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")

  record("hotkey reopens the panel", openWithHotkey(), "panel key \(panelIsKey())")
  requirePanelKey()
  press(Code.escape)

  if let handle = FileHandle(forWritingAtPath: notesPath) {
    handle.seekToEndOfFile()
    handle.write(Data("- [ ] appended in place\n".utf8))
    handle.closeFile()
  }
  expectRows("an in-place append to the notes file shows up in the open panel") { $0.contains("appended in place") }

  if let current = readFile() {
    let rewritten = current.replacingOccurrences(of: "- [ ] alpha one", with: "- [x] alpha one") + "- [ ] replaced atomically\n"
    let staging = notesPath + ".staging"
    try? rewritten.write(toFile: staging, atomically: false, encoding: .utf8)
    _ = rename(staging, notesPath)
  }
  expect("an atomic replace of the notes file, as editors do, reloads in the panel") {
    let all = rows()
    return (all.contains { $0.text == "replaced atomically" } && all.first { $0.text == "alpha one" }?.done == true, "panel shows \(all.map { ($0.done ? "[x] " : "[ ] ") + $0.text })")
  }
  if let handle = FileHandle(forWritingAtPath: notesPath) {
    handle.seekToEndOfFile()
    handle.write(Data("- [ ] appended again\n".utf8))
    handle.closeFile()
  }
  expectRows("the notes file is still watched after an atomic replace") { $0.contains("appended again") }

  press("a", .maskCommand)
  press(Code.space)
  expectFile("an edit after an external reload keeps the external changes") { sections in
    let all = sections.flatMap(\.items)
    let externals = ["appended in place", "replaced atomically", "appended again"]
    return all.count == 9 && all.allSatisfy(\.done) && externals.allSatisfy { text in all.contains { $0.text == text } }
  }

  hotkey()
  record("hotkey closes the open panel", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
  record("focus returns to the previous app after the hotkey closes the panel", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")
  record("hotkey opens the panel a second time", openWithHotkey(), "panel key \(panelIsKey())")
  requirePanelKey()
  press(Code.escape)

  var caught = false
  var expectedDone = false
  for _ in 0..<5 where !caught {
    guard let before = readFile() else { break }
    let target = !parseNotes(before).flatMap(\.items).allSatisfy(\.done)
    press(Code.space)
    let shown = wait(3) {
      let states = doneStates()
      return !states.isEmpty && states.allSatisfy { $0 == target }
    }
    guard shown else { break }
    if readFile() == before {
      caught = true
      expectedDone = target
      _ = kill(memoPID, SIGTERM)
    }
  }
  record("an edit was observed in the panel before its debounced save reached the file", caught, caught ? "file still held the old content" : "the save always landed first")
  if caught {
    record("MEMO exits on SIGTERM", wait(3) { processGone(memoPID) }, "pid \(memoPID)")
    expect("SIGTERM right after an edit flushes the pending save") {
      let all = readSections()?.flatMap(\.items) ?? []
      return (all.count == 9 && all.allSatisfy { $0.done == expectedDone }, describe(readSections()))
    }
  }

  finish()
}

/// The search box and the composer, by their place in the panel, whichever has the keyboard.
func fieldValues() -> (search: String, composer: String)? {
  guard let window = panelWindow() else { return nil }
  var fields: [AXUIElement] = []
  walk(window) { if ["AXTextField", "AXTextArea"].contains(role($0)) { fields.append($0) } }
  fields.sort { (frame($0)?.minY ?? 0) < (frame($1)?.minY ?? 0) }
  guard let first = fields.first, let last = fields.last, fields.count >= 2 else { return nil }
  return (attr(first, kAXValueAttribute) as? String ?? "", attr(last, kAXValueAttribute) as? String ?? "")
}

/// A point in the list below the last card, where nothing but the list's own background is.
func emptyListPoint() -> CGPoint? {
  guard let list = listFrame(), let last = rows().last, last.frame.maxY + 40 < list.maxY else { return nil }
  return CGPoint(x: list.midX, y: list.maxY - 16)
}

/// With a text field holding the keyboard, a click on a card, a section header or the list's empty space hands the keyboard
/// to the list: arrow keys then move the selection, typing starts a note instead of reaching the field, and what was
/// already typed in the field stays.
func clickingTheListTakesTheKeyboard() {
  press("f", .maskCommand)
  type("alpha")
  expectRows("search narrows the list to the alpha notes") { $0 == ["alpha one", "alpha two edited", "alpha three"] }
  click(center(rowFrame("alpha two edited")))
  expectField("a click on a card while searching gives the list the keyboard") { $0 == .list }
  press(Code.down)
  expectCopy("then Down moves the selection from the clicked card", "alpha three")
  type("q")
  expectField("then a letter starts a note in the composer") { $0 == .composer("q") }
  record("and the search box keeps its text without the letter", fieldValues()?.search == "alpha", "fields \(fieldValues().map { "\($0)" } ?? "none")")
  expectRows("and the search still narrows the list") { $0 == ["alpha one", "alpha two edited", "alpha three"] }

  // The composer holds "q" now. A click on the empty space, then a header, moves the keyboard off it.
  type("uick")
  guard let empty = emptyListPoint() else {
    return record("the list has empty space below its cards to click", false, "list \(listFrame().map { "\($0)" } ?? "none"), last card \(rows().last.map { "\($0.frame)" } ?? "none")")
  }
  click(empty)
  expectField("a click on the list's empty space while composing gives the list the keyboard") { $0 == .list }
  press(Code.up)
  expectCopy("then Up moves the selection", "alpha two edited")
  type("ly")
  expectField("then typing goes back to the composer after the half-written note, not over it") { $0 == .composer("quickly") }
  click(center(require("the ALPHA header", headerFrame("ALPHA"))))
  expectField("a click on a section header while composing gives the list the keyboard") { $0 == .list }
  record("the composer keeps its draft", fieldValues()?.composer == "quickly", "fields \(fieldValues().map { "\($0)" } ?? "none")")

  // An edit in progress is saved by a click on the empty space.
  pause(NSEvent.doubleClickInterval + 0.15)
  click(center(rowFrame("alpha one")), count: 2)
  expectField("double-clicking a card still edits it after these clicks") { $0 == .editor("alpha one") }
  press(126, .maskCommand) // to the start, so the text is added at the end below regardless of the selection
  press(125, .maskCommand)
  type(" edited")
  if let empty = emptyListPoint() { click(empty) }
  expectField("a click on the empty space ends the edit") { $0 == .list }
  expectFile("and saves it") { texts("Alpha", $0).first == "alpha one edited" }
  press("z", .maskCommand)
  expectFile("Cmd+Z takes the edit back") { texts("Alpha", $0).first == "alpha one" }

  // Leave as the next steps expect: no search, an empty composer, the list focused.
  click(center(composerFrame() ?? .zero))
  press("a", .maskCommand)
  press(Code.delete)
  press(Code.escape)
  press("f", .maskCommand)
  press(Code.escape)
  expectRows("with the search cleared every note shows again") { $0.count == 6 }
  expectField("and the list has the keyboard") { $0 == .list }
}

func headerFrame(_ title: String) -> CGRect? {
  guard let window = panelWindow() else { return nil }
  var found: CGRect?
  walk(window) { if found == nil, role($0) == "AXStaticText", (attr($0, kAXValueAttribute) as? String) == title { found = frame($0) } }
  return found
}

func quitScenario() {
  preflight()

  for title in ["Gamma", "Delta"] {
    record("the panel menu offers New Section", chooseFromPanelMenu("New Section"), "menu item pressed")
    expectField("New Section starts renaming the new section with its title in the field") { $0 == .editor("New Section") }
    press("a", .maskCommand)
    type(title)
    press(Code.returnKey)
    expectFile("renaming the section to \(title) writes its title to the file") { sections in
      sections.contains { $0.title == title } && !sections.contains { $0.title == "New Section" }
    }
    expectField("Return in the section title hands focus back to the list") { $0 == .list }
  }
  expectFile("the file keeps every section in order") { $0.compactMap(\.title) == ["Alpha", "Beta", "Gamma", "Delta"] }

  press(Code.down)
  press(Code.returnKey)
  expectField("Return edits the first note") { $0 == .editor("alpha one") }
  press("a", .maskCommand)
  type("unsaved draft")
  expectField("typing replaces the text in the editor without committing it") { $0 == .editor("unsaved draft") }
  record("the draft is not in the file before Return", texts("Alpha", readSections()).first == "alpha one", describe(readSections()))
  press("q", .maskCommand)
  record("Cmd+Q quits MEMO", wait(3) { processGone(memoPID) }, "pid \(memoPID)")
  expectFile("Cmd+Q with a note edit open keeps the typed text") { texts("Alpha", $0).first == "unsaved draft" }
  finish()
}

// MARK: Attachments

let attachmentsPath = (notesPath as NSString).deletingLastPathComponent + "/attachments"

func attachedFiles() -> [String] {
  ((try? FileManager.default.contentsOfDirectory(atPath: attachmentsPath)) ?? []).sorted()
}

func makePNG(width: Int, height: Int, color: NSColor) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  color.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  NSColor.white.setFill()
  NSRect(x: width / 8, y: height / 3, width: width / 2, height: height / 6).fill()
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

/// A picture on the clipboard the way a screenshot to the clipboard leaves it: PNG and TIFF.
func putPictureOnClipboard(_ png: Data) {
  let pasteboard = NSPasteboard.general
  pasteboard.clearContents()
  pasteboard.setData(png, forType: .png)
  if let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
}

/// A file on the clipboard the way Finder copies it: the file URL, and the file's name as text.
func putFileOnClipboard(_ path: String) {
  let pasteboard = NSPasteboard.general
  pasteboard.clearContents()
  pasteboard.writeObjects([URL(fileURLWithPath: path) as NSURL])
  pasteboard.setString(URL(fileURLWithPath: path).lastPathComponent, forType: .string)
}

struct Tile {
  var label: String
  var frame: CGRect
  var element: AXUIElement
}

/// Every attachment tile in the panel, found by the identifier the app gives them.
func tiles() -> [Tile] {
  guard let window = panelWindow() else { return [] }
  var found: [Tile] = []
  walk(window) { element in
    guard attr(element, "AXIdentifier") as? String == "attachment", let box = frame(element) else { return }
    let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].compactMap { attr(element, $0) as? String }.first { !$0.isEmpty }
    found.append(Tile(label: label ?? "", frame: box, element: element))
  }
  return found
}

func listFrame() -> CGRect? {
  guard let window = panelWindow() else { return nil }
  var scroll: AXUIElement?
  walk(window) { if scroll == nil, role($0) == "AXScrollArea" { scroll = $0 } }
  return scroll.flatMap(frame)
}

/// Tiles on cards are inside the list's accessibility subtree. A card that the growing composer pushes out of view can
/// still overlap the composer on screen, so position cannot tell the two apart.
func cardTiles() -> [Tile] {
  guard let window = panelWindow() else { return [] }
  var scroll: AXUIElement?
  walk(window) { if scroll == nil, role($0) == "AXScrollArea" { scroll = $0 } }
  guard let scroll else { return [] }
  var found: [Tile] = []
  walk(scroll) { element in
    guard attr(element, "AXIdentifier") as? String == "attachment", let box = frame(element) else { return }
    let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].compactMap { attr(element, $0) as? String }.first { !$0.isEmpty }
    found.append(Tile(label: label ?? "", frame: box, element: element))
  }
  return found
}

func composerTiles() -> [Tile] {
  let onCards = cardTiles()
  return tiles().filter { tile in !onCards.contains { CFEqual($0.element, tile.element) } }
}

func expectTiles(_ name: String, cards: Int, composer: Int) {
  expect(name) {
    let (onCards, inComposer) = (cardTiles(), composerTiles())
    return (onCards.count == cards && inComposer.count == composer, "card tiles \(onCards.map(\.label)), composer tiles \(inComposer.map(\.label))")
  }
}

func clipboardFiles() -> [String] {
  let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  return urls.map { $0.resolvingSymlinksInPath().path }
}

/// A note whose files are PNG pictures copies as its text with the picture as image data on the clipboard, which is what a
/// browser takes as text and a picture together, and no file URL.
func expectCopyWithPicture(_ name: String, text: String, picture: Data, flags: CGEventFlags = .maskCommand) {
  let pasteboard = NSPasteboard.general
  pasteboard.clearContents()
  pasteboard.setString(sentinel, forType: .string)
  press("c", flags)
  expect(name) {
    let (value, data, urls) = (pasteboard.string(forType: .string), pasteboard.data(forType: .png), clipboardFiles())
    return (value == text && data == picture && urls.isEmpty, "clipboard text \(value.map { $0.debugDescription } ?? "nil"), picture bytes \(data?.count ?? 0) of \(picture.count), files \(urls)")
  }
}

func expectCopyWithFiles(_ name: String, text: String?, files: [String], flags: CGEventFlags = .maskCommand) {
  let pasteboard = NSPasteboard.general
  pasteboard.clearContents()
  pasteboard.setString(sentinel, forType: .string)
  press("c", flags)
  let wanted = files.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
  expect(name) {
    let (value, urls) = (pasteboard.string(forType: .string), clipboardFiles())
    return (value == text && urls == wanted, "clipboard text \(value.map { $0.debugDescription } ?? "nil"), files \(urls)")
  }
}

/// A small window of the helper's own that a drag can start from, offering one file the way Finder does.
final class DragSource: NSView, NSDraggingSource {
  var payload: NSPasteboardWriting = URL(fileURLWithPath: "/") as NSURL
  /// Set when the pointer is seen over this window, which is how the helper knows a click here will land on it.
  var sawPointer = false

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self))
  }

  override func mouseEntered(with event: NSEvent) { sawPointer = true }
  override func mouseMoved(with event: NSEvent) { sawPointer = true }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {
    let item = NSDraggingItem(pasteboardWriter: payload)
    item.setDraggingFrame(bounds, contents: NSImage(size: bounds.size, flipped: false) { rect in
      NSColor.systemGray.setFill()
      rect.fill()
      return true
    })
    beginDraggingSession(with: [item], event: event, source: self)
  }
}

var dragWindow: NSWindow?

/// The helper has no application loop of its own, so the events of its drag window are taken off the queue here.
func pumpEvents(_ seconds: Double) {
  let deadline = Date().addingTimeInterval(seconds)
  repeat {
    for mode in [RunLoop.Mode.default, .eventTracking] {
      RunLoop.current.run(mode: mode, before: Date().addingTimeInterval(0.004))
      while let event = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: mode, dequeue: true) { NSApp.sendEvent(event) }
    }
  } while Date() < deadline
}

/// Drags `file` from a window of this helper, over the screen, and drops it at `target` in the MEMO panel. The mouse
/// goes down only on the helper's own window, and comes up over the panel, or back over the helper's window if the
/// panel is not what is under the target.
func drag(file: String, to target: CGPoint) -> Bool { drag(URL(fileURLWithPath: file) as NSURL, to: target) }
func drag(text: String, to target: CGPoint) -> Bool { drag(text as NSString, to: target) }

/// A picture dragged out of a web page, the way Chrome offers it: a promise of a JPEG file and the page's URL, with no
/// file URL and no image data. MEMO's own log of the owner's drop on 2026-11-18 asked for exactly public.url and
/// com.apple.pasteboard.promised-file-content-type.
final class BrowserPicture: NSFilePromiseProvider {
  override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
    super.writableTypes(for: pasteboard) + [.URL]
  }
  override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
    type == .URL ? "https://example.com/photos/room.jpg" : super.pasteboardPropertyList(forType: type)
  }
}

final class PromiseWriter: NSObject, NSFilePromiseProviderDelegate {
  let name: String
  let bytes: Data
  private(set) var written: URL?
  init(name: String, bytes: Data) { self.name = name; self.bytes = bytes }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
  func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
    do {
      try bytes.write(to: url)
      written = url
      completionHandler(nil)
    } catch {
      completionHandler(error)
    }
  }
}

var promiseWriters: [PromiseWriter] = []

func drag(browserPicture bytes: Data, named name: String, to target: CGPoint) -> Bool {
  let writer = PromiseWriter(name: name, bytes: bytes)
  promiseWriters.append(writer)
  let ok = drag(BrowserPicture(fileType: "public.jpeg", delegate: writer), to: target)
  // The receiver asks for the file after the drop, on the main queue, so the helper keeps serving it a moment longer.
  pumpEvents(1.5)
  return ok
}

/// A 120 by 80 lossless WebP, pink with a dark band at the top (Pillow). ImageIO reads WebP but cannot write it.
let pinkWebP = Data(base64Encoded: "UklGRjIAAABXRUJQVlA4TCUAAAAvd8ATAA+gIG0DFptod06xfoqg+Q/4GYQEhP+nPZCkiP4nUY4BAA==")!

/// A picture dragged out of a page the way Chrome 157 writes it (tests/probes/drop-lab.swift, 2026-11-18): one item with the
/// picture's bytes under its own type, the page's URL and title, an empty promised file URL and the promised type.
func drag(chromePicture bytes: Data, type: String, to target: CGPoint) -> Bool {
  let item = NSPasteboardItem()
  item.setString("https://www.google.com/imgres?imgurl=https://example.com/sunflower.webp", forType: .URL)
  item.setString("Sunflower", forType: .init("public.url-name"))
  item.setData(bytes, forType: .init(type))
  item.setData(Data(), forType: .init("com.apple.pasteboard.promised-file-url"))
  item.setString(type, forType: .init("com.apple.pasteboard.promised-file-content-type"))
  item.setString("<img src=\"https://example.com/sunflower.webp\">", forType: .init("org.chromium.image-html"))
  return drag(item, to: target)
}

/// Whether two image files show the same pixels, drawn into sRGB.
func samePixels(_ a: Data, _ b: Data) -> Bool {
  func pixels(_ data: Data) -> [UInt8]? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
      guard
        let context = CGContext(
          data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    return drawn ? bytes + [UInt8(truncatingIfNeeded: image.width), UInt8(truncatingIfNeeded: image.height)] : nil
  }
  guard let first = pixels(a) else { return false }
  return first == pixels(b)
}

/// The composer's first tile, photographed, holds the pink of the dragged picture rather than the photo placeholder.
func composerTileShowsPicture() -> Bool {
  guard let tile = composerTiles().first, let shot = screenshot(of: tile.frame), let pixels = Pixels(shot) else { return false }
  return pixels.count { near($0, $1, $2, (255, 45, 85), by: 70) } > 40
}

func makeJPEG(width: Int, height: Int, color: NSColor) -> Data {
  let rep = NSBitmapImageRep(data: makePNG(width: width, height: height, color: color))!
  return rep.representation(using: .jpeg, properties: [:])!
}

func drag(_ payload: NSPasteboardWriting, to target: CGPoint) -> Bool {
  requireLive()
  _ = NSApplication.shared
  NSApp.setActivationPolicy(.accessory)
  let screen = NSScreen.screens[0].frame
  let box = CGRect(x: 30, y: 60, width: 90, height: 90)
  // A panel that does not activate the helper, so MEMO stays the active app while the drag starts here.
  let window = dragWindow ?? NSPanel(
    contentRect: NSRect(x: box.minX, y: screen.height - box.maxY, width: box.width, height: box.height),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  let view = DragSource(frame: NSRect(origin: .zero, size: box.size))
  view.payload = payload
  window.contentView = view
  window.level = .floating + 2
  window.isOpaque = true
  window.backgroundColor = .systemGray
  window.acceptsMouseMovedEvents = true
  window.orderFrontRegardless()
  dragWindow = window
  pumpEvents(0.4)
  let start = CGPoint(x: box.midX, y: box.midY)
  func post(_ type: CGEventType, _ point: CGPoint) {
    let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = []
    event?.post(tap: .cghidEventTap)
  }
  for nudge in [CGFloat(-6), 0, 6, 0] {
    post(.mouseMoved, CGPoint(x: start.x + nudge, y: start.y))
    pumpEvents(0.15)
  }
  // The mouse goes down only when the pointer has been seen over the helper's own window, so the click cannot reach another app.
  guard view.sawPointer else {
    record("the pointer reaches the drag source window", false, "no mouse event arrived at \(start), so another window is on top there")
    window.orderOut(nil)
    return false
  }
  // Once the drag starts, AppKit runs it inside the call that started it and the main thread is busy until the mouse
  // comes up, so the rest of the mouse events come from another thread while this one keeps the window's events moving.
  final class Outcome: @unchecked Sendable { var overPanel = false }
  let outcome = Outcome()
  let finished = DispatchSemaphore(value: 0)
  let memoPID = memoPID
  Thread.detachNewThread {
    Thread.sleep(forTimeInterval: 0.15)
    post(.leftMouseDown, start)
    Thread.sleep(forTimeInterval: 0.2)
    let steps = 24
    for step in 1...steps {
      let fraction = CGFloat(step) / CGFloat(steps)
      post(.leftMouseDragged, CGPoint(x: start.x + (target.x - start.x) * fraction, y: start.y + (target.y - start.y) * fraction))
      Thread.sleep(forTimeInterval: 0.03)
    }
    for _ in 0..<6 {
      post(.leftMouseDragged, CGPoint(x: target.x + 1, y: target.y))
      Thread.sleep(forTimeInterval: 0.05)
      post(.leftMouseDragged, target)
      Thread.sleep(forTimeInterval: 0.05)
    }
    let over = panelBounds()?.contains(target) == true && topWindowOwner(at: target) == memoPID
    if !over { post(.leftMouseDragged, start) }
    Thread.sleep(forTimeInterval: 0.2)
    post(.leftMouseUp, over ? target : start)
    outcome.overPanel = over
    finished.signal()
  }
  while finished.wait(timeout: .now()) == .timedOut { pumpEvents(0.05) }
  pumpEvents(0.8)
  window.orderOut(nil)
  if !outcome.overPanel { record("the drag ended over the MEMO panel", false, "AX owner at \(target) is \(topWindowOwner(at: target).map(String.init) ?? "none")") }
  if !panelIsKey() {
    NSRunningApplication(processIdentifier: memoPID)?.activate()
    _ = wait(1.5) { panelIsKey() }
  }
  return outcome.overPanel
}

func composerFrame() -> CGRect? {
  guard let window = panelWindow() else { return nil }
  var fields: [AXUIElement] = []
  walk(window) { if ["AXTextField", "AXTextArea"].contains(role($0)) { fields.append($0) } }
  return fields.compactMap(frame).max { $0.minY < $1.minY }
}

func attachScenario() {
  preflight()
  record("the attachments folder does not exist before anything is attached", attachedFiles().isEmpty, "files \(attachedFiles())")

  // A picture on the clipboard, pasted with the list focused, starts a note.
  let picture = makePNG(width: 120, height: 80, color: .systemOrange)
  putPictureOnClipboard(picture)
  press("v", .maskCommand)
  expectField("Cmd+V of a picture in the list moves to the composer") { $0 == .composer("") }
  expectTiles("the pasted picture waits in the composer as a tile", cards: 0, composer: 1)
  var pastedName = ""
  expect("the pasted picture is saved as a PNG in the attachments folder beside the notes file") {
    let files = attachedFiles()
    guard files.count == 1, files[0].hasPrefix("Pasted-image-"), files[0].hasSuffix(".png") else { return (false, "files \(files)") }
    pastedName = files[0]
    return (FileManager.default.contents(atPath: attachmentsPath + "/" + files[0]) == picture, "files \(files)")
  }
  record("the notes file does not hold the picture before the note is saved", !(readFile() ?? "").contains("attachments/"), "file \(describe(readSections()))")
  type("pasted screenshot")
  press(Code.returnKey)
  expectFile("Return saves the note with the reference to its picture after its text") { sections in
    let lines = texts("Beta", sections).last?.components(separatedBy: "\n") ?? []
    return lines == ["pasted screenshot", "", "![](attachments/\(pastedName))"]
  }
  expectTiles("the saved card shows the picture as a tile and the composer is empty of tiles", cards: 1, composer: 0)
  expect("the tile sits above the note's text") {
    guard let tile = cardTiles().first, let text = row("pasted screenshot") else { return (false, "tiles \(cardTiles().count), rows \(rowTexts())") }
    return (tile.frame.maxY <= text.frame.minY + 1, "tile \(tile.frame), text \(text.frame)")
  }
  expect("the tile is labelled for VoiceOver with the file name") {
    (cardTiles().first?.label == "Image attachment \(pastedName)", "label \(cardTiles().first?.label ?? "none")")
  }
  expectField("the composer is empty after saving") { $0 == .composer("") }

  press(Code.escape)
  expectField("Escape returns to the list") { $0 == .list }
  expectCopyWithPicture("Cmd+C on a note with a picture puts its text and the picture as image data on the clipboard", text: "pasted screenshot", picture: picture)
  expectCopyWithPicture("Shift+Cmd+C copies the list text and the picture", text: "- pasted screenshot", picture: picture, flags: [.maskCommand, .maskShift])
  press(Code.up)
  expectCopy("a note without attachments still copies as plain text", "beta one")
  record("a note without attachments puts no file on the clipboard", clipboardFiles().isEmpty, "files \(clipboardFiles())")

  // A file copied in Finder: its URL, and its name as text that must not be pasted.
  let source = (notesPath as NSString).deletingLastPathComponent + "/Quarterly Report 1.txt"
  FileManager.default.createFile(atPath: source, contents: Data("quarterly report".utf8))
  putFileOnClipboard(source)
  press("v", .maskCommand)
  expectField("Cmd+V of a file moves to the composer and does not paste the file's name") { $0 == .composer("") }
  expectTiles("the pasted file waits in the composer as a tile", cards: 1, composer: 1)
  expect("the file is copied under a clean name and the original stays") {
    let files = attachedFiles()
    return (files.contains("Quarterly-Report-1.txt") && FileManager.default.fileExists(atPath: source), "files \(files)")
  }
  press(Code.returnKey)
  expectFile("Return with only a file saves a note that is just its reference") {
    texts("Beta", $0).last == "[Quarterly-Report-1.txt](attachments/Quarterly-Report-1.txt)"
  }
  expectTiles("the card shows the file as a second tile", cards: 2, composer: 0)
  press(Code.escape)
  expectCopyWithFiles("Cmd+C on a note whose file is not a picture puts the file on the clipboard as a file URL", text: nil, files: [attachmentsPath + "/Quarterly-Report-1.txt"])

  // Taking a pending attachment back.
  putPictureOnClipboard(makePNG(width: 60, height: 60, color: .systemBlue))
  press("v", .maskCommand)
  expectTiles("a second picture waits in the composer", cards: 2, composer: 1)
  expect("its file is in the folder") { (attachedFiles().count == 3, "files \(attachedFiles())") }
  var remove: AXUIElement?
  if let window = panelWindow() { walk(window) { if remove == nil, attr($0, "AXIdentifier") as? String == "remove-attachment" { remove = $0 } } }
  record("a waiting tile has a remove button", remove != nil, "button found \(remove != nil)")
  if let remove { _ = AXUIElementPerformAction(remove, kAXPressAction as CFString) }
  expectTiles("removing it takes the tile out of the composer", cards: 2, composer: 0)
  expect("removing a waiting attachment deletes its copy and no other file") { (attachedFiles().count == 2, "files \(attachedFiles())") }
  record("the notes file never held the removed picture", (readFile() ?? "").components(separatedBy: "attachments/").count == 3, "file \(describe(readSections()))")

  // A picture pasted while a note is being edited goes into the note's text.
  backToList()
  click(center(rowFrame("pasted screenshot")))
  press(Code.returnKey)
  expectField("Return opens the note for editing with its reference in the text") { field in
    if case .editor(let value) = field { return value.contains("![](attachments/\(pastedName))") }
    return false
  }
  putPictureOnClipboard(makePNG(width: 50, height: 90, color: .systemPurple))
  press("v", .maskCommand)
  expectField("Cmd+V of a picture while editing adds a second reference to the text") { field in
    if case .editor(let value) = field { return value.components(separatedBy: "![](attachments/Pasted-image-").count == 3 }
    return false
  }
  press(Code.returnKey)
  expectFile("Return saves the edited note with both references") {
    (texts("Beta", $0).dropFirst().first ?? "").components(separatedBy: "![](attachments/Pasted-image-").count == 3
  }
  expectTiles("the edited card shows two tiles above its text, and the file's card still shows its own", cards: 3, composer: 0)
  press("z", .maskCommand)
  expectFile("Cmd+Z takes the edit back to the first reference") {
    (texts("Beta", $0).dropFirst().first ?? "").components(separatedBy: "![](attachments/Pasted-image-").count == 2
  }

  // Files and text dragged in from outside the panel, the way a screenshot thumbnail or a Finder file arrives.
  backToList()
  let sourceDir = (notesPath as NSString).deletingLastPathComponent
  let dropped = sourceDir + "/Dragged shot.png"
  try? makePNG(width: 160, height: 100, color: .systemGreen).write(to: URL(fileURLWithPath: dropped))
  type("drag test")
  expectField("typing starts a note in the composer before the drag") { $0 == .composer("drag test") }
  if drag(file: dropped, to: center(require("the composer", composerFrame()))) {
    expectTiles("a file dropped on the focused composer waits there as a tile", cards: 2, composer: 1)
    expectField("the drop did not paste the file's path into the text") { $0 == .composer("drag test") }
    expect("the dropped file is in the attachments folder under a clean name") { (attachedFiles().contains("Dragged-shot.png"), "files \(attachedFiles())") }
    press(Code.returnKey)
    expectFile("Return saves the dropped picture with the typed text") {
      (texts("Beta", $0).last ?? "") == "drag test\n\n![](attachments/Dragged-shot.png)"
    }
  }
  backToList()
  // A picture dropped on the empty composer is a note at once, with no Return, and Command-Z right after takes it back.
  type("x")
  press(Code.delete)
  expectField("the empty composer has the keyboard before the drop") { $0 == .composer("") }
  let unfocused = sourceDir + "/Dropped picture.png"
  try? makePNG(width: 90, height: 60, color: .systemBlue).write(to: URL(fileURLWithPath: unfocused))
  if drag(file: unfocused, to: center(require("the composer", composerFrame()))) {
    expectFile("a picture dropped on the empty composer is a note at once, with no Return") {
      (texts("Beta", $0).last ?? "") == "![](attachments/Dropped-picture.png)"
    }
    expect("nothing waits in the composer") { (composerTiles().isEmpty, "composer tiles \(composerTiles().map(\.label))") }
    photographPanel("drop-note.png")
    press("z", .maskCommand)
    expectFile("Cmd+Z takes the dropped note back") { !(texts("Beta", $0).last ?? "").contains("Dropped-picture") }
  }
  // Typed after the drop, then Return, the text titles the picture's note (owner check, 2026-11-20).
  let titled = sourceDir + "/Titled picture.png"
  try? makePNG(width: 90, height: 60, color: .systemPurple).write(to: URL(fileURLWithPath: titled))
  if drag(file: titled, to: center(require("the composer", composerFrame()))) {
    expectFile("a second picture dropped on the empty composer is a note too") { (texts("Beta", $0).last ?? "") == "![](attachments/Titled-picture.png)" }
    type("Sunflower")
    press(Code.returnKey)
    expectFile("text typed right after, then Return, titles that note instead of making another") {
      (texts("Beta", $0).last ?? "") == "Sunflower\n\n![](attachments/Titled-picture.png)"
    }
    photographPanel("drop-titled.png")
    press(Code.escape)
    press("z", .maskCommand)
    press("z", .maskCommand)
    expectFile("two Cmd+Z take the title and the note back") { !(texts("Beta", $0).last ?? "").contains("Titled-picture") }
  }
  if drag(text: "dropped words", to: center(require("the composer", composerFrame()))) {
    expectField("text dropped on the composer is added to its draft") { $0 == .composer("dropped words") }
    press("a", .maskCommand)
    press(Code.delete)
    expectField("the draft is empty again") { $0 == .composer("") }
  }
  // A picture dragged out of a web page in a browser arrives as a file promise, not as a file. A caption is being typed,
  // so it waits with it.
  type("web picture")
  if drag(browserPicture: makeJPEG(width: 120, height: 80, color: .systemPink), named: "room.jpg", to: center(require("the composer", composerFrame()))) {
    expectTiles("a picture dragged from a web page while typing waits in the composer as a tile", cards: 3, composer: 1)
    expect("the promised file is in the attachments folder") { (attachedFiles().contains("room.jpg"), "files \(attachedFiles())") }
    expect("its tile shows the picture, not a placeholder") { (composerTileShowsPicture(), "tiles \(tiles())") }
    var remove: AXUIElement?
    if let window = panelWindow() { walk(window) { if remove == nil, attr($0, "AXIdentifier") as? String == "remove-attachment" { remove = $0 } } }
    if let remove { _ = AXUIElementPerformAction(remove, kAXPressAction as CFString) }
    expectTiles("taking the web picture back empties the composer", cards: 3, composer: 0)
  }
  // A WebP dragged out of Google Images in Chrome: the picture's bytes, the page's URL and a file promise that cannot be
  // received, on one item, as tests/probes/drop-lab.swift recorded it. Before 2026-11-19 this said "Nothing there could be
  // attached".
  let before = Set(attachedFiles())
  if drag(chromePicture: pinkWebP, type: "org.webmproject.webp", to: center(require("the composer", composerFrame()))) {
    expectTiles("a WebP dragged from a web page while typing waits in the composer as a tile", cards: 3, composer: 1)
    var added: [String] = []
    expect("the WebP is saved in the attachments folder as a picture") {
      added = attachedFiles().filter { !before.contains($0) }
      return (added.count == 1 && added[0].hasPrefix("Dropped-image-"), "new files \(added)")
    }
    expect("with the WebP's pixels, 120 by 80") {
      let saved = added.first.flatMap { FileManager.default.contents(atPath: attachmentsPath + "/" + $0) }
      return (saved.map { samePixels($0, pinkWebP) } == true, "file \(added) \(saved.map { "\($0.count) bytes" } ?? "unreadable")")
    }
    expect("its tile shows the picture, not a placeholder") { (composerTileShowsPicture(), "tiles \(tiles())") }
    var remove: AXUIElement?
    if let window = panelWindow() { walk(window) { if remove == nil, attr($0, "AXIdentifier") as? String == "remove-attachment" { remove = $0 } } }
    if let remove { _ = AXUIElementPerformAction(remove, kAXPressAction as CFString) }
    expectTiles("taking the WebP back empties the composer", cards: 3, composer: 0)
  }
  // A drop that attaches nothing says what came and why (before 2026-11-19: "Nothing there could be attached").
  let refusedComposer = composerFrame()
  record("the composer is on screen for the refused drop", refusedComposer != nil, "no composer")
  let (notesBefore, filesBefore) = (readFile(), attachedFiles())
  if let box = refusedComposer, drag(chromePicture: Data("not a picture".utf8), type: "org.webmproject.webp", to: center(box)) {
    expect("a drop that attaches nothing says which type came and why") {
      var said: String?
      walk(axApp) {
        if said == nil, role($0) == "AXStaticText", let text = attr($0, kAXValueAttribute) as? String, text.contains("org.webmproject.webp") { said = text }
      }
      return (said?.contains("could not be read as a picture") == true, said ?? "no message naming the type")
    }
    pause(1.5)
    record("and attaches nothing", readFile() == notesBefore && attachedFiles() == filesBefore, "files \(attachedFiles()), was \(filesBefore)")
  }
  press("a", .maskCommand)
  press(Code.delete)
  backToList()
  let second = sourceDir + "/Notes on card.txt"
  FileManager.default.createFile(atPath: second, contents: Data("card file".utf8))
  if drag(file: second, to: center(rowFrame("beta one"))) {
    expectFile("a file dropped on a card is added to that note's text") {
      texts("Beta", $0).first == "beta one\n\n[Notes-on-card.txt](attachments/Notes-on-card.txt)"
    }
    expectTiles("the card that took the drop shows a tile", cards: 4, composer: 0)
    press("z", .maskCommand)
    expectFile("Cmd+Z takes the dropped file back out of the note") { texts("Beta", $0).first == "beta one" }
  }

  // The + button.
  backToList()
  plusSteps()

  finish()
}

/// The open panel the + button shows is a window of MEMO's own, found by the identifier AppKit gives it.
func openPanel() -> AXUIElement? {
  (attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []).first { attr($0, "AXIdentifier") as? String == "open-panel" }
}

/// Keys for the open panel go to MEMO only while that panel exists and MEMO is in front.
func pressInOpenPanel(_ character: Character, _ flags: CGEventFlags = [], text: String? = nil) {
  requireLive()
  guard openPanel() != nil, frontmostPID() == memoPID else { bail("refused a key for the open panel: it is not showing, or MEMO is not in front") }
  let source = CGEventSource(stateID: .hidSystemState)
  let code = character == "\r" ? Code.returnKey : keyCode(for: character, command: flags.contains(.maskCommand))
  for isDown in [true, false] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
    event?.flags = flags
    if let text, isDown {
      var units = Array(text.utf16)
      event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
    }
    // The picker's window is hosted from another process, so only the system's key routing reaches it. MEMO is in front.
    event?.post(tap: .cghidEventTap)
    pause(0.03)
  }
}

func findElement(in root: AXUIElement, _ matches: (AXUIElement) -> Bool) -> AXUIElement? {
  var found: AXUIElement?
  walk(root) { if found == nil, matches($0) { found = $0 } }
  return found
}

func plusSteps() {
  let sourceDir = (notesPath as NSString).deletingLastPathComponent
  let picked = sourceDir + "/Picked by plus.txt"
  FileManager.default.createFile(atPath: picked, contents: Data("picked".utf8))
  var plus: AXUIElement?
  if let window = panelWindow() { plus = findElement(in: window) { attr($0, "AXIdentifier") as? String == "attach-files" } }
  record("the composer has a + button labelled for VoiceOver", plus.flatMap { attr($0, kAXDescriptionAttribute) as? String ?? attr($0, kAXTitleAttribute) as? String } == "Attach files", "label \(plus.flatMap { attr($0, kAXDescriptionAttribute) as? String } ?? "none")")
  guard let plus else { return }
  _ = AXUIElementPerformAction(plus, kAXPressAction as CFString)
  guard expect("the + button opens a file picker above the panel", timeout: 5, { (openPanel() != nil, "open panel showing \(openPanel() != nil)") }) else { return }
  pressInOpenPanel("g", [.maskCommand, .maskShift])
  pause(1.2)
  // The path sheet's field is inside the picker's remote view, out of reach of accessibility, so the path is typed.
  for character in picked {
    let key = Character(character.lowercased())
    pressInOpenPanel(key, character.isUppercase ? .maskShift : [], text: String(character))
  }
  pause(0.4)
  pressInOpenPanel("\r")
  pause(1.0)
  var ok: AXUIElement?
  if let panel = openPanel() { ok = findElement(in: panel) { attr($0, "AXIdentifier") as? String == "OKButton" } }
  record("the picker offers Attach once a file is chosen", ok != nil, "Attach button found \(ok != nil)")
  if let ok { _ = AXUIElementPerformAction(ok, kAXPressAction as CFString) }
  expect("choosing a file closes the picker", timeout: 5) { (openPanel() == nil, "open panel showing \(openPanel() != nil)") }
  expectTiles("the chosen file waits in the composer as a tile", cards: cardTiles().count, composer: 1)
  expect("the chosen file was copied and the original stays") { (attachedFiles().contains("Picked-by-plus.txt") && FileManager.default.fileExists(atPath: picked), "files \(attachedFiles())") }
  expect("the panel is the key window again and the composer has focus", timeout: 5) { (panelIsKey() && focusField() == .composer(""), "key \(panelIsKey()), focus \(focusField())") }
  if let remove = panelWindow().flatMap({ window in findElement(in: window) { attr($0, "AXIdentifier") as? String == "remove-attachment" } }) {
    _ = AXUIElementPerformAction(remove, kAXPressAction as CFString)
  }
  expect("taking it back deletes its copy") { (!attachedFiles().contains("Picked-by-plus.txt"), "files \(attachedFiles())") }
}

/// Closes the picker with its Cancel button when a step could not go on.
func cancelPicker() {
  if let panel = openPanel(), let cancel = findElement(in: panel, { attr($0, "AXIdentifier") as? String == "CancelButton" }) {
    _ = AXUIElementPerformAction(cancel, kAXPressAction as CFString)
  }
}

func plusScenario() {
  preflight()
  plusSteps()
  finish()
}

// MARK: Deleting done notes

/// The panel as it looks now, kept in E2E_SHOTS when that folder is given. A picture is not a check.
func photographPanel(_ name: String) {
  guard let folder = ProcessInfo.processInfo.environment["E2E_SHOTS"], let bounds = panelBounds(),
    let shot = screenshot(of: bounds.insetBy(dx: -24, dy: -24)), FileManager.default.createFile(atPath: folder + "/" + name, contents: shot)
  else { return print("NOTE: no picture for \(name)") }
}

/// Return goes to MEMO only while its dialog is up and MEMO is in front.
func pressReturnInDialog() {
  requireLive()
  guard dialogButton("Delete") != nil, frontmostPID() == memoPID else { bail("refused Return: no MEMO dialog in front") }
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    CGEvent(keyboardEventSource: source, virtualKey: Code.returnKey, keyDown: isDown)?.postToPid(memoPID)
    pause(0.03)
  }
}

func trashButton() -> AXUIElement? {
  guard let window = panelWindow() else { return nil }
  return findElement(in: window) { role($0) == "AXButton" && attr($0, kAXDescriptionAttribute) as? String == "Delete Done Notes" }
}

func dialogButton(_ title: String) -> AXUIElement? {
  let windows = attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []
  for window in windows {
    let found = findElement(in: window) { element in
      role(element) == "AXButton" && [kAXTitleAttribute, kAXDescriptionAttribute].contains { attr(element, $0) as? String == title }
    }
    if let found { return found }
  }
  return nil
}

/// The seed has a done note in each of two sections.
func trashScenario() {
  preflight()
  let start = readSections()
  let doneBefore = (start ?? []).flatMap(\.items).filter(\.done).map(\.text)
  record("the seed has done notes in two sections", doneBefore.count == 2, describe(start))
  guard let button = trashButton(), let box = frame(button) else {
    record("the header has a Delete Done Notes button", false, "no such button")
    finish()
  }
  record("the header has a Delete Done Notes button", true, "")
  record("the button is enabled with done notes", attr(button, kAXEnabledAttribute) as? Bool == true, "enabled \(String(describing: attr(button, kAXEnabledAttribute)))")
  let search = require("the search field", findElement(in: panelWindow()!, { role($0) == "AXTextField" }).flatMap(frame))
  record("the button sits right of the search field", box.minX >= search.maxX, "button \(box), search \(search)")
  photographPanel("trash-1-button.png")

  click(center(box))
  let asked = wait(2) { dialogButton("Delete") != nil }
  record("a click on the button asks first", asked, "no Delete button appeared")
  if !asked {
    for window in attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? [] { print("--- window\n" + axTree(window)) }
    finish()
  }
  photographPanel("trash-2-dialog.png")
  expectFile("asking deletes nothing") { $0.flatMap(\.items).filter(\.done).count == 2 }
  pressReturnInDialog()
  record("Return picks Cancel and closes the dialog", wait(2) { dialogButton("Delete") == nil }, "the dialog stayed")
  expectFile("Return keeps every note") { $0.flatMap(\.items).count == (start ?? []).flatMap(\.items).count }

  requirePanelKey()
  click(center(box))
  guard wait(2, until: { dialogButton("Delete") != nil }), let delete = dialogButton("Delete") else {
    record("the dialog comes back", false, "no Delete button")
    finish()
  }
  _ = AXUIElementPerformAction(delete, kAXPressAction as CFString)
  expectFile("Delete removes the done notes of every section") { sections in
    let items = sections.flatMap(\.items)
    return !items.contains(where: \.done) && items.count == (start ?? []).flatMap(\.items).count - 2
  }
  record("the button is disabled with no done notes", wait(2) { trashButton().flatMap { attr($0, kAXEnabledAttribute) as? Bool } == false }, "still enabled")
  photographPanel("trash-3-after.png")

  requirePanelKey()
  press("z", .maskCommand)
  expectFile("Command-Z brings every deleted note back in place") { sections in
    sections.map { $0.items } == (start ?? []).map { $0.items }
  }

  // The same from a search that hides the Alpha section's done note: both go, and Command-Z brings both back.
  requirePanelKey()
  press("f", .maskCommand)
  type("beta")
  record("a search narrows the panel to Beta", wait(2) { fieldValues()?.search == "beta" }, "fields \(fieldValues().map { "\($0)" } ?? "none")")
  click(center(box))
  guard wait(2, until: { dialogButton("Delete") != nil }), let again = dialogButton("Delete") else {
    record("the dialog opens from a search", false, "no Delete button")
    finish()
  }
  _ = AXUIElementPerformAction(again, kAXPressAction as CFString)
  expectFile("Delete from a search removes the hidden done note too") { !$0.flatMap(\.items).contains(where: \.done) }
  requirePanelKey()
  press("z", .maskCommand)
  expectFile("Command-Z from a search brings both back in place") { sections in
    sections.map { $0.items } == (start ?? []).map { $0.items }
  }
  record("the search stays as it was", fieldValues()?.search == "beta", "fields \(fieldValues().map { "\($0)" } ?? "none")")
  finish()
}

// MARK: A card dragged into another process

/// A picture card and a text card dragged onto a drop lab started in another process (E2E_LAB_PID, its zone at
/// E2E_LAB_POINT "x,y"), which records every type the drag carries, as another app such as Finder would see it.
func cardLabScenario() {
  preflight()
  let env = ProcessInfo.processInfo.environment
  guard let labPID = env["E2E_LAB_PID"].flatMap({ pid_t($0) }), let parts = env["E2E_LAB_POINT"]?.split(separator: ","), parts.count == 2,
    let x = Double(parts[0]), let y = Double(parts[1])
  else {
    record("the drop lab is running", false, "E2E_LAB_PID and E2E_LAB_POINT")
    finish()
  }
  let zone = CGPoint(x: x, y: y)
  putPictureOnClipboard(makePNG(width: 120, height: 80, color: .systemOrange))
  press("v", .maskCommand)
  press(Code.returnKey)
  expectFile("a pasted picture is saved as a note") { (texts("Beta", $0).last ?? "").hasPrefix("![](attachments/") }
  backToList()
  let labTile = require("the picture card", cardTiles().first)
  record("the picture card is dragged onto the lab", pointerDrag(from: center(labTile.frame), to: zone, endOwner: labPID), "")
  backToList()
  let one = rowFrame("alpha one")
  record("a text card is dragged onto the lab", pointerDrag(from: CGPoint(x: one.midX, y: one.midY), to: zone, endOwner: labPID), "")
  finish()
}

// MARK: Drawings

/// Left Command, then left and right Shift, then all of them up, with the device bits a real keyboard sets.
func commandBothShifts() {
  if screenIsLocked() { bail("refused Command and both Shifts: the screen is locked") }
  guard frontmostPID() == previousPID || frontmostPID() == memoPID else {
    bail("refused Command and both Shifts: front pid \(frontmostPID().map(String.init) ?? "none") is neither the starting app \(previousPID) nor MEMO")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  let command = CGEventFlags.maskCommand.rawValue | 0x8
  let shift = CGEventFlags.maskShift.rawValue
  let steps: [(CGKeyCode, UInt64)] = [
    (55, command), (56, command | shift | 0x2), (60, command | shift | 0x6), (56, command | shift | 0x4), (60, command), (55, 0),
  ]
  for (code, flags) in steps {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: flags != 0 && flags != command)
    event?.type = .flagsChanged
    event?.flags = CGEventFlags(rawValue: flags)
    event?.post(tap: .cghidEventTap)
    pause(0.04)
  }
}

func drawingWindows() -> [AXUIElement] {
  (attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { attr($0, kAXTitleAttribute) as? String == "Drawing" }
}

func drawingWindow() -> AXUIElement? { drawingWindows().first }

func drawingElement(_ identifier: String) -> AXUIElement? {
  drawingWindow().flatMap { findElement(in: $0) { attr($0, "AXIdentifier") as? String == identifier } }
}

func canvasFrame() -> CGRect? { drawingElement("drawing-canvas").flatMap(frame) }

func pressDrawingButton(_ identifier: String) -> Bool {
  guard let button = drawingElement(identifier) else { return false }
  return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
}

func drawingFiles() -> [String] { attachedFiles().filter { $0.hasPrefix("Drawing-") && $0.hasSuffix(".png") } }

/// Keys for the drawing window go to MEMO only while that window exists and MEMO is in front.
func pressInDrawing(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: String? = nil) {
  requireLive()
  guard drawingWindow() != nil, frontmostPID() == memoPID else {
    bail("refused a key for the drawing window: it is not showing, or MEMO is not in front (front pid \(frontmostPID().map(String.init) ?? "none"))")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
    event.flags = flags
    if let text, isDown {
      var units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
    }
    event.postToPid(memoPID)
    pause(0.012)
  }
}

func pressInDrawing(_ character: Character, _ flags: CGEventFlags = []) {
  pressInDrawing(keyCode(for: character, command: flags.contains(.maskCommand)), flags)
}

func typeInDrawing(_ text: String) {
  for character in text {
    let key = Character(character.lowercased())
    pressInDrawing(keyCode(for: key), character.isUppercase ? .maskShift : [], text: String(character))
  }
}

/// A Japanese input method would turn typed letters into kana, so text is typed through the ABC layout and the owner's
/// input source is put back, also when the run stops early.
func withABCInputSource(_ body: () -> Void) {
  ownInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
  let abc = (TISCreateInputSourceList([kTISPropertyInputSourceID: "com.apple.keylayout.ABC"] as CFDictionary, false)?
    .takeRetainedValue() as? [TISInputSource])?.first
  if let abc {
    TISSelectInputSource(abc)
    pause(0.3)
  }
  body()
  pause(0.2)
  restoreInputSource()
}

func restoreInputSource() {
  if let own = ownInputSource { TISSelectInputSource(own) }
  ownInputSource = nil
}

// MARK: The drag demo, recorded on screen

/// The part of the first still picture of a Google Images results page that the throwaway Chrome shows, on screen. A
/// picture cut off by the window's bottom edge has its center outside the window (the first recording, 2026-11-19).
func googlePicture() -> CGRect? {
  struct Box: Decodable { var x: Double; var y: Double; var w: Double; var h: Double }
  let script = "(() => { const i = [...document.images].filter(i => i.getBoundingClientRect().width > 60 && !i.closest('a')?.innerText.includes('Video'))[0]; const r = i.getBoundingClientRect(); const top = Math.max(r.top, 0), bottom = Math.min(r.bottom, window.innerHeight); return JSON.stringify({x: window.screenX + (window.outerWidth - window.innerWidth) / 2 + r.x, y: window.screenY + window.outerHeight - window.innerHeight + top, w: r.width, h: bottom - top}); })()"
  guard let outer = try? JSONDecoder().decode(String.self, from: Data(cdp(["eval", "google", script]).utf8)),
    let box = try? JSONDecoder().decode(Box.self, from: Data(outer.utf8))
  else { return nil }
  return CGRect(x: box.x, y: box.y, width: box.w, height: box.h)
}

/// A real drag from a point the throwaway Chrome owns to one MEMO owns.
func pointerDrag(fromChrome start: CGPoint, to end: CGPoint) -> Bool {
  requireLive()
  guard topWindowOwner(at: start) == chromePID, topWindowOwner(at: end) == memoPID else {
    record("the drag goes from the throwaway Chrome to MEMO", false, "owners \(topWindowOwner(at: start).map(String.init) ?? "?") and \(topWindowOwner(at: end).map(String.init) ?? "?")")
    return false
  }
  let source = CGEventSource(stateID: .hidSystemState)
  func post(_ type: CGEventType, _ point: CGPoint) {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = []
    event?.post(tap: .cghidEventTap)
  }
  post(.mouseMoved, start)
  pause(0.4)
  post(.leftMouseDown, start)
  pause(0.35)
  for point in path(from: start, to: end, steps: 40).dropFirst() {
    post(.leftMouseDragged, point)
    pause(0.03)
  }
  for _ in 0..<6 {
    post(.leftMouseDragged, CGPoint(x: end.x + 1, y: end.y))
    pause(0.05)
    post(.leftMouseDragged, end)
    pause(0.05)
  }
  post(.leftMouseUp, end)
  pause(1)
  return true
}

/// For the screen recording: a Google Images picture dragged from Chrome into the composer, saved as a note, and that
/// note's card dragged out to the recording page. Checked the way the e2e checks it.
func dragDemo() {
  preflight()
  var composer: CGRect?
  _ = wait(3) {
    composer = composerFrame()
    return composer != nil
  }
  guard chromePID != 0, let picture = googlePicture(), let composer else {
    record("Google Images, the recording page and the composer are on screen", false, "chrome \(chromePID), picture \(googlePicture().map { "\($0)" } ?? "none")")
    finish()
  }
  let before = Set(attachedFiles())
  // A person drags from the Chrome window they are using. With MEMO's panel key, Chrome took the press as a click to
  // focus its window and started no drag (the recording, 2026-11-19), so Chrome comes forward first, as in the lab.
  raiseChrome()
  var element: AXUIElement?
  _ = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(center(picture).x), Float(center(picture).y), &element)
  print("demo: dragging from \(center(picture)) on \(element.map { "\(role($0)) \(attr($0, kAXDescriptionAttribute) as? String ?? "")" } ?? "nothing") to \(center(composer))")
  if pointerDrag(fromChrome: center(picture), to: center(composer)) {
    expect("the Google picture is a note at once", timeout: 5) { (cardTiles().count == 1 && composerTiles().isEmpty, "card tiles \(cardTiles().map(\.label))") }
  }
  var name = ""
  expect("the dropped picture's copy is in the attachments folder") {
    let added = attachedFiles().filter { !before.contains($0) }
    name = added.first ?? ""
    return (added.count == 1, "new files \(added)")
  }
  expect("the note shows as a card with the picture", timeout: 5) { (cardTiles().count == 1, "card tiles \(cardTiles().map(\.label))") }
  pause(1.5)
  guard let zone = pageDropZone(), let tile = cardTiles().last else { finish() }
  if pointerDrag(from: center(tile.frame), to: CGPoint(x: zone.midX, y: zone.midY), endOwner: chromePID) {
    let saved = FileManager.default.contents(atPath: attachmentsPath + "/" + name) ?? Data()
    expect("the page receives the picture as one file with the attachment's bytes", timeout: 5) {
      guard let file = pageDrops().first?.files.first, pageDrops().count == 1, pageDrops()[0].files.count == 1 else { return (false, "drops \(pageDrops().count)") }
      return (file.type.hasPrefix("image/") && file.sha256 == sha256Prefix(saved), "page \(file.name) \(file.type) \(file.pixels ?? "?") \(file.size) bytes")
    }
  }
  pause(2)
  finish()
}

// MARK: Dragging a card out

/// The throwaway Chrome that e2e-panel.sh starts for the drag-out scenario, with tests/probes/drop-record.html open.
let chromePID = pid_t(ProcessInfo.processInfo.environment["E2E_CHROME_PID"] ?? "") ?? 0
let cdpPort = ProcessInfo.processInfo.environment["E2E_CDP_PORT"] ?? ""
let repoRoot = ProcessInfo.processInfo.environment["E2E_ROOT"] ?? ""

/// Runs tests/probes/cdp.mjs against the throwaway Chrome and returns what it printed.
func cdp(_ arguments: [String]) -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["node", repoRoot + "/tests/probes/cdp.mjs", cdpPort] + arguments
  let out = Pipe()
  process.standardOutput = out
  process.standardError = FileHandle.nullDevice
  guard (try? process.run()) != nil else { return "" }
  process.waitUntilExit()
  return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

struct PageDrop: Decodable {
  struct File: Decodable { var name: String; var type: String; var size: Int; var sha256: String; var pixels: String? }
  var types: [String]
  var files: [File]
  var strings: [String: String]?
}

/// A background helper's activate() is refused while another app is in front, so System Events brings Chrome up.
func raiseChrome() {
  let raise = Process()
  raise.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
  raise.arguments = ["-e", "tell application \"System Events\" to set frontmost of (first process whose unix id is \(chromePID)) to true"]
  try? raise.run()
  raise.waitUntilExit()
  pause(0.6)
}

/// What the recording page saw dropped on it, in order.
func pageDrops() -> [PageDrop] {
  let printed = cdp(["eval", "drop-record", "JSON.stringify(window.drops)"])
  guard let outer = try? JSONDecoder().decode(String.self, from: Data(printed.utf8)) else { return [] }
  return (try? JSONDecoder().decode([PageDrop].self, from: Data(outer.utf8))) ?? []
}

/// The page's drop zone on screen, in points from the top left.
func pageDropZone() -> CGRect? {
  struct Box: Decodable { var x: Double; var y: Double; var w: Double; var h: Double }
  let script = "(() => { const r = document.getElementById('zone').getBoundingClientRect(); return JSON.stringify({x: window.screenX + (window.outerWidth - window.innerWidth) / 2 + r.x, y: window.screenY + window.outerHeight - window.innerHeight + r.y, w: r.width, h: r.height}); })()"
  guard let outer = try? JSONDecoder().decode(String.self, from: Data(cdp(["eval", "drop-record", script]).utf8)),
    let box = try? JSONDecoder().decode(Box.self, from: Data(outer.utf8))
  else { return nil }
  return CGRect(x: box.x, y: box.y, width: box.w, height: box.h)
}

/// A real mouse drag that starts on a point MEMO owns and ends on a point `endOwner` owns, nothing else. The pointer
/// lingers over the end so the target sees the drag before the button comes up.
func pointerDrag(from start: CGPoint, to end: CGPoint, endOwner: pid_t) -> Bool {
  requireLive()
  guard topWindowOwner(at: start) == memoPID else {
    record("the drag starts on MEMO", false, "\(topWindowOwner(at: start).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "?") owns \(start)")
    return false
  }
  guard topWindowOwner(at: end) == endOwner else {
    record("the drag ends on the expected app", false, "\(topWindowOwner(at: end).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "?") owns \(end)")
    return false
  }
  let source = CGEventSource(stateID: .hidSystemState)
  func post(_ type: CGEventType, _ point: CGPoint) {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = []
    event?.post(tap: .cghidEventTap)
  }
  // A drag right after another one ended did not start (dragout e2e, 2026-11-19), so the pointer rests and moves over
  // the card first, as a hand would.
  pause(1)
  for nudge in [CGFloat(-4), 0, 4, 0] {
    post(.mouseMoved, CGPoint(x: start.x + nudge, y: start.y))
    pause(0.1)
  }
  post(.leftMouseDown, start)
  pause(0.3)
  for point in path(from: start, to: end, steps: 30).dropFirst() {
    post(.leftMouseDragged, point)
    pause(0.025)
  }
  for _ in 0..<6 {
    post(.leftMouseDragged, CGPoint(x: end.x + 1, y: end.y))
    pause(0.05)
    post(.leftMouseDragged, end)
    pause(0.05)
  }
  post(.leftMouseUp, end)
  pause(0.8)
  return true
}

func sha256Prefix(_ data: Data) -> String { SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined() }

/// A note that is only a picture, as a saved drawing is, dragged inside the panel to move it and out to a web page in a
/// throwaway Chrome, which has to receive one PNG with the picture's bytes.
func dragOutScenario() {
  preflight()
  guard chromePID != 0, !cdpPort.isEmpty, NSRunningApplication(processIdentifier: chromePID) != nil else {
    record("the throwaway Chrome with the recording page is running", false, "E2E_CHROME_PID \(chromePID), port \(cdpPort)")
    finish()
  }
  record("the recording page is empty before the drag", pageDrops().isEmpty, "drops \(pageDrops().count)")

  let picture = makePNG(width: 120, height: 80, color: .systemOrange)
  putPictureOnClipboard(picture)
  press("v", .maskCommand)
  expectTiles("the pasted picture waits in the composer", cards: 0, composer: 1)
  press(Code.returnKey)
  var name = ""
  expectFile("Return saves a note that is only the picture, at the end of the last section") { sections in
    guard let text = texts("Beta", sections).last, text.hasPrefix("![](attachments/"), text.hasSuffix(".png)"), !text.contains("\n") else { return false }
    name = String(text.dropFirst("![](attachments/".count).dropLast())
    return true
  }
  backToList()

  // Moving the picture's card inside the panel still moves the note, now that its drag also carries the file.
  let movedTile = require("the picture card", cardTiles().first)
  if pointerDrag(from: center(movedTile.frame), to: CGPoint(x: rowFrame("alpha one").midX, y: rowFrame("alpha one").minY + 6), endOwner: memoPID) {
    expectFile("dragging the picture's card above alpha one moves the note there") { texts("Alpha", $0).first == "![](attachments/\(name))" && texts("Beta", $0) == ["beta one"] }
  }
  // A text card moves too, now that its drag carries its text beside io.github.ikusaba-tohki-0415.memo.notes: the notes type alone reached
  // no drop target in the same app (measured with tests/probes/drop-lab.swift, 2026-11-19).
  let two = rowFrame("alpha two")
  if pointerDrag(from: CGPoint(x: two.midX, y: two.midY), to: CGPoint(x: rowFrame("alpha one").midX, y: rowFrame("alpha one").minY + 6), endOwner: memoPID) {
    expectFile("dragging a text card above alpha one moves it there") {
      texts("Alpha", $0) == ["![](attachments/\(name))", "alpha two", "alpha one", "alpha three"]
    }
  }
  // Dropped on the composer, a card is not text to type.
  let composer = composerFrame()
  record("the composer is on screen", composer != nil, "no composer")
  if let composer {
    let three = rowFrame("alpha three")
    let before = readFile()
    if pointerDrag(from: CGPoint(x: three.midX, y: three.midY), to: center(composer), endOwner: memoPID) {
      expect("a text card dropped on the composer types nothing there") { (fieldValues()?.composer == "", "fields \(fieldValues().map { "\($0)" } ?? "none")") }
      expect("and changes no note") { (readFile() == before, describe(readSections())) }
    }
  }
  backToList()

  // Out of the panel, onto the page.
  raiseChrome()
  NSRunningApplication(processIdentifier: memoPID)?.activate()
  _ = wait(1.5) { panelIsKey() }
  guard let zone = pageDropZone(), let tile = cardTiles().first else {
    record("the page's drop zone and the picture's card are on screen", false, "zone \(pageDropZone().map { "\($0)" } ?? "none"), tiles \(cardTiles().count)")
    finish()
  }
  if pointerDrag(from: center(tile.frame), to: CGPoint(x: zone.midX, y: zone.midY), endOwner: chromePID) {
    let saved = FileManager.default.contents(atPath: attachmentsPath + "/" + name) ?? Data()
    expect("the page receives one drop with one PNG file", timeout: 5) {
      let drops = pageDrops()
      return (drops.count == 1 && drops[0].files.count == 1 && drops[0].files[0].type == "image/png", "drops \(drops.map { "types \($0.types) files \($0.files.map { "\($0.name) \($0.type) \($0.size)" })" })")
    }
    expect("the PNG is the picture's file, 120 by 80, byte for byte") {
      guard let file = pageDrops().first?.files.first else { return (false, "no file") }
      return (
        file.pixels == "120x80" && file.size == saved.count && file.sha256 == sha256Prefix(saved),
        "page \(file.name) \(file.pixels ?? "?") \(file.size) bytes sha \(file.sha256), attachment \(saved.count) bytes sha \(sha256Prefix(saved))")
    }
  }
  // A text card lands on the page as its text.
  backToList()
  raiseChrome()
  NSRunningApplication(processIdentifier: memoPID)?.activate()
  _ = wait(1.5) { panelIsKey() }
  let one = rowFrame("alpha one")
  if pointerDrag(from: CGPoint(x: one.midX, y: one.midY), to: CGPoint(x: zone.midX, y: zone.midY), endOwner: chromePID) {
    expect("the page receives a text card as its text", timeout: 5) {
      let drops = pageDrops()
      return (drops.count == 2 && drops[1].strings?["text/plain"] == "alpha one" && drops[1].files.isEmpty, "drops \(drops.map { "types \($0.types) strings \($0.strings) files \($0.files.count)" })")
    }
  }
  expectFile("the note is still there after the drag out") { texts("Alpha", $0).first == "![](attachments/\(name))" && texts("Alpha", $0).count == 4 }
  expect("and so is its file") { (attachedFiles().contains(name), "files \(attachedFiles())") }

  // A card of two pictures lands on the page as both files, byte for byte, not as their references in text.
  NSRunningApplication(processIdentifier: memoPID)?.activate()
  requirePanelKey()
  backToList()
  let pictures = [makePNG(width: 90, height: 60, color: .systemBlue), makePNG(width: 70, height: 50, color: .systemGreen)]
  NSPasteboard.general.clearContents()
  NSPasteboard.general.writeObjects(pictures.map { png in
    let item = NSPasteboardItem()
    item.setData(png, forType: .png)
    return item
  })
  press("v", .maskCommand)
  expectTiles("two pasted pictures wait in the composer", cards: 1, composer: 2)
  press(Code.returnKey)
  var pair: [String] = []
  expectFile("Return saves a note of the two pictures") { sections in
    guard let note = sections.flatMap(\.items).map(\.text).first(where: { $0.components(separatedBy: "![](attachments/").count == 3 }) else { return false }
    pair = note.split(separator: "\n").map { String($0.dropFirst("![](attachments/".count).dropLast()) }
    return pair.count == 2
  }
  backToList()
  raiseChrome()
  NSRunningApplication(processIdentifier: memoPID)?.activate()
  _ = wait(1.5) { panelIsKey() }
  // The one-picture card heads Alpha, so the tiles after its own belong to the new card.
  let pairTile = require("the two-picture card", cardTiles().dropFirst().first)
  if pointerDrag(from: center(pairTile.frame), to: CGPoint(x: zone.midX, y: zone.midY), endOwner: chromePID) {
    let saved = pair.map { FileManager.default.contents(atPath: attachmentsPath + "/" + $0) ?? Data() }
    expect("the page receives the two-picture card as two PNG files, byte for byte", timeout: 5) {
      let drops = pageDrops()
      guard drops.count == 3 else { return (false, "drops \(drops.map { "types \($0.types) strings \($0.strings ?? [:]) files \($0.files.count)" })") }
      let files = drops[2].files
      return (
        files.map(\.sha256).sorted() == saved.map(sha256Prefix).sorted() && files.allSatisfy { $0.type == "image/png" },
        "page types \(drops[2].types) strings \(drops[2].strings ?? [:]) files \(files.map { "\($0.name) \($0.type) \($0.pixels ?? "?") \($0.size) sha \($0.sha256)" }), attachments \(saved.map { "\($0.count) sha \(sha256Prefix($0))" })")
    }
  }
  finish()
}

/// A mouse drag inside the drawing's canvas: press at the first point, move through the rest, let go at the last.
/// Every point has to be on the canvas, and MEMO has to own the first one.
func dragInCanvas(_ points: [CGPoint]) {
  guard let first = points.first, let last = points.last else { return }
  requireLive()
  guard let canvas = canvasFrame(), points.allSatisfy({ canvas.contains($0) }) else { bail("refused a drag: a point is outside the drawing canvas") }
  guard topWindowOwner(at: first) == memoPID else {
    bail("refused a drag at \(first): \(topWindowOwner(at: first).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "?") owns that point")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  func post(_ type: CGEventType, _ point: CGPoint) {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = []
    event?.post(tap: .cghidEventTap)
  }
  post(.mouseMoved, first)
  pause(0.06)
  post(.leftMouseDown, first)
  pause(0.03)
  for point in points.dropFirst() {
    post(.leftMouseDragged, point)
    pause(0.012)
  }
  post(.leftMouseUp, last)
  pause(0.08)
}

/// A real mouse click on a part of the drawing window, such as a toolbar button, as opposed to pressing it through Accessibility.
func clickInDrawing(_ identifier: String) {
  requireLive()
  guard let rect = drawingElement(identifier).flatMap(frame), let window = drawingWindow().flatMap(frame) else { bail("refused a click: no \(identifier) in the drawing window") }
  let point = center(rect)
  guard window.contains(point), topWindowOwner(at: point) == memoPID else {
    bail("refused a click at \(point): \(topWindowOwner(at: point).flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "?") owns that point")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = []
    event?.post(tap: .cghidEventTap)
    pause(0.06)
  }
}

/// Points on a straight path, so a drag has the many small moves a real hand makes.
func path(from a: CGPoint, to b: CGPoint, steps: Int = 24) -> [CGPoint] {
  (0...steps).map { CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / CGFloat(steps), y: a.y + (b.y - a.y) * CGFloat($0) / CGFloat(steps)) }
}

func canvasPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
  let canvas = canvasFrame() ?? .zero
  return CGPoint(x: canvas.minX + x, y: canvas.minY + y)
}

/// RGB pixels of a PNG, row 0 at the top.
struct Pixels: Equatable {
  let width: Int
  let height: Int
  private let bytes: [UInt8]

  init?(_ png: Data) {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { return nil }
    let (w, h) = (image.width, image.height)
    var raw = [UInt8](repeating: 0, count: w * h * 4)
    let drawn = raw.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(
        data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drawn else { return nil }
    (width, height, bytes) = (w, h, raw)
  }

  /// The smallest box around the pixels that match, in pixels, or nil when none does.
  func box(where match: (Int, Int, Int) -> Bool) -> (minX: Int, minY: Int, maxX: Int, maxY: Int)? {
    var found: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
    for y in 0..<height {
      for x in 0..<width {
        let offset = (y * width + x) * 4
        guard match(Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])) else { continue }
        found = (min(found?.minX ?? x, x), min(found?.minY ?? y, y), max(found?.maxX ?? x, x), max(found?.maxY ?? y, y))
      }
    }
    return found
  }

  func count(where match: (Int, Int, Int) -> Bool) -> Int {
    var total = 0
    for offset in stride(from: 0, to: bytes.count, by: 4) where match(Int(bytes[offset]), Int(bytes[offset + 1]), Int(bytes[offset + 2])) { total += 1 }
    return total
  }
}

func near(_ r: Int, _ g: Int, _ b: Int, _ color: (Int, Int, Int), by tolerance: Int = 14) -> Bool {
  abs(r - color.0) <= tolerance && abs(g - color.1) <= tolerance && abs(b - color.2) <= tolerance
}

/// The drawing palette in 8 bits, as the model defines it.
enum Ink {
  static let black = (26, 26, 31)
  static let red = (230, 56, 51)
  static let green = (46, 168, 92)
  static let blue = (41, 115, 237)
  static let purple = (148, 87, 217)
}

func screenshot(of rect: CGRect) -> Data? {
  let file = NSTemporaryDirectory() + "memo-e2e-shot-\(getpid()).png"
  defer { try? FileManager.default.removeItem(atPath: file) }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  process.arguments = ["-x", "-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))", file]
  guard (try? process.run()) != nil else { return nil }
  process.waitUntilExit()
  return FileManager.default.contents(atPath: file)
}

func newestDrawing() -> (name: String, data: Data)? {
  // By creation time: two saves in one second get "-2" names, which sort before the plain one.
  let created = { (name: String) in
    (try? FileManager.default.attributesOfItem(atPath: attachmentsPath + "/" + name)[.creationDate] as? Date) ?? .distantPast
  }
  guard let name = drawingFiles().max(by: { created($0) < created($1) }), let data = FileManager.default.contents(atPath: attachmentsPath + "/" + name) else { return nil }
  return (name, data)
}

func chooseColor(_ name: String) {
  guard pressDrawingButton("color-dot") else { return record("the color dot opens a palette", false, "no color dot in the drawing window") }
  var swatch: AXUIElement?
  _ = wait(2) {
    swatch = findElement(in: axApp) { attr($0, "AXIdentifier") as? String == "color-\(name)" }
    return swatch != nil
  }
  guard let swatch else { return record("the palette offers \(name)", false, "no swatch color-\(name) found") }
  _ = AXUIElementPerformAction(swatch, kAXPressAction as CFString)
  _ = wait(2) { findElement(in: axApp) { attr($0, "AXIdentifier") as? String == "color-\(name)" } == nil }
}

func colorDotLabel() -> String {
  drawingElement("color-dot").flatMap { attr($0, kAXDescriptionAttribute) as? String ?? attr($0, kAXTitleAttribute) as? String } ?? "none"
}

/// The panel stays on screen after a drawing is saved, without the keyboard, and the hotkey brings it to the key window.
func focusPanel() -> Bool {
  if panelIsKey() { return true }
  hotkey()
  return wait(2, until: { panelIsKey() })
}

func openDrawingWithChord() -> Bool {
  commandBothShifts()
  return wait(3) { drawingWindow() != nil && canvasFrame() != nil && frontmostPID() == memoPID }
}

func discardOpenDrawing() {
  guard drawingWindow() != nil else { return }
  pressInDrawing(Code.escape)
  _ = wait(1) { drawingWindow() == nil || findElement(in: drawingWindow()!) { attr($0, kAXTitleAttribute) as? String == "Discard" } != nil }
  if let window = drawingWindow(), let discard = findElement(in: window, { attr($0, kAXTitleAttribute) as? String == "Discard" }) {
    _ = AXUIElementPerformAction(discard, kAXPressAction as CFString)
  }
  _ = wait(2) { drawingWindow() == nil }
}

func drawScenario() {
  let sentinelText = "memo-e2e-sentinel"
  preflight()
  record("the attachments folder does not exist before anything is drawn", attachedFiles().isEmpty, "files \(attachedFiles())")

  // The chord must not open the panel, so start with the panel hidden.
  press(Code.escape)
  record("Escape hides the panel", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
  record("focus returns to the app that was frontmost before", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")

  record("Command and both Shift keys open the drawing window with MEMO in front", openDrawingWithChord(), "windows \(drawingWindows().count), canvas \(canvasFrame().map { "\($0)" } ?? "none"), front pid \(frontmostPID().map(String.init) ?? "none")")
  guard let canvas = canvasFrame() else { finish() }
  record("the chord did not open the panel", panelBounds() == nil, "panel on screen: \(panelBounds() != nil)")
  record("the canvas is a big sheet", canvas.width > 480 && canvas.height > 320, "canvas \(canvas)")
  record("Save is off while the drawing is empty", drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool } == false, "enabled \(drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool }.map { "\($0)" } ?? "no button")")
  record("Copy and Save is off while the drawing is empty", drawingElement("copy-and-save").flatMap { attr($0, kAXEnabledAttribute) as? Bool } == false, "no button or enabled")
  commandBothShifts()
  pause(0.6)
  record("the chord with the window open does not open a second one", drawingWindows().count == 1, "windows \(drawingWindows().count)")

  // Blue box, red pen stroke across it, a green line that is undone, purple text.
  chooseColor("blue")
  record("choosing blue from the color dot changes the dot", colorDotLabel().contains("Blue"), "label \(colorDotLabel())")
  record("the Rectangle button is there", pressDrawingButton("tool-rectangle"), "pressed")
  dragInCanvas(path(from: canvasPoint(120, 110), to: canvasPoint(440, 290), steps: 20))
  chooseColor("red")
  record("the Pen button is there", pressDrawingButton("tool-pen"), "pressed")
  let zigzag = (0...30).map { canvasPoint(150 + CGFloat($0) * 9, 150 + (($0 % 2 == 0) ? 0 : 60) + CGFloat($0)) }
  dragInCanvas(zigzag)
  record("Save is on once something is drawn", wait(2) { drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool } == true }, "enabled \(drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool }.map { "\($0)" } ?? "no button")")
  chooseColor("green")
  pressInDrawing("l")
  dragInCanvas(path(from: canvasPoint(500, 120), to: canvasPoint(700, 330)))
  pressInDrawing("z", .maskCommand)
  chooseColor("purple")
  pressInDrawing("t")
  withABCInputSource {
    dragInCanvas([canvasPoint(500, 380)])
    typeInDrawing("Hi")
    pressInDrawing(Code.returnKey)
  }
  record("the notes file is untouched while drawing", !(readFile() ?? "").contains("attachments/"), "file \(describe(readSections()))")
  record("nothing is in the attachments folder while drawing", drawingFiles().isEmpty, "files \(attachedFiles())")

  let notesBefore = readSections()
  record("the Save button saves", pressDrawingButton("save"), "pressed")
  expect("Save closes the drawing window", timeout: 5) { (drawingWindow() == nil, "windows \(drawingWindows().count)") }
  expect("Save writes a Drawing PNG to the attachments folder", timeout: 5) { (drawingFiles().count == 1, "files \(attachedFiles())") }
  var saved: (name: String, data: Data)?
  if let drawing = newestDrawing(), let pixels = Pixels(drawing.data) {
    saved = drawing
    let blue = pixels.count { near($0, $1, $2, Ink.blue) }
    let red = pixels.count { near($0, $1, $2, Ink.red) }
    let green = pixels.count { near($0, $1, $2, Ink.green) }
    let purple = pixels.count { near($0, $1, $2, Ink.purple) }
    record("the saved picture is big enough to hold the sketch", pixels.width > 640 && pixels.height > 400, "\(pixels.width) by \(pixels.height) pixels")
    record("it holds the blue box", blue > 400, "blue pixels \(blue)")
    record("it holds the red stroke", red > 400, "red pixels \(red)")
    record("it holds the purple text", purple > 60, "purple pixels \(purple)")
    record("it holds no green, since the line was undone", green == 0, "green pixels \(green)")
  } else {
    record("the saved picture decodes as an image", false, "files \(attachedFiles())")
  }
  if let saved {
    expectFile("Save adds a note holding only the picture to the section the panel aims at") {
      texts("Beta", $0) == ["beta one", "![](attachments/\(saved.name))"] && texts("Alpha", $0).count == 3
    }
    expect("the panel shows the new note's picture as a tile", timeout: 5) {
      let tile = cardTiles().first { $0.label.contains(saved.name) }
      return (panelBounds() != nil && tile != nil, "panel on screen \(panelBounds() != nil), tiles \(cardTiles().map(\.label))")
    }
    if let tile = cardTiles().first(where: { $0.label.contains(saved.name) }) {
      pause(0.5)
      if let shot = screenshot(of: tile.frame), let pixels = Pixels(shot) {
        let blue = pixels.count { near($0, $1, $2, Ink.blue, by: 40) }
        record("the tile shows the drawing, not a placeholder", blue > 12, "blue pixels in the tile \(blue) of \(pixels.width * pixels.height)")
      } else {
        record("the tile can be photographed", false, "screencapture gave no picture")
      }
    }
  }
  record("focus returns to the app that was frontmost before", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")
  _ = notesBefore

  // Escape asks before throwing a drawing away.
  let filesBefore = drawingFiles()
  record("the chord opens the drawing window again", openDrawingWithChord(), "windows \(drawingWindows().count)")
  dragInCanvas(path(from: canvasPoint(200, 150), to: canvasPoint(400, 250)))
  pressInDrawing(Code.escape)
  var keep: AXUIElement?
  expect("Escape on a drawing with something in it asks before closing", timeout: 3) {
    keep = drawingWindow().flatMap { window in findElement(in: window) { attr($0, kAXTitleAttribute) as? String == "Keep Drawing" } }
    return (keep != nil && drawingWindow() != nil, "windows \(drawingWindows().count), Keep Drawing button \(keep != nil)")
  }
  if let keep { _ = AXUIElementPerformAction(keep, kAXPressAction as CFString) }
  pause(0.5)
  record("Keep Drawing leaves the window open with the drawing in it", drawingWindow() != nil && drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool } == true, "windows \(drawingWindows().count)")
  pressInDrawing(Code.escape)
  var discard: AXUIElement?
  _ = wait(3) {
    discard = drawingWindow().flatMap { window in findElement(in: window) { attr($0, kAXTitleAttribute) as? String == "Discard" } }
    return discard != nil
  }
  if let discard { _ = AXUIElementPerformAction(discard, kAXPressAction as CFString) }
  expect("Discard closes the window", timeout: 3) { (drawingWindow() == nil, "windows \(drawingWindows().count)") }
  record("a discarded drawing leaves nothing in the attachments folder", drawingFiles() == filesBefore, "files \(drawingFiles())")
  expectFile("and no note") { texts("Beta", $0).count == 2 }

  // Select, delete, and Copy and Save.
  pause(1.2)
  record("the chord opens the window a third time", openDrawingWithChord(), "windows \(drawingWindows().count)")
  pressInDrawing("r")
  dragInCanvas(path(from: canvasPoint(100, 100), to: canvasPoint(600, 340), steps: 30))
  pressInDrawing("e")
  dragInCanvas(path(from: canvasPoint(250, 180), to: canvasPoint(350, 240)))
  pressInDrawing("v")
  dragInCanvas([canvasPoint(100, 220)])
  pressInDrawing(Code.delete)
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(sentinelText, forType: .string)
  record("the Copy and Save button works", pressDrawingButton("copy-and-save"), "pressed")
  expect("Copy and Save closes the drawing window", timeout: 5) { (drawingWindow() == nil, "windows \(drawingWindows().count)") }
  expect("Copy and Save writes a second Drawing PNG", timeout: 5) { (drawingFiles().count == 2, "files \(attachedFiles())") }
  if let drawing = newestDrawing(), let pixels = Pixels(drawing.data) {
    record("the box was deleted, so the picture is cropped to the ellipse", pixels.width == 320 && pixels.height == 240, "\(pixels.width) by \(pixels.height) pixels")
    record("the ellipse is in the picture", pixels.count { near($0, $1, $2, Ink.black) } > 300, "ink pixels \(pixels.count { near($0, $1, $2, Ink.black) })")
    let clip = NSPasteboard.general.data(forType: .png)
    record("the clipboard holds the same PNG as the file", clip == drawing.data, "clipboard \(clip?.count ?? 0) bytes, file \(drawing.data.count)")
    record("and the picture alone, in place of the text that was there", NSPasteboard.general.string(forType: .string) == nil, "text \(NSPasteboard.general.string(forType: .string) ?? "nil")")
    expectFile("a second note holds the second picture") { texts("Beta", $0) == ["beta one", "![](attachments/\(saved?.name ?? "?"))", "![](attachments/\(drawing.name))"] }
  } else {
    record("the second picture decodes as an image", false, "files \(attachedFiles())")
  }

  // The panel opens it too: Command-D, and the panel's menu.
  record("the hotkey brings the panel, left open by the save, to the key window", focusPanel(), "panel key \(panelIsKey())")
  requirePanelKey()
  press("d", .maskCommand)
  record("Command-D in the panel opens the drawing window", wait(3) { drawingWindow() != nil && canvasFrame() != nil && frontmostPID() == memoPID }, "windows \(drawingWindows().count)")
  record("the panel stays open behind the window", panelBounds() != nil, "panel on screen \(panelBounds() != nil)")
  pressInDrawing(Code.escape)
  expect("Escape closes an empty drawing without asking", timeout: 3) { (drawingWindow() == nil, "windows \(drawingWindows().count)") }
  record("closing it hands the keyboard back to the panel it was opened from", wait(2) { panelIsKey() }, "panel key \(panelIsKey())")
  requirePanelKey()
  type("x")
  expectField("and typing goes straight into the panel's composer") { $0 == .composer("x") }
  press("a", .maskCommand)
  press(Code.delete)
  backToList()
  record("the panel menu offers New Drawing", chooseFromPanelMenu("New Drawing"), "menu item pressed")
  record("the menu's New Drawing opens the drawing window", wait(3) { drawingWindow() != nil && canvasFrame() != nil && frontmostPID() == memoPID }, "windows \(drawingWindows().count)")
  discardOpenDrawing()
  expect("the window closes", timeout: 3) { (drawingWindow() == nil, "windows \(drawingWindows().count)") }

  // Text, and the keyboard after a real click on the toolbar.
  record("the chord with the panel in front opens the drawing window", focusPanel() && openDrawingWithChord(), "windows \(drawingWindows().count)")
  pressInDrawing("t")
  withABCInputSource {
    dragInCanvas([canvasPoint(150, 150)])
    typeInDrawing("ab")
    pressInDrawing(Code.returnKey, .maskShift)
    typeInDrawing("cd")
    record("Save is on while the only content is text still being typed", wait(2) { drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool } == true }, "enabled \(drawingElement("save").flatMap { attr($0, kAXEnabledAttribute) as? Bool }.map { "\($0)" } ?? "no button")")
    pressInDrawing(Code.escape)
  }
  pause(0.5)
  record("Escape in the text box keeps the text and leaves the window open without asking", drawingWindow() != nil && drawingWindow().flatMap { findElement(in: $0) { attr($0, kAXTitleAttribute) as? String == "Keep Drawing" } } == nil, "windows \(drawingWindows().count)")
  let beforeText = drawingFiles().count
  pressInDrawing("s", .maskCommand)
  expect("Command-S saves and closes the window", timeout: 5) { (drawingWindow() == nil && drawingFiles().count == beforeText + 1, "windows \(drawingWindows().count), files \(attachedFiles())") }
  if let drawing = newestDrawing(), let pixels = Pixels(drawing.data), let box = pixels.box(where: { near($0, $1, $2, Ink.black) }) {
    record("Shift-Return made a second line, so the two-line text is taller than one line", box.maxY - box.minY > 60, "text is \(box.maxY - box.minY) pixels tall")
  } else {
    record("the text drawing is a picture with ink in it", false, "files \(attachedFiles())")
  }

  record("the chord opens the window for the shortcut drawing", wait(2) { panelBounds() != nil } && openDrawingWithChord(), "windows \(drawingWindows().count)")
  chooseColor("green")
  pressInDrawing("l")
  dragInCanvas(path(from: canvasPoint(100, 300), to: canvasPoint(400, 300)))
  chooseColor("blue")
  pressInDrawing("r")
  dragInCanvas(path(from: canvasPoint(300, 120), to: canvasPoint(500, 220)))
  clickInDrawing("tool-ellipse")
  pressInDrawing("z", .maskCommand)
  let beforeCopy = drawingFiles().count
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(sentinelText, forType: .string)
  pressInDrawing("s", [.maskCommand, .maskShift])
  expect("Shift-Command-S saves and copies, and closes the window", timeout: 5) { (drawingWindow() == nil && drawingFiles().count == beforeCopy + 1, "windows \(drawingWindows().count), files \(attachedFiles())") }
  let commandZDrawing = newestDrawing()
  if let drawing = commandZDrawing, let pixels = Pixels(drawing.data) {
    record("Command-Z works after a real click on a toolbar button: the box is gone", pixels.count { near($0, $1, $2, Ink.blue) } == 0, "blue pixels \(pixels.count { near($0, $1, $2, Ink.blue) })")
    record("and the line before it is still there", pixels.count { near($0, $1, $2, Ink.green) } > 300, "green pixels \(pixels.count { near($0, $1, $2, Ink.green) })")
    record("the clipboard holds that picture", NSPasteboard.general.data(forType: .png) == drawing.data, "clipboard \(NSPasteboard.general.data(forType: .png)?.count ?? 0) bytes, file \(drawing.data.count)")
  } else {
    record("the shortcut drawing is a picture", false, "files \(attachedFiles())")
  }

  // The same two shapes, with the box taken back by real clicks on the toolbar's undo button instead of Command-Z.
  func isEnabled(_ identifier: String) -> Bool? { drawingElement(identifier).flatMap { attr($0, kAXEnabledAttribute) as? Bool } }
  record("the chord opens the window for the undo button drawing", wait(2) { panelBounds() != nil } && openDrawingWithChord(), "windows \(drawingWindows().count)")
  record("undo and redo are off on an empty drawing", isEnabled("undo") == false && isEnabled("redo") == false, "undo \(isEnabled("undo").map { "\($0)" } ?? "no button"), redo \(isEnabled("redo").map { "\($0)" } ?? "no button")")
  chooseColor("green")
  pressInDrawing("l")
  dragInCanvas(path(from: canvasPoint(100, 300), to: canvasPoint(400, 300)))
  chooseColor("blue")
  pressInDrawing("r")
  dragInCanvas(path(from: canvasPoint(300, 120), to: canvasPoint(500, 220)))
  record("undo turns on once something is drawn, and redo stays off", wait(2) { isEnabled("undo") == true && isEnabled("redo") == false }, "undo \(isEnabled("undo").map { "\($0)" } ?? "no button"), redo \(isEnabled("redo").map { "\($0)" } ?? "no button")")
  clickInDrawing("undo")
  record("a click on undo turns redo on", wait(2) { isEnabled("redo") == true }, "redo \(isEnabled("redo").map { "\($0)" } ?? "no button")")
  // A plain key reaches only what holds the keyboard, unlike Command-Z, which AppKit offers to every view in the window.
  func isPicked(_ identifier: String) -> Bool { drawingElement(identifier).flatMap { attr($0, kAXSelectedAttribute) as? Bool } == true }
  pressInDrawing("e")
  record("after the click the canvas still has the keyboard: E picks the ellipse", wait(2) { isPicked("tool-ellipse") }, "ellipse picked \(isPicked("tool-ellipse")), rectangle picked \(isPicked("tool-rectangle"))")
  pressInDrawing("r")
  pressInDrawing("z", [.maskCommand, .maskShift])
  record("Shift-Command-Z redoes after the click, and redo turns off", wait(2) { isEnabled("redo") == false }, "redo \(isEnabled("redo").map { "\($0)" } ?? "no button")")
  clickInDrawing("undo")
  clickInDrawing("redo")
  clickInDrawing("undo")
  let beforeButtons = drawingFiles().count
  pressInDrawing("s", .maskCommand)
  expect("Command-S saves the undo button drawing", timeout: 5) { (drawingWindow() == nil && drawingFiles().count == beforeButtons + 1, "windows \(drawingWindows().count), files \(attachedFiles())") }
  if let buttons = newestDrawing().flatMap({ Pixels($0.data) }), let keys = commandZDrawing.flatMap({ Pixels($0.data) }) {
    record("the picture undone with the buttons has the same pixels as the one undone with Command-Z", buttons == keys, "buttons \(buttons.width)x\(buttons.height), Command-Z \(keys.width)x\(keys.height), blue pixels \(buttons.count { near($0, $1, $2, Ink.blue) })")
  } else {
    record("both pictures to compare exist", false, "files \(attachedFiles())")
  }

  // Quitting with a drawing open keeps it.
  let filesBeforeQuit = Set(drawingFiles())
  let beforeQuit = filesBeforeQuit.count
  record("the chord opens the window once more", openDrawingWithChord(), "windows \(drawingWindows().count)")
  pressInDrawing("r")
  dragInCanvas(path(from: canvasPoint(200, 200), to: canvasPoint(400, 300)))
  pressInDrawing("q", .maskCommand)
  record("Command-Q quits MEMO with the drawing open", wait(5) { processGone(memoPID) }, "pid \(memoPID)")
  expect("the open drawing is kept as a picture", timeout: 3) { (drawingFiles().count == beforeQuit + 1, "files \(attachedFiles())") }
  expectFile("and as a note holding only that picture") {
    // Two saves in one second share a timestamp, so the newest file is the one that was not there before, not the last by name.
    guard let last = texts("Beta", $0).last, let name = drawingFiles().first(where: { !filesBeforeQuit.contains($0) }) else { return false }
    return last == "![](attachments/\(name))"
  }
  restoreInputSource()
  finish()
}

// MARK: Ask

func askWindows() -> [AXUIElement] {
  (attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { attr($0, "AXIdentifier") as? String == "ask-panel" || attr($0, kAXTitleAttribute) as? String == "Ask" }
}

func askWindow() -> AXUIElement? { askWindows().first }

func askElement(_ identifier: String) -> AXUIElement? {
  askWindow().flatMap { findElement(in: $0) { attr($0, "AXIdentifier") as? String == identifier } }
}

func askIsKey() -> Bool {
  guard frontmostPID() == memoPID, let window = askWindow(), let focused = elementAttr(axApp, kAXFocusedWindowAttribute) else { return false }
  return CFEqual(focused, window)
}

/// The text field holding the keyboard in the Ask panel, if any.
func askFocusedField() -> AXUIElement? {
  guard askIsKey(), let window = askWindow(), let focused = elementAttr(axApp, kAXFocusedUIElementAttribute),
    ["AXTextField", "AXTextArea"].contains(role(focused)), let owner = elementAttr(focused, kAXWindowAttribute), CFEqual(owner, window)
  else { return nil }
  return focused
}

func composerValue() -> String? { askFocusedField().map { attr($0, kAXValueAttribute) as? String ?? "" } }

/// Every piece of text the Ask panel shows outside its composer, one entry per element.
func askTexts() -> [String] {
  guard let window = askWindow() else { return [] }
  var texts: [String] = []
  walk(window) { element in
    guard ["AXStaticText", "AXTextArea", "AXTextField"].contains(role(element)), attr(element, "AXIdentifier") as? String != "ask-composer",
      askFocusedField().map({ !CFEqual($0, element) }) ?? true
    else { return }
    for name in [kAXValueAttribute, kAXDescriptionAttribute] {
      if let text = attr(element, name) as? String, !text.isEmpty { texts.append(text); break }
    }
  }
  return texts
}

func count(_ text: String) -> Int { askTexts().filter { $0 == text }.count }

/// Keys for the Ask panel go to MEMO only while the panel is MEMO's key window and MEMO is in front.
func pressInAsk(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: String? = nil) {
  requireLive()
  guard askIsKey() || wait(0.6, until: askIsKey) else {
    bail("refused a key for the Ask panel: it is not the key window, or MEMO is not in front (front pid \(frontmostPID().map(String.init) ?? "none"))")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
    event.flags = flags
    if let text, isDown {
      var units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
    }
    event.postToPid(memoPID)
    pause(0.012)
  }
}

func typeInAsk(_ text: String) {
  for character in text {
    let key = Character(character.lowercased())
    pressInAsk(keyCode(for: key), character.isUppercase ? .maskShift : [], text: String(character))
  }
}

func pressAsk(_ identifier: String) -> Bool {
  guard let button = askElement(identifier) else { return false }
  return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
}

/// MEMO's status menu, opened through Accessibility, so no click lands anywhere. Its items are looked up in the status
/// item alone: the hidden main menu has a Settings… and a Quit MEMO of its own.
func chooseFromStatusMenu(_ title: String) -> Bool {
  let bar = require("MEMO's status item", elementAttr(axApp, "AXExtrasMenuBar").flatMap { children($0).first })
  func item() -> AXUIElement? { findElement(in: bar) { role($0) == "AXMenuItem" && attr($0, kAXTitleAttribute) as? String == title } }
  _ = AXUIElementPerformAction(bar, kAXPressAction as CFString)
  guard wait(2, until: { item() != nil }), let item = item() else { return false }
  return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
}

struct GeminiRequest {
  var key: String?
  /// The text of each turn sent, oldest first.
  var turns: [String]
}

func geminiRequests() -> [GeminiRequest] {
  guard let dir = ProcessInfo.processInfo.environment["E2E_GEMINI_DIR"],
    let text = try? String(contentsOfFile: dir + "/requests.jsonl", encoding: .utf8)
  else { return [] }
  return text.split(separator: "\n").compactMap { line in
    guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
      let contents = (entry["body"] as? [String: Any])?["contents"] as? [[String: Any]]
    else { return nil }
    let turns = contents.map { (($0["parts"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
    return GeminiRequest(key: entry["key"] as? String, turns: turns)
  }
}

/// The file that makes the fake Gemini fail as `flag` says, one of the names in tests/e2e/fake-gemini.py's FAULTS with
/// "-once" for the next request alone or "-on" for every one until `mendGemini`.
func geminiFlag(_ flag: String) -> String {
  require("E2E_GEMINI_DIR", ProcessInfo.processInfo.environment["E2E_GEMINI_DIR"]) + "/" + flag
}

func breakGemini(_ flag: String) { FileManager.default.createFile(atPath: geminiFlag(flag), contents: nil) }

func mendGemini(_ flag: String) { try? FileManager.default.removeItem(atPath: geminiFlag(flag)) }

/// How many times MEMO asks before it shows a failure that could pass by itself.
let askTries = 5
/// The seconds a step waits for that failure. MEMO's pauses take 15.
let askTriesTimeout = 25.0

/// A failure the fake Gemini plays, the message the Ask panel shows for it, and the buttons it offers.
struct AskFault {
  let flag: String
  /// Nil for a dropped connection, whose message is the system's own.
  let message: String?
  let buttons: Set<String>
  var requests = 1
}

let askFaults = [
  AskFault(flag: "quota-once", message: "The free quota is used up for now. Try again later.", buttons: []),
  AskFault(flag: "badkey-once", message: "The Gemini API key was refused.", buttons: ["ask-open-settings", "ask-retry"]),
  AskFault(flag: "blocked-once", message: "Gemini gave no answer (SAFETY).", buttons: []),
  AskFault(flag: "drop-on", message: nil, buttons: ["ask-retry"], requests: askTries),
]

func failureTexts() -> [String] {
  guard let row = askElement("ask-failure") else { return [] }
  var texts: [String] = []
  walk(row) { element in
    if role(element) == "AXStaticText", let text = attr(element, kAXValueAttribute) as? String, !text.isEmpty { texts.append(text) }
  }
  return texts
}

func failureButtons() -> Set<String> { Set(["ask-retry", "ask-open-settings"].filter { askElement($0) != nil }) }

/// Each fault in turn, each on a new question, which replaces the one that failed before it. The last one drops the
/// connection, and Retry then gets the answer.
func askFailureSteps() {
  for fault in askFaults {
    let question = "why " + fault.flag.prefix { $0 != "-" }
    let before = geminiRequests().count
    breakGemini(fault.flag)
    withABCInputSource {
      typeInAsk(question)
      pressInAsk(Code.returnKey)
    }
    expect("\(fault.flag) shows \(fault.message.map(\.debugDescription) ?? "the system's network error") with buttons \(fault.buttons.sorted()) after \(fault.requests) requests", timeout: fault.requests > 1 ? askTriesTimeout : 5) {
      let texts = failureTexts()
      let said = fault.message.map { texts == [$0] } ?? (texts.count == 1 && !askFaults.contains { $0.message == texts[0] })
      return (
        said && failureButtons() == fault.buttons && geminiRequests().count == before + fault.requests,
        "failure texts \(texts), buttons \(failureButtons().sorted()), requests \(geminiRequests().count) (before \(before))"
      )
    }
  }
  mendGemini("drop-on")
  let beforeRetry = geminiRequests()
  record("Retry after the dropped connection is pressed", pressAsk("ask-retry"), "pressed")
  expect("Retry after a dropped connection asks again and shows the answer", timeout: 5) {
    let now = geminiRequests()
    return (
      now.count == beforeRetry.count + 1 && now.last?.turns == beforeRetry.last?.turns && count("first point") == 1 && askElement("ask-failure") == nil,
      "requests \(now.count) (before \(beforeRetry.count)), texts \(askTexts())"
    )
  }
}

/// Starts with the notes panel hidden and the starting app in front.
func preflightThenHide() {
  preflight()
  press(Code.escape)
  record("Escape hides the notes panel", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
}

/// Starts with the notes panel hidden and the starting app in front, then opens the Ask panel from the status menu.
func openAskFromMenu() {
  preflightThenHide()
  record("focus returns to the app that was frontmost before", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")
  record("the status menu offers Ask…", chooseFromStatusMenu("Ask…"), "menu item pressed")
  expect("Ask… opens the Ask panel with MEMO in front and the caret in its composer", timeout: 3) {
    (composerValue() == "", "windows \(askWindows().count), front pid \(frontmostPID().map(String.init) ?? "none"), composer \(composerValue()?.debugDescription ?? "not focused")")
  }
  record("the notes panel stays hidden", panelBounds() == nil, "panel on screen: \(panelBounds() != nil)")
}

func askScenario() {
  openAskFromMenu()
  let points = ["first point", "second point", "third point"]
  withABCInputSource {
    typeInAsk("what is it")
    pressInAsk(Code.returnKey)
    expect("Return asks, and the answer's list items show as separate text", timeout: 5) {
      (points.allSatisfy { count($0) == 1 }, "texts \(askTexts())")
    }
    record("no text element holds two list items", !askTexts().contains { $0.contains("first point") && $0.contains("second point") }, "texts \(askTexts())")
    record("the question shows in the conversation", count("what is it") == 1, "texts \(askTexts())")
    let first = geminiRequests()
    record("Gemini got one request, with the e2e key and the question", first.count == 1 && first.last?.key == "e2e-key" && first.last?.turns == ["what is it"], "requests \(first.map { "\($0.key ?? "no key") \($0.turns)" })")
    expect("the composer is empty and has the keyboard again", timeout: 3) { (composerValue() == "", "composer \(composerValue()?.debugDescription ?? "not focused")") }

    typeInAsk("line one")
    pressInAsk(Code.returnKey, .maskShift)
    typeInAsk("line two")
    expect("Shift-Return starts a new line without asking", timeout: 2) {
      (composerValue() == "line one\nline two" && geminiRequests().count == 1, "composer \(composerValue()?.debugDescription ?? "not focused"), requests \(geminiRequests().count)")
    }
    pressInAsk(Code.returnKey)
    expect("Return asks the two lines as one follow-up, after the first question and answer", timeout: 5) {
      let last = geminiRequests().last
      return (geminiRequests().count == 2 && last?.turns.count == 3 && last?.turns.last == "line one\nline two" && count(points[0]) == 2, "requests \(geminiRequests().map(\.turns)), texts \(askTexts())")
    }

    expect("the composer has the keyboard after the follow-up", timeout: 3) { (composerValue() == "", "composer \(composerValue()?.debugDescription ?? "not focused")") }
    let beforeBusy = geminiRequests().count
    breakGemini("busy-once")
    typeInAsk("busy for a moment")
    pressInAsk(Code.returnKey)
    expect("one 503 is asked again by itself, and only the answer shows", timeout: 8) {
      let now = geminiRequests()
      return (
        now.count == beforeBusy + 2 && now.last?.turns == now.dropLast().last?.turns && count(points[0]) == 3 && askElement("ask-failure") == nil,
        "requests \(now.count) (before \(beforeBusy)), texts \(askTexts())"
      )
    }

    expect("the composer has the keyboard after that answer", timeout: 3) { (composerValue() == "", "composer \(composerValue()?.debugDescription ?? "not focused")") }
    breakGemini("busy-on")
    typeInAsk("once more")
    pressInAsk(Code.returnKey)
  }
  expect("a Gemini that stays busy is said to be, with Retry", timeout: askTriesTimeout) {
    (count("Gemini is busy.") == 1 && askElement("ask-retry") != nil, "texts \(askTexts()), retry \(askElement("ask-retry") != nil)")
  }
  mendGemini("busy-on")
  let beforeRetry = geminiRequests()
  record("a Gemini that stays busy was asked \(askTries) times", beforeRetry.suffix(askTries).allSatisfy { $0.turns.last == "once more" } && beforeRetry.dropLast(askTries).last?.turns.last == "busy for a moment", "last questions \(beforeRetry.suffix(askTries + 1).map { $0.turns.last ?? "" })")
  record("Retry is pressed", pressAsk("ask-retry"), "pressed")
  expect("Retry asks the same question once more and shows the answer", timeout: 5) {
    let now = geminiRequests()
    return (now.count == beforeRetry.count + 1 && now.last?.turns == beforeRetry.last?.turns && count(points[0]) == 4 && count("Gemini is busy.") == 0,
      "requests \(now.count) (before \(beforeRetry.count)), texts \(askTexts())")
  }
  record("the retried question shows once", count("once more") == 1, "texts \(askTexts())")

  pressInAsk(Code.escape)
  expect("Escape closes the Ask panel", timeout: 3) { (askWindows().isEmpty, "windows \(askWindows().count)") }
  record("closing hands the keyboard back to the app that was in front", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")

  record("the status menu opens Ask… again", chooseFromStatusMenu("Ask…"), "menu item pressed")
  expect("the conversation is still there", timeout: 3) { (count(points[0]) == 4 && composerValue() == "", "texts \(askTexts())") }
  record("New Conversation is pressed", pressAsk("ask-new"), "pressed")
  expect("New Conversation empties the panel", timeout: 2) { (count(points[0]) == 0 && count("what is it") == 0, "texts \(askTexts())") }
  askFailureSteps()
  record("the close button is pressed", pressAsk("ask-close"), "pressed")
  record("the close button hands the keyboard back too", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")
  finish()
}

func settingsWindow() -> AXUIElement? {
  (attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []).first { attr($0, kAXTitleAttribute) as? String == "MEMO Settings" }
}

func askNoKeyScenario() {
  let before = geminiRequests().count
  openAskFromMenu()
  withABCInputSource {
    typeInAsk("hello")
    pressInAsk(Code.returnKey)
  }
  expect("with no key the panel asks for one, with Open Settings and Retry", timeout: 3) {
    (
      count("Add a Gemini API key in Settings, then retry.") == 1 && askElement("ask-open-settings") != nil
        && askElement("ask-retry") != nil, "texts \(askTexts())"
    )
  }
  record("no request reached Gemini", geminiRequests().count == before, "requests \(geminiRequests().count), before \(before)")
  record("Open Settings is pressed", pressAsk("ask-open-settings"), "pressed")
  expect("Open Settings opens MEMO Settings", timeout: 3) { (settingsWindow() != nil, "windows \((attr(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { attr($0, kAXTitleAttribute) as? String })") }
  let settings = require("the Settings window", settingsWindow())
  record(
    "Settings says the key comes from MEMO_GEMINI_KEY, so the keychain is not read",
    findElement(in: settings) { (attr($0, kAXValueAttribute) as? String)?.contains("MEMO_GEMINI_KEY") == true } != nil, "tree\n\(axTree(settings))")
  closeSettings()
  record("the Ask panel's close button is pressed", pressAsk("ask-close"), "pressed")
  record("closing the Ask panel hands the keyboard back to the app that was in front", wait(3) { frontmostPID() == previousPID }, "front pid \(frontmostPID().map(String.init) ?? "none"), expected \(previousPID)")
  finish()
}

/// Settings' element whose title, value or description is `text`. SwiftUI's buttons carry theirs as a description.
func settingsElement(_ text: String) -> AXUIElement? {
  settingsWindow().flatMap { window in
    findElement(in: window) { element in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute].contains { attr(element, $0) as? String == text } }
  }
}

func settingsIsKey() -> Bool {
  guard frontmostPID() == memoPID, let window = settingsWindow(), let focused = elementAttr(axApp, kAXFocusedWindowAttribute) else { return false }
  return CFEqual(focused, window)
}

/// Keys for Settings go to MEMO only while Settings is its key window and MEMO is in front.
func pressInSettings(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: String? = nil) {
  requireLive()
  guard settingsIsKey() || wait(0.6, until: settingsIsKey) else {
    bail("refused a key for Settings: it is not the key window, or MEMO is not in front (front pid \(frontmostPID().map(String.init) ?? "none"))")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
    event.flags = flags
    if let text, isDown {
      var units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
    }
    event.postToPid(memoPID)
    pause(0.012)
  }
}

func typeInSettings(_ text: String) {
  for character in text {
    let key = Character(character.lowercased())
    pressInSettings(keyCode(for: key), character.isUppercase ? .maskShift : [], text: String(character))
  }
}


func closeSettings() {
  let close = require("the Settings close button", settingsWindow().flatMap { elementAttr($0, kAXCloseButtonAttribute) })
  _ = AXUIElementPerformAction(close, kAXPressAction as CFString)
  record("Settings closes", wait(2) { settingsWindow() == nil }, "settings open: \(settingsWindow() != nil)")
}

func pressInSettingsWindow(_ title: String) -> Bool {
  guard let button = settingsElement(title) else { return false }
  return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
}

/// Whether the login keychain holds an item for `service`. Only its attributes are read, never the key.
func keychainHasItem(_ service: String) -> Bool {
  let security = Process()
  security.executableURL = URL(fileURLWithPath: "/usr/bin/security")
  security.arguments = ["find-generic-password", "-s", service, "-a", "api-key"]
  security.standardOutput = FileHandle.nullDevice
  security.standardError = FileHandle.nullDevice
  guard (try? security.run()) != nil else { return false }
  security.waitUntilExit()
  return security.terminationStatus == 0
}

/// The Gemini key row in Settings, with the keychain item a service of the run's own (MEMO_GEMINI_KEYCHAIN_SERVICE)
/// and no MEMO_GEMINI_KEY, as a new user meets it: Ask asks for a key, Open Settings takes one, Retry sends it, and
/// Remove takes it away again.
func askKeychainScenario() {
  let service = ProcessInfo.processInfo.environment["MEMO_GEMINI_KEYCHAIN_SERVICE"] ?? ""
  // MEMO reads the item only once Settings or Ask opens, so a run without a service of its own stops before that.
  guard service.hasPrefix("io.github.ikusaba-tohki-0415.memo.e2e-"), ProcessInfo.processInfo.environment["MEMO_GEMINI_KEY"] == nil else {
    record("the run gives MEMO a throwaway keychain service and no MEMO_GEMINI_KEY", false, "service \(service.debugDescription)")
    finish()
  }
  let notSet = "Not set. Ask uses a free key from Google AI Studio."
  let saved = "Saved in your login keychain."
  let noKey = "Add a Gemini API key in Settings, then retry."
  let key = "e2e-typed-key"
  record("the throwaway keychain item starts empty", !keychainHasItem(service), "service \(service)")
  let before = geminiRequests().count
  openAskFromMenu()
  withABCInputSource {
    typeInAsk("key check")
    pressInAsk(Code.returnKey)
  }
  expect("with nothing in the keychain item, Ask asks for a key", timeout: 3) {
    (count(noKey) == 1 && askElement("ask-open-settings") != nil && geminiRequests().count == before, "texts \(askTexts()), requests \(geminiRequests().count) (before \(before))")
  }

  record("Open Settings is pressed", pressAsk("ask-open-settings"), "pressed")
  expect("Open Settings opens MEMO Settings as the key window", timeout: 3) { (settingsIsKey(), "settings open \(settingsWindow() != nil)") }
  expect("Settings says no key is set", timeout: 3) { (settingsElement(notSet) != nil, "tree\n\(settingsWindow().map { axTree($0) } ?? "none")") }
  let field = require("the Gemini API key field", settingsWindow().flatMap { findElement(in: $0) { attr($0, kAXSubroleAttribute) as? String == "AXSecureTextField" } })
  _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
  expect("the key field takes the keyboard", timeout: 2) {
    let focused = elementAttr(axApp, kAXFocusedUIElementAttribute)
    return (focused.map { CFEqual($0, field) } ?? false, "focused \(focused.map(role) ?? "none")")
  }
  withABCInputSource { typeInSettings(key) }
  record("Save is pressed", pressInSettingsWindow("Save"), "pressed")
  expect("Save says the key is saved in the login keychain", timeout: 3) { (settingsElement(saved) != nil, "saved shown \(settingsElement(saved) != nil)") }
  record("the key is in the run's own keychain item", keychainHasItem(service), "service \(service)")
  closeSettings()

  record("Retry is pressed", pressAsk("ask-retry"), "pressed")
  expect("Retry sends the key saved in Settings and shows the answer", timeout: 5) {
    let last = geminiRequests().last
    return (geminiRequests().count == before + 1 && last?.key == key && last?.turns == ["key check"] && count("first point") == 1, "last request key \(last?.key ?? "none"), texts \(askTexts())")
  }

  pressInAsk(keyCode(for: ",", command: true), .maskCommand)
  expect("Cmd+, in the Ask panel opens Settings, which still says the key is saved", timeout: 3) { (settingsIsKey() && settingsElement(saved) != nil, "key \(settingsIsKey()), saved shown \(settingsElement(saved) != nil)") }
  record("Remove is pressed", pressInSettingsWindow("Remove"), "pressed")
  expect("Remove says no key is set again", timeout: 3) { (settingsElement(notSet) != nil, "not set shown \(settingsElement(notSet) != nil)") }
  record("the keychain item is gone", !keychainHasItem(service), "service \(service)")
  closeSettings()

  let asked = geminiRequests().count
  withABCInputSource {
    typeInAsk("after remove")
    pressInAsk(Code.returnKey)
  }
  expect("with the key removed, Ask asks for one again and nothing reaches Gemini", timeout: 3) {
    (count(noKey) == 1 && geminiRequests().count == asked, "texts \(askTexts()), requests \(geminiRequests().count) (before \(asked))")
  }
  record("the Ask panel's close button is pressed", pressAsk("ask-close"), "pressed")
  expect("the Ask panel closes", timeout: 3) { (askWindows().isEmpty, "windows \(askWindows().count)") }
  finish()
}

// MARK: The status menu

func statusItem() -> AXUIElement {
  require("MEMO's status item", elementAttr(axApp, "AXExtrasMenuBar").flatMap { children($0).first })
}

struct MenuLine: Equatable, CustomStringConvertible {
  let title: String
  let checked: Bool
  var description: String { (checked ? "✓ " : "") + title }
}

/// The status menu's lines as it shows them now, read by opening it through Accessibility and closing it again.
func statusMenuLines() -> [MenuLine] {
  let item = statusItem()
  func menu() -> AXUIElement? { children(item).first { role($0) == "AXMenu" } }
  _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
  guard wait(2, until: { menu() != nil }), let open = menu() else { return [] }
  let lines = children(open).filter { role($0) == "AXMenuItem" }.compactMap { line -> MenuLine? in
    guard let title = attr(line, kAXTitleAttribute) as? String, !title.isEmpty else { return nil }
    return MenuLine(title: title, checked: !(attr(line, "AXMenuItemMarkChar") as? String ?? "").isEmpty)
  }
  _ = AXUIElementPerformAction(open, kAXCancelAction as CFString)
  _ = wait(2) { menu() == nil }
  return lines
}

func expectMenu(_ name: String, timeout: Double = 3, _ matches: @escaping ([MenuLine]) -> Bool) {
  expect(name, timeout: timeout) {
    let lines = statusMenuLines()
    return (matches(lines), "menu \(lines)")
  }
}

func statusItemLabel() -> String { attr(statusItem(), kAXDescriptionAttribute) as? String ?? "" }

/// The notes folder made read-only, so saves fail; put back by `finish` and the watchdog however the run ends.
var lockedFolder: String?

func lockNotesFolder() {
  let folder = (notesPath as NSString).deletingLastPathComponent
  lockedFolder = folder
  try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
}

func unlockNotesFolder() {
  guard let folder = lockedFolder else { return }
  try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
  lockedFolder = nil
}

func notesHold(_ text: String) -> ([Sec]) -> Bool { { $0.contains { $0.items.contains { $0.text == text } } } }

func showPanelFromMenu() {
  record("the status menu offers Show Panel", chooseFromStatusMenu("Show Panel"), "menu item pressed")
  record("Show Panel opens the panel as the key window", wait(3) { panelIsKey() }, "key \(panelIsKey()), on screen \(panelBounds() != nil)")
}

/// Settings… from the status menu opens Settings without the keyboard when chosen through Accessibility, which is
/// no click of the user's, so steps that type in Settings open it with Cmd+, from the panel instead.
func openSettingsFromMenu() {
  record("the status menu offers Settings…", chooseFromStatusMenu("Settings…"), "menu item pressed")
  expect("Settings… opens MEMO Settings", timeout: 3) { (settingsWindow() != nil, "settings open \(settingsWindow() != nil)") }
}

/// Hides the panel the way a user does once it is in front: Escape out of any field, then Escape in the list.
func hidePanel() {
  if panelBounds() != nil, !panelIsKey() { showPanelFromMenu() }
  if panelBounds() != nil {
    requirePanelKey()
    backToList()
    press(Code.escape)
  }
  record("the panel is hidden", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
}

func openSettingsWithCommandComma() {
  showPanelFromMenu()
  requirePanelKey()
  press(",", .maskCommand)
  expect("Cmd+, with MEMO in front opens MEMO Settings as the key window", timeout: 3) { (settingsIsKey(), "settings open \(settingsWindow() != nil)") }
}

/// The status menu and what it opens, the notes-file warning, the panel hotkey recorder, and Quit.
func menuScenario() {
  preflightThenHide()

  expectMenu("the menu's first line says capture is on, with Shift") { $0.first == MenuLine(title: "Capture: on (⇧⇧)", checked: false) }
  record("Pause Capture is chosen", chooseFromStatusMenu("Pause Capture"), "menu item pressed")
  expectMenu("paused, the first line says so and Pause Capture is checked") {
    $0.first?.title == "Capture paused" && $0.contains(MenuLine(title: "Pause Capture", checked: true))
  }
  record("Pause Capture is chosen again", chooseFromStatusMenu("Pause Capture"), "menu item pressed")
  expectMenu("chosen again, capture is on and Pause Capture is not checked") {
    $0.first?.title == "Capture: on (⇧⇧)" && $0.contains(MenuLine(title: "Pause Capture", checked: false))
  }

  showPanelFromMenu()
  hidePanel()

  record("the status menu offers New Drawing", chooseFromStatusMenu("New Drawing"), "menu item pressed")
  expect("New Drawing opens the drawing window with MEMO in front", timeout: 3) {
    (drawingWindow() != nil && frontmostPID() == memoPID, "drawing windows \(drawingWindows().count), front pid \(frontmostPID().map(String.init) ?? "none")")
  }
  discardOpenDrawing()
  record("the empty drawing closes", drawingWindow() == nil, "drawing windows \(drawingWindows().count)")

  openSettingsFromMenu()
  closeSettings()
  openSettingsWithCommandComma()
  closeSettings()

  // Saves replace the file, so a folder that takes no new file refuses every save.
  showPanelFromMenu()
  requirePanelKey()
  expectField("Show Panel puts the caret in the composer") { $0 == .composer("") }
  lockNotesFolder()
  withABCInputSource {
    type("menu edit")
    press(Code.returnKey)
  }
  expectMenu("a save that fails puts a warning in the menu") { $0.contains { $0.title == "Can’t save the notes file" } }
  expect("and the status item says notes are not being saved") { (statusItemLabel() == "MEMO, notes are not being saved", "label \(statusItemLabel().debugDescription)") }
  record("the edit is not in the file yet", !(readSections().map(notesHold("menu edit")) ?? false), describe(readSections()))
  unlockNotesFolder()
  expectFile("once the folder takes files again, the next try saves the edit", timeout: 20, notesHold("menu edit"))
  expectMenu("and the warning leaves the menu") { !$0.isEmpty && !$0.contains { $0.title == "Can’t save the notes file" } }
  expect("and the status item is plain MEMO again") { (statusItemLabel() == "MEMO", "label \(statusItemLabel().debugDescription)") }
  hidePanel()

  openSettingsWithCommandComma()
  let recorder = require("the panel hotkey recorder showing ⌃⌥M", settingsElement("⌃⌥M"))
  _ = AXUIElementPerformAction(recorder, kAXPressAction as CFString)
  expect("the recorder waits for a shortcut", timeout: 2) { (settingsElement("Type a shortcut…") != nil, "waiting \(settingsElement("Type a shortcut…") != nil)") }
  withABCInputSource { pressInSettings(Code.hotkeyK, [.maskControl, .maskAlternate]) }
  expect("Control+Option+K becomes the panel hotkey", timeout: 2) { (settingsElement("⌃⌥K") != nil, "shows ⌃⌥K \(settingsElement("⌃⌥K") != nil)") }
  closeSettings()
  hidePanel()
  hotkey(Code.hotkeyK)
  record("Control+Option+K opens the panel as the key window", wait(3) { panelIsKey() }, "key \(panelIsKey()), on screen \(panelBounds() != nil)")
  hotkey(Code.hotkeyK)
  record("Control+Option+K hides it again", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")
  hotkey()
  record("Control+Option+M no longer opens the panel", !wait(1.5) { panelBounds() != nil }, "panel on screen: \(panelBounds() != nil)")

  record("the status menu offers Quit MEMO", chooseFromStatusMenu("Quit MEMO"), "menu item pressed")
  record("Quit MEMO ends MEMO", wait(5) { processGone(memoPID) }, "pid \(memoPID)")
  expectFile("the notes file holds the edit after quitting", notesHold("menu edit"))
  finish()
}

// MARK: Double taps that must not capture

/// The fixture's paragraph, `Plain start. **Bold part.** …`, selected in the throwaway Chrome, or nothing selected.
func selectInChrome(_ selected: Bool) {
  let script = selected
    ? "(() => { const s = getSelection(); s.selectAllChildren(document.querySelector('p')); return s.toString(); })()"
    : "(() => { getSelection().removeAllRanges(); return getSelection().toString(); })()"
  let shown = cdp(["eval", "fixture.html", script])
  guard selected == shown.contains("Bold part.") else { bail("the fixture's selection in Chrome is \(shown.debugDescription)") }
}

/// The captures in the notes file: each holds the fixture's bold text once.
func captures() -> Int { (readFile() ?? "").components(separatedBy: "**Bold part.**").count - 1 }

/// The left key of `modifier` tapped twice, as a hand does, while the throwaway Chrome or MEMO is in front.
func doubleTap(_ modifier: (code: CGKeyCode, flags: UInt64)) {
  requireLive()
  guard frontmostPID() == chromePID || frontmostPID() == memoPID else {
    bail("refused a double tap: front pid \(frontmostPID().map(String.init) ?? "none") is neither the throwaway Chrome \(chromePID) nor MEMO")
  }
  let source = CGEventSource(stateID: .hidSystemState)
  for _ in 0..<2 {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.code, keyDown: down)
      event?.type = .flagsChanged
      event?.flags = down ? CGEventFlags(rawValue: modifier.flags) : []
      event?.post(tap: .cghidEventTap)
      pause(down ? 0.06 : 0.12)
    }
  }
}

let shiftKey = (code: CGKeyCode(56), flags: CGEventFlags.maskShift.rawValue | 0x2)
let optionKey = (code: CGKeyCode(58), flags: CGEventFlags.maskAlternate.rawValue | 0x20)

/// Raised every time: after the status menu is opened and closed through Accessibility, Chrome stays the frontmost app
/// but its window no longer takes Cmd+C.
func chromeInFront() {
  raiseChrome()
  record("the throwaway Chrome is in front", wait(3) { frontmostPID() == chromePID }, "front pid \(frontmostPID().map(String.init) ?? "none"), Chrome \(chromePID)")
}

func expectCapture(_ name: String, tap modifier: (code: CGKeyCode, flags: UInt64) = shiftKey) {
  let before = captures()
  doubleTap(modifier)
  expect(name, timeout: 4) { (captures() == before + 1, "captures \(captures()), before \(before)") }
}

/// A double tap that must leave the notes file as it was, and the HUD that must say why, which shows for a second or two.
func expectNoCapture(_ name: String, tap modifier: (code: CGKeyCode, flags: UInt64) = shiftKey, saying reason: String? = nil) {
  let before = readFile()
  doubleTap(modifier)
  var said = false
  let changed = wait(2.5) {
    if let reason, !said { said = findElement(in: axApp) { attr($0, kAXValueAttribute) as? String == reason } != nil }
    return readFile() != before
  }
  record(name, !changed, changed ? "the notes file became \(describe(readSections()))" : "the notes file is unchanged")
  if let reason { record("and MEMO says \(reason.debugDescription)", said, "HUD seen \(said)") }
}

/// Settings' one plain text field; the Gemini key's is a secure one.
func neverCaptureField() -> AXUIElement? {
  settingsWindow().flatMap { findElement(in: $0) { role($0) == "AXTextField" && attr($0, kAXSubroleAttribute) as? String != "AXSecureTextField" } }
}

/// Replaces the text of Settings' "Never capture in" field, as a user selecting it all and typing does. Settings opens
/// from the panel, which is hidden again after: a panel left key while Chrome is in front refuses every capture.
func setNeverCaptureIn(_ text: String) {
  openSettingsWithCommandComma()
  let field = require("the Never capture in field", neverCaptureField())
  _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
  withABCInputSource {
    pressInSettings(keyCode(for: "a", command: true), .maskCommand)
    pressInSettings(Code.delete)
    typeInSettings(text)
  }
  expect("Never capture in reads \(text.debugDescription)", timeout: 2) {
    let value = neverCaptureField().flatMap { attr($0, kAXValueAttribute) as? String }
    return (value == text, "value \(value.debugDescription)")
  }
  closeSettings()
  hidePanel()
}

func setCaptureKey(_ title: String) {
  openSettingsWithCommandComma()
  let picker = require("the Capture selection picker", settingsWindow().flatMap { findElement(in: $0) { role($0) == "AXPopUpButton" } })
  _ = AXUIElementPerformAction(picker, kAXPressAction as CFString)
  func choice() -> AXUIElement? { findElement(in: picker) { role($0) == "AXMenuItem" && attr($0, kAXTitleAttribute) as? String == title } }
  let item = require("the picker's \(title) item", wait(2) { choice() != nil } ? choice() : nil)
  _ = AXUIElementPerformAction(item, kAXPressAction as CFString)
  expect("Capture selection is \(title)", timeout: 2) {
    let value = attr(picker, kAXValueAttribute) as? String ?? attr(picker, kAXTitleAttribute) as? String
    return (value == title, "picker shows \(value.debugDescription)")
  }
  closeSettings()
  hidePanel()
}

/// Each way a double tap in another app must not capture, each followed by the change that lets it capture again, in
/// a throwaway Chrome showing tests/probes/fixture.html.
func refuseScenario() {
  guard chromePID != 0, !cdpPort.isEmpty, NSRunningApplication(processIdentifier: chromePID) != nil else {
    record("the throwaway Chrome with the fixture is running", false, "E2E_CHROME_PID \(chromePID), port \(cdpPort)")
    finish()
  }
  raiseChrome()
  preflightThenHide()
  chromeInFront()
  selectInChrome(true)
  expectCapture("a Shift double tap on the selection in Chrome captures it")

  selectInChrome(false)
  expectNoCapture("with nothing selected, a Shift double tap adds nothing", saying: "Nothing selected")
  selectInChrome(true)

  record("Pause Capture is chosen", chooseFromStatusMenu("Pause Capture"), "menu item pressed")
  chromeInFront()
  expectNoCapture("paused, a Shift double tap adds nothing")
  record("Pause Capture is chosen again", chooseFromStatusMenu("Pause Capture"), "menu item pressed")
  chromeInFront()
  expectCapture("resumed, a Shift double tap captures again")

  showPanelFromMenu()
  requirePanelKey()
  backToList()
  press(Code.down)
  expectField("Down in the list selects a note, which Cmd+C would copy") { $0 == .list }
  expectNoCapture("while the panel has the keyboard, a Shift double tap adds nothing")
  press(Code.escape)
  record("Escape hides the panel", wait(2) { panelBounds() == nil }, "panel on screen: \(panelBounds() != nil)")

  setNeverCaptureIn("com.google.Chrome")
  chromeInFront()
  expectNoCapture("with Chrome in Never capture in, a Shift double tap adds nothing")
  setNeverCaptureIn("")
  chromeInFront()
  expectCapture("with the list cleared, a Shift double tap captures again")

  setCaptureKey("Double-tap ⌥ Option")
  expectMenu("the menu's first line says capture is on, with Option") { $0.first?.title == "Capture: on (⌥⌥)" }
  chromeInFront()
  expectCapture("an Option double tap captures", tap: optionKey)
  expectNoCapture("and a Shift double tap does not")
  setCaptureKey("Double-tap ⇧ Shift")
  chromeInFront()

  // The helper holds secure input itself, as a password field would; it ends with this process at the latest.
  EnableSecureEventInput()
  expectMenu("with secure input on, the menu's first line says capture is off") { $0.first?.title == "Capture: off while secure input is on" }
  chromeInFront()
  expectNoCapture("with secure input on, a Shift double tap adds nothing", saying: "Capture is off while secure input is on")
  DisableSecureEventInput()
  expectMenu("with secure input off again, capture is on") { $0.first?.title == "Capture: on (⇧⇧)" }
  chromeInFront()
  expectCapture("and a Shift double tap captures again")
  finish()
}

let watchdog = Thread {
  Thread.sleep(forTimeInterval: 360)
  record("run finished within its time budget", false, "still running after 360s")
  // Input sources are changed on the main thread, which is spinning its run loop.
  DispatchQueue.main.async {
    restoreInputSource()
    unlockNotesFolder()
    exit(1)
  }
  Thread.sleep(forTimeInterval: 3)
  exit(1)
}
watchdog.start()
switch arguments[0] {
case "run-quit": quitScenario()
case "run-attach": attachScenario()
case "run-plus": plusScenario()
case "run-draw": drawScenario()
case "run-dragout": dragOutScenario()
case "run-dragdemo": dragDemo()
case "run-trash": trashScenario()
case "run-cardlab": cardLabScenario()
case "run-ask": askScenario()
case "run-ask-nokey": askNoKeyScenario()
case "run-ask-keychain": askKeychainScenario()
case "run-menu": menuScenario()
case "run-refuse": refuseScenario()
default: scenario()
}
