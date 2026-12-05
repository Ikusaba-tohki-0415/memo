import AppKit
import QuartzCore
import ApplicationServices
import Carbon

let notesPath = CommandLine.arguments[1]
let windowTitle = CommandLine.arguments[2]

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

/// The owner's input source while a step types through ABC, put back however the run ends.
var ownInputSource: TISInputSource?

func fail(_ message: String) -> Never {
  log("FAIL: \(message)")
  if let own = ownInputSource { TISSelectInputSource(own) }
  exit(1)
}

func ax(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
}

func frame(of element: AXUIElement) -> CGRect? {
  guard let pos = ax(element, kAXPositionAttribute), let size = ax(element, kAXSizeAttribute) else { return nil }
  var p = CGPoint.zero
  var s = CGSize.zero
  AXValueGetValue(pos as! AXValue, .cgPoint, &p)
  AXValueGetValue(size as! AXValue, .cgSize, &s)
  return CGRect(origin: p, size: s)
}

func children(_ element: AXUIElement) -> [AXUIElement] { ax(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

func find(_ root: AXUIElement, depth: Int = 0, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
  if match(root) { return root }
  guard depth < 40 else { return nil }
  for child in children(root) { if let hit = find(child, depth: depth + 1, match) { return hit } }
  return nil
}

func app(_ bundleID: String) -> NSRunningApplication? {
  NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
}

func chromeWithWindow() -> (NSRunningApplication, AXUIElement)? {
  for chrome in NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome") {
    let element = AXUIElementCreateApplication(chrome.processIdentifier)
    AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    let windows = ax(element, kAXWindowsAttribute) as? [AXUIElement] ?? []
    if let window = windows.first(where: { (ax($0, kAXTitleAttribute) as? String)?.hasPrefix(windowTitle) == true }) {
      return (chrome, window)
    }
  }
  return nil
}

func chromeWindow() -> AXUIElement? { chromeWithWindow()?.1 }

func domElement(_ id: String) -> AXUIElement? {
  guard let window = chromeWindow() else { return nil }
  return find(window) { (ax($0, "AXDOMIdentifier") as? String) == id }
}

/// The recording window is shorter than the article, so later paragraphs start below the fold.
func visibleElement(_ id: String) -> AXUIElement? {
  guard let element = domElement(id) else { return nil }
  AXUIElementPerformAction(element, "AXScrollToVisible" as CFString)
  wait(0.5)
  guard let element = domElement(id), let rect = frame(of: element),
    let window = chromeWindow().flatMap(frame(of:)), window.contains(CGPoint(x: rect.minX + 40, y: rect.minY + 12))
  else { return nil }
  return element
}

func memoElement(prefix: String) -> AXUIElement? {
  guard let memo = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.ikusaba-tohki-0415.memo").first
    ?? NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "MEMO" })
  else { return nil }
  let element = AXUIElementCreateApplication(memo.processIdentifier)
  for window in ax(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
    if let hit = find(window, { e in
      let value = (ax(e, kAXValueAttribute) as? String) ?? (ax(e, kAXDescriptionAttribute) as? String) ?? ""
      return value.hasPrefix(prefix)
    }) { return hit }
  }
  return nil
}

func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

func waitFor(_ what: String, timeout: Double = 6, _ condition: () -> Bool) {
  let deadline = Date().addingTimeInterval(timeout)
  while !condition() {
    if Date() > deadline { fail("timed out waiting for \(what)") }
    wait(0.05)
  }
}

func notes() -> String { (try? String(contentsOfFile: notesPath, encoding: .utf8)) ?? "" }

let source = CGEventSource(stateID: .hidSystemState)

func post(_ event: CGEvent?) {
  event?.post(tap: .cghidEventTap)
  wait(0.004)
}

func mouse(_ type: CGEventType, _ point: CGPoint, clicks: Int = 1) {
  let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
  event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
  // A click must not pick up a modifier from the shared event state, or Control turns it into a context menu.
  event?.flags = []
  post(event)
}

var cursor = NSEvent.mouseLocation.flipped

extension CGPoint {
  var flipped: CGPoint { CGPoint(x: x, y: (NSScreen.screens.first?.frame.height ?? 0) - y) }
}

