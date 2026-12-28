import MemoCore

func checkCaptureRules() {
  let defaults = CaptureRules.defaultExcludedApps
  for id in ["com.jetbrains.intellij", "com.jetbrains.pycharm.ce", "com.jetbrains.WebStorm", "com.google.android.studio", "com.google.android.studio-EAP"] {
    check(CaptureRules.isExcluded(bundleID: id, prefixes: defaults), "\(id) is excluded by default")
  }
  for id in ["com.apple.Safari", "com.google.Chrome", "com.microsoft.VSCode", "com.jetbrains", "org.jetbrains.fleet"] {
    check(!CaptureRules.isExcluded(bundleID: id, prefixes: defaults), "\(id) is not excluded by default")
  }
  check(!CaptureRules.isExcluded(bundleID: nil, prefixes: defaults), "an app with no bundle id is never excluded")
  check(!CaptureRules.isExcluded(bundleID: "com.jetbrains.intellij", prefixes: []), "an empty list excludes nothing")
  check(!CaptureRules.isExcluded(bundleID: "com.apple.Safari", prefixes: [""]), "an empty prefix excludes nothing instead of everything")
  check(CaptureRules.isExcluded(bundleID: "com.Sublimetext.4", prefixes: ["com.sublimetext."]), "prefixes match ignoring case")
  check(CaptureRules.isExcluded(bundleID: "com.apple.Safari", prefixes: ["com.jetbrains.", "com.apple.Safari"]), "any prefix in the list can match")

  expectEqual(
    CaptureRules.parsePrefixes("com.jetbrains., com.sublimetext.\ncom.example.app  com.jetbrains."),
    ["com.jetbrains.", "com.sublimetext.", "com.example.app"],
    "a typed list splits on commas, spaces and line breaks and drops repeats")
  expectEqual(CaptureRules.parsePrefixes(" , \n "), [], "a blank list parses to nothing")
  expectEqual(CaptureRules.parsePrefixes(defaults.joined(separator: ", ")), defaults, "the default list survives a round trip through the settings text")

  check(CaptureRules.hasSelection(rangeLength: nil), "an app that reports no selected range is captured as before")
  check(CaptureRules.hasSelection(rangeLength: 1), "a one character selection is captured")
  check(CaptureRules.hasSelection(rangeLength: 4200), "a long selection is captured")
  check(!CaptureRules.hasSelection(rangeLength: 0), "an empty selected range is nothing selected")

  let editors: [(String, FocusedText, Bool)] = [
    ("an app that reports nothing", FocusedText(), true),
    ("an input with its text selected", FocusedText(selectedLength: 10, length: 10, isWeb: true), true),
    ("VS Code's or xterm.js's empty input, with text selected or not", FocusedText(selectedLength: 0, length: 0, isWeb: true), true),
    ("a caret in CodeMirror 6", FocusedText(selectedLength: 0, length: 36, isWeb: true), false),
    ("a caret in VS Code's older input, which holds the word before it", FocusedText(selectedLength: 0, length: 3, isWeb: true), false),
    ("a caret in a web page", FocusedText(selectedLength: 0, isWeb: true), false),
    ("a caret in a native field", FocusedText(selectedLength: 0, length: 90), false),
    ("an empty native field", FocusedText(selectedLength: 0, length: 0), false),
    ("a native field with text selected and an empty range", FocusedText(selectedLength: 0, selected: "fourteen chars", length: 90), true),
    ("a web page with text selected and an empty range", FocusedText(selectedLength: 0, selected: "fourteen chars", isWeb: true), true),
    ("a caret with blank selected text", FocusedText(selectedLength: 0, selected: " \n\u{200B}", length: 90), false),
  ]
  for (label, focused, asks) in editors { expectEqual(focused.mayHaveSelection, asks, "\(label): whether Command-C is worth sending") }
  for range in [0, nil, 5] as [Int?] {
    check(FocusedText(selectedLength: range, selected: "選択").reportsSelection, "selected text makes a missing copy a failure even with a missing or empty range")
    let report = FocusedText(selectedLength: range, selected: " \n", length: 0, isWeb: true)
    expectEqual(report.reportsSelection, range == 5, "without selected text, only a positive range makes a missing copy a failure")
  }
  for blank in ["", " \n\t", "\u{200B}\u{FFFC}\u{AD}"] {
    let focused = FocusedText(selectedLength: 0, selected: blank, length: 0, isWeb: true)
    check(focused.selected == nil && focused.isStandIn, "blank selected text \(blank.debugDescription) counts as not reported, and an empty web field stays a stand-in")
  }
  check(!FocusedText(selectedLength: 0, selected: "text", length: 0, isWeb: true).isStandIn, "an empty web field that reports selected text can tell")

  expectEqual(CaptureStatus(paused: false, trusted: true, listening: true), .on, "a trusted, listening tap captures")
  expectEqual(CaptureStatus(paused: true, trusted: true, listening: true), .paused, "a pause stops a working capture")
  expectEqual(CaptureStatus(paused: false, trusted: false, listening: false), .needsAccessibility, "without Accessibility, capture asks for it")
  expectEqual(CaptureStatus(paused: false, trusted: true, listening: false), .needsInputMonitoring, "a trusted app whose tap failed asks for Input Monitoring")
  expectEqual(CaptureStatus(paused: true, trusted: false, listening: false), .needsAccessibility, "missing access is reported even while paused")

  expectEqual(AskTrigger(paused: false, inMemo: false, secureInput: false, excluded: false), .readSelection, "a Command double tap over another app reads its selection")
  expectEqual(AskTrigger(paused: true, inMemo: false, secureInput: true, excluded: true), .paused, "pausing takes precedence over secure input and exclusions")
  expectEqual(AskTrigger(paused: false, inMemo: false, secureInput: true, excluded: true), .secureInput(warns: true), "secure input takes precedence over exclusions")
  expectEqual(AskTrigger(paused: true, inMemo: false, secureInput: false, excluded: false), .paused, "pausing capture pauses the Command double tap too")
  expectEqual(AskTrigger(paused: true, inMemo: true, secureInput: false, excluded: false), .paused, "and inside MEMO as well")
  expectEqual(AskTrigger(paused: false, inMemo: true, secureInput: false, excluded: false), .showPanel, "inside MEMO the Ask panel shows as it is, with nothing read")
  expectEqual(AskTrigger(paused: false, inMemo: true, secureInput: false, excluded: true), .showPanel, "an excluded app behind MEMO's panel does not stop it")
  expectEqual(AskTrigger(paused: false, inMemo: false, secureInput: true, excluded: false), .secureInput(warns: true), "over another app, secure input stops the read and says so")
  expectEqual(AskTrigger(paused: false, inMemo: true, secureInput: true, excluded: false), .secureInput(warns: false), "secure input inside MEMO, as in its key field, opens nothing")
  expectEqual(AskTrigger(paused: false, inMemo: false, secureInput: false, excluded: true), .excludedApp, "an excluded app is left alone")

  // Both Shifts read the same key tap as the double tap, so they need the same access. Only the hot key works without it.
  for status in [CaptureStatus.needsAccessibility, .needsInputMonitoring] {
    let text = status.onboardingText(modifier: "Shift", hotKey: "⌃⌥M")
    check(!text.contains("even before"), "\(status) onboarding does not promise both Shifts before access")
    check(text.contains("both Shift keys") && text.contains("⌃⌥M"), "\(status) onboarding says both Shifts wait for access and the hot key does not")
  }
  let accessibility = CaptureStatus.needsAccessibility.onboardingText(modifier: "Shift", hotKey: "⌃⌥M")
  check(accessibility.contains("earlier copy"), "Accessibility onboarding explains a switch that is on but belongs to an earlier build")
  check(CaptureStatus.needsAccessibility.menuTitle(symbol: "⇧").contains("both Shifts"), "the status menu says both Shifts are off too")
  expectEqual(CaptureStatus.on.menuTitle(symbol: "⇧"), "Capture: on (⇧⇧)", "a working capture keeps its menu title")
  expectEqual(CaptureStatus(paused: false, trusted: true, listening: true, secureInput: true), .blockedBySecureInput, "secure input is reported when it stops a working capture")
  expectEqual(CaptureStatus(paused: true, trusted: true, listening: true, secureInput: true), .blockedBySecureInput, "secure input is reported even while paused")
  expectEqual(CaptureStatus(paused: false, trusted: false, listening: true, secureInput: true), .needsAccessibility, "missing access outranks secure input")
  expectEqual(CaptureStatus(paused: false, trusted: true, listening: false, secureInput: true), .needsInputMonitoring, "a failed tap outranks secure input")
  expectEqual(CaptureStatus(paused: false, trusted: true, listening: true, secureInput: false), .on, "capture is on once secure input ends")
}
