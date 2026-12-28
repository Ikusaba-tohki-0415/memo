import AppKit
import ApplicationServices
import MemoCore
import MemoEvents

@MainActor
enum Activation {
  private static var record = HandBack()
  private static var me: pid_t { ProcessInfo.processInfo.processIdentifier }
  private static var front: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

  /// Whether MEMO is the app in front. Ask this, not `NSApp.isActive`, which stays true for a moment after MEMO
  /// hands the keyboard to another app; memo-check fails code that reads it.
  static var isFrontmost: Bool { front == me }
  private static let watch: NSObjectProtocol = NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
  ) { note in
    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    MainActor.assumeIsolated { app.map { record.appCameForward($0.processIdentifier, me: me) } }
  }

  /// The app MEMO handed the keyboard to, while MEMO is still in front because that activation has not landed.
  static var pendingHandBack: NSRunningApplication? {
    record.pending(now: ProcessInfo.processInfo.systemUptime, front: front, me: me).flatMap(NSRunningApplication.init)
  }

  /// The app to give the keyboard back to when a window of MEMO's takes it now.
  static var previousApp: NSRunningApplication? {
    record.previous(now: ProcessInfo.processInfo.systemUptime, front: front, me: me).flatMap(NSRunningApplication.init)
  }

  /// Gives the keyboard back to `app`, remembered until it lands so a quick `bringForward` can take it again.
  static func handBack(to app: NSRunningApplication?) {
    guard let app else { return }
    _ = watch
    app.activate()
    record.handedBack(to: app.processIdentifier, at: ProcessInfo.processInfo.systemUptime)
  }

  /// Asks for the keyboard for `window`. The system does not always honor the first request, for example right after
  /// MEMO handed focus back to another app, so the request is repeated for a moment, and from the third try is also
  /// made through Accessibility, which MEMO has for its key tap. Only the app in front now and a pending hand-back are
  /// taken back from; once any other app comes forward, the user chose it and the asking stops.
  static func bringForward(_ window: NSWindow) {
    let rivals = Set([NSWorkspace.shared.frontmostApplication, pendingHandBack].compactMap { $0?.processIdentifier }).subtracting([me])
    let start = ContinuousClock.now
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    Task { @MainActor [weak window] in
      // Eight more requests, and a ninth look to see what the last one did.
      for attempt in 1...9 {
        try? await Task.sleep(for: .milliseconds(200))
        guard let window else { return Events.record(.windowFocus, .skipped(.userMovedOn), since: start, count: attempt) }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        Diagnostics.input.notice(
          "bringForward attempt=\(attempt, privacy: .public) key=\(window.isKeyWindow, privacy: .public) front=\(front, privacy: .public)")
        // Frontmost, not `NSApp.isActive`: an activation handed to another app on hide can land after this one, and
        // MEMO still reports being active for a moment after it.
        let otherWindowIsKey = NSApp.keyWindow.map { $0 !== window } ?? false
        guard ForwardRetry.again(visible: window.isVisible, isKey: window.isKeyWindow, otherWindowIsKey: otherWindowIsKey, front: front, me: me, rivals: rivals)
        else {
          let taken = window.isVisible && window.isKeyWindow && front == me
          return Events.record(.windowFocus, taken ? .ok : .skipped(.userMovedOn), since: start, count: attempt)
        }
        guard attempt < 9 else { return Events.record(.windowFocus, .failed(.keyboardNotTaken), since: start, count: attempt) }
        if attempt >= 3, AXIsProcessTrusted() {
          AXUIElementSetAttributeValue(AXUIElementCreateApplication(me), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
      }
    }
  }
}
