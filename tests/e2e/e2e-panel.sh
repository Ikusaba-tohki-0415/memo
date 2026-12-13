#!/bin/bash
# The panel e2e scenarios on the real screen. E2E_ONLY picks one: main (panel), quit, attach, draw, dragout, dragdemo,
# trash, cardlab, ask, menu, refuse; unset runs them all. Each seeds its own notes file and keeps its evidence in build/evidence.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
app="$root/build/MEMO.app/Contents/MacOS/MEMO"
memo_app="$root/build/MEMO.app"
# shellcheck source=launch-memo.sh
source "$root/scripts/launch-memo.sh"

# A misspelled scenario would run nothing and pass, so it is refused before anything is built or touched.
only="${E2E_ONLY:-}"
case "$only" in
  "" | main | quit | attach | draw | dragout | dragdemo | trash | cardlab | ask | menu | refuse) ;;
  *)
    echo "FAIL: unknown E2E_ONLY=$only; use one of: main quit attach draw dragout dragdemo trash cardlab ask menu refuse" >&2
    exit 2
    ;;
esac

if [[ "${1:-}" == "--build" || ! -x "$app" ]]; then "$root/scripts/bundle.sh"; fi
swiftc -O "$root/tests/e2e/e2e-panel-helper.swift" -o "$root/build/e2e-panel-helper"
helper="$root/build/e2e-panel-helper"

if [[ -n "$(memo_rivals)" ]]; then
  echo "FAIL: a MEMO is already running (pid $(memo_rivals | tr '\n' ' ')) and would own the panel hotkey; quit it and rerun" >&2
  exit 1
fi
if defaults read io.github.ikusaba-tohki-0415.memo panelHotKey > /dev/null 2>&1; then
  echo "FAIL: io.github.ikusaba-tohki-0415.memo has a custom panelHotKey, so Control+Option+M would not open the panel" >&2
  exit 1
fi
if [[ "$(defaults read io.github.ikusaba-tohki-0415.memo showDone 2> /dev/null || echo 1)" == "0" ]]; then
  echo "FAIL: io.github.ikusaba-tohki-0415.memo hides done notes, which would hide the notes this check marks done" >&2
  exit 1
fi

work="$(mktemp -d)"
# Card drags copy their files here, and MEMO's sweep of copies over an hour old lists only this folder, not the
# temporary folder the owner's MEMO uses (a run on 2026-12-08 removed the owner's old drag copies).
export MEMO_DRAG_DIR="$work/drag"
# The Settings key steps save a key in the login keychain under this service, never the owner's; cleanup deletes it.
keychain_service="io.github.ikusaba-tohki-0415.memo.e2e-gemini-$$"
# What the run leaves to look at, pass or fail: each notes file and attachments folder as MEMO left them, MEMO's own
# log and pictures of the panel. The clipboard snapshot and Chrome's profile stay out.
evidence="$root/build/evidence/e2e-panel-${only:-all}-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$evidence/shots"
export E2E_SHOTS="${E2E_SHOTS:-$evidence/shots}"
notes="$work/notes.md"
seed() {
  cat > "$1" << 'SEED'
## Alpha
- [ ] alpha one
- [ ] alpha two
- [ ] alpha three

## Beta
- [ ] beta one
SEED
}
seed "$notes"
# The + picker remembers its last folder and the size of its path sheet in this app's defaults, so the settings go
# back exactly as they were after the run.
memo_settings_save "$work/settings.plist" || exit 1
front_app="$(lsappinfo info -only bundleID "$(lsappinfo front)" | cut -d'"' -f4)"
# The input source first: if it cannot be kept the run stops before a copy of the clipboard exists.
"$helper" snapshot-input-source "$work/input-source.txt"
"$helper" snapshot-clipboard "$work/clipboard.plist"

