import hashlib
import json
import os
from pathlib import Path
import runpy
import tarfile
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
build = runpy.run_path(str(ROOT / "scripts/cloud/pstack.py"))["build"]


def write(path, content=b"fixture"):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content)
    return path


class PstackTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.archive = self.home / "tools.tar.gz"
        self.codex, self.claude = [], []
        for name, market in [("pstack", "cursor-plugins"), ("cursor-team-kit", "cursor-team-kit-local")]:
            codex = self.home / ".codex/plugins/cache/cursor-plugins-local" / name / "1"
            claude = self.home / ".claude/plugins/cache" / market / name / "2"
            self.codex.append(dict(pluginId=f"{name}@cursor-plugins-local", version="1", enabled=True))
            self.claude.append(dict(id=f"{name}@{market}", scope="user", version="2",
                                    installPath=str(claude), enabled=True))
            for client, root in [("codex", codex), ("claude", claude)]:
                write(root / f".{client}-plugin/plugin.json", json.dumps(dict(name=name, version=root.name)).encode())
                skill = "poteto-mode" if name == "pstack" else "control-cli"
                write(root / "skills" / skill / "SKILL.md", f"See {self.home}/docs".encode())
        self.claude.insert(0, dict(self.claude[0], scope="project", installPath="/outside"))
        self.plugin = self.home / ".codex/plugins/cache/cursor-plugins-local/pstack/1"
        write(self.home / ".codex/pstack/codex.md")
        write(self.home / ".codex/pstack/pstack-models.md")
        self.rule = write(self.home / ".claude/rules/pstack-models.md", b"example /Users/example/docs")
        for mock in [patch.dict(os.environ, HOME=str(self.home)), patch("subprocess.check_output", self.list_plugins)]:
            mock.start()
            self.addCleanup(mock.stop)

    def list_plugins(self, args, **kwargs):
        if args == ["codex", "plugin", "list", "--marketplace", "cursor-plugins-local", "--json"]:
            return json.dumps(dict(installed=self.codex)).encode()
        self.assertEqual(args, ["claude", "plugin", "list", "--json"])
        return json.dumps(self.claude).encode()

    def test_portable_archive_only_contains_allowed_inputs(self):
        for path in [".in_use", ".codex-plugin/settings.json", ".claude-plugin/plugin.json", "unrelated/a",
                     "skills/.hidden/file", "skills/a/.env", "docs/client_secret.json", "assets/user.PEM",
                     "rules/credentials.json", "agents/id_rsa", "token.txt", "skills/auth.json", "personal.txt"]:
            write(self.plugin / path)
        (self.plugin / "skills/link").symlink_to(self.rule.parent)
        (self.plugin / "linked-file").symlink_to(self.rule)
        script = b"#!/bin/sh\n# keep this\necho ok\n"
        write(self.plugin / "skills/demo/run.sh", script).chmod(0o751)
        image = b"\x00/Users/example/image"
        write(self.plugin / "assets/image", image)
        write(self.plugin / "LICENSE")
        digest = build(self.archive)
        self.assertEqual(digest, hashlib.sha256(self.archive.read_bytes()).hexdigest())
        expected = {"rules/codex.md", "rules/pstack-models.md", "rules/claude-models.md",
                    "codex/plugins/pstack/skills/demo/run.sh", "codex/plugins/pstack/assets/image",
                    "codex/plugins/pstack/LICENSE"}
        with tarfile.open(self.archive, "r:gz") as tar:
            def read(name):
                return tar.extractfile(name).read()

            for client, folder in [("codex", ".agents/plugins"), ("claude", ".claude-plugin")]:
                path = f"{client}/{folder}/marketplace.json"
                expected.add(path)
                market = json.loads(read(path))
                self.assertEqual(market["name"], "memo-boat-tools")
                plugins = {item["name"]: item["source"] for item in market["plugins"]}
                self.assertEqual(set(plugins), {"pstack", "cursor-team-kit"})
                for name, source in plugins.items():
                    local = f"./plugins/{name}"
                    self.assertEqual(source, local if client == "claude" else dict(source="local", path=local))
                    prefix = f"{client}/plugins/{name}"
                    expected.add(f"{prefix}/.{client}-plugin/plugin.json")
                    folder = "poteto-mode" if name == "pstack" else "control-cli"
                    skill = f"{prefix}/skills/{folder}/SKILL.md"
                    expected.add(skill)
                    self.assertEqual(read(skill), b"See /home/user/docs")
            self.assertCountEqual(tar.getnames(), expected)
            self.assertTrue(all(member.isfile() for member in tar))
            self.assertEqual(read("rules/claude-models.md"), b"example /home/user/docs")
            self.assertEqual(read("codex/plugins/pstack/assets/image"), image)
            runner = "codex/plugins/pstack/skills/demo/run.sh"
            self.assertEqual(read(runner), script)
            self.assertEqual(tar.getmember(runner).mode, 0o755)

    def test_digest_tracks_contents_but_not_mtime_or_output_name(self):
        first = build(self.archive)
        os.utime(self.rule, (10, 10))
        self.assertEqual(build(self.home / "other.gz"), first)
        self.rule.write_bytes(b"updated models")
        second = build(self.archive)
        self.assertNotEqual(second, first)
        write(self.plugin / "skills/demo/run.sh", b"echo changed")
        self.assertNotEqual(build(self.archive), second)

    def test_claude_changes_version_and_enables_only_if_necessary(self):
        api = build.__globals__
        market = api["MARKET"]
        root = self.home / "incoming"
        for name in ["pstack", "cursor-team-kit"]:
            write(root / "claude/plugins" / name / ".claude-plugin/plugin.json", b'{"version":"2"}')
        registered = {f"pstack@{market}": "1"}

        def install(args, **kwargs):
            if args[:3] == ["claude", "plugin", "enable"]:
                registered[args[3]] = "2"

        with patch.dict(api, enabled_versions=lambda _: dict(registered)), patch("subprocess.run", side_effect=install) as run:
            api["register"](root)
            updates = [call.args[0][2:4] for call in run.call_args_list if call.args[0][0] == "claude"]
            self.assertEqual(updates, [["marketplace", "add"], ["update", f"pstack@{market}"],
                                       ["install", f"cursor-team-kit@{market}"], ["enable", f"cursor-team-kit@{market}"]])
            registered[f"pstack@{market}"] = "2"
            run.reset_mock()
            api["register"](root)
            self.assertFalse(any(c.args[0][2] in ("install", "enable", "update") for c in run.call_args_list))

    def test_bad_archive_does_not_replace_installed_tools(self):
        root = self.home / "current"
        marker = write(root / "keep")
        build(self.archive)
        self.assertRaisesRegex(RuntimeError, "checksum", build.__globals__["install"], root, "wrong", self.archive)
        self.assertEqual(marker.read_bytes(), b"fixture")

    def test_reject_wrong_inventory(self):
        for record, change in [(self.codex[0], dict(enabled=False)), (self.codex[1], dict(version="../1")),
                               (self.claude[1], dict(scope="project")), (self.claude[2], dict(installPath="/tmp"))]:
            with self.subTest(change=change), patch.dict(record, change):
                self.assertRaises(RuntimeError, build, self.archive)
                self.assertFalse(self.archive.exists())

    def test_missing_and_linked_inputs(self):
        for path in [self.rule, self.plugin / ".codex-plugin", self.plugin / "skills", self.plugin]:
            with self.subTest(path=path):
                saved = path.rename(path.with_name(path.name + "-saved"))
                self.assertRaises(RuntimeError, build, self.archive)
                path.symlink_to(saved)
                self.assertRaises(RuntimeError, build, self.archive)
                path.unlink()
                saved.rename(path)
                self.assertFalse(self.archive.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
