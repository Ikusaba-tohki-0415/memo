"""TRIAL ONLY: reads build/ci-trial and says which speed-ups helped, and whether every run made the same checks.

Usage: verdict.py FOLDER. Prints Markdown. Exits 1 when a needed run is missing or failed, or a count differs.
"""
import csv
import pathlib
import statistics
import sys

folder = pathlib.Path(sys.argv[1])
EXPECTED = 1371
GOAL = 65.0


def text(name):
    path = folder / name
    return path.read_text() if path.exists() else ""


def number(value):
    try:
        return float(value)
    except ValueError:
        return None


def spread(values):
    values = [v for v in values if v is not None]
    if not values:
        return "-"
    return f"{statistics.median(values):.1f} ({min(values):.1f}-{max(values):.1f})"


rows = list(csv.DictReader(text("runs.tsv").splitlines(), delimiter="\t"))
problems = []
needed = {}
for line in text("plan.txt").splitlines():
    _, name, _, _, need = line.split()
    if need == "need":
        needed[name] = needed.get(name, 0) + 1
if not needed:
    problems.append("measure never started")
for name, count in needed.items():
    done = sum(row["variant"] == name for row in rows)
    if done < count:
        problems.append(f"{name}: {done} of {count} runs")

results = {row["results"] for row in rows}
counts = {row["checks"] for row in rows}
for row in rows:
    if row["exit"] != "0":
        problems.append(f"{row['round']}-{row['variant']} exited {row['exit']}: {row['results']}")
    if row["modules"] == "missing":
        problems.append(f"{row['round']}-{row['variant']} had no modules to start with")
if len(results) > 1:
    problems.append(f"the runs did not have the same results: {sorted(results)}")
if len(counts) > 1 or "-" in counts:
    problems.append(f"the runs did not make the same number of checks: {sorted(counts)}")

stamps = {}
for line in text("stamps.tsv").splitlines():
    name, when = line.split("\t")
    stamps[name] = float(when)
steps = {}
for name in ("restore-new-mac", "save", "restore-1", "restore-2"):
    if f"{name}-start" in stamps and f"{name}-end" in stamps:
        steps[name] = stamps[f"{name}-end"] - stamps[f"{name}-start"]
hits = [part.split("=")[0] for part in text("hits.txt").split() if part.endswith("=true")]
restores = [steps[name] for name in hits if name in steps]
restore = statistics.median(restores) if restores else None

print("# CI speed trial\n")
print("```\n" + text("machine.txt").strip() + "\n```\n")
print("Gate seconds, median (lowest-highest). `with restore` adds the median time of the step that computes the key and restores.\n")
print("| Variant | Modules at the start | Runs | Gate | With restore | Times base | build | its compile | memo-check | its compile | New module files | Checks |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
groups = {}
for row in rows:
    groups.setdefault(row["variant"], []).append(row)
base = [number(row["total_s"]) for row in groups.get("base", [])]
for name in sorted(groups, key=lambda n: ["base", "cache", "once", "parallel", "t01", "all-but-cache", "all"].index(n)):
    group = groups[name]
    column = lambda key: [number(row[key]) for row in group]
    total = statistics.median(column("total_s"))
    cached = group[0]["modules"] != "empty"
    full = total + (restore or 0) if cached else total
    shown = f"{full:.1f}" if not cached or restore is not None else "restore not measured"
    ratio = f"{statistics.median(base) / full:.2f}" if base else "-"
    new = "/".join(str(int(number(r["module_files_after"]) - number(r["module_files_before"]))) for r in group)
    print(f"| {name} | {group[0]['modules']} | {len(group)} | {spread(column('total_s'))} | {shown} | {ratio} "
          f"| {spread(column('build_s'))} | {spread(column('build_complete_s'))} | {spread(column('memo_check_s'))} "
          f"| {spread(column('rebuild_complete_s'))} | {new} | {'/'.join(sorted({r['checks'] for r in group}))} |")

print("\n| actions/cache step | Seconds | Hit |\n| --- | --- | --- |")
for name, seconds in steps.items():
    print(f"| {name} | {seconds:.1f} | {'yes' if name in hits else 'no' if name != 'save' else '-'} |")
print("\n```\n" + (text("modules.tsv") + text("not-run.txt")).strip() + "\n```\n")

if "all" in groups and base:
    full = statistics.median(number(row["total_s"]) for row in groups["all"]) + (restore or 0)
    print(f"All together: {full:.1f} s, goal {GOAL:.0f} s or less: {'reached' if full <= GOAL else 'NOT reached'}.")
if counts == {str(EXPECTED)}:
    print(f"Every run made {EXPECTED} checks, as on the developer's Mac.")
elif len(counts) == 1:
    print(f"Every run made {counts.pop()} checks, not the {EXPECTED} of the developer's Mac: say why before using this.")
print("\n## Verdict\n")
print("\n".join(f"- PROBLEM: {p}" for p in problems) if problems else "Every needed run passed with the same checks and results.")
sys.exit(1 if problems else 0)
