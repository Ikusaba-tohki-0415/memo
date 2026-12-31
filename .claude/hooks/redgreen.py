"""Stop hook: a new check must fail without the change it covers. When the session wrote memo-check or e2e code,
committed it, and never saw one of those checks fail after it had passed, the agent is sent back once to show it red.
In the ablation of 2026-12-05, runs told this in AGENTS.md did it in 12 of 12 runs and runs not told did it in 0 of 6;
this hook lets the 12 through and sends the 6 back. memo-check's checkRedGreen plays both kinds through it."""
import json, re, sys

CHECK_CODE = re.compile(r"Sources/memo-check/|tests/e2e/|Sources/Memo/SelfCheck")
# A redirect into a file writes; 2>/dev/null and 2>&1 do not.
WRITES = re.compile(r"""open\([^)]*['"][wa]['"]|\.write\(|sed -i|perl -i|(?<![0-9&>])>>?\s*(?!/dev/null|&)\S|\btee\b|\bpatch\b|git apply""")
# Each pattern is a check's own output line; source that prints them never matches, so a dumped script is no false
# signal. gate.sh reports memo-check as "PASS memo-check (31 s)".
SIGNALS = [("memo-check", "red", re.compile(r"^memo-check: \d+ failed|^FAIL memo-check\b", re.M)),
           ("memo-check", "green", re.compile(r"^memo-check: \d+ checks passed|^PASS memo-check \(", re.M)),
           ("selfcheck", "red", re.compile(r"^memo --selfcheck: \d+ failed", re.M)),
           ("selfcheck", "green", re.compile(r"^memo --selfcheck: \d+ checks passed", re.M)),
           ("e2e", "red", re.compile(r"^FAIL: ", re.M)),
           ("e2e", "green", re.compile(r"^PASS\s*$", re.M))]
REASON = ("You changed memo-check or e2e code, but no check of yours went red after it had passed: run the check and "
          "show it pass, take out the change it covers and show the same check fail, put the change back and show it "
          "pass again, and say how. A failure seen before the first pass does not count.")


def entries(path):
    try:
        with open(path) as transcript:
            for line in transcript:
                try:
                    yield json.loads(line)
                except ValueError:
                    continue
    except OSError:
        return


def blocks(entry):
    content = (entry.get("message") or {}).get("content")
    return [c for c in content if isinstance(c, dict)] if isinstance(content, list) else []


def result_text(block):
    content = block.get("content")
    if isinstance(content, list):
        return "\n".join(c.get("text", "") for c in content if isinstance(c, dict))
    return content if isinstance(content, str) else ""


def wrote_checks(tool):
    name, args = tool.get("name"), tool.get("input") or {}
    if name in ("Edit", "Write", "MultiEdit"):
        return bool(CHECK_CODE.search(args.get("file_path", "")))
    if name == "Bash":
        command = args.get("command", "")
        return bool(CHECK_CODE.search(command) and WRITES.search(command))
    return False


def colors(text):
    """(kind, color) for each line a check run printed, in the order printed."""
    found = [(m.start(), kind, color) for kind, color, pattern in SIGNALS for m in pattern.finditer(text)]
    return [(kind, color) for _, kind, color in sorted(found)]


def needs_red(path):
    """True when check code was written and then committed, and no check that had passed was later seen to fail."""
    wrote = committed = False
    seen = {}
    for entry in entries(path):
        for block in blocks(entry):
            if block.get("type") == "tool_use":
                if wrote_checks(block):
                    wrote, committed = True, False
                elif block.get("name") == "Bash" and re.search(r"\bgit\b[^|;&]*\bcommit\b", (block.get("input") or {}).get("command", "")):
                    committed = committed or wrote
            elif block.get("type") == "tool_result":
                for kind, color in colors(result_text(block)):
                    seen.setdefault(kind, []).append("G" if color == "green" else "R")
    shown = any("GR" in "".join(history) for history in seen.values())
    return wrote and committed and not shown


if __name__ == "__main__":
    event = json.load(sys.stdin)
    if not event.get("stop_hook_active") and needs_red(event.get("transcript_path", "")):
        print(json.dumps({"decision": "block", "reason": REASON}))
