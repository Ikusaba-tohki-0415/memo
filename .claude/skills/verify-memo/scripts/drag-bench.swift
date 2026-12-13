// The drag bench's driver: plays timed card drags from MEMO, or from a control source that is not MEMO, onto
// tests/probes/drop-record.html in a throwaway Chrome, with real HID mouse events, and keeps what each drag did.
// `verify.sh drag-bench` starts Chrome, runs this, pulls MEMO's signposts and runs drag-bench.py; features/drag-bench.md
// says what a run measures and how its trials are classed.
//
//   drag-bench layout             the frame for the page's Chrome window beside MEMO's panel, as X,Y,W,H
//   drag-bench run OPTIONS        the trials, one JSON line each in OUT/trials.jsonl (see `options` below)
//   drag-bench source             the control's drag source: a small nonactivating panel of its own process that
//                                 drags FILES (and TEXT) the way Finder drags files; `run` starts one per block
//
// Every time it records is mach_continuous_time in nanoseconds, the clock of the system log's machTimestamp, so the
// driver's events and MEMO's signposts share one clock. Each trial also keeps a pair of that clock and the wall clock,
// read together, to bring the page's wall-clock times onto it.
import AppKit
import ApplicationServices
import CoreMedia
import ScreenCaptureKit
import os

setvbuf(stdout, nil, _IOLBF, 0)
let env = ProcessInfo.processInfo.environment
var args = Array(CommandLine.arguments.dropFirst())

func die(_ message: String) -> Never {
  print("FAIL: \(message)")
  exit(1)
}

// MARK: Clock

let timebase: mach_timebase_info_data_t = {
  var info = mach_timebase_info_data_t()
  mach_timebase_info(&info)
  return info
}()
func ns(_ ticks: UInt64) -> UInt64 { ticks * UInt64(timebase.numer) / UInt64(timebase.denom) }
/// The reference clock: nanoseconds of mach_continuous_time.
func now() -> UInt64 { ns(mach_continuous_time()) }
/// Waits until `deadline` (nanoseconds of mach_absolute_time) without spinning a run loop, so event spacing holds.
func sleep(untilAbsolute deadline: UInt64) { mach_wait_until(deadline * UInt64(timebase.denom) / UInt64(timebase.numer)) }
func absoluteNow() -> UInt64 { ns(mach_absolute_time()) }
/// The wall clock in epoch ms and the reference clock, read together.
func clockPair() -> [String: Double] {
  let before = now()
  let wall = Date().timeIntervalSince1970 * 1000
  let after = now()
  return ["wallMs": wall, "contNs": Double(before / 2 + after / 2), "spreadNs": Double(after - before)]
}

/// Spins the main run loop, so NSWorkspace and the control's windows stay current.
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

// MARK: Control source

/// Signposts with the names MEMO's Diagnostics.drag uses, so the analysis reads both sources the same way.
let controlSignposts = OSSignposter(subsystem: "io.github.ikusaba-tohki-0415.memo-bench", category: "control")

final class ControlPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

/// Drags the files and text the way Finder drags files: one pasteboard item per file URL, the first with the text.
final class ControlSource: NSView, NSDraggingSource {
  let files: [URL]
  let text: String?
  var pressed: NSPoint?
  var dragging = false

  init(frame: NSRect, files: [URL], text: String?) {
    self.files = files
    self.text = text
    super.init(frame: frame)
  }
  required init?(coder: NSCoder) { nil }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) { pressed = event.locationInWindow }
  override func mouseDragged(with event: NSEvent) {
    // The gesture is the first move 4 pt from the press, as for MEMO's DragGesture(minimumDistance: 4), so that
    // gesture→session is the source's own time and not the pointer's slow start.
    guard let pressed, hypot(event.locationInWindow.x - pressed.x, event.locationInWindow.y - pressed.y) >= 4 else { return }
    let age = (ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000
    controlSignposts.emitEvent(
      "gesture", "event=\(event.type.rawValue, privacy: .public) age=\(age, format: .fixed(precision: 1), privacy: .public) dragging=\(self.dragging, privacy: .public)")
    guard !dragging else { return }
    let interval = controlSignposts.beginInterval("begin")
    let items = controlSignposts.withIntervalSignpost("dragItems") {
      files.enumerated().map { index, file -> NSPasteboardItem in
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        if index == 0, let text { item.setString(text, forType: .string) }
        return item
      } + (files.isEmpty ? [text.map { text in
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        return item
      }].compactMap { $0 } : [])
    }
    let image = NSImage(size: bounds.size, flipped: false) { rect in
      NSColor.systemTeal.setFill()
      rect.fill()
      return true
    }
    let dragging = items.enumerated().map { index, item in
      let dragging = NSDraggingItem(pasteboardWriter: item)
      dragging.setDraggingFrame(bounds, contents: index == 0 ? image : nil)
      return dragging
    }
    self.dragging = true
    controlSignposts.withIntervalSignpost("beginDraggingSession") {
      _ = beginDraggingSession(with: dragging, event: event, source: self)
    }
    controlSignposts.endInterval("begin", interval)
  }
  override func mouseUp(with event: NSEvent) { pressed = nil }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
  func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) { controlSignposts.emitEvent("sessionBegan") }
  func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
    controlSignposts.emitEvent(
      "moved", "x=\(screenPoint.x, format: .fixed(precision: 1), privacy: .public) y=\(screenPoint.y, format: .fixed(precision: 1), privacy: .public)")
  }
  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    controlSignposts.emitEvent("sessionEnded", "operation=\(operation.rawValue, privacy: .public)")
    dragging = false
    pressed = nil
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemTeal.withAlphaComponent(0.85).setFill()
    bounds.fill()
    ("control" as NSString).draw(at: NSPoint(x: 8, y: 8), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 13)])
  }
}

