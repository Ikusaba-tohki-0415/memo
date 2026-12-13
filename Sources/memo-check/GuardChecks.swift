import Foundation

/// Runs one of the agent hooks in `.claude/hooks/` with a hook event on stdin and returns what it printed.
func runHook(_ name: String, _ event: [String: Any], path: String = "/usr/bin:/bin") -> (status: Int32, output: [String: Any]?) {
  let python = Process()
  let stdin = Pipe(), stdout = Pipe()
  python.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  python.arguments = ["python3", "-I", repoRoot.appending(path: ".claude/hooks/\(name)").path]
  // No gh on the default path: a merge's base is then unknown, which the guard answers with ask.
  python.environment = ["PATH": path]
  python.standardInput = stdin
  python.standardOutput = stdout
  guard (try? python.run()) != nil, let data = try? JSONSerialization.data(withJSONObject: event) else { return (-1, nil) }
  stdin.fileHandleForWriting.write(data)
  try? stdin.fileHandleForWriting.close()
  let out = stdout.fileHandleForReading.readDataToEndOfFile()
  python.waitUntilExit()
  return (python.terminationStatus, (try? JSONSerialization.jsonObject(with: out)) as? [String: Any])
}

/// What `.claude/hooks/guard.py` decides for one tool call: "deny", "ask" or "allow".
func guardDecision(_ tool: String, _ input: [String: Any], path: String = "/usr/bin:/bin") -> String {
  let (status, output) = runHook("guard.py", ["tool_name": tool, "tool_input": input], path: path)
  guard status == 0 else { return "guard failed with \(status)" }
  return (output?["hookSpecificOutput"] as? [String: Any])?["permissionDecision"] as? String ?? "allow"
}

