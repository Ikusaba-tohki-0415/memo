import AppKit
import ApplicationServices
import MemoCore
import MemoEvents
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @Bindable var prefs: Preferences
  let fileURL: URL
  var keySource = APIKey.gemini()
  @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
  @State private var loginError: String?
  @State private var excludedText = ""
  @State private var keyDraft = ""
  @State private var keySaved = false
  @State private var keyError: String?

  var body: some View {
    Form {
      Picker("Capture selection", selection: $prefs.captureModifier) {
        ForEach(Modifier.captureChoices, id: \.self) { modifier in
          Text("Double-tap \(modifier.symbol) \(modifier.name)").tag(modifier)
        }
      }

      VStack(alignment: .leading, spacing: 4) {
        TextField("Never capture in", text: $excludedText, prompt: Text("com.jetbrains., com.example.app"))
          .onChange(of: excludedText) { _, text in
            let prefixes = CaptureRules.parsePrefixes(text)
            if prefixes != prefs.excludedApps { prefs.excludedApps = prefixes }
          }
        Text("Bundle identifier prefixes, separated by commas. Double-tapping works as usual in these apps.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 4) {
        LabeledContent("Show or hide panel") {
          HotKeyRecorder(prefs: prefs)
        }
        Text("Pressing both Shift keys together does the same.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 4) {
        LabeledContent("Gemini API key") {
          switch keySource {
          case .environment:
            Text("From \(APIKey.environmentName)").foregroundStyle(.secondary)
          case .keychain(let item):
            HStack(spacing: 8) {
              SecureField("Gemini API key", text: $keyDraft, prompt: Text(keySaved ? "Saved" : "Paste your key"))
                .labelsHidden()
                .onSubmit { if !keyDraftIsBlank { changeKey { try item.save(keyDraft) } } }
              Button("Save") { changeKey { try item.save(keyDraft) } }
                .disabled(keyDraftIsBlank)
            }
          }
        }
        HStack(spacing: 6) {
          Text(keyStatus).font(.caption).foregroundStyle(.secondary)
          if keySaved, case .keychain(let item) = keySource {
            Button("Remove") { changeKey { try item.delete() } }
              .buttonStyle(.link)
              .font(.caption)
          }
          Spacer()
          Link("Get a key", destination: URL(string: "https://aistudio.google.com/apikey")!)
            .font(.caption)
        }
      }

      Toggle("Launch at login", isOn: Binding(get: { launchAtLogin }, set: { setLaunchAtLogin($0) }))
      if let loginError {
        Text(loginError).font(.caption).foregroundStyle(.secondary)
      }

      LabeledContent("Notes file") {
        HStack(spacing: 8) {
          Text(fileURL.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
          Button("Reveal") {
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            Events.record(.notesReveal)
          }
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 460)
    .fixedSize(horizontal: false, vertical: true)
    .onAppear {
      excludedText = prefs.excludedApps.joined(separator: ", ")
      if case .keychain(let item) = keySource { keySaved = item.read() != nil }
    }
  }

  private var keyDraftIsBlank: Bool { keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  private var keyStatus: String {
    if let keyError { return keyError }
    if case .environment = keySource { return "The keychain is not used while it is set." }
    return keySaved ? "Saved in your login keychain." : "Not set. Ask uses a free key from Google AI Studio."
  }

  private func changeKey(_ change: () throws -> Void) {
    guard case .keychain(let item) = keySource else { return }
    do {
      try change()
      keyDraft = ""
      keyError = nil
      Events.record(.apiKeyChange)
    } catch {
      keyError = "Could not change the key: \(error)"
      let status = (error as? APIKey.KeychainError)?.status
      Events.record(.apiKeyChange, .failed(.keychain, status.map { SystemCode(.osstatus, Int($0)) }))
    }
    keySaved = item.read() != nil
  }

  private func setLaunchAtLogin(_ enabled: Bool) {
    var refusal: SystemCode?
    do {
      if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      loginError = nil
    } catch {
      loginError = "macOS declined: \(error.localizedDescription)"
      refusal = SystemCode(error)
    }
    launchAtLogin = SMAppService.mainApp.status == .enabled
    // macOS can take the request without an error and still wait for the user's approval in System Settings.
    Events.record(.loginItem, refusal == nil && launchAtLogin == enabled ? .ok : .failed(.loginItemRefused, refusal))
  }
}

struct HotKeyRecorder: View {
  let prefs: Preferences
  @State private var monitor: Any?

  var body: some View {
    Button {
      prefs.isRecordingHotKey ? stop() : start()
    } label: {
      Text(prefs.isRecordingHotKey ? "Type a shortcut…" : prefs.panelHotKey.display)
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .frame(minWidth: 110)
    }
    .onDisappear { stop() }
  }

  private func start() {
    prefs.isRecordingHotKey = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      MainActor.assumeIsolated {
        if event.keyCode == 53 {
          stop()
        } else if let spec = HotKeySpec(event: event) {
          prefs.panelHotKey = spec
          stop()
        }
      }
      return nil
    }
  }

  private func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    prefs.isRecordingHotKey = false
  }
}

/// Which privacy setting onboarding asks for. The trust poll moves it on once Accessibility is granted.
@MainActor @Observable
final class OnboardingStep {
  var status: CaptureStatus

  init(_ status: CaptureStatus) {
    self.status = status
  }
}

struct OnboardingView: View {
  let modifier: Modifier
  let hotKey: String
  let step: OnboardingStep
  let dismiss: () -> Void

  private var needsInputMonitoring: Bool { step.status == .needsInputMonitoring }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable()
          .frame(width: 48, height: 48)
        Text("Let MEMO capture your selection")
          .font(.system(size: 17, weight: .semibold))
      }
      Text(
        "When you double-tap \(modifier.name), MEMO presses ⌘C for you, turns the copied text into a note, and puts your clipboard back the way it was."
      )
      Text(step.status.onboardingText(modifier: modifier.name, hotKey: hotKey))
        .foregroundStyle(.secondary)
      Spacer(minLength: 0)
      HStack {
        Spacer()
        Button("Not Now", action: dismiss)
        Button(needsInputMonitoring ? "Open Input Monitoring Settings" : "Open Accessibility Settings") {
          // Asking again puts this build in the list when the owner has removed an earlier one's entry.
          if !needsInputMonitoring { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
          if needsInputMonitoring { PrivacySettings.openInputMonitoring() } else { PrivacySettings.openAccessibility() }
        }
        .keyboardShortcut(.defaultAction)
      }
    }
    .font(.system(size: 13))
    .fixedSize(horizontal: false, vertical: true)
    .padding(22)
    .frame(width: 420)
  }
}
