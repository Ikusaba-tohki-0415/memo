@_exported import Foundation

public typealias CFTypeRef = AnyObject
public typealias CFString = String
public typealias CFTypeID = UInt
public typealias CFData = NSData
public typealias pid_t = Int32

public struct FakeApp: Sendable {
  public var name = "App"
  public var bundleID = "com.example.app"
  public var pid: pid_t = 100
  public var selected: Int?
  public var selectedText: String?
  public var characters: Int?
  public var isWeb = false
  public var hasFocus = true
  public var copies: [String: Data]?
  public var copyDelay = 0.03
  /// The app empties the clipboard this long before it writes, without a new change count for the text.
  public var emptiesFirst: Double?
  public var restoreDelay: Double?

  public init(_ configure: (inout FakeApp) -> Void) { configure(&self) }
}

@MainActor
public enum Mac {
  /// The app that gets keys and answers accessibility.
  public static var app = FakeApp { _ in } { didSet { frontmost = app } }
  /// What NSWorkspace says is in front, which can lag behind `app` while the main thread is held up.
  public static var frontmost: FakeApp? = app
  /// Runs once, as the accessibility attribute named is asked for.
  public static var duringAX: (name: String, run: @MainActor () -> Void)?
  public static var secureInput = false
  public static var commandCs = 0
  static let cKey: Int64 = 8
  /// Accessibility questions by the app that got them.
  public static var asked: [String] = []
  static var tap: ((CGEventType, CGEvent) -> Void)?

  public static func key(_ type: CGEventType, code: Int64, flags: UInt64, at seconds: Double) {
    let event = CGEvent(code: code, flags: CGEventFlags(rawValue: flags))
    event.timestamp = UInt64(seconds * 1e9)
    tap?(type, event)
  }

  static func posted(_ event: CGEvent) {
    event.poster = getpid()
    event.timestamp = UInt64(ProcessInfo.processInfo.systemUptime * 1e9)
    tap?(event.isDown ? .keyDown : .keyUp, event)
    guard event.isDown, event.code == cKey, event.flags == .maskCommand else { return }
    commandCs += 1
    let app = app
    if let delay = app.restoreDelay {
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(delay))
        NSPasteboard.general.put(["public.utf8-plain-text": Data("a clipboard tool's restore".utf8), "org.nspasteboard.RestoredType": Data()])
      }
    }
    guard let copies = app.copies else { return }
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(app.copyDelay - (app.emptiesFirst ?? 0)))
      if let gap = app.emptiesFirst {
        NSPasteboard.general.clearContents()
        try? await Task.sleep(for: .seconds(gap))
        NSPasteboard.general.add(copies)
      } else {
        NSPasteboard.general.put(copies)
      }
    }
  }
}

public final class NSPasteboardItem {
  var contents: [(type: NSPasteboard.PasteboardType, data: Data)] = []
  public init() {}
  public var types: [NSPasteboard.PasteboardType] { contents.map(\.type) }
  public func data(forType type: NSPasteboard.PasteboardType) -> Data? {
    NSPasteboard.interrupt()
    return contents.first { $0.type == type }?.data
  }
  @discardableResult public func setData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
    contents.append((type, data))
    return true
  }
}

public final class NSPasteboard {
  public struct PasteboardType: RawRepresentable, Hashable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public static let string = PasteboardType("public.utf8-plain-text")
    public static let html = PasteboardType("public.html")
  }

  nonisolated(unsafe) public static let general = NSPasteboard()
  /// Another process that writes while the clipboard is being read. Runs once.
  nonisolated(unsafe) public static var duringRead: (() -> Void)?
  static func interrupt() {
    let write = duringRead
    duringRead = nil
    write?()
  }
  public private(set) var changeCount = 0
  public private(set) var pasteboardItems: [NSPasteboardItem]? = []
  public var types: [PasteboardType]? { pasteboardItems?.first?.types }
  /// How often a text marked secret was read.
  public var secretReads = 0
  public func data(forType type: PasteboardType) -> Data? {
    if type == .string, types?.contains(PasteboardType("org.nspasteboard.ConcealedType")) == true { secretReads += 1 }
    return pasteboardItems?.lazy.compactMap { $0.data(forType: type) }.first
  }
  public func string(forType type: PasteboardType) -> String? { data(forType: type).map { String(decoding: $0, as: UTF8.self) } }

  @discardableResult public func clearContents() -> Int {
    changeCount += 1
    pasteboardItems = []
    return changeCount
  }

  @discardableResult public func writeObjects(_ items: [NSPasteboardItem]) -> Bool {
    pasteboardItems = (pasteboardItems ?? []) + items
    return true
  }

  public func put(_ contents: [String: Data]) {
    clearContents()
    add(contents)
  }

  func add(_ contents: [String: Data]) {
    let item = NSPasteboardItem()
    for (type, data) in contents.sorted(by: { $0.key < $1.key }) { item.setData(data, forType: PasteboardType(type)) }
    writeObjects([item])
  }
}

