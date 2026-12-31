"""Package the Mac's enabled pstack tools and install them on MEMO's Boat."""

import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


MARKET = "memo-boat-tools"
SOURCES = {
    "codex": {"pstack": "cursor-plugins-local", "cursor-team-kit": "cursor-plugins-local"},
    "claude": {"pstack": "cursor-plugins", "cursor-team-kit": "cursor-team-kit-local"},
}
RULES = {
    "codex.md": ".codex/pstack/codex.md",
    "pstack-models.md": ".codex/pstack/pstack-models.md",
    "claude-models.md": ".claude/rules/pstack-models.md",
}
FOLDERS = {"skills", "docs", "agents", "rules", "assets"}
PRIVATE = re.compile(
    r"credentials?|secrets?|password|passwd|tokens?|api[-_]?key|private[-_]?key|"
    r"id_(rsa|dsa|ecdsa|ed25519)|oauth|service[-_]?account|authorized_keys|keychain|"
    r"(?:^|[._-])(auth|cookies?|env|netrc|key|pem|p12|pfx|tfstate)(?:[._-]|$)",
    re.I,
)


def inventory(client, market="cursor-plugins-local"):
    args = [client, "plugin", "list"]
    if client == "codex":
        args.extend(["--marketplace", market])
    data = json.loads(subprocess.check_output(args + ["--json"], timeout=30, stderr=subprocess.DEVNULL))
    if client == "codex":
        return [item for item in data["installed"] if item["enabled"] is True and item.get("installed", True)]
    return [item for item in data if item["enabled"] is True and item["scope"] == "user"]


def required(path):
    current = Path.home()
    for part in path.relative_to(current).parts:
        current /= part
        if current.is_symlink():
            raise RuntimeError(f"Linked pstack input: {current}")
    if not path.is_file():
        raise RuntimeError(f"Missing pstack input: {path}")
    return path


def files(directory, root=False):
    for path in directory.iterdir():
        if path.name.startswith(".") or path.name == "__pycache__" or PRIVATE.search(path.name) or path.is_symlink():
            continue
        if path.is_file() and (not root or path.name in {"LICENSE", "README.md", "plugin.json"}):
            yield path
        elif path.is_dir() and (not root or path.name in FOLDERS):
            yield from files(path)


def read(path):
    data = path.read_bytes()
    if b"\0" not in data:
        try:
            text = data.decode().replace(str(Path.home()), "/home/user")
            data = re.sub(r"/Users/[\w.-]+", "/home/user", text).encode()
        except UnicodeDecodeError:
            pass
    return data, 0o755 if path.stat().st_mode & 0o111 else 0o644


def package(entries, client, name, market, installed):
    plugin = f"{name}@{market}"
    key = "pluginId" if client == "codex" else "id"
    matches = [item for item in installed if item[key] == plugin]
    if len(matches) != 1 or not re.fullmatch(r"[\w-][\w.+-]*", matches[0]["version"]):
        raise RuntimeError(f"Expected one enabled {client} plugin: {plugin}")
    version = matches[0]["version"]
    root = Path.home() / f".{client}/plugins/cache" / market / name / version
    if client == "claude" and matches[0]["installPath"] != str(root):
        raise RuntimeError(f"Unexpected Claude cache for {plugin}")
    manifest = required(root / f".{client}-plugin/plugin.json")
    prefix = f"{client}/plugins/{name}/"
    metadata = read(manifest)
    info = json.loads(metadata[0])
    if info["name"] != name or info["version"] != version:
        raise RuntimeError(f"Mismatched {client} plugin: {plugin}")
    entries[prefix + str(manifest.relative_to(root))] = metadata
    for path in files(root, root=True):
        relative = path.relative_to(root)
        data, mode = read(path)
        entries[prefix + str(relative)] = data, mode
    skill = "poteto-mode" if name == "pstack" else "control-cli"
    if not entries.get(prefix + f"skills/{skill}/SKILL.md", (b"",))[0].strip():
        raise RuntimeError(f"Missing skills for {client} plugin: {plugin}")


def collect():
    entries = {}
    for client, sources in SOURCES.items():
        installed = inventory(client)
        plugins = []
        for name, market in sources.items():
            package(entries, client, name, market, installed)
            source = f"./plugins/{name}"
            if client == "codex":
                plugins.append(dict(name=name, source=dict(source="local", path=source),
                                    policy=dict(installation="AVAILABLE", authentication="ON_INSTALL"),
                                    category="Developer Tools"))
            else:
                plugins.append(dict(name=name, source=source))
        marketplace = dict(name=MARKET, plugins=plugins)
        if client == "claude":
            marketplace["owner"] = {"name": "MEMO"}
        folder = ".agents/plugins" if client == "codex" else ".claude-plugin"
        entries[f"{client}/{folder}/marketplace.json"] = json.dumps(marketplace).encode(), 0o644
    for name, source in RULES.items():
        data, mode = read(required(Path.home() / source))
        if not data.decode().strip() or b"\0" in data:
            raise RuntimeError(f"Invalid rule: {source}")
        entries[f"rules/{name}"] = data, mode
    return entries


