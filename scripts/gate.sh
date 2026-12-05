#!/bin/bash
# The one verification gate. The PR check in CI, the pre-push hook and a run by hand all call this file, and the list
# of checks lives here and nowhere else.
#
#   scripts/gate.sh [local]      what the pre-push hook runs: presubmit plus memo-check under TSan
#   scripts/gate.sh presubmit    what every PR must pass in CI: cheap, deterministic, no screen, never starts MEMO
#   scripts/gate.sh screen       the checks that need a screen; started by hand, only on a GitHub-hosted runner
#   scripts/gate.sh integrity    only the check that compares a PR with its merge target (needs GATE_BASE)
#   scripts/gate.sh report       a table of what a PR does to check code, for the owner; never fails (needs GATE_BASE)
#   scripts/gate.sh list         the checks of each mode
#
# GitHub Actions runs only presubmit on a PR: the screen checks take about 25 macOS minutes a run, and TSan doubled a
# PR's macOS time without finding anything, so it runs before each push instead.
#
# GATE_ROOT is the tree to check (default: the checkout holding this file). In a PR, CI runs the merge target's copy of
# this file against the PR's merge commit, so a PR that edits this file is still checked by the copy it would replace.
# GATE_BASE, a commit in that tree, turns on the checks that compare the tree with its merge target.
set -uo pipefail

root="$(cd "${GATE_ROOT:-$(dirname "$0")/..}" && pwd)"
mode="${1:-local}"
logs="$root/build/gate/$mode"
entry_hash="$(shasum -a 256 "$0" | cut -c1-16)"

# The gate's own definition: this file, the actionlint runner it calls, the hooks and everything under .github. A PR
# that changes any of it is stopped and needs the owner. No script can tell a weakened check from one rewritten for new
# behaviour, so changes to checks are left to the owner's review.
definition_paths=(scripts/gate.sh scripts/actionlint.sh .githooks .github)
presubmit=(definition-unchanged actionlint build memo-check)
before_push=("${presubmit[@]}" memo-check-tsan)
screen=(runner-build no-grant-guidance runner-grant verify-on-screen retina-screen dark-fullscreen-draw)

definition() { git -C "$root" ls-tree -r "$1" -- "${definition_paths[@]}"; }

check_definition-unchanged() {
  local changed
  changed="$(diff <(definition "$GATE_BASE") <(definition HEAD))" && return 0
  echo "This change edits the gate's own definition (${definition_paths[*]}):"
  echo "$changed"
  echo "The gate that checks a PR comes from its merge target, so a PR cannot loosen it. The owner merges such a PR."
  return 1
}

# The owner reviews check changes, so CI writes this table to the job summary. Per check file: the assertion lines
# removed and added (whitespace ignored, comment-only lines dropped), and added lines that can end a run early or clear
# its failures. A file is listed only when one of these is non-empty or it was deleted.
check_code=(Sources/memo-check Sources/Memo/SelfCheck.swift Sources/Memo/AttachInterleavings.swift tests/e2e
  'scripts/check-*.sh')
