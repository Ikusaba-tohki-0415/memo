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
    open "$app" && say "reopened the owner's MEMO: $app" || code=1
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
      say "building $app (${stale:+older than $stale}${stale:-missing})"
      "$root/scripts/bundle.sh" > "$base.bundle.log" 2>&1 || { fail "scripts/bundle.sh failed; see $base.bundle.log"; return 1; }
    fi
  fi
  [[ -x "$exe" ]] || { fail "no MEMO at $app"; return 1; }
  build_driver || return 1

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
  "$drive_bin" seed "$run/data" || { stop_cmd > /dev/null; return 1; }
  cp "$run/data/notes.md" "$evidence/seed-notes.md"

  memo_app="$app"
  if ! memo_launch "$run/data/notes.md" "$run/memo.log"; then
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

case "${1:-}" in
  launch) shift; launch_cmd "$@" ;;
  doctor) shift; doctor_cmd "$@" ;;
  drive) shift; drive_cmd "$@" ;;
  stop) stop_cmd ;;
  evidence) if load_state; then say "$EVIDENCE"; else readlink "$base/last" || fail "no run yet"; fi ;;
  *) sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
