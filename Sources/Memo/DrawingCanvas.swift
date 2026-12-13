import AppKit
import MemoCore
import SwiftUI

struct DrawingCanvas: NSViewRepresentable {
  let session: DrawingSession

  func makeNSView(context: Context) -> CanvasView { CanvasView(session: session) }
  func updateNSView(_ view: CanvasView, context: Context) {}
}

/// The white sheet. It forwards the pointer and the keys to the session's editor and draws what the editor holds with the
/// same routine the saved picture uses.
final class CanvasView: NSView, NSTextViewDelegate {
  private enum Action {
    case tool(DrawingTool), undo, redo, delete, close
  }

  private static let keys: [Chord: Action] = {
    var table: [Chord: Action] = [
      Chord(.delete): .delete, Chord(.escape): .close,
      Chord("z", .command): .undo, Chord("z", [.command, .shift]): .redo,
    ]
    for tool in DrawingTool.allCases { table[Chord(tool.key)] = .tool(tool) }
    return table
  }()

  private let session: DrawingSession
  /// Text being typed, in a text view laid over the canvas so it takes input methods and editing keys like any text field.
  private var typing: (view: NSTextView, origin: CGPoint)?
  private var cursorTool: DrawingTool?
  /// The text view's own undo history, so a later text view never undoes an earlier one.
  private var typingUndo: UndoManager?

