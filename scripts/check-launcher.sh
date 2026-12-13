#!/bin/bash
# Proves two promises of scripts/launch-memo.sh without a screen, a grant or the real app:
#   1. it knows MEMO is ready from the lines MEMO writes to the log file it was given, not from the unified log;
#   2. it refuses to start MEMO while another MEMO runs, because both key taps would see the run's synthetic keys.
# A stand-in MEMO (a small C program in an app bundle of its own) plays the app, started by the real `open`.
#
#   scripts/check-launcher.sh [path/to/launch-memo.sh]
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
launcher="${1:-$root/scripts/launch-memo.sh}"
work="$(cd "$(mktemp -d)" && pwd -P)" # LaunchServices reports /private/var, not /var
trap 'pkill -f "^$work/" 2> /dev/null; rm -rf "$work"' EXIT

memo_app="$work/MEMO.app"
mkdir -p "$memo_app/Contents/MacOS" "$work/rival"
cat > "$work/stand-in.c" << 'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(void) {
  /* open passes MEMO only MEMO_NOTES_PATH, so the notes file's name says whether the tap starts. */
  const char *notes = getenv("MEMO_NOTES_PATH");
  fprintf(stderr, "memo[%d] trust accessibility=true listenEvents=true postEvents=true\n", getpid());
  fprintf(stderr, "memo[%d] tap created enabled=%s\n", getpid(), notes && strstr(notes, "tap-off") ? "false" : "true");
  sleep(60);
  return 0;
}
EOF
cc -o "$memo_app/Contents/MacOS/MEMO" "$work/stand-in.c" || exit 1
cat > "$memo_app/Contents/Info.plist" << 'EOF2'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>MEMO</string>
  <key>CFBundleIdentifier</key><string>io.github.ikusaba-tohki-0415.memo.launcher-check</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF2
cp "$memo_app/Contents/MacOS/MEMO" "$work/rival/MEMO"

# shellcheck source=launch-memo.sh
source "$launcher"

# The real memo_open, noting that it was asked: a refused launch must not reach it.
eval "real_$(declare -f memo_open)"
memo_open() {
  echo "$*" >> "$work/opened"
  real_memo_open "$@"
}

failures=0
check() {
  if [[ "$2" == ok ]]; then echo "PASS: $1"; else echo "FAIL: $1 ($3)"; failures=$((failures + 1)); fi
}

# The tests below decide which processes count as another MEMO, so the owner's own MEMO does not get in the way.
memo_rivals() { :; }

start=$SECONDS
if memo_launch "$work/notes.md" "$work/memo.log" && memo_require_own_trust > "$work/ready.txt" 2>&1; then
  result=ok
else
  result=no
fi
check "a MEMO whose tap started is ready, read from its own log file" "$result" \
  "after $((SECONDS - start)) s: $(tr '\n' ' ' < "$work/ready.txt")"
check "and that is known within 5 s" "$([[ $((SECONDS - start)) -le 5 ]] && echo ok)" "took $((SECONDS - start)) s"
memo_stop

if memo_launch "$work/tap-off.md" "$work/memo.log" && memo_require_own_trust > "$work/ready.txt" 2>&1; then
  result=no
else
  result=ok
fi
check "a MEMO whose tap is off is refused" "$result" "$(tr '\n' ' ' < "$work/ready.txt")"
memo_stop

"$work/rival/MEMO" 2> /dev/null &
rival=$!
disown
memo_rivals() { echo "$rival"; }
rm -f "$work/opened"
if memo_launch "$work/notes.md" "$work/memo.log" 2> "$work/refusal.txt"; then result=no; else result=ok; fi
[[ -f "$work/opened" ]] && result=no
check "no MEMO is started while another runs" "$result" "opened: $(cat "$work/opened" 2> /dev/null)"
check "and the refusal names the other one" "$(grep -q "$rival" "$work/refusal.txt" && echo ok)" \
  "said: $(cat "$work/refusal.txt")"
kill "$rival" 2> /dev/null

[[ $failures -eq 0 ]] && echo "check-launcher: all passed" || echo "check-launcher: $failures failed"
exit $((failures > 0))
