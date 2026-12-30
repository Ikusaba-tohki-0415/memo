#!/bin/bash
# MEASUREMENT BRANCH ONLY, never merged. Times MEMO's panel, notes file and drawing canvas off screen, on synthetic notes,
# before and after each change. Runs only on a GitHub-hosted macOS runner, one step per call, so one failure leaves the
# rest running:
#
#   run.sh build <variant>    base, card (the collapsed-card change alone), expanded (card and the expanded-card
#                             prototype) or all (the notes-file changes, card and the canvas)
#   run.sh measure <part>     store, cards, expanded, list, canvas or picture, every variant in turn, twice
#   run.sh shots <kind>       card (card twice, then expanded) or canvas (base twice, then all): the same scenes drawn by
#                             the old build twice and the new build once,
#                             compared pixel for pixel. The two old sets show what differs from run to run anyway
#   run.sh selfcheck          MEMO --selfcheck of every variant
#   run.sh summary            one table of the medians and every verdict, to the job summary
#
# The benchmark is added to a temporary copy of the sources, so Sources/ holds nothing of it.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="$root/build/runtime-bench"
work="${RUNNER_TEMP:-/tmp}/runtime-bench"
variants=(base card expanded all)
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || { echo 'run.sh: GitHub-hosted runners only' >&2; exit 2; }
mkdir -p "$out" "$work"

build() {
  local name="$1" tree="$work/$1" patches=()
  case "$name" in
    base) ;;
    card) patches=(long-card) ;;
    expanded) patches=(long-card expanded) ;;
    all) patches=(merge-notes sync serialize long-card canvas) ;;
    *) echo "no variant $name" >&2; exit 2 ;;
  esac
  rm -rf "$tree"
  mkdir -p "$tree"
  cp -R "$root/Package.swift" "$root/Sources" "$tree/"
  for p in ${patches[@]+"${patches[@]}"}; do patch -s -p1 -d "$tree" < "$here/patches/$p.patch"; done
  cp "$here"/{RuntimeBench,CardShots,CanvasShots}.swift "$tree/Sources/Memo/"
  /usr/bin/python3 - "$tree/Sources/Memo/main.swift" << 'PY'
import sys

path = sys.argv[1]
source = open(path).read()
at = "let notesURL = "
assert source.count(at) == 1
entry = """if CommandLine.arguments.contains("--bench") { exit(MainActor.assumeIsolated { RuntimeBench.run() }) }
if CommandLine.arguments.count == 3, ["--card-shots", "--canvas-shots"].contains(CommandLine.arguments[1]) {
  let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
  exit(MainActor.assumeIsolated { CommandLine.arguments[1] == "--card-shots" ? CardShots.run(folder) : CanvasShots.run(folder) })
}

"""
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
      MEMO_NOTES_PATH="$work/none/notes.md" BENCH="$part" /usr/bin/perl -e 'alarm shift; exec @ARGV' 170 "$binary" --bench >> "$log" 2>&1 ||
        { echo "STOPPED $name $part round $round (exit $?)" >> "$log"; rc=1; }
    done
  done
  cat "$log"
  return "$rc"
}

# Runs a variant's binary with a time limit: capped <seconds> <variant> <argument ...>
capped() {
  local seconds="$1" name="$2"
  shift 2
  MEMO_NOTES_PATH="$work/none/notes.md" /usr/bin/perl -e 'alarm shift; exec @ARGV' "$seconds" "$work/$name/.build/release/Memo" "$@"
}

