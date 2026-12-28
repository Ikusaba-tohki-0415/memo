#!/usr/bin/env python3
# Answers questions about MEMO's event log in JSON: totals, errors, sessions, crashes, and any SQL. Reads only this Mac's files.
"""Reads events.1.jsonl and events.jsonl (OpenTelemetry's OTLP JSON lines) into the table `events`:

  time (ISO, UTC), ts (seconds), session, seq, event, outcome (ok, skipped, failed), reason (why skipped), error_type,
  error_domain, error_code, duration_ms, count, version, revision, os, pid, trace_id and span_id (the same on all events of
  one question to Gemini, null elsewhere)

Exit 0: answered. 1: `check` found a problem. 2: bad use, or no log to read; the reason is on stderr.
"""
import argparse
import datetime
import json
import math
import os
import pathlib
import re
import sqlite3
import stat
import subprocess
import sys
import time

VOCABULARY = pathlib.Path(__file__).resolve().parent.parent / "Sources/MemoEvents/Event.swift"
NAMES = ["events.1.jsonl", "events.jsonl"]
BUNDLE_ID = "io.github.ikusaba-tohki-0415.memo"
COLUMNS = {
    "time": "TEXT", "ts": "REAL", "session": "TEXT", "seq": "INTEGER", "event": "TEXT", "outcome": "TEXT", "reason": "TEXT",
    "error_type": "TEXT", "error_domain": "TEXT", "error_code": "INTEGER", "duration_ms": "REAL", "count": "INTEGER",
    "version": "TEXT", "revision": "TEXT", "os": "TEXT", "pid": "INTEGER", "trace_id": "TEXT", "span_id": "TEXT",
}
REQUIRED = {"session", "seq", "event", "outcome"}
TYPES = {"TEXT": str, "REAL": (int, float), "INTEGER": int}
UTC = datetime.timezone.utc


class Problem(Exception):
    """Something the user has to change. Printed on stderr, exit 2."""


def iso(ts):
    moment = datetime.datetime.fromtimestamp(ts, UTC)
    return moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def since_time(text):
    try:
        ago = re.fullmatch(r"(\d+)([mhd])", text)
        if ago:
            return time.time() - int(ago[1]) * {"m": 60, "h": 3600, "d": 86400}[ago[2]]
        moment = datetime.datetime.fromisoformat(re.sub("[zZ]$", "+00:00", text))
        return (moment if moment.tzinfo else moment.replace(tzinfo=UTC)).timestamp()
    except (ValueError, OverflowError):
        raise argparse.ArgumentTypeError("use 90m, 24h, 7d or an ISO time such as 2026-12-27T09:00:00Z") from None


def shown(path):
    """`path` with the home folder as ~, since an answer may be pasted somewhere public."""
    home = str(pathlib.Path.home())
    return "~" + str(path)[len(home):] if str(path).startswith(home + "/") else str(path)


# Reading the log


def read_files(folder):
    """(name, bytes) of each log file, older first. MEMO can rename one while it is read, so look twice."""
    for _ in range(5):
        found, same = [], True
        for name in NAMES:
            try:
                # A pipe under this name would block an ordinary open for ever.
                descriptor = os.open(folder / name, os.O_RDONLY | os.O_NONBLOCK)
            except FileNotFoundError:
                continue
            except OSError as error:
                raise Problem(f"cannot read {name} in {shown(folder)}: {error.strerror}") from None
            with open(descriptor, "rb") as file:
                status = os.fstat(descriptor)
                if not stat.S_ISREG(status.st_mode):
                    raise Problem(f"{name} in {shown(folder)} is not an ordinary file")
                found.append((name, file.read(), status.st_ino))
        for name, _, inode in found:
            try:
                same = same and os.stat(folder / name).st_ino == inode
            except FileNotFoundError:
                same = False
        if same:
            break
    if not found:
        raise Problem(f"no {NAMES[1]} in {shown(folder)}")
    return [(name, data) for name, data, _ in found]