func glide(to target: CGPoint, duration: Double = 0.55, dragging: Bool = false) {
  let start = cursor
  let steps = max(Int(duration * 60), 1)
  for i in 1...steps {
    let t = Double(i) / Double(steps)
    let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    let p = CGPoint(x: start.x + (target.x - start.x) * e, y: start.y + (target.y - start.y) * e)
    mouse(dragging ? .leftMouseDragged : .mouseMoved, p)
    wait(duration / Double(steps))
  }
  cursor = target
}

func click(_ point: CGPoint, modifiers: CGEventFlags = []) {
  glide(to: point)
  let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
  let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
  down?.flags = modifiers
  up?.flags = modifiers
  post(down)
  wait(0.06)
  post(up)
}

func drag(from a: CGPoint, to b: CGPoint, duration: Double = 1.0) {
  glide(to: a)
  mouse(.leftMouseDown, a)
  wait(0.12)
  glide(to: b, duration: duration, dragging: true)
  wait(0.12)
  mouse(.leftMouseUp, b)
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags = [], hold: Double = 0.03) {
  let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
  down?.flags = flags
  up?.flags = flags
  post(down)
  wait(hold)
  post(up)
}

func modifierTap(_ code: CGKeyCode, _ flag: CGEventFlags) {
  let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
  down?.type = .flagsChanged
  down?.flags = flag
  post(down)
  wait(0.05)
  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
  up?.type = .flagsChanged
  up?.flags = []
  post(up)
}

/// Left Shift, then right Shift, then both up, with the device bits a real keyboard sets.
func bothShifts() {
  for (code, device) in [(CGKeyCode(56), UInt64(0x2)), (60, 0x6), (56, 0x4), (60, 0)] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: device != 0)
    event?.type = .flagsChanged
    event?.flags = device == 0 ? [] : CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | device)
    post(event)
    wait(0.05)
  }
}

/// Left Command, then left and right Shift, then all of them up, with the device bits a real keyboard sets.
func commandBothShifts() {
  let command = CGEventFlags.maskCommand.rawValue | 0x8
  let shift = CGEventFlags.maskShift.rawValue
  let steps: [(CGKeyCode, UInt64)] = [
    (55, command), (56, command | shift | 0x2), (60, command | shift | 0x6), (56, command | shift | 0x4), (60, command), (55, 0),
  ]
  for (code, flags) in steps {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: flags != 0 && flags != command)
    event?.type = .flagsChanged
    event?.flags = CGEventFlags(rawValue: flags)
    post(event)
    wait(0.05)
  }
}

func doubleShift() {
  modifierTap(56, .maskShift)
  wait(0.12)
  modifierTap(56, .maskShift)
}

/// The key on the current layout that types `character` unshifted, so MEMO sees the keyCode a real keyboard sends.
func layoutKey(for character: Character) -> CGKeyCode? {
  guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
    let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
  else { return nil }
  let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
  return data.withUnsafeBytes { bytes -> CGKeyCode? in
    guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
    for code in UInt16(0)..<128 {
      var deadKeys: UInt32 = 0
      var length = 0
      var chars = [UniChar](repeating: 0, count: 4)
      let status = UCKeyTranslate(
        layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
        &deadKeys, chars.count, &length, &chars)
      if status == noErr, length == 1, String(utf16CodeUnits: chars, count: 1) == String(character) { return code }
    }
    return nil
  }
}

/// Keys go only to MEMO, so a focus change mid-demo cannot type into another app.
func type(_ text: String, cps: Double = 16) {
  guard let memo = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.ikusaba-tohki-0415.memo").first else {
    fail("MEMO is not running")
  }
  for ch in text {
    let lower = Character(ch.lowercased())
    let code = layoutKey(for: lower) ?? layoutKey(for: ch) ?? 0
    let shifted = ch.isUppercase || (layoutKey(for: lower) == nil && layoutKey(for: ch) == nil)
    var utf16 = Array(String(ch).utf16)
    for isDown in [true, false] {
      let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown)
      event?.flags = shifted ? .maskShift : []
      event?.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
      event?.postToPid(memo.processIdentifier)
      wait(0.012)
    }
    wait(1 / cps + Double.random(in: 0...0.03))
  }
}

enum Key {
  static let ret: CGKeyCode = 36, space: CGKeyCode = 49, escape: CGKeyCode = 53, up: CGKeyCode = 126
  static let down: CGKeyCode = 125, f: CGKeyCode = 3, m: CGKeyCode = 46, z: CGKeyCode = 6
}

final class Caption {
  let window: NSPanel
  let label = NSTextField(labelWithString: "")
  let keys = NSTextField(labelWithString: "")