/// `source --frame X,Y,W,H [--text FILE] FILE...`: X,Y is the top left in screen points from the top of the main screen.
func runSource(_ options: [String]) -> Never {
  var options = options
  var frame = CGRect.zero
  var text: String?
  var files: [URL] = []
  while !options.isEmpty {
    let option = options.removeFirst()
    switch option {
    case "--frame":
      let parts = options.removeFirst().split(separator: ",").compactMap { Double($0) }
      guard parts.count == 4 else { die("--frame X,Y,W,H") }
      frame = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    case "--text": text = try? String(contentsOfFile: options.removeFirst(), encoding: .utf8)
    default: files.append(URL(fileURLWithPath: option))
    }
  }
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  let screenHeight = NSScreen.screens.first?.frame.height ?? 0
  let panel = ControlPanel(
    contentRect: NSRect(x: frame.minX, y: screenHeight - frame.maxY, width: frame.width, height: frame.height),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  // isFloatingPanel sets the floating level, MEMO's panel's, so it goes first: above it, the control stays over the
  // card when both Shifts bring MEMO's panel forward (`--grab cold`).
  panel.isFloatingPanel = true
  panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
  panel.hidesOnDeactivate = false
  panel.contentView = ControlSource(frame: NSRect(origin: .zero, size: frame.size), files: files, text: text)
  panel.makeKeyAndOrderFront(nil)
  // A source left behind by a driver that died goes too.
  Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in if getppid() == 1 { exit(0) } }
  print("ready \(getpid()) window \(panel.windowNumber)")
  app.run()
  exit(0)
}

if args.first == "source" { runSource(Array(args.dropFirst())) }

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
func isFrontmost(_ pid: pid_t) -> Bool { (attr(AXUIElementCreateApplication(pid), kAXFrontmostAttribute) as? Bool) == true }
func makeFrontmost(_ pid: pid_t) {
  AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
}
/// The front app by name and pid, as NSWorkspace has it. Asking each app's accessibility element named Notification
/// Center while Chrome was in front (2026-12-07): it says it is frontmost too.
func frontApp() -> String {
  let front = NSWorkspace.shared.frontmostApplication
  return front.map { "\($0.localizedName ?? "?") \($0.processIdentifier)" } ?? "none"
}

/// The pid of the top window at `point` that takes the mouse there: the window list's first window holding the point,
/// below the Dock's level, not fully transparent. Accessibility does not list an accessory app's borderless panels,
/// such as the control's, so it is not asked.
func owner(at point: CGPoint) -> pid_t? {
  let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  return windows.first { window in
    guard let b = window[kCGWindowBounds as String] as? [String: Double], (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
      (window[kCGWindowLayer as String] as? Int ?? 0) < Int(CGWindowLevelForKey(.dockWindow))
    else { return false }
    return CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!).contains(point)
  }?[kCGWindowOwnerPID as String] as? pid_t
}

// MARK: Input

let source = CGEventSource(stateID: .hidSystemState)
func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
func mouse(_ type: CGEventType, _ point: CGPoint, flags: CGEventFlags = []) {
  let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
  event?.flags = flags
  if type != .mouseMoved { event?.setIntegerValueField(.mouseEventClickState, value: 1) }
  event?.post(tap: .cghidEventTap)
}
func click(_ point: CGPoint, flags: CGEventFlags = []) {
  mouse(.mouseMoved, point)
  pause(0.15)
  mouse(.leftMouseDown, point, flags: flags)
  pause(0.05)
  mouse(.leftMouseUp, point, flags: flags)
  pause(0.7)
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags, to pid: pid_t) {
  for down in [true, false] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
    event?.flags = flags
    event?.postToPid(pid)
    pause(0.02)
  }
}
func bothShifts() {
  let shift = CGEventFlags.maskShift.rawValue
  for (code, raw) in [(CGKeyCode(56), shift | 0x2), (60, shift | 0x6), (56, shift | 0x4), (60, 0)] {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: raw != 0)
    event?.type = .flagsChanged
    event?.flags = CGEventFlags(rawValue: raw)
    event?.post(tap: .cghidEventTap)
    pause(0.04)
  }
}
func scroll(at point: CGPoint, by pixels: Int32) {
  mouse(.mouseMoved, point)
  let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0)
  event?.location = point
  event?.post(tap: .cghidEventTap)
  pause(0.25)
}

// MARK: MEMO

let memoPID = pid_t(env["MEMO_PID"] ?? "") ?? 0
let memo = AXUIElementCreateApplication(memoPID)

/// The panel: MEMO's window that holds the notes list (the drawing and Ask windows float too, without one).
func panelWindow() -> AXUIElement? {
  (attr(memo, kAXWindowsAttribute) as? [AXUIElement] ?? []).first { window in
    !["Drawing", "Ask"].contains(attr(window, kAXTitleAttribute) as? String ?? "") && find(window) { role($0) == "AXScrollArea" } != nil
  }
}
func listFrame() -> CGRect? { panelWindow().flatMap { find($0) { role($0) == "AXScrollArea" } }.flatMap(frame) }
func panelIsKey() -> Bool {
  guard isFrontmost(memoPID), let panel = panelWindow(), let focused = attr(memo, kAXFocusedWindowAttribute) else { return false }
  return CFEqual(focused, panel)
}

struct Card {
  let frame: CGRect
  let label: String
  let selected: Bool
}
/// The cards SwiftUI has made, top to bottom: each holds a done circle. The list is lazy, so a card far out of view
/// may be missing; cards are found by their label.
func cards() -> [Card] {
  guard let list = panelWindow().flatMap({ find($0) { role($0) == "AXScrollArea" } }) else { return [] }
  var found: [Card] = []
  walk(list) { element in
    guard children(element).contains(where: { ["circle", "checkmark.circle.fill"].contains(identifier($0)) }), let box = frame(element) else { return }
    found.append(Card(frame: box, label: label(element), selected: (attr(element, kAXSelectedAttribute) as? Bool) == true))
  }
  return found.sorted { $0.frame.minY < $1.frame.minY }
}

/// The sign of a wheel delta that shows what is below, learned from the first scroll that moved a card.
var scrollSign: Int32 = -1

