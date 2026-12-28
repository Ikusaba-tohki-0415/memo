"""Watch every T3 project on this Boat. Run as the same user as the T3 server."""

from contextlib import contextmanager, nullcontext
from datetime import datetime
import fcntl
import json
import logging
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time
from typing import NamedTuple

HOME = Path.home()
STATE = HOME / ".local/state/memo-boat"
FINISHED = ("idle", "completed", "cancelled", "failed", "interrupted", "rolled_back")
INTERVAL = 30
MAX_GAP = 3 * INTERVAL
SERVICE = "memo-boat-idle.service"


def quiet(rows):
    """Return a fingerprint of a quiet set, including the empty set. None blocks a stop."""
    if not isinstance(rows, list):
        return None
    snapshot = {}
    for row in rows:
        try:
            thread, run, status, updated = (row[k] for k in ("threadId", "latestRunId", "status", "updatedAt"))
            if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z", updated):
                return None
            datetime.strptime(updated, "%Y-%m-%dT%H:%M:%S.%fZ" if "." in updated else "%Y-%m-%dT%H:%M:%SZ")
            safe = (isinstance(thread, str) and thread.strip() and thread not in snapshot
                    and (run is None or isinstance(run, str) and run.strip())
                    and status in FINISHED
                    and row["waitingForInput"] is False
                    and row["blockedOnThreadWait"] is False
                    and row["pendingBackgroundTasks"] == [])
        except (KeyError, TypeError, ValueError):
            return None
        if not safe:
            return None
        snapshot[thread] = (status, run, updated)
    return snapshot


class Quiet(NamedTuple):
    fingerprint: object
    since: float
    seen: float

    def lasted(self, duration):
        return self.seen - self.since >= duration


def advance(state, fingerprint, began, ended, max_gap):
    if fingerprint is None or ended < began:
        return None
    if state and fingerprint == state.fingerprint and state.seen <= began and ended - state.seen < max_gap:
        return state._replace(seen=began)
    return Quiet(fingerprint, since=ended, seen=began)


def watch(sample, stop, *, duration, interval=INTERVAL, max_gap=MAX_GAP, clock=time.monotonic,
          sleep=time.sleep, report=lambda phase, seconds: None, guard=nullcontext):
    if not (0 < interval < max_gap and duration > 0):
        raise ValueError("Invalid idle interval")

    def observe(previous):
        began = clock()
        current = advance(previous, sample(), began, clock(), max_gap)
        if current:
            report("idle", max(0, int(current.seen - current.since)))
        else:
            report("busy", 0)
        return current

    state = None
    while True:
        phase = "query-error"
        try:
            state = observe(state)
            if state and state.lasted(duration):
                with guard():
                    state = observe(state)
                    if state and state.lasted(duration):
                        phase = "stop-error"
                        report("stopping", duration)
                        stop()
                        return
        except Exception as error:
            logging.warning("%s: %s", phase, type(error).__name__)
            report(phase, 0)
            state = None
        sleep(interval)


def threads(home, version):
    t3 = home / ".t3/runtime/versions" / version / "t3"
    db = (home / ".t3/userdata/statev2.sqlite").as_uri() + "?mode=ro"
    deadline = time.monotonic() + 20
    connection = sqlite3.connect(db, uri=True, timeout=2)
    try:
        projects = connection.execute("SELECT project_id FROM projection_projects WHERE deleted_at IS NULL").fetchall()
        if not projects:
            raise ValueError("No T3 projects")
        rows = []
        for (project,) in projects:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("T3 project list")
            result = subprocess.check_output([t3, "thread", "list", "--project", project, "--json"],
                                             cwd=home / "memo", timeout=remaining)
            listed = json.loads(result)
            if not isinstance(listed, list) or any(row["projectId"] != project for row in listed):
                raise ValueError("Invalid T3 thread list")
            rows.extend(listed)
        expected = connection.execute("""
            SELECT thread_id FROM orchestration_v2_projection_threads
            WHERE archived_at IS NULL AND deleted_at IS NULL
        """)
        ids = {row["threadId"] for row in rows}
        if len(ids) != len(rows) or any(thread not in ids for (thread,) in expected):
            raise ValueError("Incomplete T3 thread list")
        if connection.execute("SELECT 1 FROM orchestration_v2_projection_runs WHERE completed_at IS NULL LIMIT 1").fetchone():
            return None
        return quiet(rows)
    finally:
        connection.close()


