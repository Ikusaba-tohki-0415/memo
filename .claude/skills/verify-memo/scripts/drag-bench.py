#!/usr/bin/env python3
"""Reads a drag bench run and prints its tables (features/drag-bench.md says what they mean).

    python3 drag-bench.py analyze DIR      DIR holds run.json, trials.jsonl and the logs; writes DIR/timeline.jsonl
    python3 drag-bench.py speeds FILE...   how fast the drags in mouselog recordings are

analyze puts every trial on one clock, mach_continuous_time in ms from the trial's button down: the driver's events
and the signposts carry that clock themselves, and the page's wall-clock times come over through the pair of clocks
the driver read just before the press. Each trial gets exactly one class; the tables give, per source, case and
profile, the drops that arrived intact with a Wilson 95% interval, the failures by class, and p50 / p95 of each
interval.
"""
import json
import math
import re
import sys
from collections import Counter, defaultdict

MEMO = ("io.github.ikusaba-tohki-0415.memo", "drag")
CONTROL = ("io.github.ikusaba-tohki-0415.memo-bench", "control")
# The classes, in the order they are tested; the first that holds is the trial's.
CLASSES = ["success", "slow", "wrong-content", "no-drop", "no-dragenter", "began-after-up", "no-session", "refused",
           "no-gesture"]
# A success is slow when one of these holds (features/drag-bench.md, "Slow").
SLOW_GESTURE_TO_SESSION_MS = 100
SLOW_UP_TO_DROP_MS = 300


def load(path):
    with open(path) as f:
        return [json.loads(line) for line in f if line.strip()]


def signposts(paths, timebase):
    """(subsystem, category) -> time-ordered marks {name, kind, at (ns), message}, from every log file that exists
    (`log stream` during the run, `log show` after it), each signpost once."""
    numer, denom = timebase["numer"], timebase["denom"]
    marks = defaultdict(list)
    seen = set()
    for path in paths:
        try:
            lines = open(path).readlines()
        except OSError:
            continue
        for line in lines:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if entry.get("eventType") != "signpostEvent":
                continue
            key = (entry.get("subsystem"), entry.get("category"))
            if key not in (MEMO, CONTROL):
                continue
            ident = (entry["machTimestamp"], entry.get("signpostID"), entry["signpostType"], entry["signpostName"])
            if ident in seen:
                continue
            seen.add(ident)
            marks[key].append({"name": entry["signpostName"], "kind": entry["signpostType"],
                               "at": entry["machTimestamp"] * numer / denom, "message": entry.get("eventMessage", ""),
                               "thread": entry.get("threadID")})
    for key in marks:
        marks[key].sort(key=lambda m: m["at"])
    return marks


def intervals(marks):
    """Begin and end marks paired by name in time order: the intervals of one name run one at a time (on the main
    thread, or the sweep on its serial queue), so none overlaps another of its name. Events stay as they are."""
    out, open_ = [], defaultdict(list)
    for m in marks:
        if m["kind"] == "begin":
            open_[m["name"]].append(m)
        elif m["kind"] == "end" and open_[m["name"]]:
            begin = open_[m["name"]].pop()
            out.append({"name": m["name"], "start": begin["at"], "end": m["at"], "thread": begin["thread"]})
        elif m["kind"] == "event":
            out.append({"name": m["name"], "start": m["at"], "end": m["at"], "message": m["message"], "thread": m["thread"]})
    return sorted(out, key=lambda m: m["start"])


def fields(message):
    return dict(re.findall(r"(\w+)=([\w.\-]+)", message or ""))


def page_ns(trial, stamp):
    """A page stamp {t, hr, ev} on the driver's clock, in ns: hr (finer) unless it strays more than 2 ms from the wall
    clock t, which it follows only from the page's load."""
    if not stamp:
        return None
    clock = trial["clock"]
    wall = stamp["hr"] if abs(stamp["hr"] - stamp["t"]) <= 2 else stamp["t"]
    return clock["contNs"] + (wall - clock["wallMs"]) * 1e6


def expected_content(case):
    return [(f["name"], f["sha256"], f["size"]) for f in case["files"]], case.get("text")


