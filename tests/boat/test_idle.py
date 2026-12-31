import fcntl
import json
import logging
import os
from pathlib import Path
import runpy
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[2]
idle = runpy.run_path(str(ROOT / "scripts/cloud/idle.py"))["watch"].__globals__
quiet, watch = idle["quiet"], idle["watch"]


def thread(**change):
    return dict(dict(threadId="a", status="completed", updatedAt="2026-12-27T10:44:36.344Z", latestRunId="run-1",
                     waitingForInput=False, blockedOnThreadWait=False, pendingBackgroundTasks=[]), **change)


class QuietTests(unittest.TestCase):
    def test_finished_threads_and_an_empty_list_are_safe(self):
        self.assertIsNotNone(quiet([]))
        self.assertIsNotNone(quiet([thread(updatedAt="2026-12-27T10:44:36Z")]))
        self.assertIsNotNone(quiet([thread(status="idle", latestRunId=None)]))
        for status in ("idle", "completed", "cancelled", "failed", "interrupted", "rolled_back"):
            self.assertIsNotNone(quiet([thread(status=status)]), status)

    def test_one_unsafe_thread_blocks_the_whole_list(self):
        for change in [dict(status="running"), dict(status="starting"), dict(status="waiting"),
                       dict(status="something_new"), dict(status=None), dict(status=["idle"]),
                       dict(waitingForInput=True), dict(waitingForInput=None), dict(waitingForInput=0),
                       dict(blockedOnThreadWait=True), dict(blockedOnThreadWait="false"),
                       dict(pendingBackgroundTasks=[{"id": "task"}]), dict(pendingBackgroundTasks=None),
                       dict(threadId=""), dict(threadId="  "), dict(latestRunId="  "), dict(threadId=7), dict(latestRunId=7), dict(latestRunId=""),
                       dict(updatedAt=None), dict(updatedAt="yesterday"), dict(updatedAt="2026-13-27T10:44:36.344Z")]:
            self.assertIsNone(quiet([thread(), thread(**dict(dict(threadId="b"), **change))]), change)

    def test_missing_fields_and_malformed_lists_block(self):
        for field in thread():
            row = thread()
            del row[field]
            self.assertIsNone(quiet([row]), field)
        for rows in [None, {}, {"error": "offline"}, "[]", [None], ["a"], [[]], [thread(), thread()]]:
            self.assertIsNone(quiet(rows), rows)

    def test_only_activity_changes_the_description(self):
        a, b = thread(), thread(threadId="b")
        before = quiet([a, b])
        self.assertEqual(before, quiet([b, dict(a, title="Renamed", settled=True)]))
        for rows in [[a], [a, b, thread(threadId="c")], [a, dict(b, latestRunId="run-2")],
                     [a, dict(b, status="failed")], [a, dict(b, updatedAt="2026-12-27T10:44:36.345Z")]]:
            self.assertNotEqual(before, quiet(rows))


class Finished(BaseException):
    """End of the simulated period."""


class Machine:
    """A simulated Boat. events maps a time to the query result from then on, or to an exception."""

    def __init__(self, events, until=2000, latency=0, pauses=(), stop_errors=()):
        self.events, self.until, self.latency = events, until, latency
        self.pauses, self.stop_errors = dict(pauses), list(stop_errors)
        self.now = 0
        self.stops = []

    def sample(self):
        result = self.events[max(t for t in self.events if t <= self.now)]
        self.now += self.latency
        if isinstance(result, Exception):
            raise result
        return result

    def sleep(self, seconds):
        self.now += self.pauses.pop(self.now, seconds)
        if self.now > self.until:
            raise Finished

    def stop(self):
        self.stops.append(self.now)
        if self.stop_errors:
            raise self.stop_errors.pop(0)

    def run(self, duration=600, interval=60, max_gap=181):
        try:
            watch(lambda: quiet(self.sample()), self.stop, duration=duration, interval=interval, max_gap=max_gap,
                  clock=lambda: self.now, sleep=self.sleep)
        except Finished:
            pass
        return self.stops


