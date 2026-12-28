import AppKit
import MemoCore
import MemoEvents
import SwiftUI

@MainActor
final class Windows: NSObject, NSWindowDelegate {
  private let store: BoardStore
  private let prefs: Preferences
  private var editors: [NoteID: NSWindow] = [:]
  private var settings: NSWindow?
  /// `Preferences.excludedApps` as Settings opened. The field writes it on every key, so a change counts once, on closing.
  private var excludedAppsBefore: [String] = []
  private var onboarding: NSWindow?

  init(store: BoardStore, prefs: Preferences) {
    self.store = store
    self.prefs = prefs
  }

  func openEditor(for id: NoteID) {
    let window =
      editors[id]
      ?? makeWindow(
        title: "Note", size: NSSize(width: 480, height: 360), resizable: true,
        content: NoteEditorView(store: store, id: id) { [weak self] in self?.editors[id]?.close() })
    editors[id] = window
    present(window)
  }

  /// `floating` puts Settings at the level of MEMO's floating panels, so one it was opened from does not cover it.
  func openSettings(floating: Bool = false) {
    if settings == nil { excludedAppsBefore = prefs.excludedApps }
    let window =
      settings
      ?? makeWindow(
        title: "MEMO Settings", size: NSSize(width: 460, height: 450), resizable: false,
        content: SettingsView(prefs: prefs, fileURL: store.fileURL))
    if floating { window.level = .floating }
    settings = window
    present(window)
    Events.record(.settingsOpen)
  }

  func showOnboarding(modifier: Modifier, hotKey: String, step: OnboardingStep) {
    let window =
      onboarding
      ?? makeWindow(
        title: "Welcome to MEMO", size: NSSize(width: 420, height: 420), resizable: false,
        content: OnboardingView(modifier: modifier, hotKey: hotKey, step: step) { [weak self] in self?.onboarding?.close() })
    window.level = .floating
    onboarding = window
    present(window)
  }

  func closeOnboarding() {
    onboarding?.close()
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    if window === settings {
      settings = nil
      prefs.isRecordingHotKey = false
      if prefs.excludedApps != excludedAppsBefore { Events.record(.settingsChange) }
    }
    if window === onboarding { onboarding = nil }
    if let id = editors.first(where: { $0.value === window })?.key { editors[id] = nil }
  }

  private func makeWindow(title: String, size: NSSize, resizable: Bool, content: some View) -> NSWindow {
    var style: NSWindow.StyleMask = [.titled, .closable]
    if resizable { style.insert(.resizable) }
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: content)
    window.center()
    window.delegate = self
    return window
  }

  private func present(_ window: NSWindow) {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }
}

struct NoteEditorView: View {
  let store: BoardStore
  let id: NoteID
  let close: () -> Void

  var body: some View {
    let exists = store.board.note(id) != nil
    TextEditor(
      text: Binding(
        get: { store.board.note(id)?.text ?? "" },
        set: { text in store.updateText(of: id, to: text) }
      )
    )
    .font(.system(size: 13, design: .monospaced))
    .scrollContentBackground(.hidden)
    .padding(12)
    .frame(minWidth: 320, minHeight: 200)
    .onChange(of: exists) { _, stillThere in
      if !stillThere { close() }
    }
  }
}

@MainActor
enum HUD {
  private static var window: NSPanel?

  private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

  /// The label for `text`, wrapped at 320 points so a long message, such as why a drop was refused, shows whole, its
  /// size as the label itself draws it, and how long it stays: longer for more words, up to 6 seconds.
  static func layout(_ text: String) -> (label: NSTextField, size: NSSize, seconds: Double) {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = font
    label.textColor = .labelColor
    let size = label.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: 320, height: CGFloat.greatestFiniteMagnitude))
    label.preferredMaxLayoutWidth = ceil(size.width)
    return (label, NSSize(width: ceil(size.width), height: ceil(size.height)), min(max(0.9, Double(text.count) * 0.06), 6))
  }

  static func show(_ text: String, at point: NSPoint) {
    window?.orderOut(nil)
    let (label, size, seconds) = layout(text)
    let height = size.height + 14
    var frame = NSRect(x: point.x - size.width / 2 - 14, y: point.y - 30 - height / 2, width: size.width + 28, height: height)
    if let visible = NSScreen.screens.first(where: { $0.frame.contains(point) })?.visibleFrame {
      frame.origin.x = min(max(frame.minX, visible.minX + 8), visible.maxX - frame.width - 8)
      frame.origin.y = min(max(frame.minY, visible.minY + 8), visible.maxY - frame.height - 8)
    }
    let panel = NSPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.ignoresMouseEvents = true
    panel.hasShadow = true
    let material = NSVisualEffectView(frame: NSRect(origin: .zero, size: frame.size))
    material.material = .hudWindow
    material.blendingMode = .behindWindow
    material.state = .active
    material.wantsLayer = true
    material.layer?.cornerRadius = 9
    material.layer?.masksToBounds = true
    label.frame = NSRect(x: 14, y: 7, width: size.width, height: size.height)
    material.addSubview(label)
    panel.contentView = material
    panel.orderFrontRegardless()
    window = panel
    Task {
      try? await Task.sleep(for: .seconds(seconds))
      await NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 0 }
      panel.orderOut(nil)
      if window === panel { window = nil }
    }
  }
}
