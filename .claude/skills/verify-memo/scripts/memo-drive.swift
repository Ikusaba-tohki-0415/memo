// Drives the MEMO that `verify.sh launch` started, the way a person does: Shift chords, clicks, menus and keys, read
// back through accessibility. Run it through `verify.sh drive <command>`, which passes the run's state in the
// environment: MEMO_PID, MEMO_NOTES, VERIFY_RUN (scratch) and VERIFY_EVIDENCE (kept after stop).
// Cards and tiles are numbered from 1, top to bottom, as `cards` and `tiles` print them.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
  usage: memo-drive COMMAND
    seed DIR                         write the seed notes.md and attachments/ into DIR (used by verify.sh launch)
    ready [SECONDS]                  wait until MEMO answers accessibility
    show-panel | hide-panel          press both Shifts unless the panel is already in that state
    shifts | cmd-shifts | shift-double | cmd-double   the raw chords: both Shifts, Command with both Shifts (drawing),
                                     a Shift double tap (capture), a Command double tap (Ask)
    cards | tiles | menu             list cards, attachment tiles, or the items of the open context menu
    tree [NAME]                      accessibility dump of MEMO's windows; NAME also saves it as evidence
    state [NAME]                     panel, focus, selection, menu, clipboard, notes file; NAME also saves it
    click|right-click|double-click TARGET   TARGET: card N | tile N | composer | X,Y
    press-menu TITLE | close-menu    press an item of the open menu, or dismiss the menu
    press ID                         press the element with that accessibility identifier (save, copy-and-save, ...)
    key NAME [cmd] [shift] [opt] [ctrl]   NAME: return escape delete tab space up down left right, or one character
    type TEXT | paste [TEXT]         type into MEMO's focused field, or paste (TEXT replaces the clipboard first)
    drag card N X,Y                  press on card N and drag to the screen point X,Y
    scroll up|down [LINES]           scroll the notes list (default 20 lines, about 200 pt) to bring a card into view
    draw                             draw one stroke across the open drawing canvas
    screenshot NAME [--full]         MEMO's windows (or the whole screen) into the evidence shots/ folder
    clipboard [save FILE | restore FILE]   print the clipboard, or keep and put back every item and type; restore
                                     leaves a clipboard that changed outside the run (VERIFY_RUN/clipboard-count)
  """

let env = ProcessInfo.processInfo.environment
let args = Array(CommandLine.arguments.dropFirst())
func die(_ message: String, code: Int32 = 1) -> Never {
  print("FAIL: \(message)")
  exit(code)
}

// MARK: Clipboard, every item and type, for the run's start and end.

func saveClipboard(_ path: String) throws {
  let plist: [[String: Data]] = (NSPasteboard.general.pasteboardItems ?? []).map { item in
    Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } })
  }
  try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: URL(fileURLWithPath: path))
}

func restoreClipboard(_ path: String) -> Bool {
  guard let data = FileManager.default.contents(atPath: path),
    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Data]]
  else { return false }
  NSPasteboard.general.clearContents()
  let items = plist.map { entry -> NSPasteboardItem in
    let item = NSPasteboardItem()
    for (type, bytes) in entry { item.setData(bytes, forType: NSPasteboard.PasteboardType(type)) }
    return item
  }
  return items.isEmpty || NSPasteboard.general.writeObjects(items)
}

func clipboardSummary() -> String {
  let board = NSPasteboard.general
  if let text = board.string(forType: .string) { return "text \(text.prefix(200).debugDescription)" }
  let types = (board.pasteboardItems ?? []).flatMap(\.types).map(\.rawValue)
  return types.isEmpty ? "empty" : "no text; types \(types.prefix(6).joined(separator: ", "))"
}

// MARK: Seed data, so launch works from an empty data dir.

func png(width: Int, height: Int, color: NSColor) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  color.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  NSColor.white.setFill()
  NSRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2).frame(withWidth: 6)
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

func seed(_ dir: String) {
  let folder = URL(fileURLWithPath: dir)
  let attachments = folder.appending(path: "attachments")
  try! FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
  let pictures: [(String, Int, Int, NSColor)] = [
    ("verify-red-square.png", 240, 240, .systemRed), ("verify-blue-wide.png", 480, 240, .systemBlue),
    ("verify-green-tall.png", 200, 360, .systemGreen),
  ]
  for (name, width, height, color) in pictures {
    try! png(width: width, height: height, color: color).write(to: attachments.appending(path: name))
  }
  try! "A plain file attachment for verify-memo.\n".write(to: attachments.appending(path: "verify-readme.txt"), atomically: true, encoding: .utf8)
  let notes = """
    ## Verify
    - [ ] Plain text card for verify-memo
    - [ ] ![](attachments/verify-red-square.png)
    - [ ] Two pictures and a file under this text

      ![](attachments/verify-blue-wide.png)
      ![](attachments/verify-green-tall.png)
      [verify-readme.txt](attachments/verify-readme.txt)

    ## Done
    - [x] A finished card

    """
  try! notes.write(to: folder.appending(path: "notes.md"), atomically: true, encoding: .utf8)
  print("seeded \(folder.path): notes.md and \(pictures.count + 1) attachments")
}

// The clipboard's change count after the run's last command, in VERIFY_RUN/clipboard-count. A count that differs at
// stop means someone copied something outside the run, so stop leaves that clipboard alone.
let countFile = env["VERIFY_RUN"].map { URL(fileURLWithPath: $0).appending(path: "clipboard-count") }
func recordClipboardCount() {
  if let countFile { try? String(NSPasteboard.general.changeCount).write(to: countFile, atomically: true, encoding: .utf8) }
}
atexit { recordClipboardCount() }

// The commands that need no running MEMO.
switch args.first {
case "seed" where args.count == 2:
  seed(args[1])
  exit(0)
case "clipboard" where args.count == 3 && args[1] == "save":
  do { try saveClipboard(args[2]) } catch { die("clipboard not kept: \(error)") }
  print("kept the clipboard in \(args[2])")
  exit(0)
case "clipboard" where args.count == 3 && args[1] == "restore":
  if let countFile, let text = try? String(contentsOf: countFile, encoding: .utf8), Int(text) != NSPasteboard.general.changeCount {
    print("left the clipboard as it is: it changed outside the run after the last drive command (\(clipboardSummary()))")
    exit(0)
  }
  guard restoreClipboard(args[2]) else { die("the clipboard in \(args[2]) was not put back") }
  print("put the clipboard back from \(args[2])")
  exit(0)
case "clipboard" where args.count == 1:
  print("clipboard: \(clipboardSummary())")
  exit(0)
case nil, "-h", "--help", "help":
  print(usage)
  exit(args.isEmpty ? 2 : 0)
default:
  break
}

guard let pidText = env["MEMO_PID"], let memoPID = pid_t(pidText), kill(memoPID, 0) == 0 else {
  die("no MEMO of this run is running (MEMO_PID=\(env["MEMO_PID"] ?? "unset")); run verify.sh launch first")
}
let notesPath = env["MEMO_NOTES"] ?? ""
let runDir = env["VERIFY_RUN"] ?? NSTemporaryDirectory()
let evidenceDir = env["VERIFY_EVIDENCE"] ?? runDir
let app = AXUIElementCreateApplication(memoPID)

// MARK: Accessibility

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func children(_ element: AXUIElement) -> [AXUIElement] { attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func role(_ element: AXUIElement) -> String { attr(element, kAXRoleAttribute) as? String ?? "" }
func identifier(_ element: AXUIElement) -> String { attr(element, "AXIdentifier") as? String ?? "" }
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
func find(_ root: AXUIElement, _ matches: (AXUIElement) -> Bool) -> AXUIElement? {
  var found: AXUIElement?
  walk(root) { if found == nil, matches($0) { found = $0 } }
  return found
}
func label(_ element: AXUIElement) -> String {
  [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute].compactMap { attr(element, $0) as? String }.first { !$0.isEmpty } ?? ""
}
func short(_ rect: CGRect) -> String { "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))" }
func oneLine(_ text: String, _ limit: Int = 70) -> String {
  let flat = text.replacingOccurrences(of: "\n", with: " ⏎ ")
  return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
}

/// NSWorkspace refreshes the frontmost app only while a run loop spins, so every delay spins one.
func pause(_ seconds: Double) {
  let deadline = Date().addingTimeInterval(seconds)
  repeat { _ = RunLoop.current.run(mode: .default, before: deadline) } while Date() < deadline
}
func wait(_ seconds: Double, until condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(seconds)
  while Date() < deadline {
    if condition() { return true }
    pause(0.05)
  }
  return condition()
}

func windows() -> [AXUIElement] { attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] }
/// The drawing window and the Ask panel float at the panel's level too, so they are told apart by identifier or title.
/// The drawing window is titled "Drawing" for a sketch and "Edit <name>" for a picture drawn on, so it is found by its
/// identifier, or by its title in builds from before it had one.
func drawingWindow() -> AXUIElement? { windows().first(where: isDrawingWindow) }
func isDrawingWindow(_ window: AXUIElement) -> Bool {
  identifier(window) == "drawing-window" || attr(window, kAXTitleAttribute) as? String == "Drawing"
}
func isAskWindow(_ window: AXUIElement) -> Bool {
  identifier(window) == "ask-panel" || attr(window, kAXTitleAttribute) as? String == "Ask"
}
func askWindow() -> AXUIElement? { windows().first(where: isAskWindow) }
func isSideWindow(_ window: AXUIElement) -> Bool { isDrawingWindow(window) || isAskWindow(window) }

/// The panel: MEMO's on-screen window at the floating level that is not the drawing or Ask window. The "Copied" HUD
/// floats too, so the panel is the one that holds the notes list.
func panelWindow() -> AXUIElement? {
  windows().first { window in
    !isSideWindow(window) && find(window) { role($0) == "AXScrollArea" } != nil
  }
}
func panelFrame() -> CGRect? { panelWindow().flatMap(frame) }
func panelShown() -> Bool { panelFrame() != nil }

func listArea() -> AXUIElement? { panelWindow().flatMap { find($0) { role($0) == "AXScrollArea" } } }

struct Card {
  let frame: CGRect
  let text: String
  let done: Bool
  let selected: Bool
  let tiles: [AXUIElement]
}

let doneIdentifiers: [String: Bool] = ["circle": false, "checkmark.circle.fill": true]

/// A card is the element that holds a done circle (identifier "circle" or "checkmark.circle.fill").
func cards() -> [Card] {
  guard let list = listArea() else { return [] }
  var found: [Card] = []
  walk(list) { element in
    guard let button = children(element).first(where: { doneIdentifiers[identifier($0)] != nil }), let box = frame(element) else { return }
    var tiles: [AXUIElement] = []
    walk(element) { if identifier($0) == "attachment" { tiles.append($0) } }
    let selected = (attr(element, kAXSelectedAttribute) as? Bool) == true
    found.append(Card(frame: box, text: label(element), done: doneIdentifiers[identifier(button)]!, selected: selected, tiles: tiles))
  }
  return found
}

struct Tile {
  let frame: CGRect
  let label: String
  let card: Int?  // nil for a tile in the composer
}

func tiles() -> [Tile] {
  guard let window = panelWindow() else { return [] }
  var result: [Tile] = []
  var onCards: [AXUIElement] = []
  for (index, card) in cards().enumerated() {
    for tile in card.tiles {
      onCards.append(tile)
      if let box = frame(tile) { result.append(Tile(frame: box, label: label(tile), card: index + 1)) }
    }
  }
  walk(window) { element in
    guard identifier(element) == "attachment", !onCards.contains(where: { CFEqual($0, element) }), let box = frame(element) else { return }
    result.append(Tile(frame: box, label: label(element), card: nil))
  }
  return result
}

/// The panel's text fields top to bottom: the search field first, the composer last, a note editor in between.
func fields() -> [AXUIElement] {
  guard let window = panelWindow() else { return [] }
  var found: [AXUIElement] = []
  walk(window) { if ["AXTextField", "AXTextArea"].contains(role($0)) { found.append($0) } }
  return found.sorted { (frame($0)?.minY ?? 0) < (frame($1)?.minY ?? 0) }
}

func focus() -> String {
  guard let focusedValue = attr(app, kAXFocusedUIElementAttribute) else { return "none" }
  let focused = focusedValue as! AXUIElement
  if let ask = askWindow(), let owner = attr(focused, kAXWindowAttribute), CFEqual(owner, ask) {
    // The Ask panel's one text field is its composer; it reports its identifier only once it holds text.
    let isField = ["AXTextField", "AXTextArea"].contains(role(focused))
    return isField ? "ask composer \((attr(focused, kAXValueAttribute) as? String ?? "").debugDescription)" : "ask \(role(focused))"
  }
  guard let window = panelWindow() else { return "none" }
  if CFEqual(focused, window) { return "list" }
  let all = fields()
  guard let index = all.firstIndex(where: { CFEqual($0, focused) }) else { return "\(role(focused)) \(label(focused).debugDescription)" }
  let value = (attr(focused, kAXValueAttribute) as? String ?? "").debugDescription
  if index == 0 { return "search \(value)" }
  return index == all.count - 1 ? "composer \(value)" : "note editor \(value)"
}

/// Open context menus; MEMO's main menu bar is left out.
func openMenus() -> [AXUIElement] {
  var menus: [AXUIElement] = []
  for child in children(app) where role(child) != "AXMenuBar" {
    walk(child) { if role($0) == "AXMenu", !children($0).isEmpty { menus.append($0) } }
  }
  return menus
}
func menuItems() -> [(title: String, enabled: Bool, element: AXUIElement)] {
  openMenus().flatMap(children).filter { role($0) == "AXMenuItem" }.map {
    (attr($0, kAXTitleAttribute) as? String ?? "", (attr($0, kAXEnabledAttribute) as? Bool) ?? true, $0)
  }
}

func frontApp() -> String {
  guard let front = NSWorkspace.shared.frontmostApplication else { return "none" }
  return "\(front.localizedName ?? "?") (pid \(front.processIdentifier))\(front.processIdentifier == memoPID ? ", this run's MEMO" : "")"
}

func tree(_ element: AXUIElement, depth: Int = 0) -> String {
  var parts = [role(element)]
  let id = identifier(element)
  if !id.isEmpty { parts.append("#\(id)") }
  let text = label(element)
  if !text.isEmpty { parts.append(oneLine(text, 90).debugDescription) }
  if (attr(element, kAXSelectedAttribute) as? Bool) == true { parts.append("[selected]") }
  if (attr(element, kAXFocusedAttribute) as? Bool) == true { parts.append("[focused]") }
  if let box = frame(element) { parts.append("@" + short(box)) }
  let line = String(repeating: "  ", count: depth) + parts.joined(separator: " ")
  return ([line] + children(element).map { tree($0, depth: depth + 1) }).joined(separator: "\n")
}

// MARK: Evidence files, numbered in the order the run made them.

func nextNumber() -> String {
  let counter = URL(fileURLWithPath: runDir).appending(path: "evidence-counter")
  let next = (Int((try? String(contentsOf: counter, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0) + 1
  try? String(next).write(to: counter, atomically: true, encoding: .utf8)
  return String(format: "%02d", next)
}
func saveEvidence(_ name: String, _ text: String, kind: String) {
  let path = URL(fileURLWithPath: evidenceDir).appending(path: "\(nextNumber())-\(kind)-\(name).txt")
  try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
  try? (text + "\n").write(to: path, atomically: true, encoding: .utf8)
  print("saved \(path.path)")
}

// MARK: Input. Keys go to MEMO's process only; the mouse goes through the HID stream, so a click is refused unless
// MEMO owns the point.

let source = CGEventSource(stateID: .hidSystemState)

func owner(at point: CGPoint) -> pid_t? {
  var element: AXUIElement?
  guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
    let element
  else { return nil }
  var pid: pid_t = 0
  return AXUIElementGetPid(element, &pid) == .success ? pid : nil
}

func requireSafeInput() {
  if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true {
    die("the screen is locked, so input would reach the login window")
  }
}

func mouse(_ type: CGEventType, _ point: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1) {
  let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
  event?.setIntegerValueField(.mouseEventClickState, value: clicks)
  event?.post(tap: .cghidEventTap)
}

func click(_ point: CGPoint, kind: String) {
  requireSafeInput()
  guard owner(at: point) == memoPID else {
    die("refused \(kind) at \(Int(point.x)),\(Int(point.y)): MEMO does not own that point (owner pid \(owner(at: point).map(String.init) ?? "none"))")
  }
  mouse(.mouseMoved, point)
  pause(0.3)
  switch kind {
  case "right-click":
    mouse(.rightMouseDown, point, button: .right)
    pause(0.05)
    mouse(.rightMouseUp, point, button: .right)
  case "double-click":
    for clicks in Int64(1)...2 {
      mouse(.leftMouseDown, point, clicks: clicks)
      pause(0.04)
      mouse(.leftMouseUp, point, clicks: clicks)
      pause(0.08)
    }
  default:
    mouse(.leftMouseDown, point)
    pause(0.04)
    mouse(.leftMouseUp, point)
  }
  pause(0.8)
}

func flags(_ names: ArraySlice<String>) -> CGEventFlags {
  var result: CGEventFlags = []
  for name in names {
    switch name {
    case "cmd", "command": result.insert(.maskCommand)
    case "shift": result.insert(.maskShift)
    case "opt", "option", "alt": result.insert(.maskAlternate)
    case "ctrl", "control": result.insert(.maskControl)
    default: die("unknown modifier \(name); use cmd shift opt ctrl")
    }
  }
  return result
}

let namedKeys: [String: CGKeyCode] = [
  "return": 36, "enter": 36, "escape": 53, "esc": 53, "delete": 51, "backspace": 51, "tab": 48, "space": 49,
  "up": 126, "down": 125, "left": 123, "right": 124,
]

/// The key that types `character` on the active layout, since MEMO matches shortcuts on characters.
func keyCode(for character: Character) -> CGKeyCode? {
  guard let layoutSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
    let raw = TISGetInputSourceProperty(layoutSource, kTISPropertyUnicodeKeyLayoutData)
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

func press(_ code: CGKeyCode, _ modifiers: CGEventFlags = [], text: String? = nil) {
  requireSafeInput()
  for isDown in [true, false] {
    guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: isDown) else { continue }
    event.flags = modifiers
    if let text, isDown {
      var units = Array(text.utf16)
      event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
    }
    event.postToPid(memoPID)
    pause(0.015)
  }
}

/// Modifier-only chords go through the HID stream, where MEMO's key tap listens, with the device bits a keyboard sets.
func modifierChord(_ steps: [(CGKeyCode, UInt64)], down: (UInt64) -> Bool) {
  requireSafeInput()
  for (code, raw) in steps {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down(raw))
    event?.type = .flagsChanged
    event?.flags = CGEventFlags(rawValue: raw)
    event?.post(tap: .cghidEventTap)
    pause(0.04)
  }
}
let shiftMask = CGEventFlags.maskShift.rawValue
func bothShifts() { modifierChord([(56, shiftMask | 0x2), (60, shiftMask | 0x6), (56, shiftMask | 0x4), (60, 0)]) { $0 != 0 } }
func commandBothShifts() {
  let command = CGEventFlags.maskCommand.rawValue | 0x8
  modifierChord([(55, command), (56, command | shiftMask | 0x2), (60, command | shiftMask | 0x6), (56, command | shiftMask | 0x4), (60, command), (55, 0)]) {
    $0 != 0 && $0 != command
  }
}
/// Left Command down and up twice, the way a keyboard sends it (0x8 is the left Command device bit).
func commandDoubleTap() {
  let command = CGEventFlags.maskCommand.rawValue | 0x8
  for _ in 0..<2 {
    modifierChord([(55, command), (55, 0)]) { $0 != 0 }
    pause(0.08)
  }
}
func shiftDoubleTap() {
  for _ in 0..<2 {
    modifierChord([(56, shiftMask | 0x2), (56, 0)]) { $0 != 0 }
    pause(0.08)
  }
}

// MARK: Targets

func index(_ text: String, of count: Int, _ what: String) -> Int {
  guard let number = Int(text), (1...count).contains(number) else {
    die("no \(what) \(text): there are \(count) (numbered from 1; run `drive \(what)s`)")
  }
  return number - 1
}

/// Where a card is pressed: near its right edge at half height, inside the rounded background that takes the click,
/// clear of the done circle and of the list's scroll bar over the card's last 6 pt. A card's accessibility frame also
/// holds the gap below it, which takes no click, so a point near its bottom edge selects nothing (2026-12-09).
func cardPoint(_ box: CGRect) -> CGPoint { CGPoint(x: box.maxX - 16, y: box.midY) }

func requirePanel() {
  guard panelShown() else { die("the panel is not on screen; run `drive show-panel` first") }
}

/// The part of a card or tile that shows in the list, so a point in it is not under the search field or the composer
/// when the list has scrolled it partly out of view. A card or tile scrolled out of view is refused, not clicked through.
func visible(_ rect: CGRect, _ what: String) -> CGRect {
  guard let list = listArea().flatMap(frame) else { return rect }
  let shown = list.intersection(rect)
  if shown.isNull || shown.height < 12 { die("\(what) is scrolled out of the list's view") }
  return shown
}

func target(_ words: ArraySlice<String>) -> (point: CGPoint, name: String) {
  let parts = Array(words)
  switch parts.first {
  case "card" where parts.count == 2:
    requirePanel()
    let all = cards()
    let card = all[index(parts[1], of: all.count, "card")]
    let box = visible(card.frame, "card \(parts[1])")
    return (cardPoint(box), "card \(parts[1])")
  case "tile" where parts.count == 2:
    requirePanel()
    let all = tiles()
    let tile = all[index(parts[1], of: all.count, "tile")]
    let box = visible(tile.frame, "tile \(parts[1])")
    return (CGPoint(x: box.midX, y: box.midY), "tile \(parts[1])")
  case "composer" where parts.count == 1:
    requirePanel()
    guard let field = fields().last, let box = frame(field) else { die("the composer is not on screen") }
    return (CGPoint(x: box.midX, y: box.midY), "composer")
  case let text? where parts.count == 1 && text.split(separator: ",").count == 2:
    let xy = text.split(separator: ",").compactMap { Double($0) }
    guard xy.count == 2 else { die("not a point: \(text)") }
    return (CGPoint(x: xy[0], y: xy[1]), "point \(text)")
  default:
    die("TARGET is card N, tile N, composer or X,Y")
  }
}

// MARK: Reports

func cardsReport() -> String {
  let all = cards()
  if all.isEmpty { return panelShown() ? "no cards" : "no cards: the panel is not on screen" }
  return all.enumerated().map { index, card in
    "card \(index + 1)\(card.selected ? " [selected]" : "")\(card.done ? " [done]" : "") tiles=\(card.tiles.count) @\(short(card.frame)) \(oneLine(card.text).debugDescription)"
  }.joined(separator: "\n")
}

func tilesReport() -> String {
  let all = tiles()
  if all.isEmpty { return panelShown() ? "no tiles" : "no tiles: the panel is not on screen" }
  return all.enumerated().map { index, tile in
    "tile \(index + 1) on \(tile.card.map { "card \($0)" } ?? "composer") @\(short(tile.frame)) \(tile.label.debugDescription)"
  }.joined(separator: "\n")
}

func menuReport() -> String {
  let items = menuItems()
  return items.isEmpty ? "menu: none open" : "menu: " + items.map { $0.enabled ? $0.title : "(\($0.title))" }.joined(separator: " | ")
}

func notesReport() -> String {
  guard let data = FileManager.default.contents(atPath: notesPath) else { return "notes file: \(notesPath) is missing" }
  let text = String(decoding: data, as: UTF8.self)
  let hash = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
  return "notes file: \(notesPath) (\(lines) lines, sha256 \(hash))"
}

func stateReport() -> String {
  let selected = cards().enumerated().filter(\.element.selected).map { "card \($0.offset + 1)" }
  return [
    "memo: pid \(memoPID) running",
    "front app: \(frontApp())",
    "panel: \(panelFrame().map { "shown @" + short($0) } ?? "hidden")",
    "drawing window: \(drawingWindow().flatMap(frame).map { "shown @" + short($0) } ?? "none")",
    "ask window: \(askWindow().flatMap(frame).map { "shown @" + short($0) } ?? "none")",
    "focus: \(focus())",
    "selected: \(selected.isEmpty ? "none" : selected.joined(separator: ", "))",
    "cards: \(cards().count), tiles: \(tiles().count)",
    menuReport(),
    "clipboard: \(clipboardSummary())",
    notesReport(),
  ].joined(separator: "\n")
}

func screenshot(_ name: String, full: Bool) {
  let shots = URL(fileURLWithPath: evidenceDir).appending(path: "shots")
  try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
  let path = shots.appending(path: "\(nextNumber())-\(name).png").path
  var arguments = ["-x"]
  if !full {
    // Every on-screen window of this MEMO but its menu bar icon, padded: the panel, an open menu, a notice, a drawing.
    // The notice ("Copied path") floats at the status bar's level, like the icon, so the icon is told apart by sitting
    // in the menu bar.
    let menuBar = NSScreen.screens.first.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 40
    let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    let boxes = infos.filter { $0[kCGWindowOwnerPID as String] as? pid_t == memoPID }
      .compactMap { info -> CGRect? in
        guard let b = info[kCGWindowBounds as String] as? [String: Double] else { return nil }
        let box = CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)
        return box.maxY <= menuBar + 1 ? nil : box
      }
    guard let first = boxes.first else { die("MEMO shows no window to photograph; use --full or show the panel first") }
    let box = boxes.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -2, dy: -2)
    arguments += ["-R", "\(Int(box.minX)),\(Int(box.minY)),\(Int(box.width)),\(Int(box.height))"]
  }
  let task = Process()
  task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  task.arguments = arguments + [path]
  do { try task.run() } catch { die("screencapture did not start: \(error)") }
  task.waitUntilExit()
  guard task.terminationStatus == 0, FileManager.default.fileExists(atPath: path) else {
    die("screencapture made no picture (does this terminal have Screen Recording?)")
  }
  print("saved \(path)")
}

// MARK: Commands

let rest = args.dropFirst()
switch (args[0], rest.count) {
case ("ready", _):
  let seconds = rest.first.flatMap(Double.init) ?? 10
  guard wait(seconds, until: { attr(app, kAXWindowsAttribute) != nil }) else { die("MEMO \(memoPID) does not answer accessibility after \(seconds) s") }
  print("ready: MEMO \(memoPID) answers accessibility")
case ("show-panel", 0), ("hide-panel", 0):
  let want = args[0] == "show-panel"
  // A real key held or typed at the same moment cancels the synthetic chord, so a missed chord is tried once more.
  // A panel on screen without the keyboard (after a capture, or a drawing saved over another app) takes the keyboard on
  // the first chord and hides on the second (PanelController.toggle), so that first chord is expected, not missed.
  let keyless = !want && panelShown() && focus() == "none"
  for attempt in 1...2 where panelShown() != want {
    if attempt == 2 {
      print(keyless ? "the first chord gave the panel the keyboard; pressing both Shifts once more"
        : "the chord was not taken (is someone typing?); pressing both Shifts once more")
    }
    bothShifts()
    _ = wait(3) { panelShown() == want || (keyless && attempt == 1 && focus() != "none") }
  }
  guard panelShown() == want else {
    die("the panel did not \(want ? "show" : "hide") after both Shifts twice; memo.log shows `gesture bothShifts` for each chord MEMO took")
  }
  print("panel: \(panelFrame().map { "shown @" + short($0) } ?? "hidden"); front app: \(frontApp())")
case ("shifts", 0):
  bothShifts()
  pause(0.8)
  print("pressed both Shifts; panel: \(panelShown() ? "shown" : "hidden")")
case ("cmd-shifts", 0):
  commandBothShifts()
  _ = wait(3) { drawingWindow() != nil }
  print("pressed Command with both Shifts; drawing window: \(drawingWindow().flatMap(frame).map(short) ?? "none")")
case ("cmd-double", 0):
  commandDoubleTap()
  _ = wait(3) { askWindow() != nil }
  print("double-tapped Command; ask window: \(askWindow().flatMap(frame).map(short) ?? "none"); front app: \(frontApp())")
case ("shift-double", 0):
  shiftDoubleTap()
  pause(1)
  print("double-tapped Shift; \(notesReport())")
case ("cards", 0):
  print(cardsReport())
case ("tiles", 0):
  print(tilesReport())
case ("menu", 0):
  print(menuReport())
case ("tree", 0), ("tree", 1):
  let text = windows().map { tree($0) }.joined(separator: "\n") + "\n" + openMenus().map { tree($0) }.joined(separator: "\n")
  print(text)
  if let name = rest.first { saveEvidence(name, text, kind: "tree") }
case ("state", 0), ("state", 1):
  let text = stateReport()
  print(text)
  if let name = rest.first { saveEvidence(name, text, kind: "state") }
case ("click", _), ("right-click", _), ("double-click", _):
  let (point, name) = target(rest)
  click(point, kind: args[0])
  print("\(args[0]) \(name) at \(Int(point.x)),\(Int(point.y)); focus: \(focus()); \(menuReport())")
case ("press-menu", 1...):
  let title = rest.joined(separator: " ")
  guard let item = menuItems().first(where: { $0.title == title }) else { die("no open menu item \(title.debugDescription); \(menuReport())") }
  guard AXUIElementPerformAction(item.element, kAXPressAction as CFString) == .success else { die("pressing \(title.debugDescription) failed") }
  // A SwiftUI menu runs the item's action only once the menu has faded out.
  _ = wait(2) { openMenus().isEmpty }
  pause(0.3)
  print("pressed \(title.debugDescription); clipboard: \(clipboardSummary())")
case ("close-menu", 0):
  for menu in openMenus() { AXUIElementPerformAction(menu, kAXCancelAction as CFString) }
  if !wait(1, until: { openMenus().isEmpty }) { press(namedKeys["escape"]!) }
  guard wait(1, until: { openMenus().isEmpty }) else { die("the menu stayed open; \(menuReport())") }
  print("menu closed")
case ("press", 1):
  guard let element = windows().lazy.compactMap({ window in find(window) { identifier($0) == rest.first! } }).first else {
    die("no element with identifier \(rest.first!) in MEMO's windows")
  }
  guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { die("pressing #\(rest.first!) failed") }
  pause(0.8)
  print("pressed #\(rest.first!)")
case ("key", 1...):
  let name = rest.first!
  let code = namedKeys[name.lowercased()] ?? (name.count == 1 ? keyCode(for: Character(name.lowercased())) : nil)
  guard let code else { die("unknown key \(name)") }
  press(code, flags(rest.dropFirst()))
  pause(0.4)
  print("key \(rest.joined(separator: " ")); focus: \(focus())")
case ("type", 1...):
  for character in rest.joined(separator: " ") {
    press(keyCode(for: Character(character.lowercased())) ?? 0, character.isUppercase ? .maskShift : [], text: String(character))
  }
  pause(0.3)
  print("typed; focus: \(focus())")
case ("paste", _):
  if !rest.isEmpty {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(rest.joined(separator: " "), forType: .string)
  }
  press(keyCode(for: "v") ?? 9, .maskCommand)
  pause(0.6)
  print("pasted \(clipboardSummary()); focus: \(focus())")
case ("drag", 3) where rest.first == "card":
  let (start, _) = target(rest.prefix(2))
  let (end, _) = target(rest.dropFirst(2))
  guard owner(at: start) == memoPID else { die("refused the drag: MEMO does not own the card's point") }
  requireSafeInput()
  mouse(.mouseMoved, start)
  pause(0.5)
  mouse(.leftMouseDown, start)
  pause(0.3)
  for step in 1...30 {
    let t = CGFloat(step) / 30
    mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
    pause(0.025)
  }
  for _ in 0..<6 {
    mouse(.leftMouseDragged, CGPoint(x: end.x + 1, y: end.y))
    pause(0.05)
    mouse(.leftMouseDragged, end)
    pause(0.05)
  }
  mouse(.leftMouseUp, end)
  pause(1)
  print("dragged card \(Array(rest)[1]) to \(Int(end.x)),\(Int(end.y))")
case ("scroll", 1...2) where ["up", "down"].contains(rest.first!):
  guard let list = listArea().flatMap(frame) else { die("the panel is not on screen; run `drive show-panel` first") }
  let center = CGPoint(x: list.midX, y: list.midY)
  guard owner(at: center) == memoPID else { die("refused the scroll: MEMO does not own the list's middle") }
  requireSafeInput()
  mouse(.mouseMoved, center)
  pause(0.2)
  let lines = Int32(rest.dropFirst().first.flatMap(Int.init) ?? 20)
  for _ in 0..<lines {
    CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: rest.first == "up" ? 1 : -1, wheel2: 0, wheel3: 0)?
      .post(tap: .cghidEventTap)
    pause(0.03)
  }
  pause(0.5)
  print("scrolled the list \(rest.first!) \(lines) lines")
  print(cardsReport())
case ("draw", 0):
  guard let canvas = drawingWindow().flatMap({ find($0) { identifier($0) == "drawing-canvas" } }).flatMap(frame) else {
    die("no drawing canvas; run `drive cmd-shifts` first")
  }
  let start = CGPoint(x: canvas.minX + canvas.width * 0.2, y: canvas.midY)
  let end = CGPoint(x: canvas.minX + canvas.width * 0.8, y: canvas.midY - canvas.height * 0.2)
  guard owner(at: start) == memoPID else { die("refused the stroke: MEMO does not own the canvas point") }
  mouse(.mouseMoved, start)
  pause(0.2)
  mouse(.leftMouseDown, start)
  for step in 1...20 {
    let t = CGFloat(step) / 20
    mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
    pause(0.02)
  }
  mouse(.leftMouseUp, end)
  pause(0.4)
  print("drew one stroke on the canvas @\(short(canvas))")
case ("screenshot", 1), ("screenshot", 2):
  screenshot(rest.first!, full: rest.dropFirst().first == "--full")
default:
  print(usage)
  exit(2)
}
