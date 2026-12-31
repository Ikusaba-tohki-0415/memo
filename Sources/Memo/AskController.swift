import AppKit
import MemoCore
import SwiftUI

final class AskWindow: NSPanel {
  var keyHandler: (NSEvent) -> Bool = { _ in false }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, keyHandler(event) { return }
    super.sendEvent(event)
  }
}

/// The Ask panel: a floating window over whatever the user is doing, holding one conversation with Gemini. It takes the
/// keyboard when shown, and closing it hands the keyboard back to where it was: the notes panel when it was opened from
/// there, otherwise the app it was opened over.
@MainActor
final class AskController: NSObject, NSWindowDelegate {
  let model: AskModel
  private lazy var window = makeWindow()
  private var returnFocusTo: NSRunningApplication?
  private var openedFromPanel = false
  var openSettings: () -> Void = {}
  var panelIsKey: () -> Bool = { false }
  /// Gives the keyboard back to the notes panel, if it is still on screen.
  var restorePanel: () -> Void = {}

  init(send: @escaping (Conversation) async -> Result<String, ChatFailure>) {
    model = AskModel(send: send)
  }

  var isShown: Bool { window.isVisible }
  var isKey: Bool { window.isVisible && window.isKeyWindow }

  /// Starts a new conversation about `quote` and shows it, ready for the question.
  func ask(about quote: Quote?) {
    model.startOver(quote: quote)
    show()
  }

  /// Shows the conversation as it is, with the keyboard in the composer.
  func show() {
    if !window.isVisible { openedFromPanel = panelIsKey() }
    // What is frontmost is asked, not whether MEMO is active: after a window hands focus back, MEMO can still
    // report being active for a moment, and the app it handed focus to is the one to return to.
    if let previous = Activation.previousApp { returnFocusTo = previous }
    focusComposer()
    Activation.bringForward(window)
  }

  private func makeWindow() -> AskWindow {
    let window = AskWindow(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 560), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = "Ask"
    window.identifier = NSUserInterfaceItemIdentifier("ask-panel")
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(button)?.isHidden = true
    }
    window.isFloatingPanel = true
    window.level = .floating
    window.hidesOnDeactivate = false
    window.isReleasedWhenClosed = false
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.minSize = NSSize(width: 280, height: 320)
    window.isOpaque = false
    window.backgroundColor = .clear

    let material = NSVisualEffectView()
    material.material = .popover
    material.blendingMode = .behindWindow
    material.state = .active
    let view = AskView(
      model: model, openSettings: { [weak self] in self?.openSettings() }, close: { [weak window] in window?.performClose(nil) })
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    host.frame = material.bounds
    host.autoresizingMask = [.width, .height]
    material.addSubview(host)
    window.contentView = material

    // Left of where the notes panel starts, so the two do not cover each other.
    if !window.setFrameUsingName("MemoAsk"), let screen = NSScreen.main?.visibleFrame {
      window.setFrameOrigin(NSPoint(x: screen.maxX - 2 * 340 - 40, y: screen.maxY - 560 - 24))
    }
    window.setFrameAutosaveName("MemoAsk")
    window.delegate = self
    window.keyHandler = { [weak self] event in self?.handle(event) ?? false }
    return window
  }

  /// Return asks and Shift-Return starts a new line in the composer; Escape closes the panel. Keys that finish an input
  /// method's text are left to it.
  private func handle(_ event: NSEvent) -> Bool {
    let editor = window.firstResponder as? NSTextView
    if editor?.hasMarkedText() == true { return false }
    guard let chord = Chord(event: event) else { return false }
    let inComposer = editor.map { $0.delegate is NSTextField } ?? false
    switch chord {
    case Chord(.escape):
      window.performClose(nil)
    case Chord(.enter) where inComposer:
      model.submit()
    case Chord(.enter, .shift) where inComposer:
      editor?.insertNewlineIgnoringFieldEditor(nil)
    default:
      return false
    }
    return true
  }

  private func focusComposer() {
    window.contentView?.layoutSubtreeIfNeeded()
    func find(in view: NSView) -> NSTextField? {
      if let field = view as? NSTextField, field.isEditable { return field }
      return view.subviews.lazy.compactMap(find).first
    }
    if let field = window.contentView.flatMap(find), window.makeFirstResponder(field) {
      (window.firstResponder as? NSTextView)?.moveCaretToEnd()
    }
  }

  func windowWillClose(_ notification: Notification) {
    if openedFromPanel {
      restorePanel()
    } else if Activation.isFrontmost, !NSApp.windows.contains(where: { $0 !== window && $0.isVisible && $0.canBecomeMain }) {
      Activation.handBack(to: returnFocusTo)
    }
    returnFocusTo = nil
    openedFromPanel = false
  }
}