def terminal_busy():
    processes = subprocess.check_output(["ps", "-eo", "sid=,tpgid=,tty="], text=True, timeout=4)
    for line in processes.splitlines():
        session, foreground, tty = line.split()
        if tty.startswith("pts/") and int(foreground) > 0 and session != foreground:
            return True
    return False


@contextmanager
def exclusive():
    with (STATE / "activity.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def sample(version):
    fingerprint = threads(HOME, version)
    if fingerprint is None or terminal_busy():
        return None
    for marker in STATE.glob("transfer.*"):
        if time.time() - marker.stat().st_mtime < 30 * 60:
            return None
    stamp = STATE / "activity"
    return fingerprint, stamp.stat().st_mtime_ns if stamp.exists() else 0


def credential(machine):
    path = STATE / "stop.json"
    if path.is_symlink() or path.stat().st_mode & 0o077 or path.stat().st_uid != os.getuid():
        raise PermissionError("Insecure Boat key")
    data = json.loads(path.read_text())
    if data["machine"] != machine or not data["secret"] or not data["id"]:
        raise ValueError("Invalid Boat key")
    return data


def request_stop(machine):
    if os.environ.get("BOAT_ID") != machine:
        raise ValueError("Wrong Boat machine")
    env = dict(HOME=str(HOME), PATH="/usr/local/bin:/usr/bin:/bin", BOAT_API_KEY=credential(machine)["secret"])
    result = subprocess.run(["/usr/local/bin/boat", "--no-update", "--json", "stop", "--exact", machine],
                            env=env, capture_output=True, timeout=40, check=True)
    if json.loads(result.stdout.splitlines()[-1])["id"] != machine:
        raise ValueError("Unexpected stop target")


def stop_if_quiet(machine, version):
    with exclusive():
        if sample(version) is None:
            return False
        request_stop(machine)
        return True


def monitor(machine, version, minutes):
    if os.environ.get("BOAT_ID") != machine:
        raise ValueError("Wrong Boat machine")
    credential(machine)
    last = None

    def report(phase, seconds):
        nonlocal last
        if phase != last:
            print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), phase, flush=True)
            last = phase
        data = dict(phase=phase, seconds=seconds, minutes=minutes, pid=os.getpid(), observed=time.time())
        path = STATE / "status.tmp"
        path.write_text(json.dumps(data))
        path.replace(STATE / "status.json")

    watch(lambda: sample(version), lambda: request_stop(machine), duration=minutes * 60, report=report, guard=exclusive)


def status():
    pid = subprocess.check_output(["systemctl", "--user", "show", SERVICE, "-p", "MainPID", "--value"],
                                  text=True, timeout=5).strip()
    path = STATE / "status.json"
    if pid and pid != "0" and path.exists():
        data = json.loads(path.read_text())
        if str(data["pid"]) == pid and 0 <= time.time() - data["observed"] < MAX_GAP:
            return data
    return {}


if __name__ == "__main__":
    os.umask(0o077)
    action, *args = sys.argv[1:]
    if action == "watch":
        monitor(args[0], args[1], int(args[2]))
    elif action == "check":
        print("quiet" if sample(args[0]) is not None else "busy")
    elif action == "stop":
        print("stopping" if stop_if_quiet(*args) else "busy")
    elif action == "key":
        try:
            print(credential(args[0])["id"])
        except (OSError, ValueError, KeyError, TypeError):
            print("")
    elif action == "status":
        print(json.dumps(status()))
    else:
        raise SystemExit("Unknown monitor operation")
