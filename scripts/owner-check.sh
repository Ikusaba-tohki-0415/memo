#!/bin/bash
# The owner's check on the real Mac, about 5 minutes. Run it from the terminal app you normally use (it needs that
# app's Accessibility for the key recorder). It never touches your notes file: every MEMO it starts uses a
# throwaway notes file, except step 6, where you use your own MEMO as you normally would.
#
#   scripts/owner-check.sh
#
# Results go to build/owner-check/. Each step says what to do and waits for Return.
set -uo pipefail

# Run inside backticks or $( ), the instructions would be captured instead of shown, and the shell would then try to
# run them as a command.
if [[ ! -t 1 ]]; then
  echo "Run this directly, as: scripts/owner-check.sh   (not inside backticks)" >&2
  exit 1
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/owner-check"
mkdir -p "$out"
cd "$root"
step() { echo; echo "=== $1"; }
wait_return() { read -r -p "$1 (Return) " _; }

step "1/8  Quit MEMO"
if pgrep -f 'MEMO.app/Contents/MacOS/MEMO' > /dev/null; then
  # SIGTERM makes MEMO save before it exits.
  pkill -TERM -f 'MEMO.app/Contents/MacOS/MEMO'
  sleep 2
fi
pgrep -fl 'MEMO.app/Contents/MacOS/MEMO' && { echo "MEMO is still running; quit it from its menu and rerun"; exit 1; }
echo "no MEMO running"

step "2/8  Signing (your decision)"
if [[ -e "${MEMO_SIGNING_DIR:-$HOME/.config/memo-signing}/memo-signing.keychain-db" ]]; then
  echo "a MEMO signing identity is already there"
else
  echo "Without a signing identity, every rebuild makes macOS forget MEMO's Accessibility switch."
  echo "scripts/make-signing-identity.sh makes one in its own keychain under ~/.config/memo-signing."
  read -r -p "Make it now? [y/N] " answer
  [[ "$answer" == y* ]] && scripts/make-signing-identity.sh
fi

step "3/8  Build, then turn on Accessibility for this build"
scripts/bundle.sh 2>&1 | tail -2 | tee "$out/bundle.txt"
echo "In System Settings > Privacy & Security > Accessibility:"
echo "  select every MEMO entry and remove it with the minus button."
open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
wait_return "Done removing"
echo "Now MEMO starts once (with a throwaway notes file) so macOS adds it to the list."
scripts/check-trust.sh > /dev/null 2>&1
echo "Turn on the MEMO that appeared in the list."
wait_return "Turned on"

step "4/8  Does this build hold its own grant?"
scripts/check-trust.sh 2>&1 | tee "$out/check-trust.txt"

step "5/8  Record your Shift keys (nothing but modifier keys is recorded)"
swiftc -O scripts/keylog.swift -o build/keylog 2> /dev/null
echo "After Return: press left+right Shift together 3 times, then Command with both Shifts once,"
echo "then tap Shift twice, twice. Recording stops by itself after 20 seconds."
wait_return "Ready"
build/keylog "$out/keys.jsonl" &
logger=$!
sleep 20
kill -INT "$logger" 2> /dev/null
wait "$logger" 2> /dev/null
swift run -c release memo-check --replay "$out/keys.jsonl" 2>&1 | grep -v '^\[\|Build\|Compiling' | tee "$out/replay.txt"

step "6/8  Real use, recorded on screen for 90 seconds"
echo "MEMO starts as you normally use it (your own notes). During the recording:"
echo "  a) press both Shifts: the panel should show; press them again to hide it"
echo "  b) select a sentence in Chrome and tap Shift twice: it should become a note"
echo "  c) drag a picture from a web page in Chrome onto the panel: a tile with the picture should appear"
echo "  d) hold Command and press both Shifts: the drawing window; draw a line and Save"
echo "  e) select a sentence in Chrome and tap Command twice: the Ask panel should open quoting it, with the caret in"
echo "     its box; press Return to ask Gemini to explain it, read the answer, then Escape"
echo "  f) press Command-Tab twice quickly: no Ask panel should open"
wait_return "Start"
open "$root/build/MEMO.app"
sleep 2
screencapture -x -v -V90 "$out/real-use.mov" &
recorder=$!
echo "recording 90 s..."
wait "$recorder"
echo "saved $out/real-use.mov"

step "7/8  The menu items that act on Finder and your login items (an agent run never touches either)"
answer() {
  local reply
  read -r -p "$1 [y/n] " reply
  echo "$1 ${reply:-n}" >> "$out/finder-and-login.txt"
}
: > "$out/finder-and-login.txt"
echo "Your MEMO from step 6 is still running. Click its menu-bar icon for each of these:"
echo "  a) Show Notes File in Finder"
answer "Did Finder open with your notes file selected?"
echo "  b) Show Attachments in Finder"
answer "Did Finder open your attachments folder (or, with nothing attached yet, show the notes file)?"
echo "  c) Settings…, turn Launch at login on, then look in System Settings > General > Login Items & Extensions"
open "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
answer "Is MEMO listed under Open at Login?"
echo "  d) In MEMO Settings, turn Launch at login off again (or leave it on if you want it)"
answer "Did the switch change without a message under it?"

step "8/8  Does the grant survive a rebuild?"
pkill -TERM -f 'MEMO.app/Contents/MacOS/MEMO'
sleep 2
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%s)" build/MEMO.app/Contents/Info.plist
scripts/sign-memo.sh build/MEMO.app 2>&1 | tail -1
scripts/check-trust.sh 2>&1 | tee "$out/check-trust-after-rebuild.txt"
open "$root/build/MEMO.app"

echo
echo "Done. Send me build/owner-check/ (check-trust*.txt, replay.txt, keys.jsonl, real-use.mov, finder-and-login.txt)."