/// Scrolls the list until note `index`'s card is wholly in view, or as much of it as the list shows.
func reveal(_ index: Int) -> Card? {
  guard let list = listFrame() else { return nil }
  for _ in 0..<120 {
    let shown = cards()
    let below: Bool
    // A card not made yet may be far off: on the 80-note board, 40 cards down.
    var step: Int32 = 400
    if let found = shown.first(where: { $0.label.contains(noteMatches[index]) }) {
      if found.frame.intersection(list).height >= min(found.frame.height, list.height) - 2 { return found }
      below = found.frame.midY > list.midY
      step = 60
    } else {
      // Not made yet: it is below if a card above it is on screen.
      below = shown.contains { card in noteMatches.prefix(index).contains { card.label.contains($0) } }
    }
    let marker = shown.first.map { ($0.label, $0.frame.minY) }
    scroll(at: CGPoint(x: list.midX, y: list.midY), by: (below ? step : -step) * scrollSign)
    if let marker, let moved = cards().first(where: { $0.label == marker.0 })?.frame.minY, moved != marker.1 {
      // Showing what is below moves the cards up.
      if (moved < marker.1) != below { scrollSign = -scrollSign }
    }
  }
  return shown(index)
}
func shown(_ index: Int) -> Card? { cards().first { $0.label.contains(noteMatches[index]) } }

func showPanel() -> Bool {
  if panelWindow() != nil { return true }
  for _ in 0..<2 where panelWindow() == nil {
    bothShifts()
    _ = wait(3) { panelWindow() != nil }
  }
  return panelWindow() != nil
}

// MARK: Page

struct Options {
  var out = ""
  var fixtures = ""
  var cases: [String] = []
  var profiles: [[String: Any]] = []
  var sources = ["control", "memo"]
  var n = 20
  var chromePID: pid_t = 0
  var port = ""
  var repo = ""
  /// source, target or click-target (features/drag-bench.md).
  var front = "source"
  /// warm: the case's cards selected by clicks, so the press meets the state a drag leaves. cold: before each drag a
  /// click into the page, then both Shifts, so the keyboard is in the composer, and a case that drags one card has its
  /// neighbour selected instead (features/drag-bench.md).
  var grab = "warm"
  var restMs = 1000.0
  var settleMs = 1200.0
  var handsOff = 2.0
  /// Record what the screen shows of each drag image (FrameRecorder), to check the signposts against.
  var frames = false
}
var options = Options()

func cdp(_ arguments: [String]) -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["node", options.repo + "/tests/probes/cdp.mjs", options.port] + arguments
  let out = Pipe()
  process.standardOutput = out
  process.standardError = FileHandle.nullDevice
  guard (try? process.run()) != nil else { return "" }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
/// Evaluates `expression`, which returns JSON.stringify(...), in the page and decodes it.
func page(_ expression: String) -> Any? {
  guard let outer = try? JSONSerialization.jsonObject(with: Data(cdp(["eval", "drop-record", expression]).utf8), options: .fragmentsAllowed) as? String
  else { return nil }
  return try? JSONSerialization.jsonObject(with: Data(outer.utf8))
}
/// An element of the page on screen by its id, in points from the top left: the drop zone, or the chat box.
func pageRect(_ id: String) -> CGRect? {
  let script = "JSON.stringify((() => { const r = document.getElementById('\(id)').getBoundingClientRect(); return {x: window.screenX + (window.outerWidth - window.innerWidth) / 2 + r.x, y: window.screenY + window.outerHeight - window.innerHeight + r.y, w: r.width, h: r.height}; })())"
  guard let box = page(script) as? [String: Double] else { return nil }
  return CGRect(x: box["x"]!, y: box["y"]!, width: box["w"]!, height: box["h"]!)
}
let readPage = """
  JSON.stringify({now: Date.now(), drags: window.drags, drops: window.drops.map(d => ({dropAt: d.dropAt, types: d.types, \
  strings: d.strings, text: d.text, files: d.files.map(f => ({name: f.name, type: f.type, size: f.size, sha256: f.sha256, \
  pixels: f.pixels}))}))})
  """

// MARK: Gestures

/// One planned event: its time after the press, kind and point.
struct Step {
  var at: Double  // ms after the press
  var type: CGEventType
  var point: CGPoint
}

/// Minimum-jerk position at fraction `s` of the move.
func ease(_ s: Double) -> Double { s * s * s * (10 - 15 * s + 6 * s * s) }

/// A synthetic profile: the button goes down, rests holdMs, moves to the target in moveMs along a minimum-jerk
/// straight path at hz events a second, rests dwellMs over the target with one-point jitter, and comes up.
func synthetic(_ profile: [String: Any], from start: CGPoint, to end: CGPoint) -> [Step] {
  let hold = profile["holdMs"] as? Double ?? 0, move = profile["moveMs"] as? Double ?? 0
  let dwell = profile["dwellMs"] as? Double ?? 0, hz = profile["hz"] as? Double ?? 120
  let interval = 1000 / hz
  var steps = [Step(at: 0, type: .leftMouseDown, point: start)]
  let moves = max(1, Int((move / interval).rounded()))
  for index in 1...moves {
    let s = ease(Double(index) / Double(moves))
    steps.append(Step(at: hold + Double(index) * interval, type: .leftMouseDragged, point: CGPoint(x: start.x + (end.x - start.x) * s, y: start.y + (end.y - start.y) * s)))
  }
  let rests = Int((dwell / interval).rounded())
  for index in 0..<rests {
    steps.append(Step(at: hold + move + Double(index + 1) * interval, type: .leftMouseDragged, point: CGPoint(x: end.x + (index % 2 == 0 ? 1 : 0), y: end.y)))
  }
  steps.append(Step(at: steps.last!.at + interval, type: .leftMouseUp, point: end))
  return steps
}