def content_problem(case, drop):
    """Why a drop does not carry the case's content, or None."""
    files, text = expected_content(case)
    got = [(f["name"], f["sha256"], f["size"]) for f in drop.get("files", [])]
    if len(got) != len(files):
        return f"count {len(got)} of {len(files)}"
    if [g[0] for g in got] != [f[0] for f in files]:
        return "order or names " + ",".join(g[0] for g in got)
    if any(g[1:] != f[1:] for g, f in zip(got, files)):
        return "bytes differ"
    dropped = drop.get("text")
    if text is None and dropped and dropped.get("length"):
        return "text where none was expected"
    if text is not None and (not dropped or dropped.get("sha256") != text["sha256"]):
        return f"text {dropped.get('length') if dropped else 'missing'} of {text['length']} chars"
    return None


def timeline(trial, following, marks, case, screen_height):
    """The trial's steps in ms from its button down, and its class."""
    row = {k: trial[k] for k in ("trial", "index", "source", "case", "profile")}
    at_press = trial.get("atPress") or {}
    row["panelKey"] = at_press.get("panelKey")
    # MEMO's keyboard and selection as the press met them (`--grab`); runs from before the bench read them have none.
    row["focus"], row["grabSelected"] = at_press.get("focus"), at_press.get("grabSelected")
    if trial.get("invalid"):
        row["class"] = "invalid"
        row["detail"] = trial["invalid"]
        return row
    down, up = trial["down"], trial["up"]
    ms = lambda at: None if at is None else (at - down) / 1e6
    until = following["clock"]["contNs"] - 5e6 if following and following.get("clock") else up + 10e9
    mine = [m for m in marks if down - 50e6 <= m["start"] < until]
    row["up"] = ms(up)
    row["firstInZone"] = ms(trial.get("firstInZone"))
    gestures = [m for m in mine if m["name"] == "gesture"]
    row["gestures"] = len(gestures)
    if gestures:
        row["gesture"] = ms(gestures[0]["start"])
        first = fields(gestures[0]["message"])
        row["gestureEvent"] = int(first.get("event", 0))
        row["gestureAgeMs"] = float(first.get("age", "nan"))
    row["refused"] = [fields(m["message"]).get("reason") for m in mine if m["name"] == "refused"]
    begins = [m for m in mine if m["name"] == "begin"]
    if begins:
        row["accepted"] = ms(begins[0]["start"])
        row["begin"] = (begins[0]["end"] - begins[0]["start"]) / 1e6
        # Only steps on the thread that ran begin: a sweep on its own queue can overlap begin without delaying it.
        inside = [m for m in mine if begins[0]["start"] <= m["start"] <= begins[0]["end"] and m["thread"] == begins[0]["thread"]]
        for name in ["cacheDisplay", "dragItems", "beginDrag", "dragContent", "sweep", "copy", "encode", "beginDraggingSession"]:
            found = [(m["end"] - m["start"]) / 1e6 for m in inside if m["name"] == name]
            if found:
                row[name] = sum(found)
                row[name + "Count"] = len(found)
    for name in ["sessionBegan", "sessionEnded"]:
        event = next((m for m in mine if m["name"] == name), None)
        if event:
            row[name] = ms(event["start"])
            if name == "sessionEnded":
                row["operation"] = int(fields(event["message"]).get("operation", -1))
    follow(row, trial, mine, screen_height)

    page = trial.get("page") or {}
    drags = page.get("drags") or []
    drag = drags[0] if drags else {}
    row["pageDrags"] = len(drags)
    row["enter"] = ms(page_ns(trial, drag.get("enter")))
    zone_enters = drag.get("zoneEnters") or []
    row["zoneEnter"] = ms(page_ns(trial, zone_enters[0])) if zone_enters else None
    row["zoneOvers"] = (drag.get("zoneOver") or {}).get("count", 0)
    row["dropEffect"], row["effectAllowed"] = drag.get("dropEffect"), drag.get("effectAllowed")
    row["drop"] = ms(page_ns(trial, drag.get("drop")))
    stamps = [s for s in [drag.get("enter"), drag.get("drop")] + zone_enters if s]
    row["pageClockSkewMs"] = max((abs(s["hr"] - s["t"]) for s in stamps), default=None)
    drops = page.get("drops") or []

    # Each step must come after what caused it; 2 ms covers the page's millisecond clock.
    late = []
    if row.get("gesture") is not None and row["gesture"] < -2:
        late.append("gesture before the press")
    if row["zoneEnter"] is not None and row["firstInZone"] is not None and row["zoneEnter"] < row["firstInZone"] - 2:
        late.append("dragenter before the pointer reached the zone")
    if row["drop"] is not None and row["drop"] < row["up"] - 2:
        late.append("drop before the release")
    row["clockViolations"] = late

    row["class"], row["detail"] = classify(row, drops, case)
    row["logGap"] = row["zoneEnter"] is not None and row.get("sessionBegan") is None
    return row