def attributes(items):
    values = {}
    for item in items:
        (kind, value), = item["value"].items()
        if kind == "intValue":
            value = int(value)
            if not -2**63 <= value < 2**63:
                raise ValueError(value)
        elif kind == "doubleValue":
            value = float(value)
            if not math.isfinite(value):
                raise ValueError(value)
        values[item["key"]] = value
    return values


def trace_part(value, digits):
    """An id as OTLP writes it, or None when there is none or it is not one, which OpenTelemetry reads as no trace."""
    valid = isinstance(value, str) and re.fullmatch("[0-9a-fA-F]{%d}" % digits, value) and value.strip("0")
    return value.lower() if valid else None


def rows_of(line):
    rows = []
    for resource_logs in json.loads(line)["resourceLogs"]:
        app = attributes(resource_logs["resource"]["attributes"])
        for scope_logs in resource_logs["scopeLogs"]:
            for record in scope_logs["logRecords"]:
                own = attributes(record["attributes"])
                ts = int(record["timeUnixNano"]) / 1e9
                row = {
                    "time": iso(ts), "ts": ts, "session": own.get("session.id"), "seq": own.get("memo.seq"), "event": record["eventName"],
                    "outcome": own.get("memo.outcome"), "reason": own.get("memo.skip_reason"), "error_type": own.get("error.type"),
                    "error_domain": own.get("memo.error.domain"), "error_code": own.get("memo.error.code"),
                    "duration_ms": own.get("memo.duration_ms"), "count": own.get("memo.count"), "version": app.get("service.version"),
                    "revision": app.get("vcs.ref.head.revision"), "os": app.get("os.version"), "pid": app.get("process.pid"),
                    "trace_id": trace_part(record.get("traceId"), 32), "span_id": trace_part(record.get("spanId"), 16),
                }
                for name, kind in COLUMNS.items():
                    value = row[name]
                    if not (value is None and name not in REQUIRED or isinstance(value, TYPES[kind])):
                        raise ValueError(name)
                    if isinstance(value, str):
                        value.encode()  # half of a surrogate pair cannot go into SQLite
                rows.append(row)
    if not rows:
        raise ValueError("no record")
    return rows


class Log:
    def __init__(self, folder, since):
        self.since = since
        self.invalid = []  # "file:line" of each
        self.cut_before = -math.inf  # lines older than this are gone, dropped by a rotation
        self.all, rotated, waiting = [], False, []
        for name, data in read_files(folder):
            for number, line in enumerate(data.split(b"\n"), 1):
                if not line.strip():
                    continue
                try:
                    found = rows_of(line)
                except (ValueError, KeyError, TypeError, AttributeError, OverflowError, OSError, RecursionError):
                    waiting.append(f"{name}:{number}")
                    continue
                # A broken line has no time of its own, so it counts from the time of the next good one.
                if since is None or found[0]["ts"] >= since:
                    self.invalid += waiting
                waiting = []
                self.all += found
            rotated = rotated or name == NAMES[0]
        self.invalid += waiting
        if rotated and self.all:
            self.cut_before = self.all[0]["ts"]  # the first line and not the least time, since a clock can be set back
        self.db = sqlite3.connect(":memory:")
        self.db.execute("CREATE TABLE events (%s)" % ", ".join(f"{name} {kind}" for name, kind in COLUMNS.items()))
        kept = (row for row in self.all if since is None or row["ts"] >= since)
        self.db.executemany("INSERT INTO events VALUES (%s)" % ", ".join(f":{name}" for name in COLUMNS), kept)

    def query(self, sql, *values):
        cursor = self.db.execute(sql, values)
        names = [column[0] for column in cursor.description or []]
        if len(set(names)) < len(names):
            raise Problem("two columns share a name; give them names of their own with AS")
        return [dict(zip(names, row)) for row in cursor]

    def sessions(self):
        """Every session with an event since --since, counted whole."""
        grouped = {}
        for row in self.all:
            grouped.setdefault(row["session"], []).append(row)
        result = []
        for session, rows in grouped.items():
            if self.since is not None and all(row["ts"] < self.since for row in rows):
                continue
            seen = {row["seq"] for row in rows}
            truncated = min(seen) > 1 and began(session) < self.cut_before
            first = min(seen) if truncated else 1
            gaps = missing_ranges(seen, first)
            ended = any(row["event"] == "session.end" for row in rows)
            aside = len(rows) == 1 and steps_aside(rows[0])
            state = "ended" if ended else "stepped_aside" if aside else "running" if is_memo(rows[0]["pid"], rows[0]["ts"]) else "unclean"
            result.append({
                "session": session, "state": state, "start": rows[0]["time"], "end": rows[-1]["time"], "pid": rows[0]["pid"],
                "version": rows[0]["version"], "revision": rows[0]["revision"], "events": len(rows),
                "failures": sum(row["outcome"] == "failed" for row in rows), "last_event": rows[-1]["event"], "truncated": truncated,
                "expected": max(seen) - first + 1, "missing": sum(last - start + 1 for start, last in gaps), "missing_ranges": gaps,
                "duplicates": len(rows) - len(seen), "out_of_order": falls(row["seq"] for row in rows),
            })
        return result


