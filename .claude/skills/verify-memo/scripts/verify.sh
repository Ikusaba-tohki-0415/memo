#!/bin/bash
# Starts, checks, drives and stops one throwaway MEMO for verification, keeping its proof in an evidence folder.
#
#   verify.sh launch [APP]      quit the owner's MEMO (reopened by stop), keep settings and clipboard, seed a notes
#                               folder, start APP (default build/MEMO.app, rebuilt when stale) through LaunchServices,
#                               and wait until it holds its own Accessibility grant and answers accessibility
#   verify.sh doctor            read only: is the running instance this run's, granted, alone and answering?
#                               With no run active, runs scripts/doctor.sh instead.
#   verify.sh drive CMD ...     one memo-drive command (memo-drive.swift), logged to the evidence folder's drive.log
#   verify.sh stop              copy the final notes and log into the evidence, stop only this run's MEMO, put the
#                               settings and clipboard back, reopen the owner's MEMO, remove the scratch folder
#   verify.sh evidence          print the evidence folder of the current (or last) run
#   verify.sh launch --drag-fixtures [APP]
#                               launch on the drag bench's notes (drag-fixtures.swift) instead of the four-card seed
#   verify.sh launch --drag-board [APP]
#                               the same with a board the size of a real one: 80 notes, 50 of them screenshots
#   verify.sh drag-bench [OPTION ...]
#                               timed card drags onto a page in a throwaway Chrome, from MEMO and from a control
#                               source, with MEMO's signposts and a table (features/drag-bench.md)
#   verify.sh mouselog FILE     record your own left-button drags as JSONL until Control-C, for --mouselog
#
# Scratch state lives in build/verify-memo/run/ and goes away at stop. Evidence lives in
# build/verify-memo/evidence/<run id>/ and is never removed by this script; build/verify-memo/last points at it.
set -uo pipefail

skill="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$skill/../../.." && pwd)"
base="$root/build/verify-memo"
run="$base/run"
drive_src="$skill/scripts/memo-drive.swift"
drive_bin="$base/memo-drive"
bench_src="$skill/scripts/drag-bench.swift"
bench_bin="$base/drag-bench"
bench_port=9346
# shellcheck source=../../../../scripts/launch-memo.sh
source "$root/scripts/launch-memo.sh"
# A verification run is about the app's own grant, never one borrowed from the terminal (launch-memo.sh).
unset MEMO_E2E_BORROW_GRANT

say() { printf '%s\n' "$*"; }
fail() {
  say "FAIL: $*" >&2
  return 1
}

build_driver() {
  mkdir -p "$base"
  if [[ ! -x "$drive_bin" || "$drive_src" -nt "$drive_bin" ]]; then
    swiftc -O "$drive_src" -o "$drive_bin" || fail "memo-drive.swift did not build"
  fi
}

