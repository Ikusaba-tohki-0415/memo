# Sourced by the on-screen scripts. Starts MEMO the way the owner does, through LaunchServices, so macOS judges it by
# its own signature and its own Accessibility grant.
#
# A MEMO started as a child of a shell is attributed to the app that owns the shell (Terminal, T3 Code), and borrows
# that app's grant. Every e2e run before 2026-11-18 did that, so the checks passed while the owner's MEMO, started
# from Spotlight, had no grant at all. tccd's log showed it: responsible=com.t3tools.t3code for the e2e runs, and
# "Failed to match existing code requirement" for every launch of the owner's.
#
# MEMO_E2E_BORROW_GRANT=1 starts MEMO as a child instead, with the shell app's grant, for runs that need the key
# tap before the owner has granted this build. Every result of such a run says so and is not a result for the owner's
# setup.
#
# Needs: $memo_app (the .app bundle). Sets: $memo (pid) and $memo_log. Writes MEMO's stdout and stderr to the log
# file given. Refuses while any other MEMO runs.
# Arguments after the log file go to MEMO.

# The pids of every MEMO running now, the owner's own included. A run drives MEMO with synthetic keys that every
# MEMO's key tap sees, so another one would act on them too, on its own notes file.
memo_rivals() { pgrep -x MEMO || true; }

# open with launchd's own environment, as from Spotlight; --env still passes a variable. open hands the caller's
# environment to the app, and an agent's shell carries T3 Code's T3CODE_CLAUDE_CLI marker: when that agent's process
# exited, T3 Code sent SIGKILL to every process started since that carried it, MEMO included (2026-12-09).
memo_open() { env -i /usr/bin/open "$@"; }

memo_launch() {
  local notes="$1" log="$2"
  shift 2
  local exe="$memo_app/Contents/MacOS/MEMO"
  local rivals
  rivals="$(memo_rivals | tr '\n' ' ')"
  if [[ -n "${rivals// /}" ]]; then
    echo "FAIL: another MEMO is running (pid ${rivals% }). Quit it first; this run's keys would reach it too." >&2
    return 1
  fi
  memo_log="$log"
  local before
  before="$(pgrep -f "^$exe" | sort || true)"
  memo_launched_at="$(date '+%Y-%m-%d %H:%M:%S')"
  # The owner's Gemini key is never read: MEMO gets the run's key, a keychain item of the run's own, or no key at all
  # (blank, not empty, so the variable surely reaches it). The Ask e2e also points it at a fake Gemini.
  local vars=(MEMO_NOTES_PATH="$notes")
  if [[ -n "${MEMO_GEMINI_KEYCHAIN_SERVICE+set}" ]]; then
    vars+=(MEMO_GEMINI_KEYCHAIN_SERVICE="$MEMO_GEMINI_KEYCHAIN_SERVICE")
  else
    vars+=(MEMO_GEMINI_KEY="${MEMO_GEMINI_KEY- }")
  fi
  [[ -n "${MEMO_GEMINI_URL+set}" ]] && vars+=(MEMO_GEMINI_URL="$MEMO_GEMINI_URL")
  # A card drag's file copies, and the sweep that removes old ones, go to the run's folder, not the temporary folder
  # the owner's MEMO shares (AttachmentIntake.dragFolder).
  [[ -n "${MEMO_DRAG_DIR+set}" ]] && vars+=(MEMO_DRAG_DIR="$MEMO_DRAG_DIR")
  if [[ "${MEMO_E2E_BORROW_GRANT:-}" == 1 ]]; then
    env "${vars[@]}" "$exe" "$@" >> "$log" 2>&1 &
    memo=$!
    echo "BORROWED GRANT: MEMO $memo runs as a child of this shell, with its app's Accessibility grant" >&2
    return 0
  fi
  local env=() var
  for var in "${vars[@]}"; do env+=(--env "$var"); done
  memo_open -n -g "${env[@]}" --stdout "$log" --stderr "$log" "$memo_app" --args "$@"
  memo=""
  for _ in $(seq 1 50); do
    memo="$(comm -13 <(echo "$before") <(pgrep -f "^$exe" | sort || true) | head -1)"
    [[ -n "$memo" ]] && break
    sleep 0.1
  done
  if [[ -z "$memo" ]]; then
    echo "FAIL: MEMO did not start from $memo_app" >&2
    return 1
  fi
}