# A display frame at 60 Hz. AppKit's drag loop moves the drag image once per frame, to the newest pointer position.
FRAME_MS = 1000 / 60
# A wait between two moves of the drag image longer than one and a half frames: at least one frame went by without
# a move. A callback that comes a few ms late (22 ms after the last) still makes its frame.
GAP_MS = 25


def follow(row, trial, mine, screen_height):
    """R1 and R2 (features/drag-bench.md, "Responsiveness"): when the drag loop first moved the drag image, and how long
    each pointer event posted during the session waited until a move showed it or a later one."""
    began = trial["down"] + row["sessionBegan"] * 1e6 if row.get("sessionBegan") is not None else None
    if began is None:
        return
    # The moves of this session, each with the posted event it showed: the newest posted event at its point.
    posted = [(i, e[1], e[2], e[3]) for i, e in enumerate(trial["events"]) if e[0] == 6]
    moves = []
    for m in mine:
        if m["name"] != "moved" or m["start"] < began or m["start"] > trial["up"]:
            continue
        f = fields(m["message"])
        x, y = float(f["x"]), screen_height - float(f["y"])
        candidates = [(math.hypot(px - x, py - y), i) for i, px, py, t in posted if t <= m["start"]]
        if not candidates:
            continue
        nearest = min(d for d, _ in candidates)
        if nearest > 1.5:
            continue
        moves.append((m["start"], max(i for d, i in candidates if d <= nearest + 0.3)))
    if not moves:
        return
    row["firstMoved"] = (moves[0][0] - trial["down"]) / 1e6
    row["moves"] = len(moves)
    lags, unshown = [], 0
    for i, px, py, t in posted:
        if t < began:
            continue
        shown = next((at for at, index in moves if index >= i and at >= t), None)
        if shown is None:
            unshown += 1
        else:
            lags.append(round((shown - t) / 1e6, 2))
    row["lags"] = lags
    row["unshown"] = unshown
    times = [p[3] for p in posted]
    gaps = []
    for (a, _), (b, _) in zip(moves, moves[1:]):
        waited = any(a < t < b - FRAME_MS * 1e6 for t in times)
        if (b - a) / 1e6 > GAP_MS and waited:
            gaps.append(round((b - a) / 1e6, 1))
    row["gaps"] = gaps
    row["droppedFrames"] = sum(round(g / FRAME_MS) - 1 for g in gaps)