class WatchTests(unittest.TestCase):
    def setUp(self):
        logging.disable(logging.CRITICAL)
        self.addCleanup(logging.disable, logging.NOTSET)

    def test_stops_once_after_the_full_quiet_period(self):
        self.assertEqual(Machine({0: [thread()]}).run(), [600])
        self.assertEqual(Machine({0: []}).run(), [600])

    def test_never_stops_while_work_or_doubt_remains(self):
        for rows in [[thread(status="running")], [thread(waitingForInput=True)], {"error": "offline"}]:
            self.assertEqual(Machine({0: rows}).run(), [])

    def test_work_restarts_the_period(self):
        done = thread(latestRunId="run-2")
        self.assertEqual(Machine({0: [thread()], 300: [thread(status="running")], 480: [done]}).run(), [1080])

    def test_work_that_finishes_between_queries_restarts_the_period(self):
        for rows in [[thread(latestRunId="run-2", updatedAt="2026-12-27T10:50:00.000Z")],
                     [thread(), thread(threadId="b")], []]:
            self.assertEqual(Machine({0: [thread()], 310: rows}).run(), [960])

    def test_failed_queries_do_not_count_as_quiet(self):
        self.assertEqual(Machine({0: [thread()], 300: OSError(), 360: [thread()]}).run(), [960])
        self.assertEqual(Machine({0: OSError()}).run(), [])

    def test_a_long_gap_restarts_the_period_but_a_short_one_does_not(self):
        self.assertEqual(Machine({0: [thread()]}, pauses={300: 181}).run(), [1081])
        self.assertEqual(Machine({0: [thread()]}, pauses={300: 180}).run(), [600])

    def test_backwards_time_and_a_gap_exactly_at_the_limit_reset_the_window(self):
        tick = idle["advance"]
        state = tick(None, {}, 10, 11, 90)
        self.assertIsNone(tick(state, {}, 14, 13, 90))
        self.assertEqual(tick(state, {}, 8, 9, 90).since, 9)
        self.assertEqual(tick(state, {}, 99, 100, 90).since, 100)

    def test_time_spent_inside_slow_queries_is_not_counted_up_front(self):
        interval, latency = 60, 60
        first_eligible_poll = 6 * (interval + latency)
        stopped = Machine({0: [thread()]}, latency=latency).run(duration=600, interval=interval)
        self.assertEqual(stopped, [first_eligible_poll + 2 * latency])
        self.assertEqual(Machine({0: [thread()]}, latency=200).run(), [])

    def test_activity_found_by_the_final_check_prevents_the_stop(self):
        interval, latency = 60, 5
        recheck = 10 * (interval + latency) + latency
        for late in [[thread(status="running")], [thread(latestRunId="run-2")], OSError()]:
            machine = Machine({0: [thread()], recheck: late}, until=1000, latency=latency)
            self.assertEqual(machine.run(interval=interval), [])
        machine = Machine({0: [thread()]}, until=1000, latency=latency)
        self.assertEqual(machine.run(interval=interval), [recheck + latency])

    def test_a_failed_stop_is_retried_after_another_full_period(self):
        self.assertEqual(Machine({0: [thread()]}, stop_errors=[OSError()]).run(), [600, 1260])

    def test_timing_that_could_stop_at_once_or_never_is_rejected(self):
        for timing in [dict(duration=0), dict(duration=-1), dict(interval=0), dict(interval=60, max_gap=59)]:
            self.assertRaises(ValueError, Machine({0: []}).run, **timing)


class BoatTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.state = self.home / "state"
        self.state.mkdir()
        (self.home / "memo").mkdir()
        db = self.home / ".t3/userdata/statev2.sqlite"
        db.parent.mkdir(parents=True)
        self.db = sqlite3.connect(db)
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE projection_projects(project_id, deleted_at);
            CREATE TABLE orchestration_v2_projection_threads(thread_id, archived_at, deleted_at);
            CREATE TABLE orchestration_v2_projection_runs(completed_at);
            INSERT INTO projection_projects VALUES ('first',NULL),('second',NULL),('deleted',1);
            INSERT INTO orchestration_v2_projection_threads VALUES ('a',NULL,NULL),('b',NULL,NULL),
                ('archived',1,NULL),('deleted',NULL,1);
        """)
        self.listed = {"first": [thread(projectId="first")], "second": [thread(threadId="b", projectId="second")]}
        self.terminals = " 100 100 pts/1\n 101 101 pts/0\n"
        for mock in (patch.dict(idle, HOME=self.home, STATE=self.state),
                     patch("subprocess.check_output", side_effect=self.respond)):
            mock.start()
            self.addCleanup(mock.stop)

    def respond(self, args, **kwargs):
        if args[0] == "ps":
            return self.terminals
        self.assertEqual(args[0], self.home / ".t3/runtime/versions/1.2.3/t3")
        self.assertEqual(args[1:4], ["thread", "list", "--project"])
        self.assertEqual(args[5:], ["--json"])
        self.assertEqual(kwargs["cwd"], self.home / "memo")
        self.assertGreater(kwargs["timeout"], 0)
        data = self.listed[args[4]]
        if isinstance(data, Exception):
            raise data
        return json.dumps(data)

    def sample(self):
        return idle["sample"]("1.2.3")

    def test_other_project_and_unfinished_runs(self):
        self.assertEqual(set(self.sample()[0]), {"a", "b"})
        for change in [dict(status="running"), dict(waitingForInput=True), dict(blockedOnThreadWait=True),
                       dict(pendingBackgroundTasks=["active"])]:
            with patch.dict(self.listed["second"][0], change):
                self.assertIsNone(self.sample())
        self.db.execute("INSERT INTO orchestration_v2_projection_runs VALUES (NULL)")
        self.db.commit()
        self.assertIsNone(self.sample())

    def test_partial_results_timeouts_and_wrong_project(self):
        for rows in [[], [thread(projectId="first", threadId="b")], [thread(projectId="second")], {}]:
            self.listed["second"] = rows
            self.assertRaises(ValueError, self.sample)
        self.listed["second"] = subprocess.TimeoutExpired("demo", 2)
        self.assertRaises(subprocess.TimeoutExpired, self.sample)
        self.db.execute("DELETE FROM projection_projects")
        self.db.commit()
        self.assertRaises(ValueError, self.sample)

    def test_active_terminal_transfer_and_previous_activity(self):
        before = self.sample()
        self.terminals += " 100 123 pts/1\n"
        self.assertIsNone(self.sample())
        self.terminals = " 100 100 pts/1\n"
        transfer = self.state / "transfer.demo"
        transfer.touch()
        self.assertIsNone(self.sample())
        os.utime(transfer, (10, 10))
        self.assertEqual(self.sample(), before)
        (self.state / "activity").touch()
        self.assertNotEqual(self.sample(), before)

    def test_manual_stop_locks_out_transfer_through_the_check_and_request(self):
        with (self.state / "activity.lock").open("a") as other:
            def locked(machine):
                self.assertRaises(BlockingIOError, fcntl.flock, other, fcntl.LOCK_EX | fcntl.LOCK_NB)

            sample = idle["sample"]
            def check(version):
                locked(version)
                return sample(version)
            stop = idle["stop_if_quiet"]
            with patch.dict(idle, sample=check, request_stop=Mock(side_effect=locked)):
                (self.state / "transfer.test").touch()
                self.assertFalse(stop("bx_test", "1.2.3"))
                idle["request_stop"].assert_not_called()
                (self.state / "transfer.test").unlink()
                self.assertTrue(stop("bx_test", "1.2.3"))
                idle["request_stop"].assert_called_once_with("bx_test")
                fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_machine_clone_cannot_stop_the_source(self):
        with patch.dict(os.environ), patch("subprocess.run") as run:
            for machine in [None, "bx_copy"]:
                if machine:
                    os.environ["BOAT_ID"] = machine
                else:
                    os.environ.pop("BOAT_ID", None)
                self.assertRaisesRegex(ValueError, "Wrong Boat", idle["request_stop"], "bx_test")
                self.assertRaisesRegex(ValueError, "Wrong Boat", idle["monitor"], "bx_test", "1.2.3", 15)
            run.assert_not_called()

    @patch.dict(os.environ, BOAT_ID="bx_test")
    def test_local_stop_credential_and_failure(self):
        path = self.state / "stop.json"
        path.write_text(json.dumps(dict(machine="bx_test", secret="fixture", id="key")))
        path.chmod(0o644)
        with patch("subprocess.run") as run:
            stop = idle["request_stop"]
            self.assertRaises(PermissionError, stop, "bx_test")
            path.chmod(0o600)
            self.assertRaises(ValueError, stop, "other")
            run.assert_not_called()
            run.return_value = Mock(stdout=b'{"id":"wrong"}\n')
            self.assertRaises(ValueError, stop, "bx_test")
            run.return_value = Mock(stdout=b'{"id":"bx_test"}\n')
            stop("bx_test")
            self.assertEqual(run.call_args.args[0][-3:], ["stop", "--exact", "bx_test"])
            self.assertNotIn("fixture", run.call_args.args[0])
            self.assertEqual(set(run.call_args.kwargs["env"]), {"HOME", "PATH", "BOAT_API_KEY"})
            self.assertTrue(run.call_args.kwargs["check"])

    def test_missing_stale_and_previous_process_status_are_not_healthy(self):
        with patch("subprocess.check_output", return_value="78\n"), patch("time.time", return_value=120):
            status = idle["status"]
            self.assertFalse(status())
            for pid, when, active in [(78, 35, True), (78, 30, False), (78, 121, False), (77, 120, False)]:
                (self.state / "status.json").write_text(json.dumps(dict(pid=pid, observed=when)))
                self.assertEqual(bool(status()), active)


if __name__ == "__main__":
    unittest.main()
