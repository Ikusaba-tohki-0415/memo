#!/bin/bash
# The second e2e.com trial on a GitHub-hosted runner: whether the rewritten delete-done test catches its defects where the
# repository's own on-screen test does, and whether all three e2e tests pass ten times in a row on the healthy app. This
# branch is for the trial only.
#
#   tests/e2e-trial/run.sh defects        build one MEMO.app per patch in tests/e2e-trial/defects, beside the healthy one
#   tests/e2e-trial/run.sh install        install e2e from the lock file and check its permissions
#   tests/e2e-trial/run.sh check VARIANT  run both tests on one build: healthy, delete-done-none or delete-done-partial
#   tests/e2e-trial/run.sh verdict        write the table; exit 0 only when both defects are caught and nothing flaked
set -uo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
  echo "e2e-trial: it deletes the notes in the home folder, so it runs only on a GitHub-hosted runner" >&2
  exit 2
fi
trial="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$trial/../.." && pwd)"
builds="$root/build/variants"
out="$root/build/e2e-trial"
app="$root/build/MEMO.app"
mkdir -p "$builds" "$out"
export E2E_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1

keep_build() { mkdir -p "$builds/$1" && rm -rf "$builds/$1/MEMO.app" && ditto "$app" "$builds/$1/MEMO.app"; }

build_defects() {
  local failed=0 patch name
  keep_build healthy || return 1
  for patch in "$trial"/defects/*.patch; do
    name="$(basename "$patch" .patch)"
    git -C "$root" apply "$patch" || { echo "FAIL $name: the patch does not apply"; failed=1; continue; }
    if "$root/scripts/bundle.sh" > "$out/build-$name.txt" 2>&1 && keep_build "$name"; then
      echo "PASS built $name"
    else
      echo "FAIL $name did not build"; tail -20 "$out/build-$name.txt"
      failed=1
    fi
    git -C "$root" apply -R "$patch" || return 1
  done
  return "$failed"
}

e2e() { (cd "$trial" && npx --no-install e2e "$@"); }

install() {
  local start=$SECONDS
  (cd "$trial" && npm ci --ignore-scripts --no-audit --no-fund && npm audit signatures) || return 1
  echo "0 $((SECONDS - start))" > "$out/healthy-install.exit"
  e2e doctor --target mac 2>&1 | tee "$out/doctor.txt"
  return "${PIPESTATUS[0]}"
}

# The repository's test is run by scenario, since that is how it can be chosen.
original() {
  local variant="$1" scenario="$2" start=$SECONDS code=0
  E2E_ONLY="$scenario" "$root/tests/e2e/e2e-panel.sh" > "$out/$variant-original-$scenario.txt" 2>&1 || code=$?
  echo "$code $((SECONDS - start))" > "$out/$variant-original-$scenario.exit"
  echo "original $scenario on $variant: exit $code, $((SECONDS - start)) s"
  pkill -x MEMO && sleep 1
  return 0
}

check() {
  local variant="$1" code=0 start repeat=3
  case "$variant" in
    healthy) repeat=10 ;;
    delete-done-none | delete-done-partial) ;;
    *) echo "e2e-trial: unknown build $variant" >&2; return 2 ;;
  esac
  [[ -d "$builds/$variant/MEMO.app" ]] || { echo "NOT RUN: there is no $variant build"; return 1; }
  pkill -x MEMO && sleep 1
  rm -rf "$app" && ditto "$builds/$variant/MEMO.app" "$app" || return 1

  # e2e first: it is short, and a step cut off by its time limit then still leaves the result this trial is about.
  start=$SECONDS
  e2e run --target mac --repeat-each "$repeat" --reporter list --output "out/$variant" > "$out/$variant-e2e.txt" 2>&1 || code=$?
  echo "$code $((SECONDS - start))" > "$out/$variant-e2e.exit"
  echo "e2e on $variant: exit $code, $((SECONDS - start)) s"
  tail -40 "$out/$variant-e2e.txt"
  screencapture -x "$out/$variant-after-e2e.png" || true
  pkill -x MEMO && sleep 1

  # The original starts only with a regular app in front to hand the focus back to.
  open -b com.apple.finder && sleep 2
  original "$variant" trash
  screencapture -x "$out/$variant-after-original.png" || true
}

case "${1:-}" in
  defects) build_defects ;;
  install) install ;;
  check) check "${2:-}" ;;
  verdict) node "$trial/verdict.mjs" "$trial/out" "$out" ;;
  *) sed -n '5,8s/^#  *//p' "$0" >&2; exit 2 ;;
esac
