import AppKit
import MemoCore
import SwiftUI

final class DrawingWindow: NSWindow {
  var saveHandler: (_ copyToClipboard: Bool) -> Void = { _ in }

  override var canBecomeKey: Bool { true }

  /// Command-S saves and Shift-Command-S saves and copies, whichever part of the window has the keyboard.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if let chord = Chord(event: event), chord.key == .character("s"), chord.modifiers.contains(.command),
      chord.modifiers.isSubset(of: [.command, .shift])
    {
      saveHandler(chord.modifiers.contains(.shift))
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

/// Opens the drawing window over whatever the user is doing, and saves what they draw as a note. One drawing is open
/// at a time. Closing it, or the end of a save, hands the keyboard back to where it was: the panel when the drawing was
/// opened from the panel, otherwise the app it was opened over.
@MainActor
final class DrawingController: NSObject, NSWindowDelegate {
  private let model: PanelModel
  private var window: DrawingWindow?
  private var session: DrawingSession?
  private var returnFocusTo: NSRunningApplication?
  private var openedFromPanel = false
  /// Set when the drawing is being thrown away or has been saved, so closing the window does not ask again.
  private var closingForGood = false
  /// Called once a drawing is saved, with the note it became.
  var onSaved: (NoteID) -> Void = { _ in }
  /// Gives the keyboard back to the panel, if it is still on screen.
  var restorePanel: () -> Void = {}

  init(model: PanelModel) { self.model = model }

  var isKey: Bool { window?.isKeyWindow == true }

  /// Opens the window, or brings the open one forward.
  func show() {
    let window = window ?? makeWindow()
    // What is frontmost is asked, not whether MEMO is active: after the panel hands focus back, MEMO can still
    // report being active for a moment, and the app it handed focus to is the one to return to.
    if let previous = Activation.previousApp { returnFocusTo = previous }
    Activation.bringForward(window)
  }

  private func makeWindow() -> DrawingWindow {
    let session = DrawingSession()
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
    let size = NSSize(width: min(900, area.width * 0.8), height: min(620, area.height * 0.8))
    let window = DrawingWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Drawing"
    window.isReleasedWhenClosed = false
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let host = NSHostingView(rootView: DrawingView(session: session))
    host.sizingOptions = []
    window.contentView = host
    window.minSize = NSSize(width: 560, height: 420)
    window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
    window.delegate = self
    window.saveHandler = { [weak self] copy in self?.save(copyToClipboard: copy) }
    session.save = { [weak self] copy in self?.save(copyToClipboard: copy) }
    session.close = { [weak window] in window?.performClose(nil) }
    self.window = window
    self.session = session
    closingForGood = false
    openedFromPanel = model.panelIsKey()
    return window
  }

  // MARK: Saving

  /// The picture becomes a note in the section the panel aims at, and with `copyToClipboard` it is on the clipboard too,
  /// once the note is saved. If it cannot be saved the window stays open with the drawing in it, and the clipboard is left alone.
  private func save(copyToClipboard: Bool) {
    guard let session, let window, !session.isSaving else { return }
    session.finishTyping()
    // A drag still under way, as with Command-S mid-stroke, ends where the pointer is, so the picture holds what the
    // window shows and no gesture is left open while the save runs.
    session.edit { $0.endGesture() }
    guard !session.editor.isEmpty else { return }
    guard let png = DrawingRenderer.pngData(of: session.editor.shapes) else {
      HUD.show("Could not make the picture", at: NSEvent.mouseLocation)
      return
    }
    session.isSaving = true
    let section = model.targetSection.displayTitle
    Task {
      do {
        let id = try await model.addDrawing(png)
        if copyToClipboard {
          model.pasteboard.clearContents()
          model.pasteboard.setData(png, forType: .png)
        }
        closeForGood(window)
        onSaved(id)
        let saved = model.store.failure == nil ? "Saved to \(section)" : "Kept in MEMO, not saved yet"
        HUD.show(copyToClipboard ? saved + ", copied" : saved, at: NSEvent.mouseLocation)
      } catch {
        session.isSaving = false
        HUD.show(error.localizedDescription, at: NSEvent.mouseLocation)
      }
    }
  }

  /// Quitting with a drawing open keeps it as a note, as quitting keeps the text of an edit that is not finished.
  func saveBeforeQuitting() {
    guard let session, !closingForGood else { return }
    session.finishTyping()
    closingForGood = true
    if let png = DrawingRenderer.pngData(of: session.editor.shapes) { _ = try? model.addDrawingNow(png) }
  }

  // MARK: Closing

  /// Closing a drawing that has something in it asks first, since there is no getting it back. Escape, the close button
  /// and Command-W all come here.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let session, !closingForGood else { return true }
    guard !session.isSaving else { return false }
    session.finishTyping()
    guard !session.editor.isEmpty else { return true }
    guard sender.attachedSheet == nil else { return false }
    let alert = NSAlert()
    alert.messageText = "Discard this drawing?"
    alert.informativeText = "It has not been saved."
    alert.addButton(withTitle: "Keep Drawing")
    alert.addButton(withTitle: "Discard")
    alert.buttons[1].hasDestructiveAction = true
    alert.beginSheetModal(for: sender) { [weak self] response in
      if response == .alertSecondButtonReturn, let window = sender as? DrawingWindow { self?.closeForGood(window) }
    }
    return false
  }

  private func closeForGood(_ window: DrawingWindow) {
    closingForGood = true
    window.close()
  }

  func windowWillClose(_ notification: Notification) {
    guard let closing = notification.object as? NSWindow, closing === window else { return }
    window = nil
    session = nil
    if openedFromPanel {
      restorePanel()
    } else if Activation.isFrontmost, !NSApp.windows.contains(where: { $0 !== closing && $0.isVisible && $0.canBecomeMain }) {
      Activation.handBack(to: returnFocusTo)
    }
    returnFocusTo = nil
    openedFromPanel = false
  }
}
