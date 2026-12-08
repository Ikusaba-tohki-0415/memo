#!/bin/bash
# What a drag of two picture files hands a page in a throwaway Chrome, and MEMO-like drop targets in one app, for
# each way the drop lab can send them (see `variants` in drop-lab.swift).
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; out=${OUT:-$root/build/drop-files-lab}; mkdir -p "$out"; work=$(mktemp -d)
lab=${LAB:-$root/build/drop-lab}
port=9342
open -na "Google Chrome" --args --user-data-dir="$work/chrome" --remote-debugging-port=$port --no-first-run \
  --no-default-browser-check --disable-features=Translate --window-position=0,40 --window-size=520,640 --new-window \
  "file://$root/tests/probes/drop-record.html"
chrome=""
for _ in $(seq 1 50); do
  chrome="$(pgrep -f -- "Google Chrome --user-data-dir=$work/chrome" | head -1 || true)"
  [[ -n "$chrome" ]] && node "$root/tests/probes/cdp.mjs" $port eval drop-record 1 > /dev/null 2>&1 && break
  sleep 0.2
done
node "$root/tests/probes/cdp.mjs" $port eval drop-record 'localStorage.clear(); window.drops = []; 1' > /dev/null
box=$(node "$root/tests/probes/cdp.mjs" $port eval drop-record "(() => { const r = document.getElementById('zone').getBoundingClientRect(); return JSON.stringify({x: Math.round(window.screenX + (window.outerWidth - window.innerWidth) / 2 + r.x + r.width / 2), y: Math.round(window.screenY + window.outerHeight - window.innerHeight + r.y + r.height / 2)}); })()")
page=$(BOX="$box" python3 -c 'import json,os; b=json.loads(json.loads(os.environ["BOX"])); print("%d,%d" % (b["x"], b["y"]))')
echo "chrome $chrome page zone $page"
# SENDS replaces the list of sends below; PAGE in it stands for the page's drop zone.
sends=${SENDS:-send:url+notes+text:PAGE send:url+filenames+notes+text:PAGE send:url+append+notes+text:PAGE send:appurls+notes+text:PAGE send:appurls+notes+text:zone2 send:appurls+notes+text:zone3}
# Two different pictures: the fixture and the fixture turned a quarter.
cp "$root/tests/fixtures/drawing-light.png" "$work/first.png"
sips -r 90 "$work/first.png" --out "$work/second.png" > /dev/null
"$lab" "$out/lab.jsonl" --allow-pid "$chrome" --min-idle 5 \
  --send-file "$work/first.png" --send-file "$work/second.png" \
  ${sends//PAGE/$page}
node "$root/tests/probes/cdp.mjs" $port eval drop-record 'JSON.stringify(window.drops)' > "$out/page-drops.json"
pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
rm -rf "$work"
echo done