# MEMO starts through LaunchServices, as it does for the owner, and the run stops unless it holds its own grant.
launch() {
  memo_launch "$notes" "$work/memo.log"
  memo_require_own_trust
}
stop() {
  memo_stop
}
# A throwaway Chrome showing `$1`, driven over CDP on $cdp_port. Sets $chrome_pid once the page answers.
cdp_port=9339
start_chrome() {
  open -na "Google Chrome" --args --user-data-dir="$work/chrome" --remote-debugging-port=$cdp_port --no-first-run \
    --no-default-browser-check --disable-features=Translate --window-position=0,40 --window-size=720,640 --new-window \
    "file://$1"
  chrome_pid=""
  for _ in $(seq 1 50); do
    chrome_pid="$(pgrep -f -- "Google Chrome --user-data-dir=$work/chrome" | head -1 || true)"
    [[ -n "$chrome_pid" ]] && node "$root/tests/probes/cdp.mjs" $cdp_port eval "$(basename "$1")" 1 > /dev/null 2>&1 && break
    sleep 0.2
  done
}
cleanup() {
  local code=$?
  # A notes folder MEMO cannot write makes it keep an unsaved copy on the owner's Desktop when it quits.
  [[ -d "$work/menu" ]] && chmod u+w "$work/menu"
  stop
  pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
  [[ -n "${gemini:-}" ]] && { kill "$gemini" 2> /dev/null || true; }
  security delete-generic-password -s "$keychain_service" -a api-key > /dev/null 2>&1 || true
  if security find-generic-password -s "$keychain_service" > /dev/null 2>&1; then
    echo "The keychain item $keychain_service was not deleted; run: security delete-generic-password -s $keychain_service" >&2
    code=1
  fi
  memo_settings_restore "$work/settings.plist" || code=1
  # The snapshot holds the owner's clipboard: removed once it is back, kept and named when it is not.
  if "$helper" restore-clipboard "$work/clipboard.plist"; then
    rm -f "$work/clipboard.plist"
  else
    echo "The clipboard was not put back; its snapshot is $work/clipboard.plist" >&2
    code=1
  fi
  # A run stopped while it typed through the ABC layout would leave that layout selected.
  "$helper" restore-input-source "$work/input-source.txt" || code=1
  [[ -n "$front_app" ]] && open -b "$front_app"
  rsync -a --prune-empty-dirs --exclude='chrome/' --include='*/' --include='*.md' --include='attachments/***' \
    --include='memo.log' --exclude='*' "$work/" "$evidence/" || code=1
  echo "evidence: $evidence"
  if [[ $code -eq 0 ]]; then rm -rf "$work"; else echo "kept $work for inspection" >&2; fi
  exit "$code"
}
trap cleanup EXIT

status=0
if [[ -z "$only" || "$only" == main ]]; then
  launch
  "$helper" run "$notes" "$memo" || status=$?
  stop
fi
if [[ -z "$only" || "$only" == quit ]]; then
  echo "--- second launch"
  launch
  "$helper" run-quit "$notes" "$memo" || status=$?
  stop
fi

if [[ -z "$only" || "$only" == attach ]]; then
  echo "--- notes file after the second launch"
  cat "$notes"
  echo "--- attachments launch, with a notes file of its own"
  mkdir -p "$work/attach"
  notes="$work/attach/notes.md"
  seed "$notes"
  launch
  "$helper" "${E2E_ATTACH_MODE:-run-attach}" "$notes" "$memo" || status=$?
  stop
  echo "--- attachments folder after the run"
  ls -la "$work/attach/attachments" 2> /dev/null || echo "(none)"
fi

if [[ -z "$only" || "$only" == draw ]]; then
  echo "--- drawing launch, with a notes file of its own"
  mkdir -p "$work/draw"
  notes="$work/draw/notes.md"
  seed "$notes"
  launch
  "$helper" run-draw "$notes" "$memo" || status=$?
  stop
  echo "--- attachments folder after the run"
  ls -la "$work/draw/attachments" 2> /dev/null || echo "(none)"
fi

