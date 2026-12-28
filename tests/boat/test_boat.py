import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[2]


def git(directory, *args):
    return subprocess.check_output(["git", *args], cwd=directory, text=True).strip()


class MachineTests(unittest.TestCase):
    def setUp(self):
        self.api = runpy.run_path(str(ROOT / "scripts/boat"))["main"].__globals__
        self.boat = self.api["boat"] = Mock()
        self.server = self.api["server"] = Mock()
        self.info = dict(access="owner", team=None, labels={"memo": "demo"}, environment="demo",
                         environmentVersion=2, monitoring=False, snapshots=True, id="box", state="idle",
                         snapshotCompletedAt="before")

    def test_only_public_github_urls_for_memo(self):
        self.api["git"] = remote = Mock()
        for url in ["https://github.com/demo/memo", "git@github.com:demo/memo.git", "ssh://git@github.com/demo/memo.git"]:
            remote.return_value = url
            self.assertEqual(self.api["repository"](), "https://github.com/demo/memo.git")
        for url in ["https://name@github.com/demo/memo", "git@github.com:demo/another.git",
                    "file:///tmp/memo", "https://github.com.invalid/demo/memo"]:
            remote.return_value = url
            self.assertRaises(SystemExit, self.api["repository"])

    def test_no_reuse_of_wrong_machine(self):
        for change in [dict(team="other"), dict(monitoring=True), dict(snapshots=False),
                       dict(access="guest"), dict(labels={}), dict(environmentVersion=3), dict(environment="other")]:
            self.boat.side_effect = [{"sandboxes": [self.info]}, {"sandbox": dict(self.info, **change)}]
            self.assertRaises(SystemExit, self.api["find_machine"], "demo", 2)
        self.boat.side_effect = [{"sandboxes": [self.info, self.info]}]
        self.assertRaises(SystemExit, self.api["find_machine"], "demo", 2)

    def test_environment_cannot_inherit_other_credentials(self):
        config = dict(name="demo", effective=self.api["ACCESS"], secretFiles=[], variables=0,
                      selectedRepositories=[], isDefault=False, latestVersionNumber=2)
        for change in [dict(isDefault=True), dict(secretFiles=["x"]), dict(variables=1),
                       dict(selectedRepositories=["x"]), dict(effective=dict(config["effective"], passGithub=True))]:
            self.boat.side_effect = [{"environments": [config]}, {"environment": dict(config, **change)}]
            self.assertRaises(SystemExit, self.api["environment"], "demo", True)

    def test_refuse_uncovered_starts(self):
        for limits in [(False, 0, 90000), (True, 1, 90000), (True, 0, 899)]:
            self.boat.return_value = dict(zip(("canStart", "nextStartDollars", "creditBalanceSeconds"), limits))
            with patch.dict(os.environ, MEMO_BOAT_IDLE_MINUTES="15"):
                self.assertRaises(SystemExit, self.api["start"], "repo", "demo", 2, None)
        self.assertTrue(all(c.args == ("limits",) for c in self.boat.call_args_list))

    def test_idle_setting_and_included_credit_boundary(self):
        with patch.dict(os.environ):
            os.environ.pop("MEMO_BOAT_IDLE_MINUTES", None)
            self.assertEqual(self.api["idle_minutes"](), 15)
            for value in ["0", "-1", "1.5", "360s", "1\n2", ""]:
                os.environ["MEMO_BOAT_IDLE_MINUTES"] = value
                self.assertRaises(SystemExit, self.api["start"], "repo", "demo", 2, self.info)
            self.boat.assert_not_called()
            os.environ["MEMO_BOAT_IDLE_MINUTES"] = "2"
            self.boat.return_value = dict(canStart=True, nextStartDollars=0, creditBalanceSeconds=120)
            self.api["check_allowance"]()
            self.boat.return_value["creditBalanceSeconds"] = 119
            self.assertRaises(SystemExit, self.api["check_allowance"])

    def test_new_and_resume_have_no_fixed_lifetime(self):
        self.api["git"] = Mock(return_value="abcdef HEAD")
        self.api["find_machine"] = Mock(return_value=self.info)
        for before, command in [(None, "new"), (dict(self.info, state="stopped"), "resume")]:
            self.boat.reset_mock()
            self.boat.side_effect = [dict(canStart=True, nextStartDollars=0, creditBalanceSeconds=900), dict(id="box")]
            with patch.dict(os.environ, MEMO_BOAT_IDLE_MINUTES="15"), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(self.api["start"]("repo", "demo", 2, before)[0], self.info)
            args = self.boat.call_args_list[-1].args
            self.assertEqual(args[0], command)
            self.assertNotIn("--ttl", args)
            self.assertNotIn("--no-auto-stop", args)

    def test_deadline_removed_after_live_monitor_only(self):
        ensure = self.api["ensure_monitor"]
        self.api["ensure_key"] = key = Mock()
        self.api["remote"] = remote = Mock()
        info = dict(self.info, archiveAfter="old")
        for state in [dict(phase="query-error", minutes=3), dict(phase="idle", minutes=4)]:
            remote.return_value = json.dumps(state)
            self.assertRaises(SystemExit, ensure, info, 3)
            self.boat.assert_not_called()
        key.side_effect = SystemExit()
        self.assertRaises(SystemExit, ensure, info, 3)
        self.boat.assert_not_called()
        key.side_effect = None
        for phase in ("busy", "idle"):
            self.boat.reset_mock()
            remote.return_value = json.dumps(dict(phase=phase, minutes=3))
            self.boat.side_effect = [dict(id="box"), dict(sandbox=dict(info, archiveAfter=None))]
            ensure(info, 3)
            self.assertEqual([c.args for c in self.boat.call_args_list],
                             [("extend", "box", "--no-auto-stop"), ("info", "box")])
        self.boat.reset_mock()
        ensure(dict(info, archiveAfter=None), 3)
        self.boat.assert_not_called()
        self.boat.side_effect = [dict(id="box"), dict(sandbox=info)]
        self.assertRaises(SystemExit, ensure, info, 3)

    def test_stop_capability_is_only_for_this_machine(self):
        key = dict(id="fixture-id", name="memo-idle-box", teamId=None, expired=False, neverExpires=True,
                   scope=dict(actions=["sandbox.stop"], sandboxes=["box"], environments=[], restriction="limited"))
        valid = self.api["scoped_stop"]
        self.assertTrue(valid(key, "box"))
        for change in [dict(sandboxes=[]), dict(sandboxes=["box", "other"]), dict(actions=["sandbox.exec"]),
                       dict(actions=["sandbox.stop", "sandbox.info"]), dict(environments=["all"]), dict(restriction="full")]:
            with patch.dict(key["scope"], change):
                self.assertFalse(valid(key, "box"))
        for change in [dict(teamId="org"), dict(neverExpires=False), dict(expired=True), dict(name="other")]:
            self.assertFalse(valid(dict(key, **change), "box"))
        self.api["idle_command"] = Mock(return_value="fixture-id")
        self.boat.return_value = dict(apiKeys=[key])
        self.api["ensure_key"]("box")
        self.boat.assert_called_once_with("api-key", "list")
        self.boat.reset_mock()
        self.api["idle_command"].return_value = ""
        self.boat.side_effect = [dict(apiKey=dict(key, teamId="other"), secret="never-print"), {}]
        self.assertRaises(SystemExit, self.api["ensure_key"], "box")
        self.assertEqual(self.boat.call_args.args, ("api-key", "revoke", "fixture-id"))
        self.assertNotIn("never-print", str(self.boat.call_args_list))

    def test_transfer_protection_ends_on_failure(self):
        self.api["remote"] = remote = Mock(return_value="transfer.0123456789")
        with self.assertRaisesRegex(RuntimeError, "cancel"):
            with self.api["activity"]("box"):
                raise RuntimeError("cancel")
        self.assertEqual(remote.call_count, 2)
        self.assertIn("activity.lock", remote.call_args.args[1])
        self.assertEqual(remote.call_args.args[2], "transfer.0123456789")

    def test_missing_mac_skills_keep_the_boat_usable(self):
        self.api["remote"] = remote = Mock()
        with patch("runpy.run_path", return_value={"build": Mock(side_effect=RuntimeError("private details"))}):
            with contextlib.redirect_stderr(io.StringIO()) as warning:
                self.api["sync_pstack"]("box")
        self.assertIn("変更しません", warning.getvalue())
        self.assertNotIn("private details", warning.getvalue())
        remote.assert_not_called()

    def test_failed_skill_sync_does_not_hide_the_running_environment(self):
        descriptor = dict(platform=dict(os="linux"), label="MEMO · Boat", environmentId="env")
        self.api["remote"] = remote = Mock(return_value=json.dumps(descriptor))
        self.api["ensure_monitor"] = monitor = Mock()
        for error in [SystemExit("redacted"), OSError("redacted"), subprocess.TimeoutExpired("redacted", 30)]:
            self.api["sync_pstack"] = Mock(side_effect=error)
            with contextlib.redirect_stderr(io.StringIO()) as warning, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(self.api["setup"]("repo", self.info, ""), "env")
            self.assertIn("同期に失敗", warning.getvalue())
            self.assertNotIn("redacted", warning.getvalue())
            monitor.assert_called_once()
            monitor.reset_mock()
        self.assertEqual(remote.call_count, 6)

    def test_monitor_failure_halts_launch_before_installing_the_toolchain(self):
        descriptor = dict(platform=dict(os="linux"), label="MEMO · Boat", environmentId="env")
        self.api["remote"] = remote = Mock(return_value=json.dumps(descriptor))
        self.api["ensure_monitor"] = Mock(side_effect=SystemExit("monitor"))
        self.api["sync_pstack"] = sync = Mock()
        self.assertRaisesRegex(SystemExit, "monitor", self.api["setup"], "repo", self.info, "")
        remote.assert_called_once()
        sync.assert_not_called()

    def test_manual_stop_uses_the_same_whole_machine_check(self):
        for value in ["busy", "unknown", "", "unexpected"]:
            self.api["idle_command"] = command = Mock(return_value=value)
            self.assertRaises(SystemExit, self.api["stop"], self.info)
            command.assert_called_once_with("box", "stop", "box", self.api["T3"])
        self.boat.assert_not_called()

    def test_manual_resume_without_t3_explains_how_to_recover(self):
        boat = runpy.run_path(str(ROOT / "scripts/boat"))["boat"]
        error = "No running T3 Code server uses /home/user/.t3. Start T3 Code, then retry."
        failure = Mock(returncode=1, stdout=json.dumps({"stderr": error}))
        with patch("subprocess.run", return_value=failure):
            self.assertRaisesRegex(SystemExit, "Boat で開く", boat, "exec", "box")

    def test_no_mac_stop_when_guard_is_busy_lost_or_unresponsive(self):
        with patch("subprocess.Popen") as start, patch("select.select") as wait, contextlib.redirect_stdout(io.StringIO()):
            for signal, output, code in [([], b"quiet\n", None), ([1], b"", 1), ([1], b"busy\n", None),
                                         ([1], b"quiet\n", 1), ([1], b"other\n", None)]:
                wait.return_value = signal, [], []
                proc = start.return_value.__enter__.return_value
                proc.stdout.readline.return_value = output
                proc.poll.return_value = code
                self.assertRaisesRegex(SystemExit, "Boat で開く", self.api["stop_from_mac"], "box")
                proc.stdin.close.assert_called()
            self.boat.assert_not_called()

    def test_missing_key_uses_verified_live_guard_then_mac_stop_and_snapshot(self):
        self.api["idle_command"] = Mock(side_effect=SystemExit("key revoked"))
        saved = dict(self.info, state="stopped", snapshotAvailable=True, lastSnapshotStatus="completed",
                     snapshotCompletedAt="after", snapshotVerifiedAt="after")
        self.boat.side_effect = [dict(sandbox=self.info), dict(id="box"), dict(sandbox=saved)]
        with patch("subprocess.Popen") as start, patch("select.select", return_value=([1], [], [])), \
                contextlib.redirect_stdout(io.StringIO()) as out:
            proc = start.return_value.__enter__.return_value
            proc.stdout.readline.return_value = b"quiet\n"
            proc.poll.return_value = None
            self.api["stop"](self.info)
            self.assertIn("保存して停止しました", out.getvalue())
            proc.stdin.close.assert_called_once()
            self.assertEqual([c.args for c in self.boat.call_args_list],
                             [("info", "box"), ("stop", "--exact", "box"), ("info", "box")])

    def test_old_snapshot_does_not_count_as_a_successful_save(self):
        self.api["idle_command"] = Mock(return_value="stopping")
        old = dict(self.info, state="stopped", snapshotAvailable=True, lastSnapshotStatus="completed",
                   snapshotVerifiedAt="before")
        self.boat.side_effect = [dict(sandbox=old)]
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertRaises(SystemExit, self.api["stop"], self.info)

    def test_stop_disconnect_still_needs_a_new_verified_snapshot(self):
        self.api["idle_command"] = Mock(side_effect=SystemExit("exec disconnected"))
        done = dict(self.info, state="stopped", snapshotAvailable=True, lastSnapshotStatus="completed",
                    snapshotCompletedAt="new", snapshotVerifiedAt="new")
        self.boat.side_effect = [dict(sandbox=dict(self.info, state="stopping")), dict(sandbox=done)]
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.api["stop"](self.info)
        self.assertIn("保存して停止しました", out.getvalue())
        self.assertEqual([c.args for c in self.boat.call_args_list], [("info", "box"), ("info", "box")])

    def test_private_url_and_fragment(self):
        host = dict(sandboxId="box", port=self.api["PORT"], isProtected=True, localhost=True,
                    url="https://example.boat.dev?_token=example&_generation=4")
        for change in [dict(isProtected=False), dict(localhost=False), dict(sandboxId="other"), dict(port=1),
                       dict(url="http://example.boat.dev?_token=example"), dict(url="https://example.boat.dev"),
                       dict(url="https://?_token=example"), dict(url="https://name@example.boat.dev?_token=example"),
                       dict(url="https://example.boat.dev.invalid?_token=example")]:
            self.boat.return_value = dict(host, **change)
            self.assertRaises(SystemExit, self.api["pairing_url"], "box", None, "web")
        self.server.assert_not_called()
        self.boat.return_value = host
        self.server.return_value = {"credential": "a+b/c"}
        url = urlsplit(self.api["pairing_url"]("box", None, "phone"))
        self.assertEqual((url.path, url.query), ("/pair", "_token=example&_generation=4"))
        self.assertEqual(parse_qs(url.fragment), {"token": ["a+b/c"]})

    def test_native_desktop_pairing_wraps_the_verified_loopback(self):
        self.api["forward"] = Mock(return_value="http://127.0.0.1:40123")
        self.server.return_value = {"credential": "a+b/c"}
        url = urlsplit(self.api["pairing_url"]("box", "server", "open"))
        self.assertEqual((url.scheme, url.netloc), ("t3code", "pair"))
        self.assertEqual(parse_qs(url.query)["pairingUrl"], ["http://127.0.0.1:40123/pair#token=a%2Bb%2Fc"])
        self.boat.assert_not_called()

    def test_status_shows_only_the_verified_mac_link(self):
        self.api["remote"] = Mock(return_value=json.dumps({"environmentId": "mine"}))
        response = Mock(status=200)
        response.read.return_value = b'{"environmentId":"mine"}'
        with patch.dict(self.api, HTTPConnection=Mock()) as api, patch("subprocess.Popen") as start:
            connection = api["HTTPConnection"]
            connection.return_value.getresponse.return_value = response
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.api["show_link"]("box")
            host, port = connection.call_args.args
            self.assertEqual(host, "127.0.0.1")
            self.assertIn(f"http://127.0.0.1:{port}", out.getvalue())
            self.assertNotIn("mine", out.getvalue())
            start.assert_not_called()
            self.server.assert_not_called()

    def test_status_hides_redirects_disconnections_and_other_servers(self):
        for peer, status, data in [("mine", 302, b'{"environmentId":"mine"}'),
                                   ("mine", 200, b'{"environmentId":"other"}'),
                                   ("mine", 200, b'not JSON'), ("mine", 200, b'null'),
                                   ("", 200, b'{"environmentId":""}'), (None, 200, b'{}')]:
            self.api["remote"] = Mock(return_value=json.dumps({"environmentId": peer}) if peer else "")
            with patch.dict(self.api, HTTPConnection=Mock()) as api:
                local = api["HTTPConnection"].return_value
                local.getresponse.return_value.status = status
                local.getresponse.return_value.read.return_value = data
                out = io.StringIO()
                with contextlib.redirect_stdout(out):
                    self.api["show_link"]("box")
                self.assertNotIn("http", out.getvalue())
                self.assertIn("Boat で開く", out.getvalue())
                self.assertLessEqual(local.request.call_count, 1)
        self.api["remote"] = Mock(return_value='{"environmentId":"mine"}')
        with patch.dict(self.api, HTTPConnection=Mock()) as api, contextlib.redirect_stdout(io.StringIO()) as out:
            api["HTTPConnection"].return_value.request.side_effect = ConnectionRefusedError()
            self.api["show_link"]("box")
            self.assertNotIn("http", out.getvalue())

    def test_forward_validates_the_peer_before_display_or_pairing(self):
        self.api["forwarded_id"] = Mock(side_effect=["other", None, "expected"])
        with patch("subprocess.Popen") as start, patch("time.sleep"), contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertRaises(SystemExit, self.api["pairing_url"], "box", "", "open")
            self.assertRaises(SystemExit, self.api["pairing_url"], "box", "expected", "open")
            self.assertEqual(out.getvalue(), "")
            self.server.assert_not_called()
            start.assert_not_called()
            self.server.return_value = {"credential": "demo-secret"}
            link = self.api["pairing_url"]("box", "expected", "open")
            start.assert_called_once()
            address = out.getvalue().split()[-1]
            self.assertTrue(address.startswith("http://127.0.0.1:"))
            self.assertEqual(parse_qs(urlsplit(link).query)["pairingUrl"], [address + "/pair#token=demo-secret"])
            self.assertNotIn("demo-secret", out.getvalue())

    def test_recovering_forward_can_outlive_a_failed_second_process(self):
        self.api["forwarded_id"] = Mock(side_effect=[None, None, None, "expected"])
        with patch("subprocess.Popen") as start, patch("time.sleep"), contextlib.redirect_stdout(io.StringIO()):
            start.return_value.poll.return_value = 1
            url = self.api["forward"]("box", "expected")
            self.assertEqual(url, f'http://127.0.0.1:{self.api["local_port"]("box")}')
            start.assert_called_once()
            start.return_value.terminate.assert_not_called()

    def test_recovery_expires_without_pairing_or_killing_a_different_tunnel(self):
        self.api["forwarded_id"] = Mock(return_value=None)
        with patch("subprocess.Popen") as start, patch("time.sleep"), patch("time.monotonic", side_effect=[0, 1, 30, 60]):
            start.return_value.poll.return_value = 1
            self.assertRaises(SystemExit, self.api["pairing_url"], "box", "expected", "open")
            self.server.assert_not_called()
            start.assert_called_once()
            start.return_value.terminate.assert_not_called()

    def test_reopen_uses_the_same_mac_without_creating_more_sessions(self):
        self.api["forward"] = Mock(return_value="http://127.0.0.1:40123")
        self.api["launch_app"] = launch = Mock()
        with tempfile.TemporaryFile(mode="a+") as lock:
            name = self.api["desktop_label"](lock)
            self.assertEqual(self.api["desktop_label"](lock), name)
        session = {"method": "dpop-access-token", "client": {"label": name}, "sessionId": "first"}
        self.server.return_value = [session]
        with contextlib.redirect_stdout(io.StringIO()):
            self.api["open_desktop"]("box", "server", name)
        launch.assert_called_once_with("focus")
        self.api["forward"].assert_called_once_with("box", "server")
        self.server.assert_called_once_with("box", "auth", "session", "list", "--json")

    def test_initial_registration_waits_for_the_matching_desktop(self):
        self.api["forward"] = Mock(return_value="http://127.0.0.1:40123")
        self.api["launch_app"] = launch = Mock()
        session = dict(method="dpop-access-token", client={"label": "current"}, sessionId="new")
        other = [dict(session, client={"label": "other"}), dict(session, method="browser-session-cookie")]
        self.server.side_effect = [other, dict(credential="example"), other, [session]]
        with patch("time.sleep") as delay, contextlib.redirect_stdout(io.StringIO()):
            self.api["open_desktop"]("box", "server", "current")
        delay.assert_called_once()
        self.assertIn("token%3Dexample", launch.call_args.args[1])

    def test_repair_cannot_succeed_just_because_an_old_session_exists(self):
        self.api["forward"] = Mock(return_value="http://127.0.0.1:40123")
        self.api["launch_app"] = Mock()
        old = [dict(method="dpop-access-token", client={"label": "current"}, sessionId="old")]
        self.server.side_effect = [old, dict(credential="example"), old]
        with patch("time.monotonic", side_effect=[10, 11, 31]), patch("time.sleep"):
            self.assertRaisesRegex(SystemExit, "登録を確認できません", self.api["open_desktop"],
                                   "box", "server", "current", True)

    def test_project_menu_is_explicit(self):
        config = json.loads((ROOT / "t3.json").read_text())
        self.assertEqual(config["defaultThreadEnvMode"], "worktree")
        self.assertTrue(all(not s.get("runOnWorktreeCreate") for s in config["scripts"]))
        self.assertEqual({s["command"] for s in config["scripts"]},
                         {'"$T3CODE_PROJECT_ROOT/scripts/boat" ' + action for action in
                          ("open", "web", "phone", "status", "stop")} |
                         {'"$T3CODE_PROJECT_ROOT/scripts/boat-check.sh"'})


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    suite = unittest.defaultTestLoader.discover(str(Path(__file__).parent))
    sys.exit(not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful())
