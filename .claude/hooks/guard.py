"""PreToolUse guard for agents in this repository. Each rule is a mistake an agent made here; its reason says what to
do instead. Reads Claude Code's hook JSON on stdin and prints a decision only when a rule applies. memo-check's
checkRepo runs every rule against the commands that once broke it."""
import json, re, shlex, sys

# Anywhere in a command or a file path.
TEXT_DENY = [
    (r"io\.github\.ikusaba-tohki-0415\.memo\.gemini\b(?![.-])", "names the owner's Gemini key; set MEMO_GEMINI_KEY, or MEMO_GEMINI_KEYCHAIN_SERVICE for a keychain item of your own"),
    (r"defaults\s+(write|delete|import)\s+io\.github\.ikusaba-tohki-0415\.memo\b", "changes the owner's io.github.ikusaba-tohki-0415.memo settings; scripts change them only between memo_settings_save and memo_settings_restore (scripts/launch-memo.sh)"),
    (r"Library/Application(\\ | )Support/MEMO\b", "touches the owner's real notes file or its attachments; tests set MEMO_NOTES_PATH to a file of their own"),
]
ASK = [
    (r"git\s+push\b[^;&|\n]*(\s--force\b|\s--force-with-lease\b|\s-f\b|\s\+\S)", "force-pushes"),
    (r"git\s+push\b[^;&|\n]*\s(HEAD:)?(refs/heads/)?main\b", "pushes to main"),
    (r"git\s+push\b[^;&|\n]*\s(--delete|-d)\b", "deletes a remote branch"),
    (r"git\s+(reset\s+--hard|clean\s+-\S*f|branch\s+-D)\b", "throws away work"),
]
FILE_TOOLS = {"Read", "Write", "Edit", "MultiEdit", "NotebookEdit"}
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1[^\n]*\n.*?\n[ \t]*\2[ \t]*(?=\n|$)", re.S)


def without_heredocs(command):
    """The command with every heredoc's body taken out: that text is written somewhere, not run."""
    return HEREDOC.sub("<<heredoc", command)


def simple_commands(command):
    """Each simple command's words, quotes respected, with leading assignments, env, exec, command and time taken off."""
    lexer = shlex.shlex(command, posix=True, punctuation_chars="();<>|&\n")
    lexer.whitespace = " \t\r"
    lexer.commenters = "#"
    lexer.wordchars += "~-./*?[]{}=:,@%+$"
    try:
        tokens = list(lexer)
    except ValueError:
        tokens = command.split()
    words = []
    for token in tokens + [";"]:
        if token and set(token) <= set("();|&\n"):
            while words and (ASSIGNMENT.match(words[0]) or words[0] in ("env", "exec", "command", "time", "sudo", "then", "do", "else", "!")):
                words = words[1:]
            if words:
                yield words
            words = []
        elif token and not set(token) <= set("<>"):
            words.append(token)


# Scripts that start MEMO or drive the screen. Detached from the tool call, their MEMO cannot take the keyboard.
ON_SCREEN = {"e2e-panel.sh", "e2e-capture.sh", "verify-on-screen.sh", "check-trust.sh", "record-demo.sh",
             "owner-check.sh", "owner-drag-check.sh"}


def runs_on_screen(words):
    """The on-screen script or MEMO binary a simple command runs, if any."""
    run = words[1:] if words[0].rsplit("/", 1)[-1] in ("bash", "sh", "zsh", "nohup") and len(words) > 1 else words
    name, rest = run[0].rsplit("/", 1)[-1], run[1:]
    if name in ON_SCREEN or (run[0].endswith("MacOS/MEMO") and not (rest[:1] and rest[0].startswith("--"))):
        return name
    return None


def command_rule(words, background):
    """("deny" or "ask", why) for one simple command."""
    name, args = words[0].rsplit("/", 1)[-1], words[1:]
    joined = " ".join(args)
    if name == "osascript" and "quit" in joined and re.search(r"io\.github\.ikusaba-tohki-0415\.memo|application \"MEMO\"", joined):
        return "ask", "quits a MEMO through AppleScript, the owner's included; the owner decides that"
    if name in ("pkill", "killall") and "MEMO" in joined:
        return "ask", "kills MEMO by name, which reaches the owner's MEMO too; kill only the pid of this checkout's MEMO (pgrep -fl), or let the owner decide"
    if words[0].endswith("MacOS/MEMO") and not (args[:1] and args[0] in ("--selfcheck", "--render", "--replay", "--bench")):
        return "deny", "starts MEMO's binary from the shell, where it runs on the shell's grant; start it through LaunchServices with memo_launch (scripts/launch-memo.sh)"
    if name == "open" and any(re.search(r"MEMO\.app/?$", arg) for arg in args):
        return "deny", "opens MEMO with the agent's environment, so T3 Code kills it when the agent's process exits; start it with scripts/open-memo.sh (or memo_open in scripts)"
    script = runs_on_screen(words)
    if script and name == "nohup":
        return "deny", f"detaches {script} with nohup; its MEMO cannot take the keyboard then. Run it with run_in_background: true and wait for it"
    if script and not background:
        return "deny", f"runs {script}, an on-screen check, in the foreground; run it with run_in_background: true and wait for it"
    return None


def merge_decision():
    return "ask", "This merges a PR into main, the repository's one branch; the owner decides every merge."


def decide(event):
    tool, data = event.get("tool_name", ""), event.get("tool_input") or {}
    if tool == "Bash":
        command = without_heredocs(data.get("command", ""))
        for pattern, why in TEXT_DENY:
            if re.search(pattern, command):
                return "deny", "This command " + why + "."
        for words in simple_commands(command):
            rule = command_rule(words, bool(data.get("run_in_background")))
            if rule:
                return rule[0], "This command " + rule[1] + "."
        for pattern, what in ASK:
            if re.search(pattern, command):
                return "ask", f"This command {what}; the owner decides that."
        if re.search(r"gh\s+pr\s+merge\b", command):
            return merge_decision()
    elif tool in FILE_TOOLS:
        path = data.get("file_path", "") or data.get("notebook_path", "")
        for pattern, why in TEXT_DENY:
            if re.search(pattern, path):
                return "deny", "This path " + why + "."
    elif tool.endswith("pull_request_merge"):
        return merge_decision()
    return None


if __name__ == "__main__":
    result = decide(json.load(sys.stdin))
    if result:
        decision, reason = result
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": decision,
                                                 "permissionDecisionReason": reason}}))