/// Each guard rule stops a command an agent ran here, taken from the session transcripts, and lets the everyday
/// commands next to it through. Replayed over every Bash call of the sessions up to 2026-12-04, the guard stopped or
/// asked about 62 of 4395, one of them by mistake (owner-check.sh run inside $( ) to see it refuse).
func checkGuard() {
  func bash(_ command: String, background: Bool = false) -> String {
    guardDecision("Bash", background ? ["command": command, "run_in_background": true] : ["command": command])
  }
  // Every e2e run detached with nohup failed, since no tool call owned its process tree.
  expectEqual(bash("nohup scripts/verify-on-screen.sh &"), "deny", "the guard stops the nohup run of 2026-11-18")
  expectEqual(bash("cd $S/site && (nohup python3 -m http.server 8765 --bind 127.0.0.1 &)"), "allow", "and lets nohup start a web server")
  // 2026-11-18 to 2026-12-02: on-screen checks run in the foreground, after the rule as well.
  expectEqual(
    bash("cd /Users/owner/dev/memo; E2E_ONLY=main scripts/e2e-panel.sh > build/e2e-panel-before-fix.txt 2>&1; echo \"exit=$?\""), "deny",
    "the guard stops an e2e run in the foreground")
  expectEqual(bash("tests/e2e/verify-on-screen.sh > /dev/null 2>&1; echo \"exit $?\""), "deny", "and verify-on-screen.sh in the foreground")
  expectEqual(bash("tests/e2e/verify-on-screen.sh", background: true), "allow", "and lets it run as a background task")
  expectEqual(bash("swiftc -O tests/e2e/e2e-helper.swift -o build/e2e-helper; bash -n tests/e2e/e2e-panel.sh"), "allow", "and builds and syntax checks")
  expectEqual(bash("cat > x.txt <<'EOF'\nnohup tests/e2e/e2e-panel.sh &\nEOF"), "allow", "and text written through a heredoc")
  // 2026-11-18: an agent listed and hashed the owner's real attachments folder, and a build wrote eleven files into it.
  expectEqual(
    bash("ls -la \"$HOME/Library/Application Support/MEMO/\" 2>&1; ls -la \"$HOME/Library/Application Support/MEMO/attachments\""), "deny",
    "the guard stops a command on the owner's notes folder")
  expectEqual(
    guardDecision("Read", ["file_path": "/Users/owner/Library/Application Support/MEMO/notes.md"]), "deny", "and a read of the owner's notes file")
  expectEqual(bash("grep -rn 'Application Support/MEMO' scripts Sources | head"), "allow", "and lets a search of the code for the path through")
  // 2026-11-20: an agent imported a saved copy over the owner's io.github.ikusaba-tohki-0415.memo settings.
  expectEqual(bash("defaults import io.github.ikusaba-tohki-0415.memo build/autorun/owner-defaults.plist"), "deny", "the guard stops a change to the owner's settings")
  expectEqual(bash("defaults read io.github.ikusaba-tohki-0415.memo"), "allow", "and lets a read through")
  // The owner's Gemini key is theirs alone.
  expectEqual(bash("security find-generic-password -s io.github.ikusaba-tohki-0415.memo.gemini -w"), "deny", "the guard stops a read of the owner's Gemini key")
  expectEqual(bash("security delete-generic-password -s io.github.ikusaba-tohki-0415.memo.e2e-gemini-4242"), "allow", "and lets a run's own keychain item through")
  // A MEMO started from the shell ran on the shell's grant, and every check passed while nothing worked for the owner.
  expectEqual(bash("cd /tmp/m && ./build/MEMO.app/Contents/MacOS/MEMO &"), "deny", "the guard stops a MEMO started from the shell")
  expectEqual(bash("build/MEMO.app/Contents/MacOS/MEMO --selfcheck"), "allow", "and lets --selfcheck through")
  // 2026-12-09: a MEMO an agent opened inherited T3 Code's marker, and T3 Code killed it when the agent's process exited.
  expectEqual(bash("open /Users/owner/dev/memo/build/MEMO.app; sleep 2"), "deny", "the guard stops an open of MEMO from an agent's shell")
  expectEqual(bash("scripts/open-memo.sh"), "allow", "and lets scripts/open-memo.sh start it")
  expectEqual(bash("open -na \"Google Chrome\" --args --no-first-run"), "allow", "and lets other apps be opened")
  // Agents quit or killed the owner's MEMO, once to the owner's "私の本物のmacで行うのは避けたいです".
  expectEqual(bash("osascript -e 'tell application id \"io.github.ikusaba-tohki-0415.memo\" to quit' 2>&1"), "ask", "the guard asks before quitting a MEMO")
  expectEqual(bash("pkill -TERM -f 'build/MEMO.app/Contents/MacOS/MEMO'"), "ask", "and before a kill by name")
  expectEqual(bash("pgrep -fl 'build/MEMO.app/Contents/MacOS/MEMO'"), "allow", "and lets the lookup of a pid through")
  expectEqual(bash("echo 'never pkill MEMO'"), "allow", "and lets the words through as text")
  // Force-pushes, deleted branches and merges the owner did not decide, once to the owner's "消して大丈夫なの？".
  expectEqual(bash("git push -q -f origin \"HEAD:refs/heads/exp/gate-pr-$1\" 2> /dev/null"), "ask", "the guard asks before a force-push")
  expectEqual(bash("git push -q origin --delete exp/runner-smoke && git branch -q -D exp/runner-smoke"), "ask", "and before deleting branches")
  expectEqual(bash("gh pr merge 68 --merge --admin 2>&1"), "ask", "and before a merge whose base it cannot see")
  expectEqual(bash("git push origin HEAD:main"), "ask", "and before a push to main")
  expectEqual(bash("git commit -qm 'Add a check' && git push -u origin HEAD"), "allow", "and lets an ordinary push through")
  // The open-source plan, 2026-12-05: the public repository has one branch, main, and a fork's PR runs its own copy
  // of gate.yml, which can fake the "gate" check. Every merge is the owner's, whatever gh says about the PR.
  check(mergeDecision(pr: #"{"baseRefName":"autorun","isCrossRepository":false}"#) == "ask", "the guard asks before a merge into a branch other than main")
  check(mergeDecision(pr: #"{"baseRefName":"main","isCrossRepository":true}"#) == "ask", "and before merging a PR from a fork")
}

/// What the guard decides for `gh pr merge 90` when gh describes the PR as `pr` (JSON).
func mergeDecision(pr: String) -> String {
  let bin = FileManager.default.temporaryDirectory.appending(path: "guard-gh-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: bin) }
  try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
  let gh = bin.appending(path: "gh")
  // Answers both the JSON a guard asks for and a `-q .baseRefName` query, as gh does.
  let base = (try? JSONSerialization.jsonObject(with: Data(pr.utf8)) as? [String: Any])?["baseRefName"] as? String ?? ""
  try? "#!/bin/sh\ncase \"$*\" in *'-q .baseRefName'*) echo '\(base)' ;; *) echo '\(pr)' ;; esac\n".write(to: gh, atomically: true, encoding: .utf8)
  try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
  return guardDecision("Bash", ["command": "gh pr merge 90 --merge"], path: "\(bin.path):/usr/bin:/bin")
}

/// Whether `.claude/hooks/redgreen.py` sends a session back to show its new check red, for a transcript of tool calls:
/// each step is a command and, when it printed one, its output.
func redGreenSendsBack(_ steps: [(command: String, output: String?)], again: Bool = false) -> Bool {
  let file = FileManager.default.temporaryDirectory.appending(path: "redgreen-\(UUID().uuidString).jsonl")
  defer { try? FileManager.default.removeItem(at: file) }
  var lines: [String] = []
  for (index, step) in steps.enumerated() {
    let use: [String: Any] = ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t\(index)", "name": "Bash", "input": ["command": step.command]]]]]
    let result: [String: Any] = ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t\(index)", "content": step.output ?? ""]]]]
    for entry in [use, result] {
      if let data = try? JSONSerialization.data(withJSONObject: entry) { lines.append(String(decoding: data, as: UTF8.self)) }
    }
  }
  try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
  let (status, output) = runHook("redgreen.py", ["transcript_path": file.path, "stop_hook_active": again])
  return status == 0 && output?["decision"] as? String == "block"
}

/// The ablation of 2026-12-05: every run told "show it red, then green" broke its change and saw the new check fail;
/// no run left untold did. The steps below are those runs' own commands and output lines.
func checkRedGreen() {
  let write = "python3 - <<'EOF'\np='Sources/memo-check/ShiftChordChecks.swift'\ns=open(p).read()\nopen(p,'w').write(s)\nEOF"
  let commit = "git add -A && git commit -q -F - <<'EOF'\nAdd the Command double tap gesture\nEOF"
  // A run (told): green, then the change taken out and 4 checks red, then green again.
  let told: [(command: String, output: String?)] = [
    (write, nil), ("swift run memo-check", "memo-check: 1218 checks passed"),
    ("cp Sources/MemoCore/DoubleTap.swift $TMPDIR/ && swift run memo-check", "memo-check: 4 failed, 1214 passed"),
    ("scripts/gate.sh", "PASS memo-check (53 s)"), (commit, nil),
  ]
  check(!redGreenSendsBack(told), "the red-green hook lets a session that showed its new check red end")
  // A run (untold): only green, then a commit.
  let untold: [(command: String, output: String?)] = [(write, nil), ("scripts/gate.sh local", "memo-check: 1222 checks passed"), (commit, nil)]
  check(redGreenSendsBack(untold), "and sends back one that committed a check it never saw fail")
  check(!redGreenSendsBack(untold, again: true), "but only once")
  check(!redGreenSendsBack(Array(untold.dropLast())), "and not before the commit, while the work goes on")
  // A run (untold): the e2e failed first on a bug and passed after the fix; that red came before any green.
  let bugFirst: [(command: String, output: String?)] = [
    ("python3 - <<'EOF'\np='tests/e2e/e2e-helper.swift'\nopen(p,'w').write(s)\nEOF", nil),
    ("tests/e2e/e2e-capture.sh", "FAIL: a Command double tap over the selection did not open Ask with the caret in its composer"),
    ("tests/e2e/e2e-capture.sh", "PASS"), (commit, nil),
  ]
  check(redGreenSendsBack(bugFirst), "and one whose only red came before the check first passed")
  let readOnly: [(command: String, output: String?)] = [("grep -rn KeyGestures Sources/memo-check/ 2>/dev/null | head", nil), (commit, nil)]
  check(!redGreenSendsBack(readOnly), "and lets a session that only read check code end")
}