def build(archive: Path) -> str:
    """Write a deterministic tar.gz and return its SHA-256 hex digest.

    Raise RuntimeError for unavailable or invalid inputs and OSError for output errors.
    """
    try:
        entries = collect()
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as error:
        raise RuntimeError(f"Cannot package pstack: {error}") from error
    output = io.BytesIO()
    with gzip.GzipFile(fileobj=output, mode="wb", mtime=0) as zipped:
        with tarfile.open(fileobj=zipped, mode="w") as tar:
            for name, (data, mode) in sorted(entries.items()):
                member = tarfile.TarInfo(name)
                member.size, member.mode = len(data), mode
                tar.addfile(member, io.BytesIO(data))
    data = output.getvalue()
    archive.write_bytes(data)
    return hashlib.sha256(data).hexdigest()


def enabled_versions(client):
    key = "pluginId" if client == "codex" else "id"
    return {item[key]: item["version"] for item in inventory(client, MARKET)}


def installed(root, digest):
    try:
        if (root / "digest").read_text() != digest:
            return False
        for client, plugins in SOURCES.items():
            versions = enabled_versions(client)
            for name in plugins:
                source = root / client / "plugins" / name
                version = plugin_version(source, client)
                if versions.get(f"{name}@{MARKET}") != version:
                    return False
                if client == "codex":
                    cache = Path.home() / ".codex/plugins/cache" / MARKET / name / version
                    if subprocess.call(["diff", "-qr", "-x", ".in_use", source, cache],
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL):
                        return False
        for name, path in RULES.items():
            if (root / "rules" / name).read_bytes() != (Path.home() / path).read_bytes():
                return False
        return subprocess.call(["sha256sum", "--quiet", "-c", "sha256"], cwd=root,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) == 0
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        return False


def plugin_version(source, client):
    return json.loads((source / f".{client}-plugin/plugin.json").read_text())["version"]


def register(root):
    for client, plugins in SOURCES.items():
        def command(*args):
            subprocess.run([client, "plugin", *args, "--json"], cwd=Path.home(), timeout=60,
                           stdout=subprocess.DEVNULL, check=True)

        command("marketplace", "add", root / client)
        for name in plugins:
            plugin = f"{name}@{MARKET}"
            if client == "codex":
                command("add", plugin)
                continue
            versions = enabled_versions(client)
            if plugin not in versions:
                command("install", plugin, "--scope", "user")
                versions = enabled_versions(client)
                if plugin not in versions:
                    command("enable", plugin, "--scope", "user")
                    versions = enabled_versions(client)
            if versions.get(plugin) != plugin_version(root / client / "plugins" / name, client):
                command("update", plugin, "--scope", "user")


def install(root, digest, archive):
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise RuntimeError("pstack archive checksum mismatch")
    root.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root.parent) as tmp:
        incoming = Path(tmp) / "tools"
        incoming.mkdir()
        with tarfile.open(archive, "r:gz") as bundle:
            bundle.extractall(incoming, filter="data")
        with (incoming / "sha256").open("wb") as sums:
            subprocess.run(["sha256sum", *sorted(str(p.relative_to(incoming)) for p in incoming.rglob("*")
                                                if p.is_file() and p != incoming / "sha256")],
                           cwd=incoming, stdout=sums, check=True)
        previous = Path(tmp) / "previous"
        restored = {}
        if root.exists():
            root.rename(previous)
        try:
            incoming.rename(root)
            register(root)
            for name, path in RULES.items():
                target = Path.home() / path
                target.parent.mkdir(parents=True, exist_ok=True)
                backup = target.with_name(target.name + ".before-memo")
                source = root / "rules" / name
                if target.exists() and target.read_bytes() == source.read_bytes():
                    continue
                if target.exists() and not backup.exists():
                    shutil.copy2(target, backup)
                staging = Path(tmp) / name
                shutil.copy2(source, staging)
                old = Path(tmp) / (name + ".previous")
                if target.exists():
                    shutil.copy2(target, old)
                restored[target] = old
                staging.replace(target)
            (root / "digest").write_text(digest)
            if not installed(root, digest):
                raise RuntimeError("pstack plugin verification failed")
        except BaseException:
            if root.exists():
                root.rename(Path(tmp) / "rejected")
            if previous.exists():
                previous.rename(root)
            for target, old in restored.items():
                if old.exists():
                    old.replace(target)
                else:
                    target.unlink(missing_ok=True)
            raise


if __name__ == "__main__":
    os.umask(0o077)
    directory = Path.home() / ".local/share/memo-boat/tools"
    if len(sys.argv) == 2:
        print("ready" if installed(directory, sys.argv[1]) else "install")
    else:
        install(directory, sys.argv[1], Path(sys.argv[2]))
        print("ready")