  init() {
    window = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 64), styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    window.level = .screenSaver
    window.isOpaque = false
    window.backgroundColor = .clear
    window.ignoresMouseEvents = true
    window.hasShadow = true
    window.collectionBehavior = [.canJoinAllSpaces, .stationary]
    let blur = NSVisualEffectView()
    blur.material = .hudWindow
    blur.state = .active
    blur.blendingMode = .behindWindow
    blur.wantsLayer = true
    blur.layer?.cornerRadius = 16
    blur.layer?.masksToBounds = true
    window.contentView = blur
    label.font = .systemFont(ofSize: 19, weight: .semibold)
    label.textColor = .white
    keys.font = .monospacedSystemFont(ofSize: 17, weight: .medium)
    keys.textColor = NSColor(red: 1, green: 0.72, blue: 0.6, alpha: 1)
    let stack = NSStackView(views: [label, keys])
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    blur.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: blur.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
    ])
    window.alphaValue = 0
  }

  func show(_ text: String, keys keyText: String = "") {
    label.stringValue = text
    keys.stringValue = keyText
    keys.isHidden = keyText.isEmpty
    let width = label.intrinsicContentSize.width + (keyText.isEmpty ? 0 : keys.intrinsicContentSize.width + 14) + 56
    let screen = NSScreen.screens[0].visibleFrame
    window.setFrame(NSRect(x: screen.midX - width / 2, y: screen.minY + 26, width: width, height: 58), display: true)
    window.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { $0.duration = 0.25; window.animator().alphaValue = 1 }
    wait(0.3)
  }

  func hide() {
    NSAnimationContext.runAnimationGroup { $0.duration = 0.25; window.animator().alphaValue = 0 }
    wait(0.3)
  }
}

func centerLeft(of rect: CGRect, inset: CGFloat = 2) -> CGPoint { CGPoint(x: rect.minX + inset, y: rect.minY + 12) }

func textBounds(_ element: AXUIElement, location: Int, length: Int) -> CGRect? {
  var range = CFRange(location: location, length: length)
  guard let value = AXValueCreate(.cfRange, &range) else { return nil }
  var out: AnyObject?
  guard
    AXUIElementCopyParameterizedAttributeValue(
      element, kAXBoundsForRangeParameterizedAttribute as CFString, value, &out) == .success, let out
  else { return nil }
  var rect = CGRect.zero
  AXValueGetValue(out as! AXValue, .cgRect, &rect)
  return rect.isEmpty ? nil : rect
}

func staticTexts(in element: AXUIElement) -> [AXUIElement] {
  var out: [AXUIElement] = []
  func walk(_ e: AXUIElement) {
    if (ax(e, kAXRoleAttribute) as? String) == kAXStaticTextRole { out.append(e) }
    for c in children(e) { walk(c) }
  }
  walk(element)
  return out
}

/// Drag-selects from the first character of `id` through the end of the static text run containing `endsWith`.
func selectInPage(_ id: String, through endsWith: String) {
  guard let paragraph = visibleElement(id), let paragraphFrame = frame(of: paragraph) else { fail("no #\(id)") }
  let texts = staticTexts(in: paragraph)
  var start = centerLeft(of: paragraphFrame)
  if let first = texts.first, let r = textBounds(first, location: 0, length: 1) {
    start = CGPoint(x: r.minX + 1, y: r.midY)
  }
  var end = CGPoint(x: paragraphFrame.maxX - 4, y: paragraphFrame.maxY - 10)
  for text in texts {
    guard let value = ax(text, kAXValueAttribute) as? String, let range = value.range(of: endsWith) else { continue }
    let offset = value.distance(from: value.startIndex, to: range.upperBound) - 1
    if let r = textBounds(text, location: offset, length: 1) { end = CGPoint(x: r.maxX, y: r.midY) }
    break
  }
  drag(from: start, to: end, duration: 1.1)
}

func tripleClick(_ id: String) {
  guard let element = visibleElement(id), let rect = frame(of: element) else { fail("no #\(id)") }
  let point = CGPoint(x: rect.minX + 40, y: rect.minY + 12)
  glide(to: point)
  for n in 1...3 {
    mouse(.leftMouseDown, point, clicks: n)
    mouse(.leftMouseUp, point, clicks: n)
    wait(0.08)
  }
}

