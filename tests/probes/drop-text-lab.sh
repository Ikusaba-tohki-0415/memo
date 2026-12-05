#!/bin/bash
# What a notes+text drag reaches, inside one app (drop-lab zones) and on a page in a throwaway Chrome.
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; out=${OUT:-$root/build/drop-text-lab}; mkdir -p "$out"; work=$(mktemp -d)
port=9341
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
png=$root/tests/fixtures/drawing-light.png
"$root/build/drop-lab" "$out/${LAB_LOG:-lab.jsonl}" --allow-pid "$chrome" --min-idle 5 --send-file "$png" \
  ${LAB_ZONES:-send:notes:zone3 send:notes+text:zone3 send:ownnotes+text:zone3 send:notes+text:zone2 send:notes+text:zone1} \
  send:notes+text:$page send:notes+text+url:$page send:text:$page
node "$root/tests/probes/cdp.mjs" $port eval drop-record 'JSON.stringify(window.drops)' > "$out/${PAGE_LOG:-page-drops.json}"
pkill -f -- "--user-data-dir=$work/chrome" 2> /dev/null || true
rm -rf "$work"
echo done
