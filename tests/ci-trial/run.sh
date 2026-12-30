#!/bin/bash
# TRIAL ONLY: times the presubmit gate with each CI speed-up on one GitHub-hosted Mac, into build/ci-trial.
#
#   run.sh prepare       note the machine; make one tree per variant, shaped like a PR's merge commit
#   run.sh stamp NAME    note the time, to measure the steps around it
#   run.sh fill          compile the SDK modules as swift-modules.yml does, and time it
#   run.sh keep SOURCE   keep the modules folder as it is now for the runs that start with it
#   run.sh measure PLAN  run the gate over and over: "full" (every variant) or "short" (a new Mac, modules restored)
#
# A variant's tree is its merge target plus an empty commit, so the gate it runs is the merge target's own, as in CI.
set -uo pipefail
if [[ "${GITHUB_ACTIONS:-}" != true || "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
  echo "ci-trial: it empties caches; only on a GitHub-hosted runner" >&2
  exit 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/build/ci-trial"
work="${RUNNER_TEMP:?}/ci-trial"
modules="$HOME/Library/Caches/memo-swift-modules"
mkdir -p "$out/logs" "$work"

now() { perl -MTime::HiRes=time -e 'printf "%.2f\n", time'; }
since() { perl -e 'printf "%.1f\n", $ARGV[1] - $ARGV[0]' "$1" "$(now)"; }
files_in() { find "$1" -type f 2> /dev/null | wc -l | tr -d ' '; }
mb_of() { du -sk "$1" 2> /dev/null | awk '{ printf "%.0f", $1 / 1024 }'; }

# What a new runner does not have: this package's modules, SwiftPM's manifests, clang's own cache. Then the disk cache.
empty_caches() {
  rm -rf "$modules" "$HOME/Library/Caches/org.swift.swiftpm" "$HOME/.cache/clang" "$(getconf DARWIN_USER_CACHE_DIR)clang"
  sudo purge
}

# The variants: which patches the merge target already has.
patches_of() {
  case "$1" in
    base) ;;
    once | parallel | t01) echo "$1" ;;
    all) echo "once parallel t01" ;;
  esac
}

prepare() {
  {
    echo "date $(date -u +%FT%TZ)"
    echo "image ${ImageOS:-?} ${ImageVersion:-?}"
    sw_vers
    echo "cpu $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cores ($(sysctl -n hw.physicalcpu) physical)"
    echo "memory $(($(sysctl -n hw.memsize) / 1073741824)) GB"
    xcodebuild -version
    swift --version 2>&1
    echo "sdk header $(stat -f '%Sm' "$(xcrun --show-sdk-path)/usr/include/stdio.h")"
  } > "$out/machine.txt" 2>&1
  cat "$out/machine.txt"

  local origin variant patch failed=0
  origin="$(git -C "$root" remote get-url origin)"
  export GIT_AUTHOR_NAME=trial GIT_AUTHOR_EMAIL=trial@invalid GIT_COMMITTER_NAME=trial GIT_COMMITTER_EMAIL=trial@invalid
  git -C "$root" worktree add -q --detach "$work/make" HEAD^1 || exit 1
  for variant in base once parallel t01 all; do
    git -C "$work/make" checkout -q --detach "$(git -C "$root" rev-parse HEAD^1)"
    for patch in $(patches_of "$variant"); do
      git -C "$work/make" apply "$here/$patch.patch" || { echo "$patch.patch does not apply to $variant"; failed=1; }
    done
    git -C "$work/make" add -A
    git -C "$work/make" commit -q --allow-empty -m "$variant"
    git -C "$work/make" commit -q --allow-empty -m "a PR into $variant"
    git -C "$root" branch -f "trial/$variant" "$(git -C "$work/make" rev-parse HEAD)"
    git clone -q --depth 2 --branch "trial/$variant" "file://$root" "$work/$variant" || failed=1
    # Without a GitHub origin memo-check leaves one check out.
    git -C "$work/$variant" remote set-url origin "$origin"
  done
  return $failed
}

fill() {
  empty_caches
  local start
  start="$(now)"
  (cd "$root" && swift build -Xswiftc -warnings-as-errors) > "$out/logs/fill.txt" 2>&1
  local code=$?
  printf 'fill\t%s\texit %s\t%s files\t%s MB\n' "$(since "$start")" "$code" "$(files_in "$modules")" "$(mb_of "$modules")" | tee -a "$out/modules.tsv"
  return $code
}