def frames_check(rows, trials, frames):
    """What the screen showed of each drag image (`--frames`) beside what the signposts say: R1 against the first frame
    that shows the drag image, and each frame's lag behind the pointer against R2."""
    by_trial = defaultdict(list)
    for f in frames:
        by_trial[f["trial"]].append(f)
    out = []
    for row, trial in zip(rows, trials):
        if row["class"] == "invalid" or not by_trial.get(row["trial"]) or row.get("firstMoved") is None:
            continue
        down = trial["down"]
        shown = sorted((f for f in by_trial[row["trial"]] if f["n"] > 0 and f["t"] >= down), key=lambda f: f["t"])
        if not shown:
            continue
        sx, sy = trial["start"]
        tx, ty = trial["target"]
        dx, dy = tx - sx, ty - sy
        length2 = dx * dx + dy * dy
        centre = lambda f: ((f["box"][0] + f["box"][2]) / 2, (f["box"][1] + f["box"][3]) / 2)
        cx0, cy0 = centre(shown[0])
        # Where along the path the pointer is: 0 at the press, 1 over the target.
        along = lambda x, y: ((x - sx) * dx + (y - sy) * dy) / length2
        events = [(along(e[1], e[2]), e[3]) for e in trial["events"] if e[0] == 6]
        def reached(s):
            for (s0, t0), (s1, t1) in zip(events, events[1:]):
                if s0 <= s <= s1 and s1 > s0:
                    return t0 + (t1 - t0) * (s - s0) / (s1 - s0)
            return None
        lags = []
        for f in shown:
            x, y = centre(f)
            s = along(x - cx0 + sx, y - cy0 + sy)
            if 0.05 <= s <= 0.95:
                at = reached(s)
                if at is not None:
                    lags.append((f["t"] - at) / 1e6)
        # A frame where the drag image stood still while the pointer moved on by more than 6 points (a frame is 2 points).
        still = 0
        for a, b in zip(shown, shown[1:]):
            moved_pointer = [e for e in trial["events"] if e[0] == 6 and a["t"] - 40e6 <= e[3] <= b["t"] - 40e6]
            if len(moved_pointer) >= 2 and math.hypot(moved_pointer[-1][1] - moved_pointer[0][1], moved_pointer[-1][2] - moved_pointer[0][2]) > 6 \
                    and centre(a) == centre(b):
                still += 1
        out.append({"trial": row["trial"], "source": row["source"], "case": row["case"], "profile": row["profile"],
                    "R1": row["firstMoved"], "R1screen": (shown[0]["t"] - down) / 1e6,
                    "R2p50": quantile(row.get("lags") or [], 0.5), "R2max": max(row.get("lags") or [0]),
                    "screenLagP50": quantile(lags, 0.5), "screenLagMax": max(lags, default=None),
                    "gaps": len(row.get("gaps") or []), "stillFrames": still, "frames": len(shown)})
    return out


def classify(row, drops, case):
    if row["drop"] is not None and drops:
        problem = f"{len(drops)} drops" if len(drops) != 1 else content_problem(case, drops[0])
        if problem:
            return "wrong-content", problem
        slow = []
        if row.get("gesture") is not None and row.get("sessionBegan") is not None and row["sessionBegan"] - row["gesture"] > SLOW_GESTURE_TO_SESSION_MS:
            slow.append(f"gesture to session {row['sessionBegan'] - row['gesture']:.0f} ms")
        if row["drop"] - row["up"] > SLOW_UP_TO_DROP_MS:
            slow.append(f"release to drop {row['drop'] - row['up']:.0f} ms")
        if row.get("sessionBegan") is not None and row["firstInZone"] is not None and row["sessionBegan"] > row["firstInZone"]:
            slow.append("the session began after the pointer reached the zone")
        return ("slow", "; ".join(slow)) if slow else ("success", "")
    if row["zoneEnter"] is not None:
        return "no-drop", f"dropEffect {row['dropEffect']}, operation {row.get('operation')}, {row['zoneOvers']} dragovers on the zone"
    if row["gestures"] == 0:
        return "no-gesture", ""
    if row.get("accepted") is None:
        reasons = Counter(r for r in row["refused"] if r)
        return "refused", ",".join(f"{r} {n}" for r, n in reasons.items()) or "no reason logged"
    if row.get("sessionBegan") is None:
        return "no-session", ""
    if row["sessionBegan"] > row["up"]:
        return "began-after-up", f"{row['sessionBegan'] - row['up']:.0f} ms after the release"
    return "no-dragenter", f"{row['pageDrags']} page drags, enter {row['enter']}"