  init(session: DrawingSession) {
    self.session = session
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Drawing canvas")
    setAccessibilityIdentifier("drawing-canvas")
    session.redraw = { [weak self] in self?.redraw() }
    session.finishTyping = { [weak self] in self?.finishTyping() }
    session.focusCanvas = { [weak self] in
      guard let self, typing == nil else { return }
      window?.makeFirstResponder(self)
    }
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  /// A click that brings the window forward only does that, so it does not leave a dot.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // The hosting view builds this view before the window is on screen, and the keys go to the first responder.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window, typing == nil else { return }
      window.makeFirstResponder(self)
    }
  }

  // MARK: Drawing

  private func redraw() {
    needsDisplay = true
    if cursorTool != session.editor.tool { window?.invalidateCursorRects(for: self) }
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.white.setFill()
    bounds.fill()
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let backdrop = session.target.backdrop
    if let backdrop {
      // The view's y axis points down, so the picture is flipped about its own middle to stand upright.
      context.saveGState()
      context.translateBy(x: 0, y: backdrop.frame.minY + backdrop.frame.maxY)
      context.scaleBy(x: 1, y: -1)
      context.interpolationQuality = .high
      context.draw(backdrop.image, in: backdrop.frame)
      context.restoreGState()
    }
    DrawingRenderer.draw(session.editor.visibleShapes, in: context)
    if let backdrop {
      // Shaded outside the picture, over any shape there, since the saved picture holds only what is inside.
      let outside = NSBezierPath(rect: bounds)
      outside.append(NSBezierPath(rect: backdrop.frame))
      outside.windingRule = .evenOdd
      NSColor.black.withAlphaComponent(0.18).setFill()
      outside.fill()
    }
    let accent = NSColor(Color.memoAccent)
    if let selected = session.editor.selected {
      outline(selected.bounds.insetBy(dx: -4, dy: -4), accent)
    }
    if let typing { outline(typing.view.frame.insetBy(dx: -4, dy: -3), accent.withAlphaComponent(0.7)) }
  }

  private func outline(_ rect: CGRect, _ color: NSColor) {
    let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
    path.lineWidth = 1
    path.setLineDash([4, 3], count: 2, phase: 0)
    color.setStroke()
    path.stroke()
  }

  override func resetCursorRects() {
    cursorTool = session.editor.tool
    let cursor: NSCursor =
      switch session.editor.tool {
      case .select: .arrow
      case .text: .iBeam
      default: .crosshair
      }
    addCursorRect(bounds, cursor: cursor)
  }

  // MARK: Pointer

  private func location(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

  override func mouseDown(with event: NSEvent) {
    guard !session.isSaving else { return }
    finishTyping()
    window?.makeFirstResponder(self)
    let point = location(of: event)
    if session.editor.tool == .text {
      beginTyping(at: point)
    } else {
      session.edit { $0.pointerDown(at: point) }
    }
  }

  override func mouseDragged(with event: NSEvent) {
    let point = location(of: event)
    session.edit { $0.pointerDragged(to: point) }
  }

  override func mouseUp(with event: NSEvent) {
    let point = location(of: event)
    session.edit { $0.pointerUp(at: point) }
  }

  // MARK: Keys

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // Text being typed has its own undo and its own copy and paste.
    guard typing == nil, !(window?.firstResponder is NSText), let chord = Chord(event: event), chord.modifiers.contains(.command),
      let action = Self.keys[chord]
    else { return super.performKeyEquivalent(with: event) }
    perform(action)
    return true
  }

  override func keyDown(with event: NSEvent) {
    guard let chord = Chord(event: event), let action = Self.keys[chord] else { return super.keyDown(with: event) }
    perform(action)
  }

  private func perform(_ action: Action) {
    switch action {
    case .tool(let tool): session.choose(tool)
    case .undo: session.undo()
    case .redo: session.redo()
    case .delete: session.edit { $0.deleteSelection() }
    case .close: session.close()
    }
  }

  // MARK: Text

  private func beginTyping(at origin: CGPoint) {
    // The older text system, whose line layout the picture can match and which does not switch systems on the first key.
    let view = NSTextView(usingTextLayoutManager: false)
    view.frame = NSRect(origin: origin, size: NSSize(width: 24, height: DrawingText.lineHeight))
    view.drawsBackground = false
    view.isRichText = false
    view.allowsUndo = true
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.font = .systemFont(ofSize: DrawingStyle.fontSize)
    view.textColor = session.editor.color.nsColor
    view.insertionPointColor = session.editor.color.nsColor
    // Every line is as tall as the picture makes it, whatever font a script falls back to.
    let lines = NSMutableParagraphStyle()
    lines.minimumLineHeight = DrawingText.lineHeight
    lines.maximumLineHeight = DrawingText.lineHeight
    view.defaultParagraphStyle = lines
    view.typingAttributes[.paragraphStyle] = lines
    typingUndo = UndoManager()
    // The same top left and line height as the shape the text becomes.
    view.textContainerInset = .zero
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = false
    view.textContainer?.containerSize = NSSize(width: 10_000, height: 10_000)
    view.isHorizontallyResizable = true
    view.isVerticallyResizable = true
    view.maxSize = NSSize(width: 10_000, height: 10_000)
    view.delegate = self
    view.setAccessibilityIdentifier("drawing-text")
    view.setAccessibilityLabel("Text")
    addSubview(view)
    typing = (view, origin)
    window?.makeFirstResponder(view)
    needsDisplay = true
  }

  /// Makes the text a shape, or nothing when it is blank.
  func finishTyping() {
    guard let (view, origin) = typing else { return }
    // Text still being composed by an input method is taken as it stands, and the composition ends.
    view.inputContext?.discardMarkedText()
    view.unmarkText()
    let text = view.string
    removeTyping()
    session.edit { $0.addText(text, at: origin) }
  }

  private func removeTyping() {
    guard let (view, _) = typing else { return }
    typing = nil
    typingUndo = nil
    session.hasTypedText = false
    view.delegate = nil
    view.removeFromSuperview()
    window?.makeFirstResponder(self)
    needsDisplay = true
  }

  func textDidChange(_ notification: Notification) {
    guard let view = typing?.view, let container = view.textContainer, let layout = view.layoutManager else { return }
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    view.setFrameSize(NSSize(width: max(used.width + 8, 24), height: max(used.height, DrawingText.lineHeight)))
    session.hasTypedText = !view.string.allSatisfy(\.isWhitespace)
    needsDisplay = true
  }

  func undoManager(for view: NSTextView) -> UndoManager? { typingUndo }

  func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      // Return finishes the text, and Shift-Return, which a text view reports as a plain Return too, starts a new line.
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
        textView.insertText("\n", replacementRange: textView.selectedRange())
      } else {
        finishTyping()
      }
    case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
      textView.insertText("\n", replacementRange: textView.selectedRange())
    case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
      // Escape leaves the text box and keeps what was typed. A text view takes the key as a request to complete a word.
      finishTyping()
    default:
      return false
    }
    return true
  }
}
