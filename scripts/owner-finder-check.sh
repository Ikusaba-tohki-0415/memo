#!/bin/bash
# The owner's Finder check, about 2 minutes: which way of dragging a picture lets Finder take it. A MEMO card did
# not land in Finder on 2026-11-20, while T3 Code and a chat in Chrome took it. Finder is the owner's app, so synthetic
# input never goes there; this asks you to drag by hand.
#
# A small square appears in the middle of the screen five times, each time offering the same picture a different way.
# Drag it into a Finder window (the Desktop is fine) and say whether a file appeared. Each file is named after its
# way, so you can tell them apart; delete them afterwards. MEMO itself is not started and your notes are not touched.
# Results go to build/owner-finder-check/results.tsv.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/owner-finder-check"
mkdir -p "$out"
swiftc -O "$root/tests/probes/drop-lab.swift" -o "$root/build/drop-lab" 2> /dev/null || { echo "could not build the drop lab" >&2; exit 1; }

ways=(
  "notes+url|the way a MEMO card drags today (SwiftUI, MEMO's notes type and the file URL)"
  "url|SwiftUI, the file URL alone"
  "contents+notes|SwiftUI, NSItemProvider(contentsOf:) with the notes type"
  "appurl+notes|AppKit, the file URL with the notes type, the way Finder itself drags"
  "promise+notes|AppKit, a file promise with the notes type"
)

printf 'way\tanswer\n' > "$out/results.tsv"
echo "Open a Finder window on a folder where test files may land (the Desktop is fine)."
read -r -p "Ready (Return) " _ || exit 1
for entry in "${ways[@]}"; do
  way="${entry%%|*}"
  file="$out/MEMO finder check ${way//+/ and }.png"
  cp "$root/tests/fixtures/drawing-light.png" "$file"
  echo
  echo "Next: ${entry#*|}."
  echo "Drag the square in the middle of the screen into the Finder window within 25 seconds."
  "$root/build/drop-lab" "$out/lab.jsonl" --source-only --send-file "$file" "offer:$way:25" > /dev/null 2>&1
  read -r -p "Did a file named '$(basename "$file")' appear in Finder? [y/n] " answer || exit 1
  printf '%s\t%s\n' "$way" "$answer" >> "$out/results.tsv"
done
echo
cat "$out/results.tsv"
echo "Saved to $out/results.tsv. Delete the test files from the Finder folder."