/// A part of MEMO's drawing window, found by the identifier the app gives it.
func drawingPart(_ identifier: String) -> AXUIElement? {
  guard let memo = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.ikusaba-tohki-0415.memo").first else { return nil }
  let app = AXUIElementCreateApplication(memo.processIdentifier)
  for window in ax(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] where (ax(window, kAXTitleAttribute) as? String) == "Drawing" {
    if let hit = find(window, { (ax($0, "AXIdentifier") as? String) == identifier }) { return hit }
  }
  return nil
}

func drawingFrame(_ identifier: String) -> CGRect {
  var found: CGRect?
  waitFor("drawing part \(identifier)") {
    found = drawingPart(identifier).flatMap(frame(of:))
    return found != nil
  }
  return found!
}

func clickDrawing(_ identifier: String) {
  let rect = drawingFrame(identifier)
  click(CGPoint(x: rect.midX, y: rect.midY))
  wait(0.35)
}

/// A drag across the canvas, `x` and `y` measured from its top left.
func sketch(from a: CGPoint, to b: CGPoint, duration: Double = 0.7) {
  let canvas = drawingFrame("drawing-canvas")
  drag(from: CGPoint(x: canvas.minX + a.x, y: canvas.minY + a.y), to: CGPoint(x: canvas.minX + b.x, y: canvas.minY + b.y), duration: duration)
  wait(0.25)
}

/// A Japanese input method would turn typed letters into kana, so the word is typed through the ABC layout and the
/// owner's input source is put back.
func typeThroughABC(_ text: String) {
  let own = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
  ownInputSource = own
  let abc = (TISCreateInputSourceList([kTISPropertyInputSourceID: "com.apple.keylayout.ABC"] as CFDictionary, false)?
    .takeRetainedValue() as? [TISInputSource])?.first
  if let abc { TISSelectInputSource(abc); wait(0.3) }
  type(text, cps: 9)
  wait(0.2)
  TISSelectInputSource(own)
  ownInputSource = nil
}

func card(_ prefix: String) -> CGRect {
  var found: CGRect?
  waitFor("card \(prefix)") {
    found = memoElement(prefix: prefix).flatMap(frame(of:))
    return found != nil
  }
  return found!
}