# MEMO writes its trust and whether its key tap started to stderr, as `memo[pid] line` (Diagnostics.status), and
# memo_launch sends stderr to the log file. Waits up to 20 s for the tap's line. The unified log is not read: on a CI
# runner it never showed the tap line of 3 of the 25 MEMOs one run started, though their stderr had it (run
# 45847462628, 2026-11-27), and 4 e2e steps failed that way the day before.
# Prints the lines and returns 0 only when the tap is running under MEMO's own grant.
memo_require_own_trust() {
  local lines=""
  for _ in $(seq 1 100); do
    lines="$(grep "^memo\[$memo\] " "$memo_log" 2> /dev/null | sed "s/^memo\[$memo\] //" || true)"
    if grep -q -e 'tap created' -e 'tap create failed' -e 'capture is off' <<< "$lines"; then break; fi
    sleep 0.2
  done
  echo "$lines" | sed 's/^/  memo: /'
  if [[ "${MEMO_E2E_BORROW_GRANT:-}" == 1 ]]; then
    echo "BORROWED GRANT: this run says nothing about MEMO's own grant" >&2
  # The parent tells whether LaunchServices started it, which is what decides whose grant it runs under.
  elif [[ "$(ps -o ppid= -p "$memo" | tr -d ' ')" != 1 ]]; then
    echo "FAIL: MEMO was not started by LaunchServices, so its grant was not what the owner's copy gets" >&2
    return 1
  fi
  if ! grep -q 'tap created enabled=true' <<< "$lines"; then
    echo "FAIL: MEMO has no key tap under its own grant: both Shifts and the Shift double tap cannot work." >&2
    echo "      Grant Accessibility to $memo_app (scripts/check-trust.sh explains how), then run this again." >&2
    return 1
  fi
}

# SIGTERM makes MEMO save before it exits (AppController.flushOnSIGTERM). Waits up to 5 s.
memo_stop() {
  [[ -z "${memo:-}" ]] && return 0
  kill -TERM "$memo" 2> /dev/null || return 0
  for _ in $(seq 1 50); do
    kill -0 "$memo" 2> /dev/null || return 0
    sleep 0.1
  done
  echo "warning: MEMO $memo did not quit within 5 s" >&2
}

# MEMO's settings, kept before a run and put back exactly after it: every key and value as it was, none added. The
# one way scripts change the io.github.ikusaba-tohki-0415.memo domain (memo-check fails a script that changes it any other way).
# `defaults import` merges, so the domain is emptied first; cfprefsd takes a quit MEMO's last writes a moment late.
memo_settings_domain="${MEMO_SETTINGS_DOMAIN:-io.github.ikusaba-tohki-0415.memo}" # another domain only for testing these two
memo_settings_save() {
  # A domain never written exports as an empty plist, so a failed export means the settings could not be read; going on
  # would restore nothing over them at the end.
  defaults export "$memo_settings_domain" "$1" 2> /dev/null || { echo "Could not read MEMO's settings ($memo_settings_domain)" >&2; return 1; }
  plutil -lint -s "$1" || { echo "Could not keep a copy of MEMO's settings in $1" >&2; return 1; }
}
memo_settings_restore() {
  sleep 1
  defaults delete "$memo_settings_domain" 2> /dev/null || true # a domain that was never written has nothing to delete
  defaults import "$memo_settings_domain" "$1"
  if ! defaults export "$memo_settings_domain" - | python3 -c 'import plistlib, sys; sys.exit(plistlib.load(open(sys.argv[1], "rb")) != plistlib.loads(sys.stdin.buffer.read()))' "$1"; then
    echo "MEMO's settings were not put back. Run: defaults delete $memo_settings_domain; defaults import $memo_settings_domain $1" >&2
    return 1
  fi
}