public final class NSRunningApplication {
  public let bundleIdentifier: String?
  public let localizedName: String?
  public let processIdentifier: pid_t
  init(_ app: FakeApp) { (bundleIdentifier, localizedName, processIdentifier) = (app.bundleID, app.name, app.pid) }
}

@MainActor public final class NSWorkspace {
  public static let shared = NSWorkspace()
  public var frontmostApplication: NSRunningApplication? { Mac.frontmost.map(NSRunningApplication.init) }
}

public enum NSEvent { public static var mouseLocation: CGPoint { .zero } }

public final class AXUIElement {}
public final class AXValue {
  let range: CFRange
  init(_ range: CFRange) { self.range = range }
}
public struct CFRange {
  public var location = 0
  public var length = 0
  public init() {}
}
public enum AXError { case success, noValue, attributeUnsupported }
public enum AXValueType { case cfRange }
public let kAXFocusedUIElementAttribute = "AXFocusedUIElement"
public let kAXSelectedTextRangeAttribute = "AXSelectedTextRange"
public let kAXNumberOfCharactersAttribute = "AXNumberOfCharacters"
public let kAXSelectedTextAttribute = "AXSelectedText"

public func AXUIElementCreateSystemWide() -> AXUIElement { AXUIElement() }
public func AXUIElementGetTypeID() -> CFTypeID { 1 }
public func AXValueGetTypeID() -> CFTypeID { 2 }
public func CFGetTypeID(_ value: CFTypeRef) -> CFTypeID { value is AXUIElement ? 1 : value is AXValue ? 2 : 0 }
@discardableResult public func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError { .success }

@MainActor public func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ name: CFString, _ value: inout CFTypeRef?) -> AXError {
  Mac.asked.append(Mac.app.name)
  if let pending = Mac.duringAX, pending.name == name {
    Mac.duringAX = nil
    pending.run()
  }
  let app = Mac.app
  value =
    switch name {
    case kAXFocusedUIElementAttribute: app.hasFocus ? AXUIElement() : nil
    case kAXSelectedTextRangeAttribute:
      app.selected.map {
        var range = CFRange()
        range.length = $0
        return AXValue(range)
      }
    case kAXNumberOfCharactersAttribute: app.characters.map { NSNumber(value: $0) }
    case kAXSelectedTextAttribute: app.selectedText.map { NSString(string: $0) }
    case "AXDOMClassList": app.isWeb ? NSArray() : nil
    default: nil
    }
  return value == nil ? .noValue : .success
}

public func AXValueGetValue(_ value: AXValue, _ type: AXValueType, _ out: UnsafeMutableRawPointer) -> Bool {
  out.storeBytes(of: value.range, as: CFRange.self)
  return true
}

