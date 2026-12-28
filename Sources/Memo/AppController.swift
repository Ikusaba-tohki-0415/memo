import AppKit
import ApplicationServices
import MemoCore
import MemoEvents

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let prefs = Preferences()
  private let store = BoardStore(fileURL: BoardStore.defaultURL())
  private let capturer = Capturer()
  private let keyTap = KeyTap()
  private let hotKey = GlobalHotKey()
  private lazy var model = PanelModel(store: store, prefs: prefs, capturer: capturer)
  private lazy var panel = PanelController(model: model)
  private lazy var windows = Windows(store: store, prefs: prefs)
  private lazy var drawings = DrawingController(model: model)
  private lazy var ask = AskController(send: { conversation in
    await Events.withTrace {
      let start = ContinuousClock.now
      let result = await GeminiClient.send(conversation)
      if Task.isCancelled {
        Events.record(.askAnswer, .skipped(.cancelled), since: start)
        return result
      }
      switch result {
      case .success: Events.record(.askAnswer, since: start)
      case .failure(let failure): Events.record(.askAnswer, .failed(failure.fault), since: start)
      }
      return result
    }
  })
  private var statusItem: NSStatusItem?
  private var capturePaused = false
  private var trustPoll: Timer?
  private var termSignal: DispatchSourceSignal?

  func applicationDidFinishLaunching(_ notification: Notification) {
    Diagnostics.logLaunch()
    model.openEditor = { [weak self] id in self?.windows.openEditor(for: id) }
    model.openSettings = { [weak self] in self?.windows.openSettings() }
    model.openDrawing = { [weak self] in self?.drawings.show() }
    model.openPicture = { [weak self] attachment, id, picture in self?.drawings.edit(attachment, in: id, picture: picture) }
    model.close = { [weak self] in self?.panel.hide() }
    model.focusPanel = { [weak self] in self?.panel.show(focus: true) }
    model.willOpenPicker = { [weak self] in self?.panel.rememberFrontApp() }
    model.notify = { [weak self] text in
      guard let frame = self?.panel.window.frame else { return }
      HUD.show(text, at: NSPoint(x: frame.midX, y: frame.minY + 90))
    }
    prefs.onChange = { [weak self] in self?.applyPreferences() }
    keyTap.onDoubleTap = { [weak self] in self?.capture() }
    keyTap.onCommandDoubleTap = { [weak self] in self?.askAboutSelection() }
    keyTap.onBothShifts = { [weak self] in self?.panel.toggle() }
    keyTap.onCommandBothShifts = { [weak self] in self?.drawings.show() }
    drawings.onSaved = { [weak self] _ in self?.panel.show(focus: false) }
    drawings.restorePanel = { [weak self] in
      if self?.panel.window.isVisible == true { self?.panel.show(focus: true) }
    }
    ask.openSettings = { [weak self] in self?.windows.openSettings(floating: true) }
    ask.panelIsKey = { [weak self] in self?.panel.isKey ?? false }
    ask.restorePanel = drawings.restorePanel
    applyPreferences()
    NSApp.mainMenu = makeMainMenu()
    statusItem = makeStatusItem()
    showStoreHealth()
    flushOnSIGTERM()
    if store.isFirstRun { panel.show(focus: false) }
    startCaptureWhenTrusted()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    panel.show(focus: true)
    return false
  }

  private func flushOnSIGTERM() {
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.saveBeforeQuitting() }
      exit(0)
    }
    source.resume()
    termSignal = source
  }

  func applicationWillTerminate(_ notification: Notification) {
    saveBeforeQuitting()
  }

  /// An inline edit lives only in the panel's draft until focus leaves it, so commit it before the last save.
  private func saveBeforeQuitting() {
    drawings.saveBeforeQuitting()
    model.setFocus(.list)
    store.flush()
    Events.end()
  }

  private func applyPreferences() {
    keyTap.modifier = prefs.captureModifier
    if prefs.isRecordingHotKey {
      hotKey.unregister()
    } else {
      hotKey.register(prefs.panelHotKey) { [weak self] in self?.panel.toggle() }
    }
  }

  private func capture() {
    let start = ContinuousClock.now
    guard !capturePaused else { return Events.record(.capture, .skipped(.paused)) }
    guard !panel.isKey, !drawings.isKey, !ask.isKey else { return Events.record(.capture, .skipped(.inMemo)) }
    guard CaptureGate.allowsCapture(excluding: prefs.excludedApps) else {
      let secureInput = CaptureGate.isSecureInputOn
      if secureInput { HUD.show("Capture is off while secure input is on", at: NSEvent.mouseLocation) }
      return Events.record(.capture, .skipped(secureInput ? .secureInput : .excludedApp))
    }
    let target = model.targetSection
    Task {
      let outcome = await capturer.run { [store] text in store.update { $0.add(text, to: target.id) } }
      Events.record(.capture, outcome.outcome(saved: store.failure == nil), since: start)
      switch outcome {
      case .added:
        model.query = ""
        panel.show(focus: false)
        let message = store.failure == nil ? "Saved to \(target.displayTitle)" : "Kept in MEMO, not saved yet"
        HUD.show(message, at: NSEvent.mouseLocation)
      case .nothingSelected: HUD.show("Nothing selected", at: NSEvent.mouseLocation)
      case .concealed: HUD.show("Not saved: marked as secret", at: NSEvent.mouseLocation)
      case .idle, .reading: break
      }
    }
  }

  /// Starts a new conversation quoting the selection in the app in front, or with no quote when nothing is selected.
  private func askAboutSelection() {
    let start = ContinuousClock.now
    let inMemo = Activation.isFrontmost || panel.isKey || drawings.isKey || ask.isKey
    let secureInput = CaptureGate.isSecureInputOn
    let source = AskSource()
    let trigger = AskTrigger(
      paused: capturePaused, inMemo: inMemo, secureInput: secureInput, excluded: CaptureGate.frontmostIsExcluded(by: prefs.excludedApps))
    switch trigger {
    case .ignore:
      // The reasons in the order `AskTrigger` weighs them.
      Events.record(.askOpen, .skipped(capturePaused ? .paused : secureInput ? .secureInput : .excludedApp))
    case .warnSecureInput:
      HUD.show("Capture is off while secure input is on", at: NSEvent.mouseLocation)
      Events.record(.askOpen, .skipped(.secureInput))
    case .showPanel:
      ask.show()
      Events.record(.askOpen)
    case .readSelection:
      Task {
        let read = await SelectionReader.readForAsk(from: source)
        switch read.now {
        case .text(let text):
          ask.ask(about: Quote(text: text, app: source.name))
          Events.record(.askQuote, since: start)
          Events.record(.askOpen, since: start)
        case .nothing:
          ask.ask(about: nil)
          if read.late == nil { Events.record(.askQuote, .skipped(.nothingSelected), since: start) }
          Events.record(.askOpen, since: start)
        case .secret:
          HUD.show("Not sent: marked as secret", at: NSEvent.mouseLocation)
          Events.record(.askOpen, .skipped(.markedSecret), since: start)
        case .busy:
          let secure = CaptureGate.isSecureInputOn
          if secure { HUD.show("Capture is off while secure input is on", at: NSEvent.mouseLocation) }
          let reason: SkipReason = secure ? .secureInput : source.wouldGetCommandC ? .busy : .userMovedOn
          Events.record(.askOpen, .skipped(reason), since: start)
        }
        guard let late = read.late else { return }
        let opened = ask.model.generation
        let attached: Outcome
        switch await late.value {
        case .text(let text):
          let accepted = ask.isShown && ask.model.addLateQuote(Quote(text: text, app: source.name), to: opened)
          attached = accepted ? .ok : .skipped(.userMovedOn)
        case .secret:
          HUD.show("Not sent: marked as secret", at: NSEvent.mouseLocation)
          attached = .skipped(.markedSecret)
        case .nothing: attached = .skipped(.nothingSelected)
        case .busy: attached = .skipped(.busy)
        }
        Events.record(.askQuote, attached, since: start)
      }
    }
  }

  /// Capture needs Accessibility trust to post Cmd+C and to tap keys, and on some systems Input Monitoring for the
  /// tap as well. Without them, the panel still works.
  private func startCaptureWhenTrusted() {
    if AXIsProcessTrusted(), keyTap.start() { return Events.record(.permission) }
    var missing: Fault = AXIsProcessTrusted() ? .inputMonitoringMissing : .accessibilityMissing
    Events.record(.permission, .failed(missing))
    AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    let step = OnboardingStep(CaptureStatus(paused: false, trusted: AXIsProcessTrusted(), listening: false))
    windows.showOnboarding(modifier: prefs.captureModifier, hotKey: prefs.panelHotKey.display, step: step)
    var requestedListenAccess = false
    var lastTrust = Diagnostics.Trust.now
    Diagnostics.status("capture is off until trusted: \(lastTrust.line)", error: true)
    trustPoll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        let trust = Diagnostics.Trust.now
        if trust != lastTrust {
          Diagnostics.status("trust changed \(trust.line)")
          lastTrust = trust
        }
        guard let self, trust.accessibility else {
          if missing != .accessibilityMissing {
            missing = .accessibilityMissing
            Events.record(.permission, .failed(missing))
          }
          return
        }
        if self.keyTap.start() {
          self.trustPoll?.invalidate()
          self.trustPoll = nil
          self.windows.closeOnboarding()
          Events.record(.permission)
        } else {
          if missing != .inputMonitoringMissing {
            missing = .inputMonitoringMissing
            Events.record(.permission, .failed(missing))
          }
          step.status = .needsInputMonitoring
          if !requestedListenAccess {
            requestedListenAccess = true
            CGRequestListenEventAccess()
          }
        }
      }
    }
  }

  private func makeStatusItem() -> NSStatusItem {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.toolTip = "MEMO"
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    return item
  }

  /// The icon carries a badge while notes can't be saved, and follows the store as that changes.
  private func showStoreHealth() {
    withObservationTracking {
      let failing = store.failure != nil
      statusItem?.button?.image = Glyph.statusImage(badged: failing)
      statusItem?.button?.setAccessibilityLabel(failing ? "MEMO, notes are not being saved" : "MEMO")
    } onChange: { [weak self] in
      Task { @MainActor in self?.showStoreHealth() }
    }
  }

  /// Built each time it opens, so it reports capture and the notes file as they are now.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let symbol = prefs.captureModifier.symbol
    let status = CaptureStatus(
      paused: capturePaused, trusted: AXIsProcessTrusted(), listening: keyTap.isRunning, secureInput: CaptureGate.isSecureInputOn)
    let title = status.menuTitle(symbol: symbol)
    switch status {
    case .on, .blockedBySecureInput, .paused: menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
    case .needsAccessibility: menu.addItem(action(title, #selector(openAccessibility)))
    case .needsInputMonitoring: menu.addItem(action(title, #selector(openInputMonitoring)))
    }
    let pause = action("Pause Capture", #selector(togglePause))
    pause.state = capturePaused ? .on : .off
    menu.addItem(pause)
    menu.addItem(.separator())
    for warning in storeWarnings { menu.addItem(warning) }
    menu.addItem(action("Show Panel", #selector(showPanel)))
    menu.addItem(action("New Drawing", #selector(newDrawing)))
    menu.addItem(action("Ask…", #selector(showAsk)))
    menu.addItem(action("Show Notes File in Finder", #selector(revealNotes)))
    menu.addItem(action("Show Attachments in Finder", #selector(revealAttachments)))
    menu.addItem(action("Settings…", #selector(showSettings), key: ","))
    menu.addItem(.separator())
    menu.addItem(action("Quit MEMO", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
  }

  private var storeWarnings: [NSMenuItem] {
    var warnings: [(title: String, detail: String?)] = []
    switch store.failure {
    case .unreadable(let reason): warnings.append(("Can’t read the notes file", reason))
    case .unwritable(let reason): warnings.append(("Can’t save the notes file", reason))
    case nil: break
    }
    let kept = store.keptCopies.count
    if kept > 0 { warnings.append(("Kept \(kept == 1 ? "a copy" : "\(kept) copies") beside the notes file", nil)) }
    return warnings.map { warning in
      let item = NSMenuItem(title: warning.title, action: nil, keyEquivalent: "")
      item.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Warning")
      item.toolTip = warning.detail
      return item
    }
  }

  private func action(_ title: String, _ selector: Selector, key: String = "", target: AnyObject? = nil)
    -> NSMenuItem
  {
    let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
    item.target = target ?? self
    return item
  }

  @objc private func showPanel() { panel.show(focus: true) }
  @objc private func newDrawing() { drawings.show() }
  @objc private func showAsk() {
    ask.show()
    Events.record(.askOpen)
  }
  @objc private func revealNotes() {
    NSWorkspace.shared.activateFileViewerSelecting([store.fileURL] + store.keptCopies)
    Events.record(.notesReveal)
  }
  /// The folder itself once something has been attached, and the notes file, which sits beside it, until then.
  @objc private func revealAttachments() {
    let folder = store.attachments.url
    if FileManager.default.fileExists(atPath: folder.path) {
      Events.record(.attachmentReveal, NSWorkspace.shared.open(folder) ? .ok : .failed(.openFailed))
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
      Events.record(.attachmentReveal)
    }
  }
  @objc private func showSettings() { windows.openSettings() }
  @objc private func togglePause() {
    capturePaused.toggle()
    Events.record(.capturePause)
  }
  @objc private func openAccessibility() { PrivacySettings.openAccessibility() }
  @objc private func openInputMonitoring() { PrivacySettings.openInputMonitoring() }

  /// Hidden for an accessory app, but it is what gives text fields Cut, Copy, Paste, Undo, and Close.
  private func makeMainMenu() -> NSMenu {
    let main = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(action("Settings…", #selector(showSettings), key: ","))
    appMenu.addItem(action("Quit MEMO", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    let window = NSMenu(title: "Window")
    window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    for submenu in [appMenu, edit, window] {
      let item = NSMenuItem()
      item.submenu = submenu
      main.addItem(item)
    }
    return main
  }
}

enum PrivacySettings {
  static let accessibility = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
  static let inputMonitoring = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!

  @MainActor static func openAccessibility() { open(accessibility, as: .accessibilityOpen) }
  @MainActor static func openInputMonitoring() { open(inputMonitoring, as: .inputMonitoringOpen) }

  @MainActor private static func open(_ pane: URL, as operation: MemoEvents.Operation) {
    Events.record(operation, NSWorkspace.shared.open(pane) ? .ok : .failed(.openFailed))
  }
}

enum Glyph {
  static func statusImage(badged: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      let page = NSBezierPath(roundedRect: NSRect(x: 3, y: 2, width: 12, height: 14), xRadius: 2.5, yRadius: 2.5)
      page.lineWidth = 1.4
      page.stroke()
      let marks = NSBezierPath()
      marks.move(to: NSPoint(x: 6.6, y: 4.5))
      marks.line(to: NSPoint(x: 6.6, y: 13.5))
      for y in [12.2, 9.4] {
        marks.move(to: NSPoint(x: 8.8, y: y))
        marks.line(to: NSPoint(x: 12.4, y: y))
      }
      marks.lineWidth = 1.4
      marks.lineCapStyle = .round
      marks.stroke()
      if badged {
        let badge = NSRect(x: 11, y: 11, width: 7, height: 7)
        NSGraphicsContext.current?.compositingOperation = .clear
        NSBezierPath(ovalIn: badge.insetBy(dx: -1.5, dy: -1.5)).fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        NSBezierPath(ovalIn: badge).fill()
      }
      return true
    }
    image.isTemplate = true
    return image
  }
}