if [[ -z "$only" || "$only" == dragout ]]; then
  echo "--- drag-out launch: a picture card dragged to a page in a throwaway Chrome"
  mkdir -p "$work/dragout"
  notes="$work/dragout/notes.md"
  seed "$notes"
  start_chrome "$root/tests/probes/drop-record.html"
  launch
  E2E_CHROME_PID="$chrome_pid" E2E_CDP_PORT=$cdp_port E2E_ROOT="$root" "$helper" run-dragout "$notes" "$memo" || status=$?
  stop
  # The drags' copies, and the sweep of old ones, stay in the run's folder, never the owner's temporary folder.
  if compgen -G "${MEMO_DRAG_DIR:-/nonexistent}/MEMO-drag-*" > /dev/null; then
    echo "ok: the drag-out's copies are in the run's MEMO_DRAG_DIR"
  else
    echo "FAIL: the drag-out left no copy in the run's MEMO_DRAG_DIR (${MEMO_DRAG_DIR:-unset})"
    status=1
  fi
  pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
  echo "--- attachments folder after the run"
  ls -la "$work/dragout/attachments" 2> /dev/null || echo "(none)"
fi

if [[ "$only" == cardlab ]]; then
  echo "--- card lab: a picture card and a text card dragged onto a drop lab in another process"
  mkdir -p "$work/cardlab"
  notes="$work/cardlab/notes.md"
  seed "$notes"
  swiftc -O "$root/tests/probes/drop-lab.swift" -o "$root/build/drop-lab" 2> /dev/null
  "$root/build/drop-lab" "${E2E_LAB_LOG:-$root/build/cardlab.jsonl}" --min-idle 0 wait:120 > /dev/null 2>&1 &
  lab=$!
  sleep 2
  launch
  E2E_LAB_PID=$lab E2E_LAB_POINT="825,195" "$helper" run-cardlab "$notes" "$memo" || status=$?
  stop
  kill "$lab" 2> /dev/null || true
fi

if [[ -z "$only" || "$only" == trash ]]; then
  echo "--- trash launch: delete every done note from the header button"
  mkdir -p "$work/trash"
  notes="$work/trash/notes.md"
  cat > "$notes" << 'SEED'
## Alpha
- [ ] alpha one
- [x] alpha done
- [ ] alpha three

## Beta
- [x] beta done
- [ ] beta one
SEED
  launch
  "$helper" run-trash "$notes" "$memo" || status=$?
  stop
fi

if [[ "$only" == ask ]]; then
  echo "--- ask launch: the Ask panel against a fake Gemini"
  mkdir -p "$work/ask/gemini"
  notes="$work/ask/notes.md"
  seed "$notes"
  python3 -I "$root/tests/e2e/fake-gemini.py" "$work/ask/gemini" &
  gemini=$!
  for _ in $(seq 1 50); do
    [[ -s "$work/ask/gemini/port" ]] && break
    sleep 0.1
  done
  if [[ ! -s "$work/ask/gemini/port" ]]; then
    echo "FAIL: the fake Gemini did not start" >&2
    exit 1
  fi
  export MEMO_GEMINI_URL="http://127.0.0.1:$(cat "$work/ask/gemini/port")"
  export MEMO_GEMINI_KEY=e2e-key
  launch
  E2E_GEMINI_DIR="$work/ask/gemini" "$helper" run-ask "$notes" "$memo" || status=$?
  stop
  echo "--- ask launch with no key"
  # Blank counts as no key. A space, not an empty value, so the variable surely reaches MEMO and its keychain stays out.
  export MEMO_GEMINI_KEY=" "
  launch
  E2E_GEMINI_DIR="$work/ask/gemini" "$helper" run-ask-nokey "$notes" "$memo" || status=$?
  stop
  echo "--- ask launch with the key saved from Settings, in a keychain item of the run's own"
  unset MEMO_GEMINI_KEY
  export MEMO_GEMINI_KEYCHAIN_SERVICE="$keychain_service"
  launch
  E2E_GEMINI_DIR="$work/ask/gemini" "$helper" run-ask-keychain "$notes" "$memo" || status=$?
  stop
  unset MEMO_GEMINI_URL MEMO_GEMINI_KEYCHAIN_SERVICE
  echo "--- requests the fake Gemini received"
  cat "$work/ask/gemini/requests.jsonl" 2> /dev/null || echo "(none)"