# The drag bench's notes, made once by drag-fixtures.swift with MemoCore's own parser, and again when either changes:
# drag-fixtures/ (five notes) and drag-board/ (80 notes, --board).
build_drag_fixtures() {
  local src="$skill/scripts/drag-fixtures.swift" bin="$base/make-drag-fixtures" name="$1"
  local out="$base/$name"
  mkdir -p "$base"
  if [[ ! -x "$bin" || "$src" -nt "$bin" || -n "$(find "$root/Sources/MemoCore" -name '*.swift' -newer "$bin" | head -1)" ]]; then
    swiftc -O -swift-version 6 -parse-as-library "$root"/Sources/MemoCore/*.swift "$src" -o "$bin" || { fail "drag-fixtures.swift did not build"; return 1; }
    rm -rf "$base/drag-fixtures" "$base/drag-board"
  fi
  [[ -f "$out/cases.json" ]] || "$bin" ${2:+"$2"} "$out" > "$base/$name.log" || { fail "drag-fixtures did not finish; see $base/$name.log"; return 1; }
}

# The run's state, one KEY=value per line in run/state.env.
load_state() {
  [[ -f "$run/state.env" ]] || return 1
  # shellcheck disable=SC1091
  source "$run/state.env"
}
remember() { printf '%s=%q\n' "$1" "$2" >> "$run/state.env"; }

# The MEMO started by this run, checked by pid and by the notes file it was given, so a reused pid is not mistaken
# for it.
ours_running() {
  [[ -n "${MEMO_PID:-}" ]] && kill -0 "$MEMO_PID" 2> /dev/null \
    && ps -wwE -o command= -p "$MEMO_PID" | grep -q -- "MEMO_NOTES_PATH=$MEMO_NOTES"
}

stop_cmd() {
  if ! load_state; then
    say "nothing to stop: no run is active ($run has no state.env)"
    [[ -L "$base/last" ]] && say "last evidence: $(readlink "$base/last")"
    return 0
  fi
  local code=0
  stop_bench_chrome
  mkdir -p "$EVIDENCE/final"
  cp -R "$run/data/." "$EVIDENCE/final/" 2> /dev/null
  rm -f "$EVIDENCE/final/.notes.md.lock"
  [[ -f "$run/memo.log" ]] && cp "$run/memo.log" "$EVIDENCE/memo.log"
  if ours_running; then
    memo="$MEMO_PID"
    memo_stop
    if kill -0 "$MEMO_PID" 2> /dev/null; then
      kill -KILL "$MEMO_PID"
      while kill -0 "$MEMO_PID" 2> /dev/null; do sleep 0.1; done
    fi
    say "stopped MEMO $MEMO_PID"
    # The event log again, now that quitting has written its session.end.
    [[ -d "$run/data/logs" ]] && cp -R "$run/data/logs" "$EVIDENCE/final/"
  elif [[ -n "${MEMO_PID:-}" ]]; then
    say "MEMO $MEMO_PID of this run was not running"
  fi
  if [[ -f "$run/settings.plist" ]]; then
    memo_settings_restore "$run/settings.plist" && say "MEMO's settings are back as they were" || code=1
  fi
  if [[ -f "$run/clipboard.plist" ]]; then
    build_driver && VERIFY_RUN="$run" "$drive_bin" clipboard restore "$run/clipboard.plist" || code=1
  fi
  local app
  while IFS= read -r app; do
    [[ -n "$app" ]] || continue
    memo_open "$app" && say "reopened the owner's MEMO: $app" || code=1
  done < "$run/owner-apps"
  if [[ "$code" == 0 ]]; then
    rm -rf "$run"
  else
    say "kept $run: something above was not put back; its settings.plist and clipboard.plist hold the originals" >&2
  fi
  say "evidence: $EVIDENCE"
  find "$EVIDENCE" -type f | sort | sed "s|^$EVIDENCE/|  |"
  return "$code"
}

launch_cmd() {
  local fixtures="" board=""
  if [[ "${1:-}" == --drag-fixtures ]]; then
    fixtures=drag-fixtures
    shift
  elif [[ "${1:-}" == --drag-board ]]; then
    fixtures=drag-board
    board=--board
    shift
  fi
  local app="${1:-$root/build/MEMO.app}"
  app="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
  if [[ -d "$run" ]]; then
    fail "a run is already active or was not stopped ($run); run verify.sh stop first"
    return 1
  fi
  local exe="$app/Contents/MacOS/MEMO"
  if [[ "$app" == "$root/build/MEMO.app" ]]; then
    local stale=""
    [[ -x "$exe" ]] && stale="$(cd "$root" && find Sources scripts/bundle.sh -newer "$exe" \( -name '*.swift' -o -name bundle.sh \) | head -1)"
    if [[ ! -x "$exe" || -n "$stale" ]]; then
      say "building $app (${stale:+older than }${stale:-missing})"
      "$root/scripts/bundle.sh" > "$base.bundle.log" 2>&1 || { fail "scripts/bundle.sh failed; see $base.bundle.log"; return 1; }
    fi
  fi
  [[ -x "$exe" ]] || { fail "no MEMO at $app"; return 1; }
  build_driver || return 1
  if [[ -n "$fixtures" ]]; then build_drag_fixtures "$fixtures" "$board" || return 1; fi

  # Every MEMO now running: one started with MEMO_NOTES_PATH is another test run and is left alone; the run waits for
  # it. The owner's (no MEMO_NOTES_PATH) is quit, which saves its notes, and reopened at stop.
  local pid owners=()
  for pid in $(pgrep -x MEMO); do
    if ps -wwE -o command= -p "$pid" | grep -q 'MEMO_NOTES_PATH='; then
      fail "another test MEMO (pid $pid) is running; wait for it to end"
      return 1
    fi
    owners+=("$pid")
  done

  local id
  id="$(date +%Y%m%d-%H%M%S)"
  local evidence="$base/evidence/$id"
  mkdir -p "$run/data" "$evidence"
  ln -sfn "$evidence" "$base/last"
  : > "$run/owner-apps"
  : > "$run/state.env"
  remember EVIDENCE "$evidence"
  remember MEMO_APP "$app"
  remember MEMO_NOTES "$run/data/notes.md"
  # A drag's file copies go here, not to the temporary folder the owner's MEMO sweeps too (AttachmentIntake.dragFolder).
  mkdir -p "$run/drag-tmp"
  remember MEMO_DRAG_DIR "$run/drag-tmp"
  [[ -n "$fixtures" ]] && remember DRAG_FIXTURES "$base/$fixtures"

  for pid in ${owners[@]+"${owners[@]}"}; do
    ps -ww -o comm= -p "$pid" | sed 's#/Contents/MacOS/MEMO$##' >> "$run/owner-apps"
    (memo="$pid" memo_stop)
    if kill -0 "$pid" 2> /dev/null; then
      fail "the owner's MEMO ($pid) did not quit; nothing else was changed"
      stop_cmd > /dev/null
      return 1
    fi
    say "quit the owner's MEMO ($pid); stop reopens it"
  done

  memo_settings_save "$run/settings.plist" || { stop_cmd > /dev/null; return 1; }
  VERIFY_RUN="$run" "$drive_bin" clipboard save "$run/clipboard.plist" > /dev/null || { stop_cmd > /dev/null; return 1; }
  if [[ -n "$fixtures" ]]; then
    cp -c -R "$base/$fixtures/notes.md" "$base/$fixtures/attachments" "$run/data/" || { stop_cmd > /dev/null; return 1; }
  else
    "$drive_bin" seed "$run/data" || { stop_cmd > /dev/null; return 1; }
  fi
  cp "$run/data/notes.md" "$evidence/seed-notes.md"

  memo_app="$app"
  if ! MEMO_DRAG_DIR="$run/drag-tmp" memo_launch "$run/data/notes.md" "$run/memo.log"; then
    stop_cmd > /dev/null
    return 1
  fi
  remember MEMO_PID "$memo"
  load_state
  if ! memo_require_own_trust || ! MEMO_PID="$memo" "$drive_bin" ready 10; then
    fail "MEMO $memo is not usable; stopping it and putting everything back"
    stop_cmd
    return 1
  fi
  {
    say "run $id"
    say "app $app ($(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1))"
    say "checkout $(git -C "$root" log -1 --format='%h %s')"
    say "memo pid $memo, notes $run/data/notes.md"
  } > "$evidence/run.txt"
  say "READY: MEMO $memo from $app"
  say "notes: $run/data/notes.md"
  say "evidence: $evidence"
}

doctor_cmd() {
  if ! load_state; then
    say "no run is active; checking whether one can start (scripts/doctor.sh)"
    "$root/scripts/doctor.sh" "${1:-$root/build/MEMO.app}"
    return
  fi
  [[ -n "${MEMO_PID:-}" ]] || { fail "launch did not finish; run verify.sh stop, then launch again"; return 1; }
  local failed=0
  check() {
    if eval "$2"; then say "OK $1"; else say "FAIL $1"; failed=1; fi
  }
  check "this run's MEMO $MEMO_PID runs on $MEMO_NOTES" ours_running
  check "it was started by LaunchServices, so it runs on its own grant" '[[ "$(ps -o ppid= -p "$MEMO_PID" | tr -d " ")" == 1 ]]'
  check "it runs $MEMO_APP" 'ps -ww -o comm= -p "$MEMO_PID" | grep -qF "$MEMO_APP/Contents/MacOS/MEMO"'
  check "its key tap runs under its own grant" 'grep -q "^memo\[$MEMO_PID\] tap created enabled=true" "$run/memo.log"'
  check "no other MEMO is running" '[[ -z "$(pgrep -x MEMO | grep -vx "$MEMO_PID")" ]]'
  check "the build is not older than Sources" '[[ -z "$(cd "$root" && find Sources -name "*.swift" -newer "$MEMO_APP/Contents/MacOS/MEMO" | head -1)" ]]'
  check "secure input is off" '! ioreg -l -w 0 | grep -q "\"kCGSSessionSecureInputPID\"="'
  check "it answers accessibility" 'build_driver && MEMO_PID="$MEMO_PID" "$drive_bin" ready 2 > /dev/null'
  check "the evidence folder exists ($EVIDENCE)" '[[ -d "$EVIDENCE" ]]'
  return "$failed"
}

drive_cmd() {
  load_state || { fail "no run is active; run verify.sh launch first"; return 1; }
  [[ -n "${MEMO_PID:-}" ]] || { fail "launch did not finish; run verify.sh stop, then launch again"; return 1; }
  build_driver || return 1
  local out code
  out="$(MEMO_PID="$MEMO_PID" MEMO_NOTES="$MEMO_NOTES" VERIFY_RUN="$run" VERIFY_EVIDENCE="$EVIDENCE" "$drive_bin" "$@" 2>&1)"
  code=$?
  printf '%s\n' "$out"
  printf '$ drive %s   [%s, exit %s]\n%s\n\n' "$*" "$(date +%H:%M:%S)" "$code" "$out" >> "$EVIDENCE/drive.log"
  return "$code"
}

# The page's throwaway Chrome: its own profile in the run folder and its own CDP port, at X,Y,W,H. Quit by its pid,
# or by its profile folder, never by name: the owner's Chrome has the same name.
start_bench_chrome() {
  local x y w h chrome=""
  IFS=, read -r x y w h <<< "$1"
  # A fresh profile each time, so nothing one run leaves in it reaches the next.
  rm -rf "$run/chrome"
  open -na "Google Chrome" --args --user-data-dir="$run/chrome" --remote-debugging-port=$bench_port --no-first-run \
    --no-default-browser-check --disable-features=Translate --window-position="$x,$y" --window-size="$w,$h" --new-window \
    "file://$root/tests/probes/drop-record.html"
  # Up to 30 s for the page to answer over CDP. The pid is kept as soon as it is known, so a Chrome whose page never
  # answered is still quit by stop_bench_chrome.
  for _ in $(seq 1 150); do
    [[ -n "$chrome" ]] || chrome="$(pgrep -f -- "Google Chrome --user-data-dir=$run/chrome" | head -1 || true)"
    [[ -n "$chrome" ]] && echo "$chrome" > "$run/chrome.pid"
    [[ -n "$chrome" ]] && node "$root/tests/probes/cdp.mjs" $bench_port eval drop-record 1 > /dev/null 2>&1 && {
      echo "$chrome"
      return 0
    }
    sleep 0.2
  done
  return 1
}
stop_bench_chrome() {
  [[ -f "$run/chrome.pid" ]] || return 0
  local pid
  pid="$(cat "$run/chrome.pid")"
  [[ -n "$pid" ]] && kill -TERM "$pid" 2> /dev/null
  for _ in $(seq 1 50); do
    pgrep -f -- "--user-data-dir=$run/chrome" > /dev/null || break
    sleep 0.1
  done
  pkill -f -- "--user-data-dir=$run/chrome" 2> /dev/null || true
  # Chrome keeps its single-instance socket in a folder of the temporary folder and can leave it behind on a quit.
  local socket
  socket="$(readlink "$run/chrome/SingletonSocket" 2> /dev/null)"
  [[ "$socket" == "${TMPDIR%/}"/com.google.Chrome.*/SingletonSocket ]] && rm -rf "$(dirname "$socket")"
  rm -rf "$run/chrome"
  rm -f "$run/chrome.pid"
  say "quit the bench's Chrome $pid"
}