def wilson(k, n, z=1.96):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    center = (p + z * z / (2 * n)) / (1 + z * z / n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
    return (max(0.0, center - half), min(1.0, center + half))


def quantile(values, q):
    values = sorted(v for v in values if v is not None)
    if not values:
        return None
    k = (len(values) - 1) * q
    lo, hi = int(k), min(int(k) + 1, len(values) - 1)
    return values[lo] + (values[hi] - values[lo]) * (k - lo)


def cell(values):
    values = [v for v in values if v is not None]
    if not values:
        return "–"
    p50, p95 = quantile(values, 0.5), quantile(values, 0.95)
    return f"{p50:.0f} / {p95:.0f}" if p95 >= 10 else f"{p50:.1f} / {p95:.1f}"


def diff(rows, a, b):
    return [r[b] - r[a] if r.get(a) is not None and r.get(b) is not None else None for r in rows]


PATH = [("down→gesture", lambda rs: [r.get("gesture") for r in rs]),
        ("gesture→session", lambda rs: diff(rs, "gesture", "sessionBegan")),
        ("session→dragenter", lambda rs: diff(rs, "sessionBegan", "zoneEnter")),
        ("in zone→dragenter", lambda rs: diff(rs, "firstInZone", "zoneEnter")),
        ("up→drop", lambda rs: diff(rs, "up", "drop")),
        ("down→up", lambda rs: [r.get("up") for r in rs])]
STEPS = ["begin", "beginDrag", "dragContent", "sweep", "copy", "encode", "dragItems", "cacheDisplay", "beginDraggingSession"]


def analyze(folder):
    run = json.load(open(f"{folder}/run.json"))
    fixtures = json.load(open(run["fixtures"] + "/cases.json")) if "fixtures" in run else None
    cases = {c["name"]: c for c in fixtures["cases"]} if fixtures else {}
    trials = load(f"{folder}/trials.jsonl")
    marks = signposts([f"{folder}/log-stream.ndjson", f"{folder}/log.ndjson"], run["timebase"])
    timed = {source: intervals(marks.get(key, [])) for source, key in (("memo", MEMO), ("control", CONTROL))}
    rows = []
    for index, trial in enumerate(trials):
        following = next((t for t in trials[index + 1:] if t.get("clock")), None)
        rows.append(timeline(trial, following, timed[trial["source"]], cases[trial["case"]], run["screen"][0][1]))
    with open(f"{folder}/timeline.jsonl", "w") as f:
        for row in rows:
            f.write(json.dumps(row) + "\n")

    groups = defaultdict(list)
    for row in rows:
        groups[(row["source"], row["case"], row["profile"])].append(row)
    order = lambda key: (run["cases"].index(key[1]), [p["name"] for p in run["profiles"]].index(key[2]), run["sources"].index(key[0]))
    keys = sorted(groups, key=order)

    print(f"Grab: {run.get('grab', 'warm')}; front: {run.get('front')}\n")
    print(f"## Reliability, from the page's record\n")
    print("| source | case | profile | intact / N | 95% CI | slow | failures | invalid | panel key at press | "
          "keyboard at press | grabbed card selected at press |")
    print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for key in keys:
        valid = [r for r in groups[key] if r["class"] != "invalid"]
        k = sum(r["class"] in ("success", "slow") for r in valid)
        lo, hi = wilson(k, len(valid))
        failures = Counter(r["class"] + (f" ({r['detail']})" if r["class"] == "refused" else "") for r in valid if r["class"] not in ("success", "slow"))
        slow = sum(r["class"] == "slow" for r in valid)
        invalid = len(groups[key]) - len(valid)
        interval = f"{lo:.2f}–{hi:.2f}" if valid else "–"
        # Runs from before the bench recorded it have no panelKey.
        keyed = [r["panelKey"] for r in valid if r.get("panelKey") is not None]
        focus = Counter(r["focus"] for r in valid if r.get("focus") is not None)
        grabbed = [r["grabSelected"] for r in valid if r.get("grabSelected") is not None]
        print(f"| {key[0]} | {key[1]} | {key[2]} | {k}/{len(valid)} | {interval} | {slow} | "
              f"{', '.join(f'{c} {n}' for c, n in failures.items()) or '–'} | {invalid or '–'} | "
              f"{f'{sum(keyed)}/{len(keyed)}' if keyed else '–'} | "
              f"{', '.join(f'{f} {n}' for f, n in focus.most_common()) or '–'} | "
              f"{f'{sum(grabbed)}/{len(grabbed)}' if grabbed else '–'} |")

    print(f"\n## Path intervals, ms (p50 / p95)\n")
    print("| source | case | profile | " + " | ".join(name for name, _ in PATH) + " |")
    print("|" + " --- |" * (3 + len(PATH)))
    for key in keys:
        valid = [r for r in groups[key] if r["class"] != "invalid"]
        print(f"| {key[0]} | {key[1]} | {key[2]} | " + " | ".join(cell(f(valid)) for _, f in PATH) + " |")

    print(f"\n## Responsiveness, ms (features/drag-bench.md, \"Responsiveness\")\n")
    print("| source | case | profile | R1 press→image moves p50 / p95 | R2 event→shown p50 / p95 / max | events | "
          "gaps > 16 ms (drags with one) | frames dropped | unshown |")
    print("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for key in keys:
        valid = [r for r in groups[key] if r["class"] != "invalid"]
        lags = [lag for r in valid for lag in r.get("lags") or []]
        gaps = [len(r.get("gaps") or []) for r in valid if r.get("lags") is not None]
        r2 = f"{quantile(lags, 0.5):.1f} / {quantile(lags, 0.95):.1f} / {max(lags):.0f}" if lags else "–"
        print(f"| {key[0]} | {key[1]} | {key[2]} | {cell([r.get('firstMoved') for r in valid])} | {r2} | {len(lags)} | "
              f"{sum(gaps)} ({sum(g > 0 for g in gaps)}/{len(gaps)}) | {sum(r.get('droppedFrames', 0) for r in valid)} | "
              f"{sum(r.get('unshown', 0) for r in valid)} |")

    try:
        frames = load(f"{folder}/frames.jsonl")
    except OSError:
        frames = []
    if frames:
        checks = frames_check(rows, trials, frames)
        with open(f"{folder}/frames-check.jsonl", "w") as f:
            for c in checks:
                f.write(json.dumps(c) + "\n")
        print(f"\n## The screen against the signposts (--frames), ms\n")
        print("| source | case | profile | trials | R1 p50 | first frame with the image p50 | R1 to that frame p50 (min–max) | "
              "R2 p50 | the image's lag behind the pointer on screen p50 | gaps | frames the image stood still |")
        print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
        by = defaultdict(list)
        for c in checks:
            by[(c["source"], c["case"], c["profile"])].append(c)
        for key in [k for k in keys if k in by]:
            cs = by[key]
            d = [c["R1screen"] - c["R1"] for c in cs]
            q = lambda name: quantile([c[name] for c in cs if c[name] is not None], 0.5)
            fmt = lambda v: "–" if v is None else f"{v:.1f}"
            print(f"| {key[0]} | {key[1]} | {key[2]} | {len(cs)} | {fmt(q('R1'))} | {fmt(q('R1screen'))} | "
                  f"{fmt(quantile(d, 0.5))} ({min(d):.1f}–{max(d):.1f}) | {fmt(q('R2p50'))} | {fmt(q('screenLagP50'))} | "
                  f"{sum(c['gaps'] for c in cs)} | {sum(c['stillFrames'] for c in cs)} |")

    print(f"\n## Source steps, ms (p50 / p95); the sweep runs on a queue of its own, the rest on the main thread\n")
    print("| source | case | profile | " + " | ".join(STEPS) + " |")
    print("|" + " --- |" * (3 + len(STEPS)))
    for key in keys:
        valid = [r for r in groups[key] if r["class"] != "invalid"]
        print(f"| {key[0]} | {key[1]} | {key[2]} | " + " | ".join(cell([r.get(s) for r in valid]) for s in STEPS) + " |")

    violations = [r for r in rows if r.get("clockViolations")]
    gaps = [r for r in rows if r.get("logGap")]
    skews = [r["pageClockSkewMs"] for r in rows if r.get("pageClockSkewMs") is not None]
    spreads = [t["clock"]["spreadNs"] / 1e3 for t in trials if t.get("clock")]
    print(f"\n## Clock and data checks\n")
    print(f"- trials {len(rows)}, invalid {sum(r['class'] == 'invalid' for r in rows)}")
    # Each invalid trial's reason up to its first colon or parenthesis, so trials that differ only in pids group.
    reasons = Counter(re.split(r"[:(]", r["detail"])[0].strip() for r in rows if r["class"] == "invalid")
    for reason, count in reasons.most_common():
        print(f"  - {reason}: {count}")
    print(f"- signposts: memo {len(marks.get(MEMO, []))}, control {len(marks.get(CONTROL, []))}; trials whose page saw the "
          f"drag but whose source logged no session: {len(gaps)}")
    print(f"- order violations (a step before its cause, beyond 2 ms): {len(violations)}"
          + (f" in trials {[r['trial'] for r in violations][:10]}" if violations else ""))
    print(f"- page clock: hr and Date.now() differ by at most {max(skews, default=0):.2f} ms; clock pairs read within "
          f"{max(spreads, default=0):.1f} µs")
    print(f"- slow means a success with gesture→session over {SLOW_GESTURE_TO_SESSION_MS} ms, up→drop over "
          f"{SLOW_UP_TO_DROP_MS} ms, or a session that began after the pointer reached the zone")


# MARK: speeds, from mouselog recordings

MOVE_PT = 4.0
MEASURES = ["press_release_ms", "distance_pt", "mean_speed_pt_s", "peak_speed_pt_s", "first_move_ms", "dwell_ms"]


def gestures(paths):
    """Each complete press, drags and release, as (type, x, y, t_ns)."""
    for path in paths:
        current = None
        for e in load(path):
            sample = (e["type"], float(e["x"]), float(e["y"]), int(e["t"]))
            if e["type"] == "down":
                current = [sample]
            elif current is not None:
                current.append(sample)
                if e["type"] == "up":
                    yield current
                    current = None


def measure(g):
    (_, x0, y0, t0), (_, x1, y1, t1) = g[0], g[-1]
    drags = [s for s in g if s[0] == "dragged"]
    moved = [s for s in drags if math.hypot(s[1] - x0, s[2] - y0) >= MOVE_PT]
    # The rest over the target: from the last sample more than MOVE_PT from the release point, so a hand's small
    # tremor while it rests counts as resting.
    away = [s for s in g if math.hypot(s[1] - x1, s[2] - y1) > MOVE_PT]
    if not moved:
        return None
    steps = [math.hypot(b[1] - a[1], b[2] - a[2]) for a, b in zip(g, g[1:])]
    duration = (t1 - t0) / 1e9
    peak = max(((steps[i] + steps[i + 1]) / ((g[i + 2][3] - g[i][3]) / 1e9) for i in range(len(g) - 2) if g[i + 2][3] > g[i][3]), default=0)
    return {"press_release_ms": (t1 - t0) / 1e6, "distance_pt": math.hypot(x1 - x0, y1 - y0),
            "mean_speed_pt_s": sum(steps) / duration if duration > 0 else 0.0, "peak_speed_pt_s": peak,
            "first_move_ms": (moved[0][3] - t0) / 1e6, "dwell_ms": (t1 - away[-1][3]) / 1e6 if away else 0.0}


def speeds(paths):
    rows = [m for m in map(measure, gestures(paths)) if m]
    print("| measure | min | p50 | p90 | max |\n| --- | --- | --- | --- | --- |")
    for name in MEASURES:
        values = [r[name] for r in rows]
        if values:
            print(f"| {name} | {min(values):.0f} | {quantile(values, 0.5):.0f} | {quantile(values, 0.9):.0f} | {max(values):.0f} |")
    print(f"\n{len(rows)} drags; a press that moved less than {MOVE_PT:.0f} pt is a click and is left out")


if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] == "analyze":
        analyze(sys.argv[2])
    elif len(sys.argv) >= 3 and sys.argv[1] == "speeds":
        speeds(sys.argv[2:])
    else:
        sys.exit(__doc__)