NSApplication.shared.setActivationPolicy(.accessory)
let caption = Caption()
let backdrop = NSWindow(
  contentRect: NSScreen.screens[0].visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
backdrop.collectionBehavior = [.canJoinAllSpaces, .stationary]
let gradient = NSView()
gradient.wantsLayer = true
let layer = CAGradientLayer()
layer.colors = [
  NSColor(red: 0.93, green: 0.84, blue: 0.78, alpha: 1).cgColor, NSColor(red: 0.80, green: 0.83, blue: 0.90, alpha: 1).cgColor,
]
layer.startPoint = CGPoint(x: 0, y: 1)
layer.endPoint = CGPoint(x: 1, y: 0)
gradient.layer = layer
backdrop.contentView = gradient
backdrop.orderFrontRegardless()
wait(0.3)
waitFor("chrome window", timeout: 20) { chromeWithWindow() != nil }
waitFor("the article in Chrome's accessibility tree", timeout: 20) { domElement("p1") != nil }
let chromeApp = chromeWithWindow()!.0

/// Frontmost is not enough: activation can leave the article window under the backdrop, and the drag must land on the article.
func focusChrome() {
  chromeApp.activate()
  if let window = chromeWindow() { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
  waitFor("chrome frontmost") { NSWorkspace.shared.frontmostApplication?.processIdentifier == chromeApp.processIdentifier }
  waitFor("the article on top") {
    guard let rect = domElement("p1").flatMap(frame(of:)) else { return false }
    var hit: AXUIElement?
    var pid: pid_t = 0
    return AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(rect.midX), Float(rect.midY), &hit) == .success
      && hit.map { AXUIElementGetPid($0, &pid) == .success } == true && pid == chromeApp.processIdentifier
  }
}

focusChrome()
wait(1.0)
caption.show("MEMO keeps what you read, one gesture away")
wait(2.4)

caption.show("Select text in any app")
selectInPage("p1", through: "make.")
wait(0.4)
caption.show("Tap Shift twice", keys: "⇧ ⇧")
doubleShift()
waitFor("first capture") { notes().contains("**Plain text outlives every app.**") }
wait(2.2)

caption.show("Bold, italics, code and links stay Markdown")
selectInPage("p2", through: "forgetting")
wait(0.3)
doubleShift()
waitFor("second capture") { notes().contains("*cheaper than forgetting*") }
wait(2.0)

caption.show("Any language, any app")
tripleClick("p4")
wait(0.3)
doubleShift()
waitFor("japanese capture") { notes().contains("ローカルファースト") }
wait(2.0)

caption.show("Press both Shifts and just type", keys: "⇧ + ⇧")
bothShifts()
wait(0.6)
type("Ask: what breaks if two Macs edit notes.md at once?")
wait(0.3)
key(Key.ret)
waitFor("typed note") { notes().contains("what breaks if two Macs") }
wait(1.0)
key(Key.escape)
wait(0.4)

key(Key.escape)
wait(1.0)
caption.show("Sketch an idea over any app", keys: "⌘ + ⇧ + ⇧")
commandBothShifts()
waitFor("the drawing window") { drawingPart("drawing-canvas") != nil }
waitFor("MEMO in front of the drawing") { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "io.github.ikusaba-tohki-0415.memo" }
wait(1.2)
clickDrawing("tool-rectangle")
sketch(from: CGPoint(x: 150, y: 90), to: CGPoint(x: 400, y: 440), duration: 0.9)
sketch(from: CGPoint(x: 190, y: 170), to: CGPoint(x: 360, y: 215), duration: 0.6)
sketch(from: CGPoint(x: 190, y: 250), to: CGPoint(x: 360, y: 295), duration: 0.6)
clickDrawing("tool-ellipse")
sketch(from: CGPoint(x: 220, y: 345), to: CGPoint(x: 330, y: 400), duration: 0.6)
clickDrawing("color-dot")
waitFor("the palette") { drawingPart("color-red") != nil }
clickDrawing("color-red")
wait(0.3)
clickDrawing("tool-arrow")
sketch(from: CGPoint(x: 560, y: 330), to: CGPoint(x: 410, y: 370), duration: 0.8)
clickDrawing("tool-text")
let canvas = drawingFrame("drawing-canvas")
click(CGPoint(x: canvas.minX + 575, y: canvas.minY + 320))
wait(0.3)
typeThroughABC("Sign in")
key(Key.ret)
wait(1.0)
caption.show("Save it as a note", keys: "Save")
clickDrawing("save")
waitFor("the drawing in the notes file") { notes().contains("attachments/Drawing-") }
waitFor("the drawing window to close") { drawingPart("drawing-canvas") == nil }
wait(2.2)
caption.show("Back to the panel", keys: "⇧ + ⇧")
bothShifts()
wait(1.0)
key(Key.escape)  // from the composer, where the panel opens, to the list
wait(0.3)

caption.show("Mark done", keys: "Space")
key(Key.space)
waitFor("done") { notes().contains("- [x] Ask: what breaks") }
wait(1.6)

caption.show("Search everything", keys: "⌘F")
key(Key.f, .maskCommand)
wait(0.3)
type("file", cps: 9)
wait(1.8)
key(Key.escape)
wait(0.8)

caption.show("Select two notes and merge them", keys: "⇧↓  ⇧⌘M")
let first = card("Undo is a feature")
click(CGPoint(x: first.midX, y: first.midY))
wait(0.4)
key(Key.down, .maskShift)
wait(0.6)
key(Key.m, [.maskShift, .maskCommand])
waitFor("merge") { !notes().contains("- [ ] Prefer *boring*") }
wait(1.8)

caption.show("Undo anything", keys: "⌘Z")
key(Key.z, .maskCommand)
waitFor("undo merge") { notes().contains("- [ ] Prefer *boring*") }
wait(1.6)

if CommandLine.arguments.contains("--drag") {
  caption.show("Drag to reorder or move between sections")
  let from = card("Prefer boring")
  let to = card("How should the notes file")
  drag(from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: to.midX, y: to.minY + 4), duration: 1.3)
  wait(1.8)
}

caption.show("Close it, and you are back where you were", keys: "esc")
key(Key.escape)
wait(1.8)

caption.show("Everything lives in one Markdown file on your Mac")
wait(2.6)
caption.hide()
wait(0.4)
// Stop the recording while the backdrop is still up, so the desktop behind it never reaches the video.
if let pid = ProcessInfo.processInfo.environment["DEMO_RECORDER_PID"].flatMap(Int32.init) {
  kill(pid, SIGINT)
  wait(1.5)
}
log("DONE")