fi

if [[ "$only" == menu ]]; then
  echo "--- menu launch: the status menu, what it opens, a notes file that cannot be saved, the panel hotkey, Quit"
  mkdir -p "$work/menu"
  notes="$work/menu/notes.md"
  seed "$notes"
  launch
  "$helper" run-menu "$notes" "$memo" || status=$?
  # The save steps make this folder read-only. MEMO keeps notes it cannot save on quit in the Desktop instead.
  chmod u+w "$work/menu"
  stop
  # The recorder step changes the panel hotkey, which every later launch needs as it was.
  memo_settings_restore "$work/settings.plist" || status=1
fi

if [[ "$only" == refuse ]]; then
  echo "--- refuse launch: double taps that must not capture, in a throwaway Chrome showing the fixture"
  mkdir -p "$work/refuse"
  notes="$work/refuse/notes.md"
  seed "$notes"
  start_chrome "$root/tests/probes/fixture.html"
  launch
  E2E_CHROME_PID="$chrome_pid" E2E_CDP_PORT=$cdp_port E2E_ROOT="$root" "$helper" run-refuse "$notes" "$memo" || status=$?
  stop
  pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
  # Never capture in and the capture key are set and put back through Settings; this puts back what a failed run left.
  memo_settings_restore "$work/settings.plist" || status=1
fi

if [[ "$only" == dragdemo ]]; then
  echo "--- drag demo, recorded on screen: Google Images in a throwaway Chrome into MEMO, and the card out to a page"
  mkdir -p "$work/dragdemo" "$root/build/dropfix"
  notes="$work/dragdemo/notes.md"
  seed "$notes"
  # The recording page first, then Google Images in a window of its own above it, so the results window is the key
  # window: a drag from a Chrome window that is not key did not start (the first recording, 2026-11-19).
  open -na "Google Chrome" --args --user-data-dir="$work/chrome" --remote-debugging-port=$cdp_port --no-first-run \
    --no-default-browser-check --disable-features=Translate --lang=en-US --window-position=0,620 --window-size=720,250 \
    "file://$root/tests/probes/drop-record.html"
  chrome_pid=""
  for _ in $(seq 1 50); do
    chrome_pid="$(pgrep -f -- "Google Chrome --user-data-dir=$work/chrome" | head -1 || true)"
    [[ -n "$chrome_pid" ]] && node "$root/tests/probes/cdp.mjs" $cdp_port eval drop-record 1 > /dev/null 2>&1 && break
    sleep 0.2
  done
  node "$root/tests/probes/cdp.mjs" $cdp_port newwindow "https://www.google.com/search?q=sunflower&udm=2&hl=en" 0 40 720 570 > /dev/null
  for _ in $(seq 1 50); do
    node "$root/tests/probes/cdp.mjs" $cdp_port eval google "document.images.length > 10" 2> /dev/null | grep -q true && break
    sleep 0.2
  done
  sleep 2
  launch
  rm -f "$root/build/dropfix/drag-demo.mov" # screencapture does not replace a file
  screencapture -x -v -V45 "$root/build/dropfix/drag-demo.mov" &
  recorder=$!
  sleep 1
  E2E_CHROME_PID="$chrome_pid" E2E_CDP_PORT=$cdp_port E2E_ROOT="$root" "$helper" run-dragdemo "$notes" "$memo" || status=$?
  wait "$recorder"
  stop
  pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
fi

echo "--- notes file after the run"
cat "$notes"
if [[ $status -ne 0 ]]; then echo "--- memo log"; cat "$work/memo.log"; fi
exit "$status"
