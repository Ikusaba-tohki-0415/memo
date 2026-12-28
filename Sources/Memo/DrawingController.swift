import AppKit
import MemoCore
import MemoEvents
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

/// Opens the drawing window over whatever the user is doing, and saves what they draw as a note, or over a picture in a
/// note, in that picture's place. One drawing is open at a time. Closing it, or the end of a save, hands the keyboard
/// back to where it was: the panel when the drawing was opened from the panel, otherwise the app it was opened over.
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
    let opens = window == nil
    let window = window ?? makeWindow(for: .newNote)
    // What is frontmost is asked, not whether MEMO is active: after the panel hands focus back, MEMO can still
    // report being active for a moment, and the app it handed focus to is the one to return to.
    if let previous = Activation.previousApp { returnFocusTo = previous }
    Activation.bringForward(window)
    if opens { Events.record(.drawingOpen) }
  }

  /// Opens `picture`, the file of `attachment` in note `id`, to draw on. An open drawing is never replaced: it comes
  /// forward instead, so nothing drawn in it is lost.
  func edit(_ attachment: Attachment, in id: NoteID, picture: DrawingBackdrop) {
    if let window {
      Activation.bringForward(window)
      HUD.show("Finish the open drawing first", at: NSEvent.mouseLocation)
      Events.record(.drawingOpen, .skipped(.busy))
      return
    }
    let window = makeWindow(for: .picture(attachment, in: id, backdrop: picture))
    if let previous = Activation.previousApp { returnFocusTo = previous }
    Activation.bringForward(window)
    Events.record(.drawingOpen)
  }

  /// Room around a picture being edited for the save buttons above it and the toolbar below.
  private static let pictureInsets = NSEdgeInsets(top: 64, left: 24, bottom: 80, right: 24)

  private func makeWindow(for target: DrawingTarget) -> DrawingWindow {
    let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
    let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
    let limit = NSSize(width: area.width * 0.8, height: area.height * 0.8)
    var target = target
    let size: NSSize
    switch target {
    case .newNote:
      size = NSSize(width: min(900, limit.width), height: min(620, limit.height))
    case .picture(let attachment, let id, let picture):
      // The window fits the picture at its on-screen size, and the picture is shrunk to fit a window that cannot.
      let room = Self.pictureInsets
      let wanted = picture.pointSize
      size = NSSize(
        width: min(max(wanted.width + room.left + room.right, 560), limit.width),
        height: min(max(wanted.height + room.top + room.bottom, 420), limit.height))
      let inside = CGRect(
        x: room.left, y: room.top, width: size.width - room.left - room.right, height: size.height - room.top - room.bottom)
      target = .picture(attachment, in: id, backdrop: picture.fitted(in: inside))
    }
    let session = DrawingSession(target: target)
    let window = DrawingWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = target.title
    window.setAccessibilityIdentifier("drawing-window")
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

  /// A sketch becomes a note in the section the panel aims at, and an edited picture takes the place of the one it was
  /// drawn on. With `copyToClipboard` the picture is on the clipboard too, once it is saved. If it cannot be saved the
  /// window stays open with the drawing in it, and the clipboard is left alone.
  private func save(copyToClipboard: Bool) {
    guard let session, let window, !session.isSaving else { return }
    let start = ContinuousClock.now
    session.finishTyping()
    // A drag still under way, as with Command-S mid-stroke, ends where the pointer is, so the picture holds what the
    // window shows and no gesture is left open while the save runs.
    session.edit { $0.endGesture() }
    guard !session.editor.isEmpty else { return }
    guard let png = session.target.png(of: session.editor.shapes) else {
      HUD.show("Could not make the picture", at: NSEvent.mouseLocation)
      Events.record(.drawingSave, .failed(.renderFailed), since: start)
      return
    }
    session.isSaving = true
    let section = model.targetSection.displayTitle
    Task {
      do {
        let id: NoteID
        let saved: String
        switch session.target {
        case .newNote:
          id = try await model.addDrawing(png)
          saved = "Saved to \(section)"
        case .picture(let old, let note, _):
          let edit = try await model.saveEditedPicture(png, replacing: old, in: note)
          id = edit.note
          saved = edit.replaced ? "Saved" : "Its note had changed, so it is a new note in \(section)"
        }
        Events.record(.drawingSave, model.store.failure == nil ? .ok : .failed(.unsaved), since: start)
        if copyToClipboard {
          model.pasteboard.clearContents()
          let copied = model.pasteboard.setData(png, forType: .png)
          Events.record(.noteCopy, copied ? .ok : .failed(.clipboardRefused), count: 1)
        }
        closeForGood(window)
        onSaved(id)
        let message = model.store.failure == nil ? saved : "Kept in MEMO, not saved yet"
        HUD.show(copyToClipboard ? message + ", copied" : message, at: NSEvent.mouseLocation)
      } catch {
        session.isSaving = false
        HUD.show(error.localizedDescription, at: NSEvent.mouseLocation)
        Events.record(.drawingSave, .failed((error as? AttachmentError)?.fault ?? .unwritable), since: start)
      }
    }
  }

  /// Quitting with a drawing open keeps it, as quitting keeps the text of an edit that is not finished.
  func saveBeforeQuitting() {
    guard let session, !closingForGood else { return }
    session.finishTyping()
    closingForGood = true
    let start = ContinuousClock.now
    guard let png = session.target.png(of: session.editor.shapes) else {
      if !session.editor.isEmpty { Events.record(.drawingSave, .failed(.renderFailed), since: start) }
      return
    }
    do {
      switch session.target {
      case .newNote: try model.addDrawingNow(png)
      case .picture(let old, let note, _): try model.saveEditedPictureNow(png, replacing: old, in: note)
      }
      Events.record(.drawingSave, since: start)
    } catch {
      Events.record(.drawingSave, .failed((error as? AttachmentError)?.fault ?? .unwritable), since: start)
    }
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
      guard response == .alertSecondButtonReturn, let window = sender as? DrawingWindow else {
        return Events.record(.drawingDiscard, .skipped(.cancelled))
      }
      self?.closeForGood(window)
      Events.record(.drawingDiscard)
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
