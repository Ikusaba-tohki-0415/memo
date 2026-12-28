#!/bin/bash
# Starts the real MEMO binary while another process holds its notes file, and checks that it quits and is no crash.
# Run it by hand on a Mac: scripts/check-second-launch.sh [BINARY]. It uses its own notes file and log, and no window
# opens, since MEMO quits before it has one. If the lock ever fails, the MEMO it started is stopped after 10 s.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
memo="${1:-}"
if [[ -z "$memo" ]]; then
  swift build --package-path "$root" --product Memo || exit 1
  memo="$root/.build/debug/Memo"
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf -- '- [ ] second launch check\n' > "$work/notes.md"
cp "$work/notes.md" "$work/before.md"

python3 -I - "$memo" "$work" <<'PY'
import fcntl, os, subprocess, sys
memo, work = sys.argv[1:]
notes = os.path.join(work, "notes.md")
with open(os.path.join(work, ".notes.md.lock"), "w") as held:
    fcntl.flock(held, fcntl.LOCK_EX)
    # A blank key, so that this MEMO never reads the owner's.
    environment = {"HOME": os.environ["HOME"], "MEMO_NOTES_PATH": notes, "MEMO_GEMINI_KEY": " "}
    try:
        sys.exit(subprocess.run([memo], env=environment, stderr=subprocess.DEVNULL, timeout=10).returncode)
    except subprocess.TimeoutExpired:
        sys.exit("MEMO kept running on a notes file another process holds")
PY
status=$?

failed=0
result() {
  if [[ "$1" == 0 ]]; then echo "OK   $2"; else echo "FAIL $2"; failed=1; fi
}
reader() { python3 -I "$root/scripts/memo-events.py" --dir "$work/logs" "$@"; }
result "$status" "the second MEMO exits 0 (got $status)"
cmp -s "$work/notes.md" "$work/before.md"
result $? "the notes file is as it was"
reader sql "SELECT seq, event, outcome, reason FROM events" > "$work/events.json"
python3 -I -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["rows"] != [{"seq": 1, "event": "memo.app.lock", "outcome": "skipped", "reason": "already_running"}])' "$work/events.json"
result $? "its log is one event, memo.app.lock skipped as already_running"
reader sessions | grep -q '"state": "stepped_aside"'
result $? "sessions calls it stepped_aside"
reader check > "$work/check.json"
result $? "check finds no problem"
[[ "$failed" == 0 ]] || cat "$work"/*.json
exit "$failed"