/// The gestures of a mouselog recording (scripts/mouselog.swift's JSONL): each press, its drags and its release, as
/// (type, point, ns) from the recording.
func recordedGestures(_ path: String) -> [[(String, CGPoint, Double)]] {
  guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { die("cannot read \(path)") }
  var gestures: [[(String, CGPoint, Double)]] = []
  var open: [(String, CGPoint, Double)]?
  for line in text.split(separator: "\n") {
    guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let type = event["type"] as? String,
      let x = event["x"] as? Double, let y = event["y"] as? Double, let t = event["t"] as? Double
    else { continue }
    let sample = (type, CGPoint(x: x, y: y), t)
    if type == "down" {
      open = [sample]
    } else if open != nil {
      open!.append(sample)
      if type == "up" {
        // A press that moves less than 40 points is a click, not a drag to a target.
        if hypot(x - open![0].1.x, y - open![0].1.y) >= 40 { gestures.append(open!) }
        open = nil
      }
    }
  }
  return gestures
}

/// A recorded gesture played with its own timing and shape, turned and scaled about its press so that its press lands
/// on `start` and its release on `end`. The scale is kept with the trial: it changes the speed by the same factor.
func replay(_ gesture: [(String, CGPoint, Double)], from start: CGPoint, to end: CGPoint) -> (steps: [Step], scale: Double, turn: Double) {
  let first = gesture.first!, last = gesture.last!
  let recorded = CGVector(dx: last.1.x - first.1.x, dy: last.1.y - first.1.y)
  let wanted = CGVector(dx: end.x - start.x, dy: end.y - start.y)
  let scale = hypot(wanted.dx, wanted.dy) / hypot(recorded.dx, recorded.dy)
  let turn = atan2(wanted.dy, wanted.dx) - atan2(recorded.dy, recorded.dx)
  let steps = gesture.map { type, point, t -> Step in
    let dx = point.x - first.1.x, dy = point.y - first.1.y
    let mapped = CGPoint(
      x: start.x + scale * (dx * cos(turn) - dy * sin(turn)), y: start.y + scale * (dx * sin(turn) + dy * cos(turn)))
    let kind: CGEventType = type == "down" ? .leftMouseDown : type == "up" ? .leftMouseUp : .leftMouseDragged
    return Step(at: (t - first.2) / 1e6, type: kind, point: mapped)
  }
  return (steps, scale, turn * 180 / .pi)
}

// MARK: Frames

/// What the screen shows of the drag image, for `--frames`: the source app's windows that were not on screen when the
/// recording began (its panel was, the drag image's window was not), captured by ScreenCaptureKit at half the display's
/// size. Each complete frame becomes one line in OUT/frames.jsonl: the trial, when the frame reached the display (ns of
/// mach_continuous_time), and the box in screen points from the top left, and count, of its non-black pixels.
final class FrameRecorder: NSObject, SCStreamOutput, @unchecked Sendable {
  static let scale = 0.5
  let trial: Int
  let file: FileHandle
  /// mach_continuous_time minus mach_absolute_time, both in ns: the display time is on the absolute clock.
  let offset = Int64(now()) - Int64(absoluteNow())
  private var stream: SCStream?

  init(trial: Int, file: FileHandle) {
    self.trial = trial
    self.file = file
  }

  /// Starts recording `pid`'s new windows; false when ScreenCaptureKit refused (no Screen Recording grant).
  func start(pid: pid_t) -> Bool {
    var started: Bool?
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
      guard let content, let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
        let app = content.applications.first(where: { $0.processID == pid })
      else { started = false; return }
      let existing = content.windows.filter { $0.owningApplication?.processID == pid }
      let config = SCStreamConfiguration()
      config.width = Int(Double(display.width) * Self.scale)
      config.height = Int(Double(display.height) * Self.scale)
      config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
      config.pixelFormat = kCVPixelFormatType_32BGRA
      config.showsCursor = false
      config.queueDepth = 8
      let stream = SCStream(filter: SCContentFilter(display: display, including: [app], exceptingWindows: existing), configuration: config, delegate: nil)
      do {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
      } catch { started = false; return }
      stream.startCapture { error in
        self.stream = stream
        started = error == nil
      }
    }
    _ = wait(5) { started != nil }
    return started == true
  }

  func stop() {
    var stopped = false
    stream?.stopCapture { _ in stopped = true }
    _ = wait(2) { stopped }
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen,
      let infos = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
      let info = infos.first, info[.status] as? Int == SCFrameStatus.complete.rawValue,
      let display = info[.displayTime] as? UInt64, let pixels = CMSampleBufferGetImageBuffer(buffer)
    else { return }
    CVPixelBufferLockBaseAddress(pixels, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
    let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels), row = CVPixelBufferGetBytesPerRow(pixels)
    let base = CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self)
    var minX = width, minY = height, maxX = -1, maxY = -1, count = 0
    for y in 0..<height {
      let line = base + y * row
      for x in 0..<width where line[x * 4] > 10 || line[x * 4 + 1] > 10 || line[x * 4 + 2] > 10 {
        count += 1
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    var line: [String: Any] = ["trial": trial, "t": Int64(ns(display)) + offset, "n": count]
    if count > 0 {
      line["box"] = [Double(minX) / Self.scale, Double(minY) / Self.scale, Double(maxX + 1) / Self.scale, Double(maxY + 1) / Self.scale]
    }
    let data = try! JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
    file.write(data + Data("\n".utf8))
  }
}

// MARK: Trials

struct Interrupted: Error {}

/// Posts `steps` on their schedule and returns each posted event as [type, x, y, ns]. Stops, with the button
/// released where the pointer is, when the pointer leaves the path: someone moved the mouse.
func play(_ steps: [Step]) throws -> [[Double]] {
  var posted: [[Double]] = []
  let start = absoluteNow()
  var recent: [CGPoint] = []
  for step in steps {
    sleep(untilAbsolute: start + UInt64(step.at * 1e6))
    if let last = recent.last {
      let at = cursor()
      if recent.suffix(3).allSatisfy({ hypot($0.x - at.x, $0.y - at.y) > 12 }) && hypot(last.x - at.x, last.y - at.y) > 12 {
        mouse(.leftMouseUp, at)
        throw Interrupted()
      }
    }
    mouse(step.type, step.point)
    posted.append([Double(step.type.rawValue), step.point.x, step.point.y, Double(now())])
    recent.append(step.point)
  }
  return posted
}

