#!/bin/bash
# MEASUREMENT BRANCH ONLY, never merged. Times MEMO's panel, notes file and drawing canvas off screen, on synthetic notes,
# before and after each change. Runs only on a GitHub-hosted macOS runner, one step per call, so one failure leaves the
# rest running:
#
#   run.sh build <variant>    base, core (the notes-file changes) or card (core plus the collapsed-card prototype)
#   run.sh measure <part>     store, cards, list, canvas or picture, every variant in turn, twice
#   run.sh summary            one table of the medians, to the job summary
#
# The benchmark is added to a temporary copy of the sources, so Sources/ holds nothing of it.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/build/runtime-bench"
work="${RUNNER_TEMP:-/tmp}/runtime-bench"
variants=(base core card)
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || { echo 'run.sh: GitHub-hosted runners only' >&2; exit 2; }
mkdir -p "$out" "$work"

build() {
  local name="$1" tree="$work/$1" patches=()
  case "$name" in
    base) ;;
    core) patches=(merge-notes sync) ;;
    card) patches=(merge-notes sync card) ;;
    *) echo "no variant $name" >&2; exit 2 ;;
  esac
  rm -rf "$tree"
  mkdir -p "$tree"
  cp -R "$root/Package.swift" "$root/Sources" "$tree/"
  for p in ${patches[@]+"${patches[@]}"}; do patch -s -p1 -d "$tree" < "$here/patches/$p.patch"; done
  cp "$here/RuntimeBench.swift" "$tree/Sources/Memo/"
  /usr/bin/python3 - "$tree/Sources/Memo/main.swift" << 'PY'
import sys

path = sys.argv[1]
source = open(path).read()
at = "let notesURL = "
assert source.count(at) == 1
entry = 'if CommandLine.arguments.contains("--bench") { exit(MainActor.assumeIsolated { RuntimeBench.run() }) }\n\n'
open(path, "w").write(source.replace(at, entry + at))
PY
  (cd "$tree" && swift build -c release --product Memo) > "$out/build-$name.txt" 2>&1 || {
    grep -E 'error:' -A4 "$out/build-$name.txt" | head -60
    exit 1
  }
  echo "built $name"
}

measure() {
  local part="$1" log="$out/$1.txt" round name binary rc=0
  {
    sysctl -n machdep.cpu.brand_string hw.ncpu hw.memsize
    sw_vers
    uptime
  } > "$log"
  for round in 1 2; do
    for name in "${variants[@]}"; do
      binary="$work/$name/.build/release/Memo"
      [[ -x "$binary" ]] || { echo "NOT RUN $name: it did not build" | tee -a "$log"; continue; }
      echo "== $name round $round load $(sysctl -n vm.loadavg)" >> "$log"
      # A stopped run keeps the lines it printed.
      MEMO_NOTES_PATH="$work/none/notes.md" BENCH="$part" /usr/bin/perl -e 'alarm shift; exec @ARGV' 150 "$binary" --bench >> "$log" 2>&1 ||
        { echo "STOPPED $name $part round $round (exit $?)" >> "$log"; rc=1; }
    done
  done
  cat "$log"
  return "$rc"
}

summary() {
  /usr/bin/python3 - "$out" "${variants[@]}" << 'PY' | tee "$out/summary.md" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
import pathlib, re, sys

out, variants = pathlib.Path(sys.argv[1]), sys.argv[2:]
rows, notes = {}, []
for log in sorted(out.glob("*.txt")):
    name = None
    for line in log.read_text(errors="replace").splitlines():
        if line.startswith("== "):
            name = line.split()[1]
        elif line.startswith(("STOPPED", "NOT RUN")):
            notes.append(line)
        elif name and (found := re.match(r"(\S+)\t(\S+)\t.*median=([\d.]+)ms.*longestStall=([\d.]+)ms", line)):
            rows.setdefault(found.group(1, 2), {}).setdefault(name, []).append((float(found[3]), float(found[4])))
print("Main-thread ms on a virtual machine, off screen: the lower of two rounds. Compare ratios, not absolute times.\n")
print("| Case | Size | " + " | ".join(variants) + " | base / core | base / card |")
print("| --- | --- |" + " ---: |" * (len(variants) + 2))
for (case, size), by in rows.items():
    best = {v: min(m for m, _ in by[v]) for v in variants if v in by}
    ratio = lambda v: f"{best['base'] / best[v]:.1f}x" if "base" in best and best.get(v) else "-"
    print(f"| {case} | {size} | " + " | ".join(f"{best[v]:.2f}" if v in best else "-" for v in variants) + f" | {ratio('core')} | {ratio('card')} |")
print("\n" + "\n".join(notes))
PY
  cat "$out/summary.md"
}

case "${1:-}" in
  build | measure) "$1" "${2:?}" ;;
  summary) summary ;;
  *) echo 'usage: run.sh build <variant> | measure <part> | summary' >&2; exit 2 ;;
esac