report() {
  local assert='(^|[^A-Za-z_.])(check|expect[A-Za-z]*|require|fail)\(' hides='exit\(0\)|exit 0|failures\.removeAll|check\(true'
  local f diff removed added hidden rows=()
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    diff="$(git -C "$root" diff -w -U0 "$GATE_BASE" HEAD -- "$f" | grep -vE '^(\+\+\+|---) |^[-+][[:space:]]*(//|#)')"
    removed="$(grep -E '^-' <<< "$diff" | grep -cE "$assert")"
    added="$(grep -E '^\+' <<< "$diff" | grep -cE "$assert")"
    hidden="$(grep -E '^\+' <<< "$diff" | grep -E "$hides" | cut -c2- | sed -E 's/^[[:space:]]+//; s/\|/\\|/g' | paste -sd ';' -)"
    git -C "$root" cat-file -e "HEAD:$f" 2> /dev/null || hidden="file deleted${hidden:+; $hidden}"
    ((removed + added)) || [[ -n "$hidden" ]] || continue
    rows+=("| \`$f\` | $removed | $added | ${hidden:+\`$hidden\`} |")
  done <<< "$(git -C "$root" diff --name-only "$GATE_BASE" HEAD -- "${check_code[@]/#/:(glob)}")"
  echo "### Check code"
  if ((${#rows[@]} == 0)); then
    echo "No assertion added, removed or disarmed."
    return
  fi
  echo "| File | Assertions removed | Assertions added | Added lines that can hide a failure |"
  echo "| --- | --- | --- | --- |"
  printf '%s\n' "${rows[@]}"
}

check_actionlint() { "$root/scripts/actionlint.sh" -no-color -shellcheck= -pyflakes=; }
check_build() { swift build --package-path "$root" -Xswiftc -warnings-as-errors; }
check_memo-check() { swift build --package-path "$root" --product memo-check && "$root/.build/debug/memo-check"; }
check_memo-check-tsan() {
  swift build --package-path "$root" --product memo-check --sanitize=thread --scratch-path "$root/.build/tsan" &&
    TSAN_OPTIONS="halt_on_error=1" "$root/.build/tsan/debug/memo-check"
}

on_hosted_runner() { [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; }
check_runner-build() { "$root/scripts/ci-runner-setup.sh" build; }
# Before MEMO has a grant: it must say it needs Accessibility, and not promise both Shifts without it (2026-11-18).
check_no-grant-guidance() { "$root/tests/probes/runner/onboarding-check.sh" "$root/build/verify/no-grant" "$root/build/runner-bin/probe"; }
check_runner-grant() { "$root/scripts/ci-runner-setup.sh" grant; }
check_verify-on-screen() { "$root/tests/e2e/verify-on-screen.sh"; }
check_retina-screen() { "$root/scripts/check-retina-screen.sh" "$root/build/verify/retina"; }
# Last, since it leaves the runner dark with a full-screen TextEdit.
check_dark-fullscreen-draw() { "$root/tests/probes/runner/dark-fullscreen.sh" "$root/build/verify/dark" "$root/build/runner-bin"; }

case "$mode" in
  local) checks=("${before_push[@]}") ;;
  presubmit) checks=("${presubmit[@]}") ;;
  screen) checks=("${screen[@]}") ;;
  integrity) checks=(definition-unchanged) ;;
  report) checks=() ;;
  list)
    echo "local:     ${before_push[*]}"
    echo "presubmit: ${presubmit[*]}"
    echo "screen:    ${screen[*]}"
    exit 0
    ;;
  *)
    echo "usage: scripts/gate.sh [local|presubmit|screen|integrity|report|list]" >&2
    exit 2
    ;;
esac

if [[ "$mode" == screen ]] && ! on_hosted_runner; then
  echo "gate: screen starts MEMO and takes over the screen; it runs only on a GitHub-hosted runner." >&2
  exit 2
fi
if [[ "$mode" == integrity || "$mode" == report ]] && [[ -z "${GATE_BASE:-}" ]]; then
  echo "gate: $mode needs GATE_BASE, the merge target's commit." >&2
  exit 2
fi

# A comparison with a tree git cannot read would find no difference and pass, so stop first.
if ! git -C "$root" rev-parse --verify -q HEAD > /dev/null; then
  echo "gate: $root is not a git checkout; set GATE_ROOT to the tree to check." >&2
  exit 2
fi
if [[ -n "${GATE_BASE:-}" ]] && ! git -C "$root" rev-parse --verify -q "$GATE_BASE^{commit}" > /dev/null; then
  echo "gate: GATE_BASE $GATE_BASE is not a commit in $root." >&2
  exit 2
fi

if [[ "$mode" == report ]]; then
  report
  exit 0
fi
mkdir -p "$logs"
echo "gate: entry sha256 $entry_hash, mode $mode, tree $(git -C "$root" rev-parse HEAD), base ${GATE_BASE:-none}"
failed=()
for name in "${checks[@]}"; do
  if [[ "$name" == definition-unchanged && -z "${GATE_BASE:-}" ]]; then
    echo "SKIP $name (no merge target; runs in a PR)"
    continue
  fi
  start=$SECONDS
  if "check_$name" > "$logs/$name.txt" 2>&1; then
    echo "PASS $name ($((SECONDS - start)) s)"
  else
    echo "FAIL $name ($((SECONDS - start)) s), last lines of $logs/$name.txt:"
    tail -25 "$logs/$name.txt" | sed 's/^/  /'
    failed+=("$name")
  fi
done
if ((${#failed[@]})); then
  echo "gate: FAILED ${failed[*]} (entry sha256 $entry_hash)"
  exit 1
fi
echo "gate: passed (entry sha256 $entry_hash)"