public typealias CGKeyCode = UInt16
public typealias CGEventMask = UInt64
public typealias CGEventTimestamp = UInt64
public typealias CGEventTapCallBack = (CGEventTapProxy, CGEventType, CGEvent, UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
public struct CGEventTapProxy {}
public enum CGEventType: UInt32, Sendable {
  case leftMouseDown = 1, rightMouseDown = 3, keyDown = 10, keyUp = 11, flagsChanged = 12, scrollWheel = 22, otherMouseDown = 25
  case tapDisabledByTimeout = 0xFFFF_FFFE, tapDisabledByUserInput = 0xFFFF_FFFF
}
public struct CGEventFlags: OptionSet, Sendable {
  public var rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  public static let maskCommand = CGEventFlags(rawValue: 0x10_0000)
}
public enum CGEventField { case keyboardEventKeycode, eventSourceUnixProcessID }
public enum CGEventTapLocation { case cghidEventTap, cgSessionEventTap }
public enum CGEventTapPlacement { case headInsertEventTap }
public enum CGEventTapOptions { case listenOnly }
public final class CGEventSource {
  public enum StateID { case combinedSessionState }
  public init?(stateID: StateID) {}
}

public final class CGEvent {
  let code: Int64
  let isDown: Bool
  public var flags: CGEventFlags
  public var timestamp: CGEventTimestamp = 0

  init(code: Int64, flags: CGEventFlags) { (self.code, self.flags, isDown) = (code, flags, true) }
  public init?(keyboardEventSource: CGEventSource?, virtualKey: CGKeyCode, keyDown: Bool) {
    (code, flags, isDown) = (Int64(virtualKey), [], keyDown)
  }
  /// The window server stamps the poster's pid. A person's own keys and clicks carry 0.
  fileprivate(set) var poster: pid_t = 0
  public func getIntegerValueField(_ field: CGEventField) -> Int64 { field == .eventSourceUnixProcessID ? Int64(poster) : code }
  @MainActor public func post(tap: CGEventTapLocation) { Mac.posted(self) }

  @MainActor public static func tapCreate(
    tap: CGEventTapLocation, place: CGEventTapPlacement, options: CGEventTapOptions, eventsOfInterest: CGEventMask,
    callback: @escaping CGEventTapCallBack, userInfo: UnsafeMutableRawPointer?
  ) -> CFMachPort? {
    Mac.tap = { type, event in if eventsOfInterest & (1 << UInt64(type.rawValue)) != 0 { _ = callback(CGEventTapProxy(), type, event, userInfo) } }
    return CFMachPort()
  }
  public static func tapEnable(tap: CFMachPort, enable: Bool) {}
  public static func tapIsEnabled(tap: CFMachPort) -> Bool { true }
}

public final class CFMachPort {}
public final class CFRunLoopSource {}
public final class CFRunLoop {}
public struct CFRunLoopMode { public static var commonModes: CFRunLoopMode { CFRunLoopMode() } }
public func CFMachPortCreateRunLoopSource(_ allocator: AnyObject?, _ port: CFMachPort, _ order: Int) -> CFRunLoopSource? { CFRunLoopSource() }
public func CFRunLoopGetMain() -> CFRunLoop { CFRunLoop() }
public func CFRunLoopAddSource(_ loop: CFRunLoop, _ source: CFRunLoopSource?, _ mode: CFRunLoopMode) {}

public final class TISInputSource {}
public typealias UniChar = UInt16
public typealias OptionBits = UInt32
public struct UCKeyboardLayout {}
public let kTISPropertyUnicodeKeyLayoutData = "TISPropertyUnicodeKeyLayoutData"
public let (kUCKeyActionDown, cmdKey, kUCKeyTranslateNoDeadKeysBit) = (0, 0x100, 0)
public let noErr: Int32 = 0
public func IsSecureEventInputEnabled() -> Bool { MainActor.assumeIsolated { Mac.secureInput } }
public func LMGetKbdType() -> UInt8 { 0 }
public func TISCopyCurrentKeyboardLayoutInputSource() -> Unmanaged<TISInputSource>? { nil }
public func TISGetInputSourceProperty(_ source: TISInputSource, _ key: String) -> UnsafeMutableRawPointer? { nil }
public func UCKeyTranslate(
  _ layout: UnsafePointer<UCKeyboardLayout>, _ code: UInt16, _ action: UInt16, _ modifiers: UInt32, _ keyboard: UInt32,
  _ options: OptionBits, _ deadKeys: inout UInt32, _ capacity: Int, _ length: inout Int, _ chars: inout [UniChar]
) -> Int32 { -1 }
