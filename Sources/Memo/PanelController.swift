import AppKit
import MemoCore
import SwiftUI

final class MemoPanel: NSPanel {
  var keyHandler: (NSEvent) -> Bool = { _ in false }
  var closeHandler: () -> Void = {}
  var pressed: (PanelClick) -> Void = { _ in }
  var released: () -> Void = {}
  /// A press on the list that only made the panel key, until the button moves or comes up.
  private var withheld: NSEvent?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    keyHandler(event) || super.performKeyEquivalent(with: event)
  }

  override func performClose(_ sender: Any?) {
    closeHandler()
  }

  /// SwiftUI's list does not take the keyboard when clicked, so a text field would keep it. The press is classified
  /// before SwiftUI sees it and the release is reported after SwiftUI has acted on it, whatever the click turned out to be.
  ///
  /// A press on a panel that is not key reaches only a view that takes the first mouse, and a card does not, so a card
  /// dragged right after a click in another app never left the panel. That press is held back until the button has
  /// moved 4 pt, the card drag's minimum distance, and then given to SwiftUI: the drag begins, and a click still only
  /// makes the panel key.
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, keyHandler(event) { return }
    if event.type == .leftMouseDown {
      let click = click(at: event.locationInWindow)
      withheld = click == .list && withholds(event) ? event : nil
      pressed(click)
    }
    if event.type == .leftMouseDragged, let press = withheld,
      hypot(event.locationInWindow.x - press.locationInWindow.x, event.locationInWindow.y - press.locationInWindow.y) >= 4
    {
      withheld = nil
      super.sendEvent(press)
    }
    super.sendEvent(event)
    if event.type == .leftMouseUp {
      withheld = nil
      released()
    }
  }

  /// AppKit keeps this press from the view under it.
  private func withholds(_ event: NSEvent) -> Bool {
    guard !isKeyWindow, let content = contentView else { return false }
    return content.hitTest(content.convert(event.locationInWindow, from: nil))?.acceptsFirstMouse(for: event) != true
  }

  private func click(at point: NSPoint) -> PanelClick {
    guard let content = contentView, let hit = content.hitTest(content.convert(point, from: nil)) else { return .elsewhere }
    let views = sequence(first: hit, next: \.superview)
    if views.contains(where: { $0 is NSText || $0 is NSTextField }) { return .textField }
    // A scroll bar never takes the keyboard in AppKit, and a Delete meant for the composer would delete the selected note.
    if views.contains(where: { $0 is NSScroller }) { return .elsewhere }
    return views.contains(where: { $0 is NSScrollView }) ? .list : .elsewhere
  }
}

