#!/bin/bash
# Checks Gate.tla under every configuration beside it with TLC, and prints which invariants hold in each. Needs Java;
# CI runs it on a Linux runner (the owner's Mac has no Java, and none is installed for this).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
jar="${TLA2TOOLS:-$here/.tla2tools-1.7.4.jar}"
if [[ ! -f "$jar" ]]; then
  curl -fsSL -o "$jar" https://github.com/tlaplus/tlaplus/releases/download/v1.7.4/tla2tools.jar
  echo "936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88  $jar" | shasum -a 256 -c - > /dev/null || { rm -f "$jar"; echo "tla2tools checksum mismatch" >&2; exit 1; }
fi
cd "$here"
invariants=(NoBadChangeIntegrated WorkPushOpen SameCheckEverywhere NoSilentMergeIntoUngated)
mkdir -p states
echo "| Configuration | ${invariants[*]// / | } |"
echo "| --- |$(printf ' --- |%.0s' "${invariants[@]}")"
for cfg in [0-9]*.cfg; do
  row="| ${cfg%.cfg} |"
  for inv in "${invariants[@]}"; do
    { cat "$cfg"; echo "INVARIANT $inv"; } > "states/$inv-$cfg"
    out="$(timeout 600 java -XX:+UseParallelGC -cp "$jar" tlc2.TLC -workers auto -deadlock -metadir states/meta -config "states/$inv-$cfg" Gate.tla 2>&1)"
    echo "$out" > "states/$inv-${cfg%.cfg}.out"
    if echo "$out" | grep -q 'Model checking completed. No error has been found'; then
      row="$row holds ($(echo "$out" | grep -oE '[0-9]+ distinct states' | tail -1)) |"
    elif echo "$out" | grep -q "Invariant $inv is violated"; then
      row="$row violated, trace of $(echo "$out" | grep -cE '^State [0-9]+:') states |"
    else
      row="$row not finished in 10 min or TLC error |"
    fi
  done
  echo "$row"
done
for f in states/*.out; do
  grep -q 'is violated' "$f" || continue
  echo; echo "### ${f#states/}"
  grep -E '^State [0-9]+:|^/\\ (kinds|rulesOn|hasGate)' "$f"
done