drag_bench_cmd() {
  load_state || { fail "no run is active; run verify.sh launch --drag-fixtures first"; return 1; }
  [[ -n "${DRAG_FIXTURES:-}" && -n "${MEMO_PID:-}" ]] || { fail "this run was not launched with --drag-fixtures or --drag-board"; return 1; }
  mkdir -p "$base"
  if [[ ! -x "$bench_bin" || "$bench_src" -nt "$bench_bin" ]]; then
    swiftc -O "$bench_src" -o "$bench_bin" || { fail "drag-bench.swift did not build"; return 1; }
  fi
  local dir
  dir="$EVIDENCE/bench-$(date +%H%M%S)"
  mkdir -p "$dir"
  # The classes are fixed before any trial: README.md is the recipe as it stood when the run began.
  cp "$skill/features/drag-bench.md" "$dir/README.md"
  # The sweep a drag runs lists its folder, so the run's folder holds as many entries as the temporary folder the
  # owner's MEMO would list; empty files, made once per run.
  local entries
  entries="$(find "$TMPDIR" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
  if [[ ! -f "$run/drag-tmp/.filled" ]]; then
    python3 -c 'import os, sys; d = sys.argv[1]; [open(os.path.join(d, "filler-%05d" % i), "w").close() for i in range(int(sys.argv[2]))]' \
      "$run/drag-tmp" "$entries"
    echo "$entries" > "$run/drag-tmp/.filled"
  fi
  {
    say "commit $(git -C "$root" log -1 --format='%h %s')$( [[ -n "$(git -C "$root" status --porcelain)" ]] && echo ' (with uncommitted changes)')"
    say "app $MEMO_APP, pid $MEMO_PID"
    say "chrome $("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --version 2> /dev/null)"
    say "macOS $(sw_vers -productVersion), $(sysctl -n hw.model)"
    say "temporary folder entries $entries; the run's drag folder holds $(cat "$run/drag-tmp/.filled") fillers"
    say "load before: $(uptime | sed 's/.*load averages*: //')"
    say "options: $*"
  } > "$dir/meta.txt"
  local layout chrome code start
  layout="$(MEMO_PID="$MEMO_PID" "$bench_bin" layout)" || { fail "no layout: $layout"; return 1; }
  chrome="$(start_bench_chrome "$layout")" || { fail "the bench's Chrome did not start, or its page did not answer over CDP"; stop_bench_chrome; return 1; }
  say "page in Chrome $chrome at $layout; evidence $dir"
  start="$(date '+%Y-%m-%d %H:%M:%S')"
  # Signposts live in a memory buffer that a long run outlasts: `log show` after a 45 minute run had lost those of
  # its first 241 trials. `log stream` keeps them as they come; `log show` afterwards fills any it missed.
  local stream
  /usr/bin/log stream --signpost --style ndjson --predicate 'subsystem BEGINSWITH "io.github.ikusaba-tohki-0415.memo"' \
    > "$dir/log-stream.ndjson" 2> "$dir/log-stream.err" &
  stream=$!
  # The stream goes with this shell, also when the run is stopped by hand.
  trap "kill $stream 2> /dev/null" EXIT
  trap "exit 143" INT TERM
  sleep 1
  MEMO_PID="$MEMO_PID" "$bench_bin" run --out "$dir" --fixtures "$DRAG_FIXTURES" --chrome "$chrome" --port $bench_port \
    --repo "$root" --profiles "$skill/scripts/drag-speeds.json" "$@" 2>&1 | tee "$dir/driver.log"
  code=${PIPESTATUS[0]}
  sleep 1
  kill "$stream" 2> /dev/null
  wait "$stream" 2> /dev/null
  trap - EXIT INT TERM
  stop_bench_chrome
  say "load after: $(uptime | sed 's/.*load averages*: //')" >> "$dir/meta.txt"
  sleep 2
  /usr/bin/log show --signpost --style ndjson --start "$start" \
    --predicate 'subsystem BEGINSWITH "io.github.ikusaba-tohki-0415.memo"' > "$dir/log.ndjson" 2> "$dir/log-show.err"
  if [[ -f "$dir/run.json" ]]; then
    python3 "$skill/scripts/drag-bench.py" analyze "$dir" | tee "$dir/table.md"
  else
    say "no trials ran, so there is nothing to analyze"
  fi
  say "bench evidence: $dir"
  return "$code"
}

case "${1:-}" in
  launch) shift; launch_cmd "$@" ;;
  drag-bench) shift; drag_bench_cmd "$@" ;;
  mouselog)
    shift
    mkdir -p "$base"
    [[ -x "$base/mouselog" && ! "$skill/scripts/mouselog.swift" -nt "$base/mouselog" ]] || swiftc -O "$skill/scripts/mouselog.swift" -o "$base/mouselog" || exit 1
    exec "$base/mouselog" "${1:?usage: verify.sh mouselog FILE}"
    ;;
  doctor) shift; doctor_cmd "$@" ;;
  drive) shift; drive_cmd "$@" ;;
  stop) stop_cmd ;;
  evidence) if load_state; then say "$EVIDENCE"; else readlink "$base/last" || fail "no run yet"; fi ;;
  *) sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