// MARK: A person at the Mac

/// Counts the mouse and keyboard events this driver did not post, from a listen-only tap on its own thread. A person's
/// events carry source pid 0 and the driver's carry its own (probe, 2026-12-07). The system's idle time cannot tell
/// them apart: a posted event sometimes resets it.
final class PersonWatch: @unchecked Sendable {
  let ownPID = Int64(getpid())
  /// False when the tap could not be made (no Input Monitoring grant): then nothing waits or is marked.
  private(set) var listening = false
  private let lock = NSLock()
  private var count = 0
  private var last: UInt64 = 0

  init() {
    let types: [CGEventType] = [
      .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .otherMouseDown,
      .otherMouseUp, .scrollWheel, .keyDown, .keyUp, .flagsChanged,
    ]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
        callback: { _, _, event, info in
          let watch = Unmanaged<PersonWatch>.fromOpaque(info!).takeUnretainedValue()
          if event.getIntegerValueField(.eventSourceUnixProcessID) != watch.ownPID { watch.saw() }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return }
    listening = true
    // Its own thread: the main thread blocks in mach_wait_until while it plays a drag.
    Thread {
      CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
      CGEvent.tapEnable(tap: tap, enable: true)
      CFRunLoopRun()
    }.start()
  }
  private func saw() {
    lock.lock()
    count += 1
    last = now()
    lock.unlock()
  }
  /// How many of a person's events the tap has seen, and when the last came.
  var state: (count: Int, last: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    return (count, last)
  }
}
var person: PersonWatch!

/// Waits until nobody has used the mouse or keyboard for `--hands-off` seconds, and says so while it waits.
func waitForHandsOff() {
  var said = false
  // The last event is read before the clock, so the difference cannot go below zero.
  func quiet() -> Double {
    let last = person.state.last
    return Double(now() - last) / 1e9
  }
  while quiet() < options.handsOff {
    if !said {
      // On stderr, so it stays out of what `layout` prints for verify.sh to read.
      FileHandle.standardError.write(Data("waiting: someone is using the mouse or keyboard; the bench goes on \(options.handsOff) s after they stop\n".utf8))
      said = true
    }
    pause(0.25)
  }
}

var trialsFile: FileHandle!
var framesFile: FileHandle!
func write(_ object: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  trialsFile.write(data + Data("\n".utf8))
}

/// The case's notes in cases.json and how to find each card: by a piece of its label.
var noteMatches: [String] = []

struct Block {
  var source: String
  var test: [String: Any]
  var profile: [String: Any]
  var start = CGPoint.zero
  var sourcePID: pid_t = 0
  var control: Process?
}

/// Makes MEMO show the case: the panel up, the case's cards selected the way a person selects them, and the grabbed
/// card in view. Returns the point the drag starts from.
func prepareMemo(_ test: [String: Any]) -> CGPoint? {
  guard showPanel() else { print("the panel did not show"); return nil }
  let (clicks, selected) = selection(test), grab = test["grab"] as! Int
  if !selectionHolds(test) {
    // A person clicks in a panel they just opened, which is key. A first click into a panel that is not key made it
    // key and selected nothing (pilot, 2026-12-07).
    if !panelIsKey() {
      makeFrontmost(memoPID)
      _ = wait(2) { panelIsKey() }
    }
    for step in clicks {
      let parts = step.split(separator: " ")
      if parts[0] == "select-all" {
        key(0, .maskCommand, to: memoPID)
        pause(0.5)
        continue
      }
      let index = Int(parts[1])!
      guard let found = reveal(index) else { print("card \(index) is not on screen"); return nil }
      let flags: CGEventFlags = parts[0] == "shift-click" ? .maskShift : parts[0] == "cmd-click" ? .maskCommand : []
      // Inside the card near its bottom-left corner, clear of its done circle and text links. The card's frame takes in
      // the row's 6 pt gap below it, where a click selects nothing.
      click(CGPoint(x: found.frame.minX + 12, y: found.frame.maxY - 12), flags: flags)
    }
  }
  guard let grabbed = reveal(grab), let list = listFrame() else { print("the grabbed card is not on screen"); return nil }
  guard selectionHolds(test) else {
    print("the selection is not the case's: \(cards().map { "\($0.selected ? "*" : "-")\($0.label.prefix(30))" }) want \(selected)")
    return nil
  }
  let visible = grabbed.frame.intersection(list)
  return CGPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
}

/// prepareMemo with a few tries, each after the person's hands are off.
func setUp(_ test: [String: Any]) -> CGPoint? {
  for _ in 1...3 {
    waitForHandsOff()
    if let start = prepareMemo(test) { return start }
    pause(1)
  }
  return nil
}

/// The clicks that select the case's cards and the notes they leave selected. A cold grab of a case that drags one card
/// selects the next note instead (the one before for the last), so the press meets a card that is not selected and the
/// drag has to select it. A case that drags several cards needs them selected, so a cold grab keeps its selection.
func selection(_ test: [String: Any]) -> (clicks: [String], selected: [Int]) {
  let selected = test["selected"] as! [Int], grab = test["grab"] as! Int
  guard options.grab == "cold", selected == [grab] else { return (test["select"] as! [String], selected) }
  let other = grab + 1 < noteMatches.count ? grab + 1 : grab - 1
  return (["click \(other)"], [other])
}

/// The cards on screen are selected exactly as the case says. A card the lazy list has not made is not checked.
func selectionHolds(_ test: [String: Any]) -> Bool {
  let selected = Set(selection(test).selected)
  let shown = cards()
  var checked = 0
  for (index, match) in noteMatches.enumerated() {
    guard let found = shown.first(where: { $0.label.contains(match) }) else { continue }
    checked += 1
    if found.selected != selected.contains(index) { return false }
  }
  return checked > 0
}

