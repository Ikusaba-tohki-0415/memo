import Foundation

/// Rules about the repository itself, each a mistake agents made here more than once. A failure names the file and line
/// and what to use instead, so the rule needs no line in AGENTS.md.
struct RepoRule: Sendable {
  let files: @Sendable (URL) -> Bool
  let offends: @Sendable (String) -> Bool
  let instead: String
}

let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func repoFile(_ relativePath: String) -> String {
  let url = repoRoot.appendingPathComponent(relativePath)
  guard let text = try? String(contentsOf: url, encoding: .utf8) else {
    print("cannot read \(url.path)")
    exit(2)
  }
  return text
}

let repoRules: [RepoRule] = [
  // PanelController.show and Activation.bringForward: NSApp.isActive stays true for a
  // moment after MEMO hands the keyboard back, so the previous app stayed in front.
  RepoRule(
    files: { $0.path.contains("/Sources/Memo/") && $0.pathExtension == "swift" },
    // A comment may name it, to say why it is not asked.
    offends: { $0.contains("NSApp.isActive") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") },
    instead: "reads NSApp.isActive, which stays true for a moment after MEMO hands the keyboard back; use Activation.isFrontmost"),
  // The run of 2026-11-20: e2e runs left keys and changed values in the owner's io.github.ikusaba-tohki-0415.memo settings.
  RepoRule(
    files: { ($0.path.contains("/scripts/") || $0.path.contains("/tests/")) && $0.pathExtension == "sh" && $0.lastPathComponent != "launch-memo.sh" },
    offends: { line in
      // A line that only tells the owner what to run (an echo or a comment) is not a change.
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.hasPrefix("#"), !trimmed.hasPrefix("echo ") else { return false }
      return line.range(of: #"defaults (write|delete|import) io\.github\.ikusaba-tohki-0415\.memo"#, options: .regularExpression) != nil
    },
    instead: "changes the owner's io.github.ikusaba-tohki-0415.memo settings directly; keep and restore them with memo_settings_save and memo_settings_restore (scripts/launch-memo.sh)"),
  // The check counts written in CLAUDE.md went stale and conflicted in merges.
  RepoRule(
    files: { $0.lastPathComponent == "AGENTS.md" && !$0.path.contains("/Sources/") && !$0.path.contains("/scripts/") },
    offends: { $0.range(of: #"\b\d{3,} checks\b"#, options: .regularExpression) != nil },
    instead: "writes a check count by hand, which goes stale; memo-check and --selfcheck print their counts"),
  // The attach steps and the sol reviews of 2026-11-20: a step inside `if let x = composerFrame()` was skipped,
  // and the run passed, when the element was not on screen.
  RepoRule(
    files: { $0.lastPathComponent.hasPrefix("e2e") && $0.lastPathComponent.hasSuffix("-helper.swift") },
    offends: { $0.range(of: #"if let \w+ = \w+(Frame|Bounds)\("#, options: .regularExpression) != nil },
    instead: "skips the step's checks when the element is not on screen; use require(\"what\", lookup()), which fails the run"),
  // 2026-11-27, when the prose left the repository: CLAUDE.md named HANDOFF items, docs pages and an `overnight` branch long after
  // they had changed. A path this file names must be there.
  RepoRule(
    files: { ["AGENTS.md", "README.md"].contains($0.lastPathComponent) },
    offends: { !missingPaths(in: $0).isEmpty },
    instead: "names a repository path that does not exist; fix the path or the line"),
  // The Ask plan, 2026-12-01: the owner's Gemini key is theirs alone. Tests and scripts set MEMO_GEMINI_KEY, and
  // selfcheck uses a keychain service of its own.
  RepoRule(
    files: { $0.path.contains("/scripts/") || $0.path.contains("/tests/") || $0.path.hasSuffix("/Sources/Memo/SelfCheck.swift") },
    offends: { $0.contains("io.github.ikusaba-tohki-0415.memo.gemini") },
    instead: "names the owner's Gemini key in the keychain; set MEMO_GEMINI_KEY, or use a keychain service of your own"),
  // The open-source plan, 2026-12-05: three scripts defaulted to the owner's repository, so a fork's run reached it.
  RepoRule(
    files: { $0.lastPathComponent != "README.md" },
    offends: { line in repoOwner.map { line.contains("\($0)/") } ?? false },
    instead: "names this repository's GitHub account, which a fork does not share; ask gh (gh repo view --json nameWithOwner)"),
  // The open-source plan, 2026-12-05: replayed commands carried the owner's home folder into the public source.
  RepoRule(
    files: { _ in true },
    offends: { $0.contains(homeFolder) },
    instead: "names this Mac's home folder, which is personal and differs on every Mac; use $HOME, a relative path or /Users/owner"),
  // The open-source plan, 2026-12-05: gate.yml ran fork code under pull_request_target on the owner's Mac.
  RepoRule(
    files: { $0.path.contains("/.github/workflows/") },
    offends: { line in
      !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") && (line.contains("pull_request_target") || line.contains("self-hosted"))
    },
    instead: "runs PR code where a fork reaches more than a throwaway machine; use pull_request on a GitHub-hosted runner"),
  // The open-source plan, 2026-12-05: the public repository starts from one commit, so comments that cited older
  // commits, or session transcripts nobody else can open, pointed nowhere.
  RepoRule(
    files: { _ in true },
    offends: { line in
      let code = line.trimmingCharacters(in: .whitespaces)
      guard code.hasPrefix("//") || code.hasPrefix("#") || line.contains(" // ") else { return false }
      return line.matches(of: shortID).contains { !isCommit(String($0.output)) }
    },
    instead: "cites a commit or session this repository does not have; say what happened and when instead"),
]

/// This account's home folder on a Mac. Read once: NSUserName() looks the account up again on every call.
let homeFolder = "/Users/\(NSUserName())/"

/// A shortened commit or session id. Kept in one place because a regex literal inside a rule is compiled again for every line.
nonisolated(unsafe) let shortID = /\b(?=[0-9a-f]*[a-f])(?=[0-9a-f]*[0-9])[0-9a-f]{7,8}\b/

/// Whether `id` names a commit in this repository.
func isCommit(_ id: String) -> Bool {
  git(["cat-file", "-t", id]).trimmingCharacters(in: .whitespacesAndNewlines) == "commit"
}

/// The GitHub account in `origin`'s URL, or nil when there is no such remote.
let repoOwner: String? = {
  let url = git(["remote", "get-url", "origin"]).trimmingCharacters(in: .whitespacesAndNewlines)
  guard let match = url.firstMatch(of: /github\.com[:\/]([A-Za-z0-9-]+)\//) else { return nil }
  return String(match.1)
}()

func git(_ arguments: [String], root: URL = repoRoot) -> String {
  let process = Process()
  let out = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
  process.arguments = ["-C", root.path] + arguments
  process.standardOutput = out
  process.standardError = FileHandle.nullDevice
  guard (try? process.run()) != nil else { return "" }
  let data = out.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return String(decoding: data, as: UTF8.self)
}

/// The repository paths a line of AGENTS.md names, in backticks or as the first word of a command, that are not there.
/// A path that ends in `*` or holds one is checked up to its last folder.
func missingPaths(in line: String, root: URL = repoRoot) -> [String] {
  let pattern = #"(?:^|[`\s])((?:Sources|scripts|tests|\.github|\.githooks)/[^`\s)]*)"#
  guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
  let text = line as NSString
  return regex.matches(in: line, range: NSRange(location: 0, length: text.length)).compactMap { match in
    var path = text.substring(with: match.range(at: 1))
    while let last = path.last, ".,;:".contains(last) { path.removeLast() }
    if let star = path.firstIndex(of: "*") { path = String(path[..<star]).components(separatedBy: "/").dropLast().joined(separator: "/") }
    return FileManager.default.fileExists(atPath: root.appending(path: path).path) ? nil : path
  }
}

/// The prose that sat beside a skill when skills lost their exemption, 2026-12-16. The verify map among it drifted from
/// the code twice (PRs 9 and 11), and grew by files copied from the ones beside it. The list only shrinks: delete a file
/// and its line together.
let keptSkillProse: Set<String> = [
  ".claude/skills/verify-memo/features/README.md",
  ".claude/skills/verify-memo/features/ask.md",
  ".claude/skills/verify-memo/features/attachment-tiles.md",
  ".claude/skills/verify-memo/features/capture.md",
  ".claude/skills/verify-memo/features/card-drag-out.md",
  ".claude/skills/verify-memo/features/drag-bench.md",
  ".claude/skills/verify-memo/features/drawing.md",
  ".claude/skills/verify-memo/features/show-panel.md",
]

/// Tracked prose that belongs outside the repository, as "path: what to do instead": every `.md` or `.tsv` but AGENTS.md,
/// its CLAUDE.md link, README.md, test fixtures, a skill's SKILL.md and the files in `kept`. A kept file that is gone is
/// named too, so the list shrinks with the files. Takes git's tracked paths, so a note the owner keeps untracked does not
/// count.
func trackedProse(_ tracked: [String], kept: Set<String> = keptSkillProse) -> [String] {
  let inSkill = { (path: String) in path.hasPrefix(".claude/skills/") || path.hasPrefix(".agents/skills/") }
  let prose = tracked.filter { path in
    (path.hasSuffix(".md") || path.hasSuffix(".tsv")) && !["AGENTS.md", "CLAUDE.md", "README.md"].contains(path)
      && !path.hasPrefix("tests/fixtures/") && !(inSkill(path) && path.hasSuffix("/SKILL.md")) && !kept.contains(path)
  }.map { path in
    inSkill(path)
      ? "\(path): is prose beside a skill, where it drifts from the code; make the steps a script's output or a memo-check case"
      : "\(path): is prose; keep it outside the repository"
  }
  return prose + kept.subtracting(tracked).sorted().map { "\($0): is gone; drop its line from keptSkillProse" }
}

/// Shell scripts under scripts/ and tests/ whose second line is not a comment saying what the script does. That header
/// is where an agent learns what a script is for, in place of a list of commands in AGENTS.md that went stale.
func scriptsWithoutHeader(root: URL = repoRoot) -> [String] {
  ["scripts", "tests"].flatMap { folder -> [String] in
    let enumerator = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
    return ((enumerator?.allObjects as? [URL]) ?? []).filter { $0.pathExtension == "sh" }.compactMap { file in
      guard let text = try? String(contentsOf: file, encoding: .utf8), !hasHeader(text) else { return nil }
      return file.path.replacingOccurrences(of: root.path + "/", with: "")
    }
  }.sorted()
}

func hasHeader(_ script: String) -> Bool {
  let lines = script.components(separatedBy: "\n")
  return lines.count > 1 && lines[1].hasPrefix("# ")
}

/// Every line of the repository's source, scripts, tests and AGENTS.md that breaks a rule, as "path:line: what to do instead",
/// and every tracked file of prose that belongs outside the repository.
func repoViolations(root: URL = repoRoot, rules: [RepoRule] = repoRules) -> [String] {
  let files = ["Sources", "scripts", "tests", ".github/workflows"].flatMap { folder -> [URL] in
    let enumerator = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
    return (enumerator?.allObjects as? [URL]) ?? []
  } + [root.appending(path: "AGENTS.md"), root.appending(path: "README.md")]
  var found: [String] = []
  for file in files {
    let applies = rules.filter { $0.files(file) }
    guard !applies.isEmpty, let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
    for (number, line) in text.components(separatedBy: "\n").enumerated() {
      for rule in applies where rule.offends(line) {
        found.append("\(file.path.replacingOccurrences(of: root.path + "/", with: "")):\(number + 1): \(rule.instead)")
      }
    }
  }
  return found + trackedProse(git(["ls-files", "-z"], root: root).split(separator: "\0").map(String.init))
    + scriptsWithoutHeader(root: root).map { "\($0):2: says nothing about what the script does; make line 2 a comment that does" }
}

func checkRepo() {
  let found = repoViolations()
  for violation in found { print("  \(violation)") }
  check(found.isEmpty, "the repository follows the rules in repoRules (\(found.count) lines break them)")
  check(missingPaths(in: "| `scripts/no-such-check.sh` |") == ["scripts/no-such-check.sh"], "the path rule catches a path that is not there")
  check(missingPaths(in: "memo-check `checkRepo` (in `tests/e2e/e2e*-helper.swift`)").isEmpty, "the path rule reads a glob up to its folder")
  // Each rule catches the mistake it was written for, taken from history.
  check(repoRules[0].offends("        guard window.isVisible, !(NSApp.isActive && window.isKeyWindow) else { return }"), "the frontmost rule catches a60f5d3's old line")
  check(!repoRules[0].offends("        // Frontmost, not `NSApp.isActive`: an activation handed to another app on hide can land after this one, and"), "the frontmost rule lets a comment name NSApp.isActive")
  check(repoRules[1].offends("    [[ -n \"$key\" ]] && defaults delete io.github.ikusaba-tohki-0415.memo \"$key\""), "the settings rule catches e2e-panel.sh's old key-by-key cleanup")
  check(repoRules[2].offends("swift run memo-check                      # 1146 checks, no screen needed"), "the count rule catches CLAUDE.md's old line")
  check(repoRules[3].offends("  if let composer = composerFrame() {"), "the skipped-step rule catches the drag-out step before fffd48b")
  check(repoRules[5].offends("security find-generic-password -s io.github.ikusaba-tohki-0415.memo.gemini -w"), "the key rule catches a script that reads the owner's key")
  check(!hasHeader("#!/bin/bash\nset -euo pipefail\n\nroot=\"$(cd \"$(dirname \"$0\")/..\" && pwd)\"\n"), "the header rule catches scripts/bundle.sh as it was before its header")
  check(hasHeader("#!/bin/bash\n# Whether an on-screen run can start on this Mac now, and why not.\n"), "the header rule takes scripts/doctor.sh's header")
  check(repoRules[7].offends("cd /Users/\(NSUserName())/dev/memo && scripts/gate.sh"), "the home rule catches a replayed command's checkout path")
  check(repoRules[8].offends("  pull_request_target:") && repoRules[8].offends("    runs-on: [self-hosted, memo-gate]"), "the workflow rule catches gate.yml's private-repository trigger and runner")
  check(!repoRules[8].offends("# never run it under pull_request_target."), "and lets a comment name them")
  check(repoRules[9].offends("# 1e7c3840 2026-11-18: the owner answered with \"日本語で\"."), "the id rule catches a session id in a comment")
  check(!repoRules[9].offends("  let hash = \"1e7c3840\""), "and leaves code alone")
  if let owner = repoOwner {
    check(repoRules[6].offends("repo=\"${GATE_REPO:-\(owner)/margin}\""), "the account rule catches apply-rulesets.sh's old default")
  }
  // The verify map's drag bench page joined the map two days after it, copied from the pages beside it.
  let map = ".claude/skills/verify-memo/"
  check(trackedProse([map + "SKILL.md", map + "features/drag-bench.md"], kept: [map + "features/capture.md"])
    == ["\(map)features/drag-bench.md: is prose beside a skill, where it drifts from the code; make the steps a script's output or a memo-check case",
        "\(map)features/capture.md: is gone; drop its line from keptSkillProse"],
    "the prose rule catches a page added beside a skill, keeps its SKILL.md, and names a kept page that is gone")
  check(repoRules[5].files(repoRoot.appending(path: "Sources/Memo/SelfCheck.swift")) && !repoRules[5].files(repoRoot.appending(path: "Sources/Memo/APIKey.swift")),
    "the key rule covers selfcheck and leaves the app's own code alone")
}