shots() {
  local kind="$1" old=card new=expanded dir="$out/shots-$1" set name pids=() rc=0
  if [[ "$kind" == canvas ]]; then
    old=base
    new=all
  fi
  for name in "$old" "$new"; do
    [[ -x "$work/$name/.build/release/Memo" ]] || { mkdir -p "$dir"; echo "NOT RUN $kind pictures: $name did not build" | tee "$dir/verdict.txt"; return 1; }
  done
  mkdir -p "$dir"
  # Every scene but the times, which need the machine to themselves and come last.
  export SHOTS=short,long,code,quote,nested,empty-items,draws-nothing,emphasis,italic-edge,paragraph,done,selected,expanded,search,attachments,changes,huge,expanded-numbered,expanded-numbered-end,expanded-nested,expanded-items,expanded-mixed
  for set in before again after; do
    name=$old
    [[ "$set" == after ]] && name=$new
    mkdir -p "$dir/$set"
    capped 780 "$name" "--$kind-shots" "$dir/$set" > "$dir/$set.log" 2>&1 & pids+=($!)
  done
  local at=0
  for set in before again after; do
    wait "${pids[$at]}" || { echo "STOPPED $kind shots $set (exit $?)" | tee -a "$dir/$set.log"; rc=1; }
    at=$((at + 1))
    echo "$set: $(find "$dir/$set" -name '*.png' | wc -l | tr -d ' ') pictures. $(tail -1 "$dir/$set.log")"
  done
  for set in again after; do
    /usr/bin/python3 "$here/compare.py" "$dir/before" "$dir/$set" > "$dir/compare-$set.txt" 2>&1 && echo "SAME $kind before/$set" || {
      echo "DIFFERENT $kind before/$set"
      rc=1
    }
    tail -40 "$dir/compare-$set.txt"
  done | tee "$dir/verdict.txt"
  ! grep -q '^DIFFERENT .*after' "$dir/verdict.txt" || rc=1
  # Only pictures that differ are worth keeping.
  /usr/bin/python3 - "$dir" << 'PY'
import pathlib, sys

root = pathlib.Path(sys.argv[1])
said = "".join(f.read_text(errors="replace") for f in root.glob("compare-*.txt"))
for picture in root.glob("*/*.png"):
    if picture.name not in said and not picture.name.startswith(("long-light-1x", "expanded-nested-light-2x", "canvas-200-sheet-1x")):
        picture.unlink()
PY
  return "$rc"
}

selfcheck() {
  local name rc=0
  for name in "${variants[@]}"; do
    [[ -x "$work/$name/.build/release/Memo" ]] || { echo "selfcheck $name: NOT RUN, it did not build" | tee -a "$out/selfcheck.verdict"; rc=1; continue; }
    capped 240 "$name" --selfcheck > "$out/selfcheck-$name.log" 2>&1 || rc=1
    echo "selfcheck $name: $(grep -E 'checks passed|failed,' "$out/selfcheck-$name.log" | tail -1)" | tee -a "$out/selfcheck.verdict"
    grep '^FAIL' "$out/selfcheck-$name.log" || true
  done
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
print("| Case | Size | " + " | ".join(variants) + " | base / card | card / expanded | base / all |")
print("| --- | --- |" + " ---: |" * (len(variants) + 3))
for (case, size), by in rows.items():
    best = {v: min(m for m, _ in by[v]) for v in variants if v in by}
    ratio = lambda v, old="base": f"{best[old] / best[v]:.1f}x" if old in best and best.get(v) else "-"
    print(f"| {case} | {size} | " + " | ".join(f"{best[v]:.2f}" if v in best else "-" for v in variants) + f" | {ratio('card')} | {ratio('expanded', 'card')} | {ratio('all')} |")
print("\n" + "\n".join(notes))
for verdict in sorted(out.glob("shots-*/verdict.txt")) + sorted(out.glob("*.verdict")):
    print("\n".join("- " + line for line in verdict.read_text().splitlines() if line.startswith(("SAME", "DIFFERENT", "NOT RUN", "selfcheck"))))
for log in sorted(out.glob("shots-*/*/recorded*.txt")):
    print("\n".join(f"- {log.parent.name}: " + " ".join(line.split("\t")) for line in log.read_text().splitlines() if line.startswith("time")))
PY
  cat "$out/summary.md"
}

case "${1:-}" in
  build | measure | shots) "$1" "${2:?}" ;;
  selfcheck | summary) "$1" ;;
  *) echo 'usage: run.sh build <variant> | measure <part> | shots <kind> | selfcheck | summary' >&2; exit 2 ;;
esac