keep() {
  [[ -d "$modules" ]] || { echo "no modules folder to keep"; return 1; }
  rm -rf "$work/modules"
  cp -Rp "$modules" "$work/modules" && echo "$1" > "$work/modules-source"
  printf 'keep\t-\t%s\t%s files\t%s MB\n' "$1" "$(files_in "$modules")" "$(mb_of "$modules")" | tee -a "$out/modules.tsv"
}

# One gate run. A failure is written down and the next run starts.
run() {
  local round="$1" name="$2" tree="$3" want="$4"
  local dir="$work/$tree" log="$out/logs/$round-$name.txt" source=empty start code total
  rm -rf "$dir/.build" "$dir/build"
  empty_caches
  if [[ "$want" == restored ]]; then
    source="$(cat "$work/modules-source" 2> /dev/null || echo missing)"
    cp -Rp "$work/modules" "$modules" || source=missing
  fi
  local before load
  before="$(files_in "$modules")"
  load="$(sysctl -n vm.loadavg | tr -d '{}')"
  git -C "$dir" show HEAD^1:scripts/gate.sh > "$work/gate.sh"
  start="$(now)"
  GATE_ROOT="$dir" GATE_BASE=HEAD^1 bash "$work/gate.sh" presubmit > "$log" 2>&1
  code=$?
  total="$(since "$start")"
  local gate="$dir/build/gate/presubmit"
  cp "$gate/build.txt" "$out/logs/$round-$name.build.txt"
  cp "$gate/memo-check.txt" "$out/logs/$round-$name.memo-check.txt"
  seconds() { sed -nE "s/^(PASS|FAIL) $1 \(([0-9]+) s\).*/\2/p" "$log"; }
  complete() { sed -nE 's/.*[Cc]omplete! \(([0-9.]+)s\).*/\1/p' "$gate/$1.txt" | tail -1; }
  local row value
  row="$round $name $source $code $total $(seconds build)"
  # shellcheck disable=SC2046
  for value in "$(complete build)" "$(seconds memo-check)" "$(complete memo-check)" \
    "$(sed -nE 's/^memo-check: ([0-9]+ failed, )?([0-9]+) (checks )?passed$/\2/p' "$gate/memo-check.txt" | tail -1)" \
    "$(sed -nE 's/^(PASS|FAIL|SKIP) ([a-z-]+).*/\1:\2/p' "$log" | paste -sd , -)" \
    "$before" "$(files_in "$modules")" "$(echo $load | cut -d' ' -f1)"; do
    row="$row ${value:--}"
  done
  echo "$row" | tr ' ' '\t' | tee -a "$out/runs.tsv"
}

measure() {
  local limit=$((34 * 60)) plan round name tree want need
  printf 'round\tvariant\tmodules\texit\ttotal_s\tbuild_s\tbuild_complete_s\tmemo_check_s\trebuild_complete_s\tchecks\tresults\tmodule_files_before\tmodule_files_after\tload\n' > "$out/runs.tsv"
  # round, variant, tree, modules, and whether the verdict needs it. The second round runs backwards, so a Mac that
  # slows down or warms up counts the same for every variant. Runs marked "extra" start only while there is time.
  if [[ "$1" == short ]]; then
    plan="1 all all restored need
1 base base empty need
1 cache base restored need
2 cache base restored need
2 base base empty need
2 all all restored need"
  else
    plan="1 base base empty need
1 cache base restored need
1 once once empty need
1 parallel parallel empty need
1 t01 t01 empty need
1 all all restored need
2 all all restored need
2 t01 t01 empty need
2 parallel parallel empty need
2 once once empty need
2 cache base restored need
2 base base empty need
3 all-but-cache all empty extra
3 all all restored extra
4 all-but-cache all empty extra
3 base base empty extra
3 cache base restored extra"
  fi
  echo "$plan" > "$out/plan.txt"
  while read -r round name tree want need; do
    # An extra run needs about 4 minutes on a slow Mac.
    if ((SECONDS > limit)) || { [[ "$need" == extra ]] && ((SECONDS > limit - 240)); }; then
      echo "no time left for $round-$name ($need)" | tee -a "$out/not-run.txt"
      continue
    fi
    run "$round" "$name" "$tree" "$want" < /dev/null
  done <<< "$plan"
}

case "${1:-}" in
  prepare) prepare ;;
  stamp) printf '%s\t%s\n' "${2:?}" "$(now)" | tee -a "$out/stamps.tsv" ;;
  fill) fill ;;
  keep) keep "${2:?}" ;;
  measure) measure "${2:?}" ;;
  *) echo "usage: tests/ci-trial/run.sh prepare|stamp NAME|fill|keep SOURCE|measure full|short" >&2; exit 2 ;;
esac
