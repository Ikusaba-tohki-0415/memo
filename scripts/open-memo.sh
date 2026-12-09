#!/bin/bash
# Starts this checkout's build/MEMO.app the way the owner does, and prints its pid. An agent asked to start the owner's
# MEMO runs this: a plain `open` from an agent's shell gets MEMO killed when the agent's process exits (memo_open in
# launch-memo.sh). Starts nothing while a MEMO runs, since a second one exits at once on the notes lock.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
memo_app="$root/build/MEMO.app"
exe="$memo_app/Contents/MacOS/MEMO"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"

if [[ ! -x "$exe" ]]; then
  echo "FAIL: there is no build/MEMO.app. Run scripts/bundle.sh first." >&2
  exit 1
fi
for pid in $(memo_rivals); do
  path="$(ps -ww -o comm= -p "$pid")"
  echo "MEMO is already running (pid $pid, $path); not starting a second one."
  [[ "$path" == "$exe" ]] && exit 0 || exit 1
done
memo_open "$memo_app" || { echo "FAIL: open could not start $memo_app" >&2; exit 1; }
for _ in $(seq 1 50); do
  pid="$(pgrep -f "^$exe" | head -1)"
  [[ -n "$pid" ]] && { echo "started MEMO $pid from $memo_app"; exit 0; }
  sleep 0.1
done
echo "FAIL: MEMO did not start from $memo_app within 5 s" >&2
exit 1