/// Which of the panel's places has MEMO's keyboard, as memo-drive reads it: the list when the window itself has focus,
/// else the focused text field, the search box being the panel's first and the composer its last.
func focusedField() -> String {
  guard let window = panelWindow(), let value = attr(memo, kAXFocusedUIElementAttribute) else { return "none" }
  let focused = value as! AXUIElement
  if CFEqual(focused, window) { return "list" }
  var fields: [AXUIElement] = []
  walk(window) { if ["AXTextField", "AXTextArea"].contains(role($0)) { fields.append($0) } }
  fields.sort { (frame($0)?.minY ?? 0) < (frame($1)?.minY ?? 0) }
  guard let index = fields.firstIndex(where: { CFEqual($0, focused) }) else { return role(focused) }
  return index == 0 ? "search" : index == fields.count - 1 ? "composer" : "note editor"
}

/// MEMO's keyboard and selection as the press meets them, from accessibility, so the analysis can show what a drag had
/// to change: the focused place, the notes whose cards on screen are selected, and whether the grabbed one is.
func memoState(_ test: [String: Any]) -> [String: Any] {
  let shown = cards(), grab = test["grab"] as! Int
  let selected = noteMatches.indices.filter { index in shown.first { $0.label.contains(noteMatches[index]) }?.selected == true }
  return ["focus": focusedField(), "selected": selected, "grabSelected": selected.contains(grab)]
}

/// Starts the control source over the start point, offering the case's fixture files and text.
func startControl(_ test: [String: Any], at start: CGPoint) -> (Process, pid_t)? {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
  var arguments = ["source", "--frame", "\(Int(start.x) - 60),\(Int(start.y) - 40),120,80"]
  if let text = test["text"] as? [String: Any] { arguments += ["--text", options.fixtures + "/" + (text["path"] as! String)] }
  arguments += (test["files"] as! [[String: Any]]).map { options.fixtures + "/" + ($0["path"] as! String) }
  process.arguments = arguments
  let pipe = Pipe()
  process.standardOutput = pipe
  guard (try? process.run()) != nil else { return nil }
  let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
  guard line.hasPrefix("ready") else { process.terminate(); return nil }
  pause(0.3)
  return (process, process.processIdentifier)
}

/// The id of the page's focused element.
func pageFocus() -> String? {
  (page("JSON.stringify({id: document.activeElement && document.activeElement.id})") as? [String: Any])?["id"] as? String
}

/// Where `--front click-target` and `--grab cold` click: the middle of the page's chat box, read once before the first
/// trial.
var boxPoint = CGPoint.zero

/// The front state the trial needs: the source app in front with its window key, or the page's Chrome in front.
func establishFront(_ block: Block) -> Bool {
  if options.grab == "cold" {
    // A person types in a chat, opens the panel with both Shifts and grabs a card. So the panel goes away (both Shifts
    // hide a key panel), the page's chat box takes a real click, and both Shifts bring the panel back: MEMO in front,
    // the panel key, the keyboard in the composer (PanelController.show).
    if panelWindow() != nil {
      if !panelIsKey() {
        makeFrontmost(memoPID)
        _ = wait(2) { panelIsKey() }
      }
      bothShifts()
      guard wait(3, until: { panelWindow() == nil }) else { return false }
    }
    guard owner(at: boxPoint) == options.chromePID else { return false }
    click(boxPoint)
    guard wait(2, until: { isFrontmost(options.chromePID) && pageFocus() == "box" }) else { return false }
    bothShifts()
    return wait(3) { panelWindow() != nil && panelIsKey() && focusedField() == "composer" }
  }
  if options.front == "click-target" {
    // A person clicks into the chat box to type, then grabs a card: the page's Chrome in front with the box focused,
    // and MEMO's panel still on screen but no longer key. The click goes only to a point the page's Chrome owns.
    guard owner(at: boxPoint) == options.chromePID else { return false }
    click(boxPoint)
    return wait(2) {
      isFrontmost(options.chromePID) && pageFocus() == "box"
    }
  }
  if options.front == "target" {
    makeFrontmost(options.chromePID)
    return wait(2) { isFrontmost(options.chromePID) }
  }
  if block.source == "memo" {
    if panelIsKey() { return true }
    makeFrontmost(memoPID)
    return wait(2) { panelIsKey() }
  }
  makeFrontmost(block.sourcePID)
  return wait(2) { isFrontmost(block.sourcePID) }
}

func parseOptions() {
  var rest = Array(args.dropFirst())
  while !rest.isEmpty {
    let option = rest.removeFirst()
    func value() -> String {
      guard !rest.isEmpty else { die("\(option) needs a value") }
      return rest.removeFirst()
    }
    switch option {
    case "--out": options.out = value()
    case "--fixtures": options.fixtures = value()
    case "--cases": options.cases = value().split(separator: ",").map(String.init)
    case "--sources": options.sources = value().split(separator: ",").map(String.init)
    case "--n": options.n = Int(value()) ?? 20
    case "--chrome": options.chromePID = pid_t(value()) ?? 0
    case "--port": options.port = value()
    case "--repo": options.repo = value()
    case "--front":
      options.front = value()
      guard ["source", "target", "click-target"].contains(options.front) else { die("--front source, target or click-target") }
    case "--grab":
      options.grab = value()
      guard ["warm", "cold"].contains(options.grab) else { die("--grab warm or cold") }
    case "--rest-ms": options.restMs = Double(value()) ?? 1000
    case "--settle-ms": options.settleMs = Double(value()) ?? 1200
    case "--hands-off": options.handsOff = Double(value()) ?? 2
    case "--frames": options.frames = true
    case "--profiles":
      // A JSON file of synthetic profiles, then NAME,NAME to keep some of them.
      let path = value()
      guard let data = FileManager.default.contents(atPath: path), let all = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        die("cannot read the profiles in \(path)")
      }
      options.profiles += all
    case "--only-profiles":
      let keep = Set(value().split(separator: ",").map(String.init))
      options.profiles = options.profiles.filter { keep.contains($0["name"] as? String ?? "") }
    case "--mouselog":
      let path = value()
      options.profiles.append(["name": "mouselog", "mouselog": path, "gestures": recordedGestures(path).count])
    default: die("unknown option \(option)")
    }
  }
  guard !options.out.isEmpty, !options.fixtures.isEmpty, options.chromePID != 0, !options.port.isEmpty, !options.profiles.isEmpty else {
    die("run needs --out, --fixtures, --chrome, --port and --profiles")
  }
}

