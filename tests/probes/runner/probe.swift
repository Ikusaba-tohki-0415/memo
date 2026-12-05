// Runner experiments only (exp/gate-screen). Reads and changes the screen of a GitHub-hosted macOS runner.
//
//   probe screen                     every display: bounds, mode, pixel size, NSScreen frame and backing scale
//   probe modes                      every mode of every display, low-resolution duplicates included
//   probe switch W H SCALE           switch the main display to the first mode W by H points at SCALE (session only)
//   probe ocr PNG                    the text Vision reads in a picture, one line per observation
//   probe axtext PID                 every title and value in the windows of an app, through Accessibility
//   probe axall PID                  the same from the app element down, open menus included, with roles
//   probe appearance                 the system appearance a new process gets, and AppleInterfaceStyle
//   probe dark                       dark mode through SkyLight's private setter
//   probe fullscreen PID             AXFullScreen on the app's first window, then reads it back
//   probe windows                    on-screen windows: owner, layer, bounds
//   probe offscreen                  the backing scale of a window at (-20000, -20000), where selfcheck puts its panel
//   probe hit X Y                    what Accessibility says is at a point, and every window over it, top first
import AppKit
import ApplicationServices
import Vision

let args = CommandLine.arguments
guard args.count >= 2 else {
  print("usage: probe screen|modes|switch|ocr|axtext|appearance|dark|fullscreen|windows")
  exit(2)
}

func displays() -> [CGDirectDisplayID] {
  var count: UInt32 = 0
  CGGetOnlineDisplayList(0, nil, &count)
  var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
  CGGetOnlineDisplayList(count, &ids, &count)
  return ids
}

func describe(_ mode: CGDisplayMode) -> String {
  let scale = mode.width > 0 ? Double(mode.pixelWidth) / Double(mode.width) : 0
  return "\(mode.width)x\(mode.height) pt, \(mode.pixelWidth)x\(mode.pixelHeight) px, scale \(scale), \(mode.refreshRate) Hz, id \(mode.ioDisplayModeID), gui \(mode.isUsableForDesktopGUI())"
}

func allModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
  let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
  return (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
}

func printScreen() {
  for id in displays() {
    let mode = CGDisplayCopyDisplayMode(id)
    print(
      "display \(id) main \(id == CGMainDisplayID()) builtin \(CGDisplayIsBuiltin(id)) bounds \(CGDisplayBounds(id)) pixels \(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id)) mirror-of \(CGDisplayMirrorsDisplay(id)) vendor \(CGDisplayVendorNumber(id)) model \(CGDisplayModelNumber(id)) mm \(CGDisplayScreenSize(id))"
    )
    if let mode { print("  current mode \(describe(mode))") }
  }
  for screen in NSScreen.screens {
    let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] ?? "?"
    print("NSScreen \(number) \(screen.localizedName) frame \(screen.frame) visible \(screen.visibleFrame) backingScaleFactor \(screen.backingScaleFactor)")
  }
  if let main = NSScreen.main { print("NSScreen.main frame \(main.frame) backingScaleFactor \(main.backingScaleFactor)") }
}

func ocr(_ path: String) {
  guard let image = NSImage(contentsOfFile: path), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    print("no picture at \(path)")
    exit(1)
  }
  print("picture \(cg.width)x\(cg.height) px")
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.usesLanguageCorrection = true
  try? VNImageRequestHandler(cgImage: cg).perform([request])
  for observation in request.results ?? [] {
    if let top = observation.topCandidates(1).first { print(top.string) }
  }
}

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
  var value: AnyObject?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func axText(_ pid: pid_t, all: Bool = false) {
  print("AXIsProcessTrusted (this shell) \(AXIsProcessTrusted())")
  let app = AXUIElementCreateApplication(pid)
  let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
  print("windows \(windows.count)")
  func walk(_ element: AXUIElement, _ depth: Int) {
    guard depth < 40 else { return }
    let role = attr(element, kAXRoleAttribute) as? String ?? "?"
    for name in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
      if let text = attr(element, name) as? String, !text.isEmpty { print("\(role) \(name): \(text.replacingOccurrences(of: "\n", with: " / "))") }
    }
    for child in attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
  }
  if all { walk(app, 0) } else { for window in windows { walk(window, 0) } }
}

func appearance() {
  let app = NSApplication.shared
  print("effectiveAppearance \(app.effectiveAppearance.name.rawValue)")
  print("bestMatch dark \(app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])?.rawValue ?? "none")")
  print("AppleInterfaceStyle \(UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] ?? "unset")")
}