def steps_aside(row):
    """Whether `row` is all that a second MEMO on the same notes file logs: it quits before its session starts."""
    return (row["seq"], row["event"], row["reason"]) == (1, "memo.app.lock", "already_running")


def began(session):
    """The latest a session can have begun: its id has the millisecond (RFC 9562, version 7). An id without is taken as old."""
    match = re.fullmatch(r"([0-9a-f]{8})-([0-9a-f]{4})-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", session.lower())
    return (int(match[1] + match[2], 16) + 1) / 1000 if match else -math.inf


def missing_ranges(seen, first):
    """[[from, to], ...] of the numbers between `first` and the highest one seen that are not there."""
    gaps, expected = [], first
    for number in sorted(seen):
        if number > expected:
            gaps.append([expected, number - 1])
        expected = max(expected, number + 1)
    return gaps


def falls(numbers):
    """How many numbers come after a higher one in the log. A repeated number is a duplicate and not a fall."""
    seen, highest, count = set(), 0, 0
    for number in numbers:
        count += number < highest and number not in seen
        seen.add(number)
        highest = max(highest, number)
    return count


def is_memo(pid, first_seen):
    """Whether `pid` is a MEMO that was already running at `first_seen`. A pid is reused, by another MEMO too."""
    if not isinstance(pid, int) or pid <= 0:
        return False
    ps = ["ps", "-ww", "-o", "etime=", "-o", "comm=", "-p", str(pid)]
    answer = subprocess.run(ps, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    match = re.match(r"\s*(?:(?:(\d+)-)?(\d+):)?(\d+):(\d+)\s+(.*\S)", answer.stdout.decode(errors="replace"))
    if not match or os.path.basename(match[5]) != "MEMO":
        return False
    days, hours, minutes, seconds = (int(part or 0) for part in match.groups()[:4])
    started = time.time() - (((days * 24 + hours) * 60 + minutes) * 60 + seconds)
    return started <= first_seen + 2  # ps counts whole seconds


# The vocabulary


def vocabulary():
    """{"Operation": [names], ...} as Event.swift declares them, in its order."""
    try:
        source = re.sub(r"//.*", "", VOCABULARY.read_text(encoding="utf-8"))
    except OSError:
        raise Problem("needs Sources/MemoEvents/Event.swift from the checkout this script is in") from None
    names = {}
    for enum in ["Operation", "Fault", "SkipReason", "Domain"]:
        start = re.search(r"\benum %s\b[^{]*\{" % enum, source)
        body, depth = "", 1
        for character in source[start.end():] if start else "":
            depth += {"{": 1, "}": -1}.get(character, 0)
            if depth == 0:
                break
            body += character if depth == 1 else ""
        names[enum] = []
        for group in re.findall(r"\bcase\s+((?:[^\n,]*,\s*)*[^\n,]*)", body):
            for item in group.split(","):
                match = re.fullmatch(r'\s*`?(\w+)`?\s*(?:=\s*"([^"]*)"\s*)?', item)
                if not match:
                    raise Problem(f"cannot read a case of {enum} in Event.swift: {item.strip()}")
                names[enum].append(match[2] if match[2] is not None else match[1])
        if not names[enum]:
            raise Problem(f"found no {enum} in Event.swift")
    return names


VOCABULARY_COLUMNS = {"Operation": "event", "Fault": "error_type", "SkipReason": "reason", "Domain": "error_domain"}
OUTCOMES = ["ok", "skipped", "failed"]


# The commands


def summary(log, _):
    events = []
    for row in log.query(
        "SELECT event, count(*) AS total, sum(outcome = 'ok') AS ok, sum(outcome = 'skipped') AS skipped,"
        " sum(outcome = 'failed') AS failed, min(ts) AS first, max(ts) AS last FROM events GROUP BY event ORDER BY event"
    ):
        durations = [r["duration_ms"] for r in log.query(
            "SELECT duration_ms FROM events WHERE event = ? AND duration_ms IS NOT NULL ORDER BY duration_ms", row["event"])]

        def rank(percent):
            return durations[math.ceil(len(durations) * percent / 100) - 1] if durations else None

        events.append({
            **row, "failure_rate": round(row["failed"] / row["total"], 4), "timed": len(durations),
            "p50_ms": rank(50), "p95_ms": rank(95), "max_ms": rank(100), "first": iso(row["first"]), "last": iso(row["last"]),
        })
    return {"events": events}


def errors(log, _):
    groups = {}
    for row in log.query("SELECT * FROM events WHERE outcome = 'failed' ORDER BY ts"):
        groups.setdefault((row["event"], row["error_type"], row["error_domain"], row["error_code"]), []).append(row)
    return {"errors": [
        {
            "event": key[0], "error_type": key[1], "error_domain": key[2], "error_code": key[3], "count": len(rows),
            "first": rows[0]["time"], "last": rows[-1]["time"], "sessions": list(dict.fromkeys(row["session"] for row in rows)),
            "revisions": list(dict.fromkeys(row["revision"] for row in rows if row["revision"])),
        }
        for key, rows in sorted(groups.items(), key=lambda group: -len(group[1]))
    ]}


def sessions(log, _):
    return {"sessions": log.sessions()}


def check(log, options):
    problems = []
    if log.invalid:
        problems.append({"problem": "invalid_lines", "count": len(log.invalid), "lines": log.invalid[:20]})
    names = vocabulary()
    known = {column: names[enum] for enum, column in VOCABULARY_COLUMNS.items()}
    for column, allowed in {**known, "outcome": OUTCOMES}.items():
        for row in log.query(f"SELECT {column} AS name, count(*) AS count FROM events WHERE {column} IS NOT NULL GROUP BY {column}"):
            if row["name"] not in allowed:
                problems.append({"problem": "unknown_name", "column": column, **row})
    total, = log.db.execute("SELECT count(*) FROM events").fetchone()
    if not total:
        problems.append({"problem": "no_events"})
    found = log.sessions()
    for session in found:
        if session["missing"]:
            keys = ["session", "missing", "missing_ranges"]
            problems.append({"problem": "missing_events", **{key: session[key] for key in keys}})
        if session["duplicates"]:
            problems.append({"problem": "duplicate_events", "session": session["session"], "count": session["duplicates"]})
        if session["out_of_order"]:
            problems.append({"problem": "out_of_order", "session": session["session"], "count": session["out_of_order"]})
        if session["state"] == "unclean":
            keys = ["session", "pid", "end", "last_event", "revision"]
            problems.append({"problem": "unclean_session", **{key: session[key] for key in keys}})
    if not options.allow_failures:
        problems += [{"problem": "failed", **error} for error in errors(log, options)["errors"]]
    return {"ok": not problems, "events": total, "sessions": len(found), "problems": problems}


def coverage(log, _):
    answer, vocabularies = {}, vocabulary()
    for enum, key in {"Operation": "operations", "Fault": "faults", "SkipReason": "skip_reasons"}.items():
        logged = {row["name"] for row in log.query(f"SELECT DISTINCT {VOCABULARY_COLUMNS[enum]} AS name FROM events")}
        names = vocabularies[enum]
        answer[key] = {"seen": [name for name in names if name in logged], "unseen": [name for name in names if name not in logged]}
    return answer


def sql(log, options):
    allowed = {sqlite3.SQLITE_SELECT, sqlite3.SQLITE_READ, sqlite3.SQLITE_FUNCTION, sqlite3.SQLITE_RECURSIVE}
    log.db.set_authorizer(lambda action, *_: sqlite3.SQLITE_OK if action in allowed else sqlite3.SQLITE_DENY)
    try:
        return {"rows": log.query(options.query)}
    except (sqlite3.Error, sqlite3.Warning) as error:
        raise Problem(f"sql: {error}; one SELECT over the table events, columns {', '.join(COLUMNS)}") from None


def tail(log, options):
    return {"events": log.query("SELECT * FROM events WHERE rowid > (SELECT count(*) FROM events) - ? ORDER BY rowid", options.n)}


# macOS's crash reports


def word(value, pattern=r"[A-Za-z0-9_.]{1,60}"):
    """`value` when it is the kind of short name expected there. Anything else in a report may be private."""
    return value if isinstance(value, str) and re.fullmatch(pattern, value) else None


def crash_time(text):
    return datetime.datetime.strptime(text, "%Y-%m-%d %H:%M:%S.%f %z").timestamp()


def crash(path):
    header, body = path.read_text(encoding="utf-8", errors="replace").split("\n", 1)
    header, body = json.loads(header), json.loads(body)
    bundle = body.get("bundleInfo") or {}
    if (bundle.get("CFBundleIdentifier") or header.get("bundleID") or BUNDLE_ID) != BUNDLE_ID:
        return None
    images = body.get("usedImages") or []
    threads = body.get("threads") or []
    faulting = body.get("faultingThread")
    functions = []
    for frame in threads[faulting].get("frames", []) if isinstance(faulting, int) and faulting < len(threads) else []:
        index = frame.get("imageIndex", -1)
        if 0 <= index < len(images) and images[index].get("name") == "MEMO":
            functions.append(word(frame.get("symbol"), r"[^/\n]{1,400}") or "MEMO + %d" % int(frame.get("imageOffset", 0)))
    exception, termination = body.get("exception") or {}, body.get("termination") or {}
    code, pid = termination.get("code"), body.get("pid")
    ts = crash_time(body.get("captureTime") or header["timestamp"])
    launch = body.get("procLaunch")
    return {
        "time": iso(ts), "ts": ts, "launch": crash_time(launch) if launch else None, "pid": pid if isinstance(pid, int) else None, "exception_type": word(exception.get("type")),
        "signal": word(exception.get("signal")), "termination_namespace": word(termination.get("namespace")),
        "termination_code": code if isinstance(code, int) else None,
        "version": word(bundle.get("CFBundleShortVersionString") or header.get("app_version")), "functions": functions,
    }


def crashes(options):
    folder = options.reports or pathlib.Path.home() / "Library/Logs/DiagnosticReports"
    try:
        paths = sorted(path for path in folder.iterdir() if path.name.startswith("MEMO-") and path.suffix == ".ips")
    except OSError as error:
        if options.reports or not isinstance(error, FileNotFoundError):
            raise Problem(f"cannot read {shown(folder)}: {error.strerror}") from None
        paths = []
    unclean, note = [], None
    try:
        unclean = [session for session in Log(options.dir, None).sessions() if session["state"] == "unclean"]
    except Problem as problem:
        note = str(problem)
    found, unreadable = [], 0
    for path in paths:
        try:
            report = crash(path)
        except (ValueError, KeyError, TypeError, AttributeError, OverflowError, OSError, RecursionError):
            unreadable += 1
            continue
        if not report or (options.since is not None and report["ts"] < options.since):
            continue
        # A pid is reused, so the session must lie within the life of the process that crashed, and be of its version.
        launch, end = report.pop("launch"), report.pop("ts") + 1
        same = [
            session for session in unclean if (session["pid"], session["version"]) == (report["pid"], report["version"])
            and launch is not None and launch - 1 <= since_time(session["start"]) and since_time(session["end"]) <= end]
        match = max(same, key=lambda s: s["end"], default={})
        found.append({**report, **{key: match.get(key) for key in ["session", "revision", "last_event"]}})
    return {"crashes": sorted(found, key=lambda r: r["time"]), "unreadable_reports": unreadable, **({"log": note} if note else {})}


# The command line


def emit(answer):
    """One JSON object with each list item on a line of its own, for grep."""
    def value(item):
        if isinstance(item, list) and item:
            return "[\n  " + ",\n  ".join(json.dumps(entry, allow_nan=False, default=bytes.hex) for entry in item) + "\n ]"
        return json.dumps(item, allow_nan=False)
    print("{\n " + ",\n ".join(f"{json.dumps(key)}: {value(item)}" for key, item in answer.items()) + "\n}")


def options_from(arguments):
    common = argparse.ArgumentParser(add_help=False, argument_default=argparse.SUPPRESS)
    common.add_argument("--dir", type=pathlib.Path, help="the log's folder; else MEMO_LOG_DIR, else ~/Library/Logs/MEMO")
    common.add_argument("--since", type=since_time, metavar="TIME", help="only events from then on: 90m, 24h, 7d or an ISO time (UTC)")
    parser = argparse.ArgumentParser(description=__doc__, parents=[common], formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True, metavar="COMMAND")

    def command(name, answer, text):
        added = commands.add_parser(name, help=text, description=text, parents=[common])
        added.set_defaults(answer=answer)
        return added

    command("summary", summary, "per event: totals by outcome, failure rate, durations, first and last time")
    command("errors", errors, "failures by event, type, domain and code, most frequent first")
    command("sessions", sessions, "each run of MEMO: ended, running, unclean or stepped_aside, and the event numbers it lost")
    command("check", check, "exit 1 on invalid lines, unknown names, lost, repeated or misplaced events, unclean sessions or failures").add_argument(
        "--allow-failures", action="store_true", help="failed operations are no problem")
    command("coverage", coverage, "which operations, faults and skip reasons the log has seen, and which not")
    command("crashes", crashes, "macOS's crash reports for MEMO, matched to unclean sessions").add_argument(
        "--reports", type=pathlib.Path, help="the reports' folder; else ~/Library/Logs/DiagnosticReports")
    command("sql", sql, "one SELECT over the table events").add_argument("query")
    command("tail", tail, "the last N events").add_argument("n", type=int, nargs="?", default=20, metavar="N")
    options = parser.parse_args(arguments)
    if options.command == "tail" and options.n < 1:
        parser.error("tail: N starts at 1")
    options.dir = getattr(options, "dir", None) or pathlib.Path(os.environ.get("MEMO_LOG_DIR") or "~/Library/Logs/MEMO")
    options.dir = options.dir.expanduser()
    options.since = getattr(options, "since", None)
    return options


def main():
    options = options_from(sys.argv[1:])
    try:
        if options.command == "crashes":
            answer = crashes(options)
        else:
            log = Log(options.dir, options.since)
            answer = {**options.answer(log, options), "invalid_lines": len(log.invalid)}
        emit(answer)
    except (Problem, ValueError) as problem:
        print(f"memo-events: {problem}", file=sys.stderr)
        return 2
    return 0 if answer.get("ok", True) else 1


if __name__ == "__main__":
    sys.exit(main())