func runTrials() {
  parseOptions()
  guard memoPID != 0, kill(memoPID, 0) == 0 else { die("no MEMO of this run (MEMO_PID)") }
  guard let data = FileManager.default.contents(atPath: options.fixtures + "/cases.json"),
    let fixtures = try? JSONSerialization.jsonObject(with: data) as? [String: Any], var cases = fixtures["cases"] as? [[String: Any]],
    let matches = fixtures["notes"] as? [String]
  else { die("cannot read \(options.fixtures)/cases.json") }
  noteMatches = matches
  person = PersonWatch()
  if !person.listening { print("note: no event tap (Input Monitoring is not granted), so a person's mouse or keyboard use is not detected") }
  if !options.cases.isEmpty { cases = cases.filter { options.cases.contains($0["name"] as! String) } }
  // A Chrome window that was never in front took no drag from another app (probe runs, 2026-12-07), so it comes up once.
  makeFrontmost(options.chromePID)
  guard wait(3, until: { isFrontmost(options.chromePID) }) else { die("the page's Chrome did not come to the front") }
  var zone: CGRect?
  _ = wait(10) {
    zone = pageRect("zone")
    return zone != nil
  }
  guard let zone else { die("the page's drop zone was not found over CDP port \(options.port)") }
  let target = CGPoint(x: zone.midX.rounded(), y: zone.midY.rounded())
  if options.front == "click-target" || options.grab == "cold" {
    guard let box = pageRect("box") else { die("the page's chat box was not found") }
    boxPoint = CGPoint(x: box.midX.rounded(), y: box.midY.rounded())
  }
  FileManager.default.createFile(atPath: options.out + "/trials.jsonl", contents: nil)
  trialsFile = FileHandle(forWritingAtPath: options.out + "/trials.jsonl")
  if options.frames {
    FileManager.default.createFile(atPath: options.out + "/frames.jsonl", contents: nil)
    framesFile = FileHandle(forWritingAtPath: options.out + "/frames.jsonl")
  }
  let gestures = Dictionary(uniqueKeysWithValues: options.profiles.compactMap { profile -> (String, [[(String, CGPoint, Double)]])? in
    (profile["mouselog"] as? String).map { (profile["name"] as! String, recordedGestures($0)) }
  })
  let run: [String: Any] = [
    "timebase": ["numer": timebase.numer, "denom": timebase.denom], "clock": clockPair(), "zone": [zone.minX, zone.minY, zone.width, zone.height],
    "target": [target.x, target.y], "box": [boxPoint.x, boxPoint.y], "panel": panelWindow().flatMap(frame).map { [$0.minX, $0.minY, $0.width, $0.height] } ?? [],
    "memoPID": memoPID, "chromePID": options.chromePID, "fixtures": options.fixtures, "front": options.front, "grab": options.grab, "restMs": options.restMs, "settleMs": options.settleMs,
    "handsOffS": options.handsOff, "personWatch": person.listening, "frames": options.frames,
    "n": options.n, "sources": options.sources, "cases": cases.map { $0["name"]! }, "profiles": options.profiles,
    "screen": NSScreen.screens.map { [$0.frame.width, $0.frame.height, $0.backingScaleFactor] },
  ]
  try! JSONSerialization.data(withJSONObject: run, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: options.out + "/run.json"))
  print("zone \(zone), target \(target)")

  var number = 0
  for test in cases {
    let name = test["name"] as! String
    for profile in options.profiles {
      for sourceName in options.sources {
        var block = Block(source: sourceName, test: test, profile: profile)
        guard let start = setUp(test) else { die("could not set MEMO up for \(name)") }
        block.start = start
        block.sourcePID = memoPID
        if sourceName == "control" {
          guard let (process, pid) = startControl(test, at: start) else { die("the control source did not start") }
          block.control = process
          block.sourcePID = pid
        }
        var ok = 0, done = 0, index = 0
        // N valid trials, with up to N more for trials a person or a state the bench could not reach made invalid.
        while done < options.n && index < options.n * 2 {
          index += 1
          number += 1
          waitForHandsOff()
          let quiet = person.state.count
          var repairs: [String] = []
          // Each trial starts from the same state: the case on screen and selected, the right app in front, the
          // start point on the source, the target on the page, and the pointer where this driver left it.
          if sourceName == "memo", !selectionHolds(test) || panelWindow() == nil {
            repairs.append("selection")
            guard let again = setUp(test) else { die("could not set MEMO up again for \(name)") }
            block.start = again
          }
          if !establishFront(block) { repairs.append("front"); _ = establishFront(block) }
          // A cold grab hid and showed the panel after the selection clicks: the grabbed card is found again, so the
          // press cannot land on its neighbour. The control's panel stays where its block put it.
          if sourceName == "memo", options.grab == "cold", let list = listFrame(), let grabbed = shown(test["grab"] as! Int) {
            let visible = grabbed.frame.intersection(list)
            let start = CGPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
            if start != block.start { repairs.append("start"); block.start = start }
          }
          var startOwner = owner(at: block.start), targetOwner = owner(at: target)
          let frontPID = options.grab == "cold" ? memoPID : options.front == "source" ? block.sourcePID : options.chromePID
          func holds() -> Bool { startOwner == block.sourcePID && targetOwner == options.chromePID && isFrontmost(frontPID) }
          // A window over the page (a person's System Settings, 2026-12-07) or a banner over the start is repaired by
          // bringing the page's Chrome forward again, or waited out, for up to 5 minutes, instead of spending trials.
          let patience = Date().addingTimeInterval(300)
          var said = false
          while !holds(), Date() < patience {
            if !said {
              print("waiting: start owner \(startOwner ?? -1), target owner \(targetOwner ?? -1), front \(frontApp()); repairing")
              said = true
            }
            if targetOwner != options.chromePID {
              repairs.append("page")
              makeFrontmost(options.chromePID)
              _ = wait(2) { isFrontmost(options.chromePID) }
            }
            if !establishFront(block) { repairs.append("front") }
            pause(1)
            waitForHandsOff()
            startOwner = owner(at: block.start)
            targetOwner = owner(at: target)
          }
          let pre: [String: Any] = [
            "front": frontApp(), "panelKey": panelIsKey(), "startOwner": Int(startOwner ?? -1), "targetOwner": Int(targetOwner ?? -1),
            "repairs": repairs,
          ]
          var trial: [String: Any] = [
            "trial": number, "index": index, "source": sourceName, "case": name, "profile": profile["name"]!,
            "start": [block.start.x, block.start.y], "target": [target.x, target.y], "pre": pre,
          ]
          guard holds() else {
            trial["invalid"] = "pre-state: start owner \(startOwner ?? -1), target owner \(targetOwner ?? -1), front \(frontApp())"
            write(trial)
            print("\(name) \(profile["name"]!) \(sourceName) #\(index): invalid (\(trial["invalid"]!))")
            pause(1)
            continue
          }
          _ = cdp(["eval", "drop-record", "window.clearDrops(); 1"])
          // A hand comes to rest on the card before it presses: the e2e learned that a drag right after another
          // did not start without it (2026-11-19).
          mouse(.mouseMoved, block.start)
          pause(options.restMs / 1000)
          // Read before the nudges, so the accessibility calls MEMO answers are 0.4 s behind it when the press comes;
          // only pointer moves follow, and they change neither the keyboard nor the selection.
          let state = memoState(test)
          for nudge in [CGFloat(-4), 0, 4, 0] {
            mouse(.mouseMoved, CGPoint(x: block.start.x + nudge, y: block.start.y))
            pause(0.1)
          }
          // Whether the press meets a key panel: a click into the page takes that from it (--front click-target).
          trial["atPress"] = state.merging(["panelKey": panelIsKey(), "front": frontApp()]) { $1 }
          var steps: [Step]
          if let recorded = gestures[profile["name"] as! String] {
            let played = replay(recorded[(index - 1) % recorded.count], from: block.start, to: target)
            steps = played.steps
            trial["replay"] = ["gesture": (index - 1) % recorded.count, "scale": played.scale, "turnDegrees": played.turn]
          } else {
            steps = synthetic(profile, from: block.start, to: target)
          }
          var recorder: FrameRecorder?
          if options.frames {
            recorder = FrameRecorder(trial: number, file: framesFile)
            if recorder?.start(pid: block.sourcePID) != true { die("ScreenCaptureKit did not record the screen (--frames needs Screen Recording)") }
          }
          trial["clock"] = clockPair()
          do {
            let posted = try play(steps)
            trial["events"] = posted
            trial["down"] = posted.first![3]
            trial["up"] = posted.last![3]
            trial["firstInZone"] = (posted.first { zone.contains(CGPoint(x: $0[1], y: $0[2])) }?[3]).map { $0 as Any } ?? NSNull()
          } catch {
            trial["invalid"] = "interrupted: the pointer left the path"
          }
          pause(options.settleMs / 1000)
          recorder?.stop()
          var seen: [String: Any] = [:]
          for _ in 0..<30 {
            seen = page(readPage) as? [String: Any] ?? [:]
            let drags = seen["drags"] as? [[String: Any]] ?? []
            // A drop is read once its files are; until then it has a drop stamp and no place in window.drops.
            if !drags.contains(where: { !($0["drop"] is NSNull) && $0["drop"] != nil && $0["dropIndex"] is NSNull }) { break }
            pause(0.2)
          }
          trial["page"] = seen
          trial["clockAfter"] = clockPair()
          let touched = person.state.count - quiet
          if touched > 0, trial["invalid"] == nil {
            trial["invalid"] = "a person used the mouse or keyboard during the trial (\(touched) events)"
          }
          write(trial)
          let drops = (seen["drops"] as? [[String: Any]]) ?? []
          if trial["invalid"] == nil {
            done += 1
            if drops.count == 1 { ok += 1 }
          }
          let files = drops.first.map { ($0["files"] as? [Any])?.count ?? 0 } ?? 0
          print("\(name) \(profile["name"]!) \(sourceName) #\(index): \(trial["invalid"].map { "invalid (\($0))" } ?? (drops.isEmpty ? "no drop" : "drop, \(files) files"))")
        }
        print("== \(name) \(profile["name"]!) \(sourceName): \(ok)/\(done) dropped (by the page; classes come from drag-bench.py)")
        if let control = block.control {
          control.terminate()
          control.waitUntilExit()
        }
      }
    }
  }
}

/// Where the page's Chrome window goes: beside the panel, on the side with room, as tall as the panel.
func layout() {
  guard let panel = panelWindow().flatMap(frame), let screen = NSScreen.screens.first?.frame else { die("MEMO's panel is not on screen") }
  let width = 640.0, height = max(520, panel.height)
  let y = max(40, min(panel.minY, screen.height - height - 90))
  if panel.minX - 60 >= 480 {
    print("\(Int(max(20, panel.minX - 60 - width))),\(Int(y)),\(Int(min(width, panel.minX - 80))),\(Int(height))")
  } else {
    print("\(Int(panel.maxX + 60)),\(Int(y)),\(Int(min(width, screen.width - panel.maxX - 80))),\(Int(height))")
  }
}

switch args.first {
case "run": runTrials()
case "layout":
  // Both Shifts are not taken while a person types or moves the mouse.
  person = PersonWatch()
  waitForHandsOff()
  guard memoPID != 0, showPanel() else { die("MEMO's panel did not show") }
  layout()
default:
  print("usage: drag-bench layout | run OPTIONS | source --frame X,Y,W,H [--text FILE] FILE...")
  exit(2)
}