/// A non-activating floating panel: a capture shows it without taking focus from the user's app,
/// while the panel hotkey activates MEMO and hands focus back on hide.
@MainActor
final class PanelController {
  private var pendingKeys: [NSEvent] = []
  /// The waiting keys began with a letter typed in the list to start a note, as opposed to keys meant for a field.
  private var pendingStartsNote = false
  /// Counts the waiting queues, so a replay task left from a queue that was dropped leaves the new one alone.
  private var replays = 0
  /// The field the waiting keys were typed for. Keys typed for search never go to the composer, or the other way round.
  private var pendingField: FocusField?
  /// The app hiding hands the keyboard back to.
  var returnFocusTo: NSRunningApplication?
  /// What the mouse went down on, and the focus then, until the button comes up. A drag of a card ends inside AppKit's
  /// drag loop, so its release never arrives, and the next press replaces it.
  private var press: (click: PanelClick, focus: Focus)?
  private var fieldEditorDrops: FieldEditorDrops?
  /// The offscreen checks make the panel key without activating MEMO, so they never take focus from the owner's app.
  var bringForward: @MainActor (NSWindow) -> Void = Activation.bringForward
  /// Each display's visible frame. The selfcheck gives the panel made-up displays.
  var screens: @MainActor () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) }
  let window: MemoPanel
  private let model: PanelModel

  /// `remembersFrame` is off for the offscreen checks, so they never move the owner's panel.
  init(model: PanelModel, remembersFrame: Bool = true) {
    self.model = model
    window = MemoPanel(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 560),
      // A nonactivating panel takes the keyboard while another app stays in front. The offscreen checks must not: the
      // owner's typing in that app would land in them.
      styleMask: NSWindow.StyleMask([.titled, .fullSizeContentView, .resizable, .closable]).union(remembersFrame ? .nonactivatingPanel : []),
      backing: .buffered, defer: false)
    window.title = "MEMO"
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
    window.minSize = DisplayHop.minimumSize
    window.isOpaque = false
    window.backgroundColor = .clear

    let material = NSVisualEffectView()
    material.material = .popover
    material.blendingMode = .behindWindow
    material.state = .active
    let host = NSHostingView(rootView: PanelView(model: model))
    host.sizingOptions = []
    host.frame = material.bounds
    host.autoresizingMask = [.width, .height]
    material.addSubview(host)
    window.contentView = material

    if !remembersFrame {
      window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    } else if !window.setFrameUsingName("MemoPanel"), let screen = NSScreen.main?.visibleFrame {
      window.setFrameOrigin(NSPoint(x: screen.maxX - 340 - 24, y: screen.maxY - 560 - 24))
    }
    if remembersFrame { window.setFrameAutosaveName("MemoPanel") }
    fieldEditorDrops = FieldEditorDrops(window: window)
    window.keyHandler = { [weak self] event in self?.handle(event) ?? false }
    window.closeHandler = { [weak self] in self?.hide() }
    model.panelIsKey = { [weak window] in window?.isKeyWindow ?? false }
    window.pressed = { [weak self] click in
      guard let self else { return }
      press = (click, model.state.focus)
      if click == .textField { model.clickedField() }
    }
    window.released = { [weak self] in
      guard let self, let press else { return }
      self.press = nil
      model.setFocus(model.state.focus.afterClick(on: press.click, pressedWhile: press.focus))
      // A capture can show the panel with the search box holding the keyboard while the model says the list has it.
      if press.click == .list, model.state.focus == .list, window.firstResponder is NSText { window.makeFirstResponder(nil) }
    }
  }

  var isKey: Bool { window.isVisible && window.isKeyWindow }

  func show(focus: Bool) {
    if focus {
      // What is frontmost is asked, not whether MEMO is active. Hiding hands focus back, and for a moment after that
      // MEMO still reports being active, so a quick show would skip activating and leave the panel without the keyboard.
      let handedBack = Activation.pendingHandBack
      let needsActivating = !Activation.isFrontmost || handedBack != nil
      if needsActivating, let previous = Activation.previousApp { returnFocusTo = previous }
      // Opening the panel puts the caret in the composer, after its draft. It takes the keyboard before the panel is
      // key, or the window would hand it to its first field, Search, and from the list even when the panel is key, or
      // SwiftUI focuses it later with its text selected. A search or an edit still open keeps the keyboard.
      let enteringComposer = model.state.focus == .list
      if enteringComposer { model.setFocus(.composer) }
      if !window.isKeyWindow || enteringComposer, model.state.focus == .composer, let composer = composerField(),
        window.makeFirstResponder(composer)
      {
        (window.firstResponder as? NSTextView)?.moveCaretToEnd()
      }
      if needsActivating {
        bringForward(window)
      } else {
        window.makeKeyAndOrderFront(nil)
      }
    } else if !window.isVisible {
      window.orderFrontRegardless()
    }
  }

  /// A picker takes focus for the whole app, so the app in front now is the one to hand it back to, also when the panel
  /// was shown from another app before the user moved on. `NSApp.isActive` is not asked: it can stay true after MEMO
  /// handed focus away.
  func rememberFrontApp() {
    if let previous = Activation.previousApp { returnFocusTo = previous }
  }

  func toggle() {
    if isKey { hide() } else { show(focus: true) }
  }

  func hide() {
    model.moveOn()
    model.setFocus(.list)
    window.orderOut(nil)
    if Activation.isFrontmost, !NSApp.windows.contains(where: { $0 !== window && $0.isVisible && $0.canBecomeMain }) {
      Activation.handBack(to: returnFocusTo)
    }
    returnFocusTo = nil
  }

  private func handle(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown else { return false }
    let editor = window.firstResponder as? NSTextView
    if editor?.hasMarkedText() == true { return false }
    model.reconcile()
    // Keys still waiting for a field the model has left are stale, and the new key is the user's: for the list, or for
    // the field the keyboard went to. Keys that started a note from the list still go on when the list is back.
    if !pendingKeys.isEmpty, model.state.focus.field != pendingField, !(pendingStartsNote && model.state.focus == .list) {
      pendingKeys = []
      pendingStartsNote = false
      replays += 1
    }
    if !pendingKeys.isEmpty || !editorMatchesFocus(editor) {
      replayWhenFocused(event)
      return true
    }
    guard let chord = Chord(event: event), let action = Keymap.action(for: chord, in: model.state.focus) else {
      return startComposing(with: event)
    }
    switch action {
    case .newline:
      editor?.insertNewlineIgnoringFieldEditor(nil)
    case .moveToNextDisplay:
      if let frame = DisplayHop.frame(of: window.frame, among: screens()) {
        window.setFrame(frame, display: true)
      } else {
        model.notify("No other display")
      }
    case .paste:
      // Only files and pictures are ours. Any other paste is left to the text field.
      let pasted = model.paste()
      if let text = pasted.insert, let editor { editor.insertText(text, replacementRange: editor.selectedRange()) }
      return pasted.handled
    default:
      model.perform(action)
    }
    return true
  }

  /// Typing in the list starts a new note, so the panel hotkey is enough to jot something down.
  /// The key is replayed after the composer takes focus so input methods see it too.
  private func startComposing(with event: NSEvent) -> Bool {
    guard model.state.focus == .list,
      event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
      let text = event.characters, let scalar = text.unicodeScalars.first,
      !CharacterSet.controlCharacters.contains(scalar), !(0xF700...0xF8FF).contains(scalar.value)
    else { return false }
    model.setFocus(.composer)
    replayWhenFocused(event)
    if pendingKeys.count == 1 { pendingStartsNote = true }
    return true
  }

  /// Keys typed before the text field takes focus wait here and replay in order once it has. A field that never
  /// takes focus hands the keyboard back to the list.
  private func replayWhenFocused(_ event: NSEvent) {
    pendingKeys.append(event)
    guard pendingKeys.count == 1 else { return }
    pendingField = model.state.focus.field
    let replay = replays
    Task { @MainActor in
      for _ in 0..<50 where !editorMatchesFocus(window.firstResponder as? NSTextView) {
        try? await Task.sleep(for: .milliseconds(10))
      }
      guard replay == replays else { return }
      let (keys, startedNote) = (pendingKeys, pendingStartsNote)
      pendingKeys = []
      pendingStartsNote = false
      // The list took the keyboard back meanwhile, as a click on it does, whether or not a field editor still holds it.
      // Keys that began with a letter typed to start a note start it again, the rest waiting behind that letter; any
      // other keys were meant for a text field, and a Delete among them must not delete a card. Nothing is kept for a
      // hidden panel.
      if model.state.focus == .list {
        if startedNote, window.isVisible, let first = keys.first, startComposing(with: first) {
          for key in keys.dropFirst() { _ = handle(key) }
        }
        return
      }
      // The keyboard went to another field meanwhile, as a click into it does: these keys were not typed for it.
      guard model.state.focus.field == pendingField else { return }
      guard let editor = window.firstResponder as? NSTextView, editorMatchesFocus(editor) else {
        model.setFocus(.list)
        return
      }
      if model.state.focus == .composer { editor.moveCaretToEnd() }
      for key in keys where !handle(key) { window.firstResponder?.keyDown(with: key) }
    }
  }

  /// A panel never shown has no fields until SwiftUI lays it out.
  private func composerField() -> NSTextField? {
    window.contentView?.layoutSubtreeIfNeeded()
    func find(in view: NSView) -> NSTextField? {
      if let field = view as? NSTextField, field.isComposer { return field }
      return view.subviews.lazy.compactMap(find).first
    }
    return window.contentView.flatMap(find)
  }

  /// Whether the keyboard is with the field the model has focused. Search and the composer share one field editor,
  /// which SwiftUI moves a moment after the model's focus changes, and a window that becomes key hands it to Search.
  private func editorMatchesFocus(_ editor: NSTextView?) -> Bool {
    guard let field = model.state.focus.field else { return true }
    guard let editor else { return false }
    switch field {
    case .composer, .search: return (editor.delegate as? NSTextField).map { $0.isComposer == (field == .composer) } ?? false
    case .noteEditor, .sectionTitle: return true
    }
  }
}

extension NSTextField {
  /// The composer wraps its lines and Search scrolls them. Note editors wrap too, but none is open while the composer
  /// has focus.
  fileprivate var isComposer: Bool { cell?.wraps == true }
}

extension NSTextView {
  /// A field that takes focus selects all its text, so the first key would replace a half-written note.
  func moveCaretToEnd() { setSelectedRange(NSRange(location: (string as NSString).length, length: 0)) }
}
