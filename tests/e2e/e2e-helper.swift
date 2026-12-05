import AppKit
import ApplicationServices
import Carbon

let notesPath = CommandLine.arguments[1]
let sentinel = CommandLine.arguments[2]
let expected = CommandLine.arguments[3]
let fixtureURL = CommandLine.arguments[4]
let windowTitle = CommandLine.arguments[5]
/// The fixture opens in a Chrome of its own, on this throwaway profile, never in the owner's Chrome.
let chromeProfile = CommandLine.arguments[6]
/// Where the fake Gemini (tests/e2e/fake-gemini.py) writes each request it gets.
let geminiDir = CommandLine.arguments[7]
let memoPID = pid_t(CommandLine.arguments[8])!

/// The owner's input source while the run types through ABC, put back by `fail` too.
var switchedFrom: TISInputSource?

func fail(_ message: String) -> Never {
  print("FAIL: \(message)")
  if let switchedFrom, TISSelectInputSource(switchedFrom) != noErr { print("FAIL: the input source was not put back") }
  closeFixtureWindows()
  exit(1)
}

func ax(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

/// The Chrome started on `chromeProfile`, told apart from the owner's by its command line.
func runningChrome() -> NSRunningApplication? {
  let pgrep = Process()
  let out = Pipe()
  pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
  pgrep.arguments = ["-f", "--", "Google Chrome --user-data-dir=\(chromeProfile)"]
  pgrep.standardOutput = out
  guard (try? pgrep.run()) != nil else { return nil }
  pgrep.waitUntilExit()
  let pid = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    .split(separator: "\n").first.flatMap { pid_t($0) }
  return pid.flatMap(NSRunningApplication.init(processIdentifier:))
}

/// Chrome builds its accessibility tree only for clients that ask, and lists only windows on the current Space.
func fixtureWindows() -> [AXUIElement] {
  guard let chrome = runningChrome() else { return [] }
  let app = AXUIElementCreateApplication(chrome.processIdentifier)
  AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  let windows = ax(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
  return windows.filter { (ax($0, kAXTitleAttribute) as? String)?.hasPrefix(windowTitle) == true }
}

func closeFixtureWindows() {
  for window in fixtureWindows() {
    if let button = ax(window, kAXCloseButtonAttribute) {
      AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
    }
  }
}

func probeIsFocused(_ chrome: NSRunningApplication) -> Bool {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == chrome.processIdentifier,
    let focused = ax(AXUIElementCreateApplication(chrome.processIdentifier), kAXFocusedWindowAttribute)
  else { return false }
  return (ax(focused as! AXUIElement, kAXTitleAttribute) as? String)?.hasPrefix(windowTitle) == true
}

/// What holds the keyboard instead, for a failure that happens rarely and only under load.
func focusReport(_ chrome: NSRunningApplication) -> String {
  let front = NSWorkspace.shared.frontmostApplication
  let focused = ax(AXUIElementCreateApplication(chrome.processIdentifier), kAXFocusedWindowAttribute)
  let title = focused.flatMap { ax($0 as! AXUIElement, kAXTitleAttribute) as? String } ?? "none"
  return "front \(front?.bundleIdentifier ?? "none") pid \(front?.processIdentifier ?? 0), Chrome's focused window \(title.debugDescription), load \(String(format: "%.2f", loadAverage()))"
}

func loadAverage() -> Double {
  var load = [Double](repeating: 0, count: 1)
  return getloadavg(&load, 1) == 1 ? load[0] : -1
}

func memoWindowFrame(level: CGWindowLevelKey) -> CGRect? {
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  for window in windows where window[kCGWindowOwnerName as String] as? String == "MEMO" {
    guard window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(level)),
      let bounds = window[kCGWindowBounds as String] as? [String: Double]
    else { continue }
    return CGRect(x: bounds["X"]!, y: bounds["Y"]!, width: bounds["Width"]!, height: bounds["Height"]!)
  }
  return nil
}

func memoPanelFrame() -> CGRect? { memoWindowFrame(level: .floatingWindow) }

func click(_ point: CGPoint) {
  for type in [CGEventType.leftMouseDown, .leftMouseUp] {
    post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
  }
}

func post(_ event: CGEvent?) {
  event?.post(tap: .cghidEventTap)
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
    event?.flags = flags
    post(event)
  }
}

