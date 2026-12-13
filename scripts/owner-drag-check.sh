#!/bin/bash
# The owner's drag and drop check on the real Mac, about 2 minutes: a picture from Chrome into MEMO, and a drawing's
# card out of MEMO into T3 Code, a chat in the browser, and Finder. Run it from your usual terminal.
#
#   scripts/owner-drag-check.sh            the check: you answer y, n or s (skip) after each step
#   scripts/owner-drag-check.sh --record   also record the screen for 2 minutes; the file stays on your Mac and shows
#                                          whatever is on screen, chats included
#   scripts/owner-drag-check.sh --lab      also record a Finder file and a screenshot thumbnail dragged onto the drop
#                                          lab (about 1 more minute)
#
# For the check, MEMO runs with a throwaway notes file in build/owner-drag-check/, so your notes are not read or
# written. Your own MEMO (the one started without MEMO_NOTES_PATH) is quit first, as it saves on quit, and started
# again at the end; MEMO's settings are put back exactly as they were. Results go to build/owner-drag-check/:
# results.tsv (your answers) and drop-log.txt (every drop into MEMO and every drag started from a card).
set -uo pipefail

if [[ ! -t 1 ]]; then
  echo "Run this directly, as: scripts/owner-drag-check.sh   (not inside backticks)" >&2
  exit 1
fi
record=0
lab=0
for arg in "$@"; do
  case "$arg" in
    --record) record=1 ;;
    --lab) lab=1 ;;
    *) echo "usage: scripts/owner-drag-check.sh [--record] [--lab]" >&2; exit 2 ;;
  esac
done

# The check is about the owner's own grant, never a borrowed one (launch-memo.sh).
unset MEMO_E2E_BORROW_GRANT
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/owner-drag-check"
cd "$root"
memo_app="$root/build/MEMO.app"
exe="$memo_app/Contents/MacOS/MEMO"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"

if [[ ! -x "$exe" ]]; then
  echo "There is no build/MEMO.app. Run scripts/bundle.sh first." >&2
  exit 1
fi
stale="$(find Sources scripts/bundle.sh -newer "$exe" \( -name '*.swift' -o -name bundle.sh \) | head -1)"
if [[ -n "$stale" ]]; then
  echo "build/MEMO.app is older than $stale. Run scripts/bundle.sh first." >&2
  exit 1
fi
# One run at a time: a second one would remove the first one's copy of the settings.
lock="$root/build/owner-drag-check.lock"
if ! mkdir "$lock" 2> /dev/null; then
  echo "Another owner-drag-check is running. If one was killed instead, put MEMO's settings back first with" >&2
  echo "  defaults delete io.github.ikusaba-tohki-0415.memo; defaults import io.github.ikusaba-tohki-0415.memo $out/defaults-before.plist" >&2
  echo "then remove $lock." >&2
  exit 1
fi
trap 'rmdir "$lock"' EXIT
if [[ "$lab" == 1 ]] && ! swiftc -O tests/probes/drop-lab.swift -o build/drop-lab; then
  echo "The drop lab did not build." >&2
  exit 1
fi
rm -rf "$out"
mkdir -p "$out"
echo "MEMO built $(stat -f '%Sm' "$exe") from $(git log -1 --format='%h %s')"

# Your MEMO is the one without MEMO_NOTES_PATH. Any other MEMO is a test run with its own notes file; it would
# answer the same Shift keys, so the check waits for it to end.
yours_pids=()
yours=""
for pid in $(pgrep -f 'MEMO\.app/Contents/MacOS/MEMO( |$)'); do
  if ps -wwE -o command= -p "$pid" | grep -q 'MEMO_NOTES_PATH='; then
    echo "Another MEMO ($pid) is running for a test. Run this again once it has ended." >&2
    exit 1
  fi
  yours_pids+=("$pid")
  [[ -z "$yours" ]] && yours="$(ps -ww -o comm= -p "$pid" | sed 's#/Contents/MacOS/MEMO$##')"
done

memo=""
recorder=""
restore=0
reopen=0
finish() {
  [[ -n "$recorder" ]] && kill "$recorder" 2> /dev/null
  if [[ "$restore" == 1 ]]; then
    memo_stop
    # The test MEMO's notes are throwaway, so one that will not quit is ended before its settings can land late.
    if [[ -n "$memo" ]] && kill -0 "$memo" 2> /dev/null; then
      kill -KILL "$memo"
      while kill -0 "$memo" 2> /dev/null; do sleep 0.1; done
    fi
    memo_settings_restore "$backup"
  fi
  [[ "$reopen" == 1 ]] && memo_open "$yours"
  rmdir "$lock"
}
trap finish EXIT