func dark() {
  guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) else {
    print("SkyLight did not load")
    exit(1)
  }
  typealias Set = @convention(c) (Bool) -> Void
  typealias Get = @convention(c) () -> Bool
  guard let set = dlsym(handle, "SLSSetAppearanceThemeLegacy") else {
    print("SLSSetAppearanceThemeLegacy missing")
    exit(1)
  }
  if let get = dlsym(handle, "SLSGetAppearanceThemeLegacy") { print("before \(unsafeBitCast(get, to: Get.self)())") }
  unsafeBitCast(set, to: Set.self)(true)
  if let get = dlsym(handle, "SLSGetAppearanceThemeLegacy") { print("after \(unsafeBitCast(get, to: Get.self)())") }
}

func fullScreen(_ pid: pid_t) {
  print("AXIsProcessTrusted (this shell) \(AXIsProcessTrusted())")
  let app = AXUIElementCreateApplication(pid)
  var windows: [AXUIElement] = []
  for _ in 0..<50 {
    windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    if !windows.isEmpty { break }
    usleep(200_000)
  }
  guard let window = windows.first else {
    print("no window for pid \(pid)")
    exit(1)
  }
  let result = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
  print("set AXFullScreen: \(result.rawValue)")
  for _ in 0..<30 {
    if attr(window, "AXFullScreen") as? Bool == true { break }
    usleep(200_000)
  }
  sleep(2)
  print("AXFullScreen now \(attr(window, "AXFullScreen") as? Bool ?? false)")
  exit(attr(window, "AXFullScreen") as? Bool == true ? 0 : 1)
}

func windows() {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for info in list {
    let owner = info[kCGWindowOwnerName as String] as? String ?? "?"
    let layer = info[kCGWindowLayer as String] as? Int ?? 0
    let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let name = info[kCGWindowName as String] as? String ?? ""
    print("\(owner) pid \(info[kCGWindowOwnerPID as String] ?? "?") layer \(layer) \(bounds["X"] ?? 0),\(bounds["Y"] ?? 0) \(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0) \(name)")
  }
}

func hit(_ x: Double, _ y: Double) {
  var element: AXUIElement?
  let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(x), Float(y), &element)
  var pid: pid_t = 0
  if let element { AXUIElementGetPid(element, &pid) }
  let role = element.flatMap { attr($0, kAXRoleAttribute) as? String } ?? "-"
  let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "-"
  var stack: [String] = []
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
  for info in list {
    guard let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds),
      rect.contains(CGPoint(x: x, y: y))
    else { continue }
    stack.append("\(info[kCGWindowOwnerName as String] ?? "?")/\(info[kCGWindowLayer as String] ?? "?")/\(info[kCGWindowName as String] ?? "")/alpha \(info[kCGWindowAlpha as String] ?? "?")")
  }
  print("hit \(Int(x)),\(Int(y)): AX result \(result.rawValue) pid \(pid) \(name) role \(role) | windows top first: \(stack.joined(separator: " ; "))")
}

switch args[1] {
case "screen": printScreen()
case "modes":
  for id in displays() {
    print("display \(id)")
    for mode in allModes(id) { print("  \(describe(mode))") }
  }
case "switch" where args.count == 5:
  let (w, h, scale) = (Int(args[2])!, Int(args[3])!, Double(args[4])!)
  let id = CGMainDisplayID()
  guard let mode = allModes(id).first(where: { $0.width == w && $0.height == h && Double($0.pixelWidth) / Double($0.width) == scale }) else {
    print("no mode \(w)x\(h) at \(scale) on display \(id)")
    exit(1)
  }
  var config: CGDisplayConfigRef?
  CGBeginDisplayConfiguration(&config)
  let set = CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
  let done = CGCompleteDisplayConfiguration(config, .forSession)
  print("configure \(set.rawValue) complete \(done.rawValue) -> \(CGDisplayCopyDisplayMode(id).map(describe) ?? "none")")
  exit(done == .success && set == .success ? 0 : 1)
case "ocr" where args.count == 3: ocr(args[2])
case "axtext" where args.count == 3: axText(pid_t(args[2])!)
case "axall" where args.count == 3: axText(pid_t(args[2])!, all: true)
case "appearance": appearance()
case "dark": dark()
case "fullscreen" where args.count == 3: fullScreen(pid_t(args[2])!)
case "windows": windows()
case "offscreen":
  _ = NSApplication.shared
  let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 340, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
  window.orderFrontRegardless()
  RunLoop.main.run(until: Date().addingTimeInterval(0.5))
  print("offscreen window backingScaleFactor \(window.backingScaleFactor), screen \(window.screen.map { "\($0.frame) \($0.backingScaleFactor)" } ?? "none")")
case "hit" where args.count == 4: hit(Double(args[2])!, Double(args[3])!)
default:
  print("unknown: \(args.dropFirst().joined(separator: " "))")
  exit(2)
}
