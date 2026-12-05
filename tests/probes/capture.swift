import AppKit
import ApplicationServices

func ax(_ el: AXUIElement, _ attr: String) -> AnyObject? {
  var v: AnyObject?
  return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
}

func axSelectedText(pid: pid_t) -> String? {
  let app = AXUIElementCreateApplication(pid)
  AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
  guard let focused = ax(app, kAXFocusedUIElementAttribute) else { return nil }
  let el = focused as! AXUIElement
  if let s = ax(el, kAXSelectedTextAttribute) as? String, !s.isEmpty { return s }
  if let range = ax(el, "AXSelectedTextMarkerRange") {
    var out: AnyObject?
    if AXUIElementCopyParameterizedAttributeValue(el, "AXStringForTextMarkerRange" as CFString, range, &out) == .success, let s = out as? String, !s.isEmpty { return s }
  }
  return nil
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
  let src = CGEventSource(stateID: .combinedSessionState)
  let d = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)!; d.flags = flags; d.post(tap: .cghidEventTap)
  let u = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)!; u.flags = flags; u.post(tap: .cghidEventTap)
}

let bundle = CommandLine.arguments[1]
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { print("not running", bundle); exit(1) }
app.activate()
Thread.sleep(forTimeInterval: 1.0)
func clickWindowCenter(pid: pid_t) {
  let app = AXUIElementCreateApplication(pid)
  guard let w = ax(app, kAXFocusedWindowAttribute) else { return }
  var pos = CGPoint.zero, size = CGSize.zero
  AXValueGetValue(ax(w as! AXUIElement, kAXPositionAttribute) as! AXValue, .cgPoint, &pos)
  AXValueGetValue(ax(w as! AXUIElement, kAXSizeAttribute) as! AXValue, .cgSize, &size)
  let p = CGPoint(x: pos.x + size.width / 2, y: pos.y + size.height * 0.6)
  for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap) }
  Thread.sleep(forTimeInterval: 0.3)
}
if CommandLine.arguments.count > 2 { clickWindowCenter(pid: app.processIdentifier); key(0, .maskCommand); Thread.sleep(forTimeInterval: 0.4) }

let t0 = Date()
let axText = axSelectedText(pid: app.processIdentifier)
print("AX(\(String(format: "%.0f", Date().timeIntervalSince(t0)*1000))ms):", axText.map { String($0.prefix(120)).debugDescription } ?? "nil")

let pb = NSPasteboard.general
let saved = pb.pasteboardItems?.map { item in item.types.compactMap { t in item.data(forType: t).map { (t, $0) } } } ?? []
let before = pb.changeCount
let t1 = Date()
key(8, .maskCommand)
var waited = 0
while pb.changeCount == before && waited < 1000 { Thread.sleep(forTimeInterval: 0.01); waited += 10 }
let changedAt = Date()
while pb.string(forType: .string) == nil && Date().timeIntervalSince(changedAt) < 0.5 { Thread.sleep(forTimeInterval: 0.01) }
print("CmdC changed=\(pb.changeCount != before) after \(Int(Date().timeIntervalSince(t1)*1000))ms types=\(pb.types?.map(\.rawValue) ?? [])")
if let h = pb.string(forType: .html) { if let out = ProcessInfo.processInfo.environment["DUMP"] { try! h.write(toFile: out, atomically: true, encoding: .utf8) }; print("HTML:", String(h.prefix(300)).debugDescription) }
if let s = pb.string(forType: .string) { print("TEXT:", String(s.prefix(120)).debugDescription) }
pb.clearContents()
for item in saved { let i = NSPasteboardItem(); for (t, d) in item { i.setData(d, forType: t) }; pb.writeObjects([i]) }
print("restored", saved.count, "items")