if [[ -n "$yours" ]]; then
  read -r -p "Your MEMO ($yours) quits now and starts again at the end. (Return) " _ || exit 1
  for pid in "${yours_pids[@]}"; do
    kill -0 "$pid" 2> /dev/null || continue
    reopen=1
    (memo="$pid" memo_stop)
  done
  for pid in "${yours_pids[@]}"; do
    if kill -0 "$pid" 2> /dev/null; then
      echo "Your MEMO ($pid) is still running; quit it from its menu and rerun." >&2
      reopen=0
      exit 1
    fi
  done
fi

# MEMO's settings as your MEMO left them; an export that fails stops the check here, before anything changed.
backup="$out/defaults-before.plist"
memo_settings_save "$backup" || exit 1
restore=1

: > "$out/notes.md"
memo_launch "$out/notes.md" "$out/memo.log" || exit 1
memo_require_own_trust || exit 1
start="$memo_launched_at"

echo
echo "Open these first: Google Images in Chrome (search for anything), T3 Code, claude.ai or ChatGPT in Chrome,"
echo "and a Finder window on a folder where a test file may land (the Desktop is fine)."
read -r -p "Ready (Return) " _ || exit 1
if [[ "$record" == 1 ]]; then
  screencapture -x -v -V120 "$out/drag-check.mov" &
  recorder=$!
  echo "recording 2 minutes..."
fi

printf 'step\tanswer\tnote\n' > "$out/results.tsv"
step() {
  local name="$1" answer="" note=""
  shift
  echo
  printf '%s\n' "$@"
  until [[ "$answer" == y || "$answer" == n || "$answer" == s ]]; do
    read -r -p "Did it work? [y/n/s] " answer || exit 1
    answer="$(printf '%s' "$answer" | tr '[:upper:]' '[:lower:]' | cut -c1)"
  done
  [[ "$answer" == n ]] && { read -r -p "What happened? " note || exit 1; }
  printf '%s\t%s\t%s\n' "$name" "$answer" "$note" >> "$out/results.tsv"
}
step chrome-into-memo "1) Press both Shifts to show the panel. Drag a picture from Google Images onto it." \
  "   A tile with the picture should appear above the text box. Press Return to keep it as a note."
step drawing "2) Hold Command and press both Shifts, draw a line, and Save. The drawing becomes a card."
step card-to-t3code "3) Drag the drawing's card into T3 Code's message box. It should show as an attached image." \
  "   Do not send; remove it."
step card-to-chat "4) Drag the same card into the claude.ai or ChatGPT message box in Chrome. Same. Do not send."
step card-to-finder "5) Drag the same card into the Finder window. A PNG copy should appear, and the card stays." \
  "   Delete that copy afterwards."

/usr/bin/log show --start "$start" --style compact \
  --predicate "processID == $memo AND subsystem == \"io.github.ikusaba-tohki-0415.memo\" AND category == \"drop\"" > "$out/drop-log.txt" 2> /dev/null
echo
echo "MEMO saw $(grep -c ' perform .*carriesFiles=true' "$out/drop-log.txt") drops of files or pictures, and" \
  "$(grep -c 'drag out' "$out/drop-log.txt") drags started from a card (moves inside the panel included)."

if [[ "$lab" == 1 ]]; then
  echo
  echo "The drop lab shows four grey squares in the middle of the screen for 60 seconds. Drag onto the left one, 'memo':"
  echo "  a) a picture file from Finder"
  echo "  b) take a screenshot with Shift-Command-4, then drag its thumbnail (bottom right) before it slides away"
  read -r -p "Start (Return) " _ || exit 1
  build/drop-lab "$out/drop-lab.jsonl" wait:60 > /dev/null
  echo "saved $out/drop-lab.jsonl"
fi

if [[ -n "$recorder" ]]; then
  echo "waiting for the recording to end..."
  wait "$recorder"
  recorder=""
  if [[ -s "$out/drag-check.mov" ]]; then
    echo "saved $out/drag-check.mov (look at it before sending: it shows your screen)"
  else
    echo "The recording failed. This terminal needs Screen Recording in System Settings > Privacy & Security."
  fi
fi

echo
column -t -s $'\t' "$out/results.tsv"
worked="$(awk -F'\t' 'NR > 1 && $2 == "y"' "$out/results.tsv" | wc -l | tr -d ' ')"
if [[ "$worked" == 5 ]]; then echo "PASS: all 5 steps worked"; else echo "NOT PASSED: $worked of 5 steps worked"; fi
echo "Send me build/owner-drag-check/results.tsv and drop-log.txt."