func shift(down: Bool) {
  let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 56, keyDown: down)
  event?.type = .flagsChanged
  event?.flags = down ? .maskShift : []
  post(event)
}

/// NSWorkspace only refreshes its frontmost app while a run loop spins, so every wait spins one.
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
    pause(0.05)
  }
  return condition()
}

/// What a step acts on or reads, or the end of the run when it does not show up within `seconds`.
func require<T>(_ what: String, within seconds: Double = 0, _ lookup: () -> T?) -> T {
  var found: T?
  _ = wait(seconds) {
    found = lookup()
    return found != nil
  }
  guard let found else { fail("\(what) never showed up") }
  return found
}

func commandDoubleTap() {
  for _ in 0..<2 {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: 55, keyDown: down)
      event?.type = .flagsChanged
      event?.flags = down ? .maskCommand : []
      post(event)
      Thread.sleep(forTimeInterval: down ? 0.06 : 0.12)
    }
  }
}

let memoApp = AXUIElementCreateApplication(memoPID)

func askWindow() -> AXUIElement? {
  (ax(memoApp, kAXWindowsAttribute) as? [AXUIElement] ?? []).first { ax($0, "AXIdentifier") as? String == "ask-panel" }
}

func findElement(in element: AXUIElement, where matches: (AXUIElement) -> Bool) -> AXUIElement? {
  if matches(element) { return element }
  for child in ax(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
    if let found = findElement(in: child, where: matches) { return found }
  }
  return nil
}

/// The quote card's text: SwiftUI combines its app line and the quoted text into one element.
func askQuote() -> String? {
  guard let window = askWindow(), let card = findElement(in: window, where: { ax($0, "AXIdentifier") as? String == "ask-quote" })
  else { return nil }
  return [kAXDescriptionAttribute, kAXValueAttribute, kAXTitleAttribute].compactMap { ax(card, $0) as? String }.joined(separator: " ")
}

/// The Ask panel's empty composer, when it holds the keyboard with MEMO in front.
func askComposerFocused() -> Bool {
  guard NSWorkspace.shared.frontmostApplication?.processIdentifier == memoPID, let window = askWindow(),
    let focused = ax(memoApp, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID()
  else { return false }
  let field = focused as! AXUIElement
  guard ["AXTextField", "AXTextArea"].contains(ax(field, kAXRoleAttribute) as? String),
    let owner = ax(field, kAXWindowAttribute), CFEqual(owner, window)
  else { return false }
  return (ax(field, kAXValueAttribute) as? String ?? "") == ""
}

/// Keys for the Ask panel go to MEMO by pid, and only while its composer holds the keyboard.
func pressInAsk(_ code: CGKeyCode) {
  guard wait(2, until: askComposerFocused) else { fail("refused a key for the Ask panel: its composer does not hold the keyboard") }
  let source = CGEventSource(stateID: .hidSystemState)
  for isDown in [true, false] {
    // Without flags of its own the key takes the source's modifier state, which can still hold the Command tap's flag.
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
    event.flags = []
    event.postToPid(memoPID)
    Thread.sleep(forTimeInterval: 0.02)
  }
}

/// The text of each turn of each request the fake Gemini got, oldest first.
func geminiRequests() -> [[String]] {
  let text = (try? String(contentsOfFile: geminiDir + "/requests.jsonl", encoding: .utf8)) ?? ""
  return text.split(separator: "\n").compactMap { line in
    guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
      let contents = (entry["body"] as? [String: Any])?["contents"] as? [[String: Any]]
    else { return nil }
    return contents.map { (($0["parts"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
  }
}

guard AXIsProcessTrusted() else { fail("this shell is not Accessibility-trusted") }
let opener = Process()
opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
opener.arguments = [
  "-na", "Google Chrome", "--args", "--user-data-dir=\(chromeProfile)", "--no-first-run", "--no-default-browser-check",
  "--disable-features=Translate", "--new-window", fixtureURL,
]
try opener.run()
opener.waitUntilExit()
let opened = wait(10) {
  runningChrome()?.activate()
  return !fixtureWindows().isEmpty
}
guard opened, let chrome = runningChrome(), let window = fixtureWindows().first
else { fail("fixture window did not open in Chrome") }

let focused = (1...3).contains { _ in
  AXUIElementPerformAction(window, kAXRaiseAction as CFString)
  chrome.activate()
  return wait(1.5, until: { probeIsFocused(chrome) })
}
guard focused else { fail("fixture window never became focused") }

guard !wait(1.5, until: { memoPanelFrame() != nil }) else { fail("MEMO showed its panel at launch with an existing notes file") }
guard wait(2, until: { probeIsFocused(chrome) }) else { fail("fixture window lost focus after hiding the panel (\(focusReport(chrome)))") }

var origin = CGPoint.zero
var size = CGSize.zero
AXValueGetValue(ax(window, kAXPositionAttribute) as! AXValue, .cgPoint, &origin)
AXValueGetValue(ax(window, kAXSizeAttribute) as! AXValue, .cgSize, &size)
click(CGPoint(x: origin.x + size.width * 0.75, y: origin.y + size.height * 0.85))
Thread.sleep(forTimeInterval: 0.3)

guard probeIsFocused(chrome) else { fail("focus left the fixture window before select-all") }
key(0, .maskCommand)
Thread.sleep(forTimeInterval: 0.4)

let pasteboard = NSPasteboard.general
let changeCountBefore = pasteboard.changeCount
guard probeIsFocused(chrome) else { fail("focus left the fixture window before the double tap") }
shift(down: true)
Thread.sleep(forTimeInterval: 0.06)
shift(down: false)
Thread.sleep(forTimeInterval: 0.12)
shift(down: true)
Thread.sleep(forTimeInterval: 0.06)
shift(down: false)

var sawNothingSelectedHUD = false
let captured = wait(4) {
  if memoWindowFrame(level: .statusWindow) != nil { sawNothingSelectedHUD = true }
  return (try? String(contentsOfFile: notesPath, encoding: .utf8))?.contains(expected) == true
}
Thread.sleep(forTimeInterval: 0.3)
let clipboard = pasteboard.string(forType: .string)
let panelShown = memoPanelFrame() != nil
let focusKept = probeIsFocused(chrome)

// A Command double tap with the selection still active: the Ask panel opens on a new conversation quoting it, with the
// caret in its composer, and Return on the empty composer asks Gemini to explain it.
guard captured, clipboard == sentinel, focusKept else { fail("the capture before the Command double tap did not pass (captured \(captured), clipboard \(clipboard.map { $0.debugDescription } ?? "nil"), focus kept \(focusKept))") }
guard probeIsFocused(chrome) else { fail("focus left the fixture window before the Command double tap") }
commandDoubleTap()
let quote = require("the Ask panel's quote card", within: 4) { askQuote() }
let quoteHoldsSelection = quote.contains("Bold part.") && quote.contains("Italic part.")
let composerFocused = wait(2, until: askComposerFocused)
let clipboardAfterAsk = pasteboard.string(forType: .string)
pressInAsk(36)
let explainRequest = require("a request to the fake Gemini", within: 5) { geminiRequests().first }
let askedAboutSelection =
  explainRequest.count == 1 && explainRequest[0].contains("<selection>") && explainRequest[0].contains("Bold part.")
  && explainRequest[0].hasSuffix("これを説明して")
let answered = wait(5) {
  askWindow().flatMap { window in
    findElement(in: window) { element in [kAXValueAttribute, kAXDescriptionAttribute].contains { ax(element, $0) as? String == "first point" } }
  } != nil
}
pressInAsk(53)
let askClosed = wait(3) { askWindow() == nil }
let focusBack = wait(3) { probeIsFocused(chrome) }
print("quote card: \(quote.debugDescription)")
print("Gemini got: \(geminiRequests())")
guard quoteHoldsSelection else { fail("the quote card does not hold the selected text") }
guard composerFocused else { fail("the Ask panel's composer did not have the keyboard") }
guard clipboardAfterAsk == sentinel else { fail("the clipboard after the Command double tap was \(clipboardAfterAsk.map { $0.debugDescription } ?? "nil"), not \(sentinel.debugDescription)") }
guard askedAboutSelection else { fail("Return on the empty composer did not ask これを説明して about the selection") }
guard answered else { fail("the fake Gemini's answer did not show in the Ask panel") }
guard askClosed else { fail("Escape did not close the Ask panel") }
guard focusBack else { fail("closing the Ask panel did not give the keyboard back to the fixture window (\(focusReport(chrome)))") }

// Both Shift keys with the selection still active: typing goes to the panel and nothing new is captured.
let notesBeforeChord = try? String(contentsOfFile: notesPath, encoding: .utf8)
guard probeIsFocused(chrome) else { fail("focus left the fixture window before both Shifts") }
for (code, device) in [(CGKeyCode(56), UInt64(0x2)), (60, 0x6), (56, 0x4), (60, 0)] {
  let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: device != 0)
  event?.type = .flagsChanged
  event?.flags = device == 0 ? [] : CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | device)
  post(event)
  Thread.sleep(forTimeInterval: 0.04)
}
Thread.sleep(forTimeInterval: 0.6)
// Typing right after the chord has to reach the panel: d, o, g, then Return saves a note.
// A Japanese input method would turn the keys into kana, so type through the ABC layout and put the owner's back.
// U.S., the only layout a CI runner has, types the same letters as ABC, so it is kept.
let ownInputSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
let ownID = TISGetInputSourceProperty(ownInputSource, kTISPropertyInputSourceID)
  .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
guard ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(ownID) || (TISCreateInputSourceList([kTISPropertyInputSourceID: "com.apple.keylayout.ABC"] as CFDictionary, false)?
  .takeRetainedValue() as? [TISInputSource])?.first.map({ TISSelectInputSource($0) == noErr }) == true
else { fail("could not switch to the ABC layout, so no keys were typed") }
switchedFrom = ownInputSource
Thread.sleep(forTimeInterval: 0.3)
for code: CGKeyCode in [2, 31, 5, 36] { key(code, []); Thread.sleep(forTimeInterval: 0.05) }
Thread.sleep(forTimeInterval: 0.2)
guard TISSelectInputSource(ownInputSource) == noErr else { fail("the input source was not put back") }
switchedFrom = nil
let chordFocusedPanel = wait(3) {
  (try? String(contentsOfFile: notesPath, encoding: .utf8))?.contains("- [ ] dog") == true
}
let notesAfterChord = (try? String(contentsOfFile: notesPath, encoding: .utf8)) ?? ""
let chordCapturedNothing = notesAfterChord.replacingOccurrences(of: "- [ ] dog\n", with: "") == notesBeforeChord
closeFixtureWindows()

print("pasteboard changed during capture: \(pasteboard.changeCount != changeCountBefore)")
print("note captured with \(expected): \(captured)")
print("clipboard after capture: \(clipboard.map { $0.debugDescription } ?? "nil")")
print("panel shown by capture: \(panelShown)")
print("nothing-selected HUD seen: \(sawNothingSelectedHUD)")
print("Chrome stayed frontmost with the fixture focused: \(focusKept)")
print("typing after both Shifts made a note in the panel: \(chordFocusedPanel)")
print("both Shifts captured nothing: \(chordCapturedNothing)")
guard captured else { fail("notes file never gained \(expected)") }
guard clipboard == sentinel else { fail("clipboard was not restored to \(sentinel.debugDescription)") }
guard panelShown else { fail("capture did not show the hidden panel") }
guard focusKept else { fail("showing the panel took focus from Chrome") }
guard chordFocusedPanel else { fail("typing after both Shifts did not reach the panel") }
guard chordCapturedNothing else { fail("both Shifts changed the notes file") }
print("PASS")
