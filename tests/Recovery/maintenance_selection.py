"""Exercise the maintenance reader in a new, offline copy of a verified private fixture."""
import json
import os
from pathlib import Path
import shutil
import subprocess


def verify(source, fixture, shell):
    if not __debug__ or fixture.exists() or not fixture.is_absolute() or ".." in fixture.parts:
        raise ValueError("A fresh private fixture is required")
    if os.environ.get("GIT_ALLOW_PROTOCOL") != "":
        raise ValueError("Disable Git transports for this test")
    for folder in fixture.parents:
        if folder.is_symlink() or (hasattr(folder, "is_junction") and folder.is_junction()):
            raise ValueError("Linked fixture root")
    fixture.mkdir()
    for folder in ("operations", "installations/maintenance", "src/VoidAgent.Filesystem",
                   ".local/frozen-capabilities", "policies/frozen-capabilities"):
        shutil.copytree(source / folder, fixture / folder)
    for name in (".gitignore", "version.json", "docs/upgrade-0.8.md"):
        if (source / name).is_file():
            (fixture / name).parent.mkdir(exist_ok=True)
            shutil.copyfile(source / name, fixture / name)
    for args in (["init", "-q"], ["remote", "add", "origin",
                                  subprocess.check_output(["git", "-C", source, "remote", "get-url", "origin"], text=True).strip()]):
        subprocess.run(["git", "-C", fixture, *args], check=True)
    base = fixture / "installations/maintenance"
    file = base / "active.json"
    receipt = json.loads(file.read_bytes())
    receipt["repositoryRoot"] = str(fixture)
    file.write_text(json.dumps(receipt))
    edition = receipt["edition"]
    assert Path(edition).name == edition and edition not in (".", "..")
    package = base / edition
    original = package / "source-selection.json"
    inventory = package / "maintenance-package-inventory.json"
    manifest = package / "packages/vaw-maintenance/claude/void-package.json"
    binding = package / "registry/maintenance/bindings.json"
    config = fixture / "operations/tracking/installation-maintenance/checkdocs.json"
    failures = []

    def run(label, expected=None, extra=()):
        proc = subprocess.run([shell, "-NoProfile", "-NonInteractive", "-File",
                               fixture / "operations/maintenance.ps1", "-Action", "resolve", "-Agent", "codex", *extra],
                              cwd=fixture, capture_output=True, text=True, encoding="utf8", timeout=90)
        result = json.loads(proc.stdout)
        if expected is None:
            assert proc.returncode == 0 and result["status"] == "bound", result.get("message")
        else:
            assert proc.returncode == 1 and result["status"] == "error" and expected in result["message"], (label, result.get("message"))
            failures.append(label)

    def alter(path, data, label, expected):
        before = path.read_bytes()
        try:
            path.write_bytes(data)
            run(label, expected)
        finally:
            path.write_bytes(before)

    run("before")
    for path, label in [(original, "source selector"), (inventory, "original inventory"),
                        (manifest, "other adapter"), (binding, "private binding"), (config, "tracking configuration")]:
        alter(path, path.read_bytes() + b" ", label, "input changed")
    for key, value, message in [("repositoryRoot", str(source), "another repository"),
                                ("edition", "../outside", "Invalid maintenance generation"),
                                ("profileRevision", "999", "original maintenance identity"),
                                ("schemaVersion", 1, "Incompatible maintenance selector")]:
        alter(file, json.dumps({**receipt, key: value}).encode(), key, message)
    extra = manifest.parent / "unlisted.txt"
    extra.touch(exist_ok=False)
    run("unexpected file", "membership changed")
    extra.unlink()
    member = manifest.parent / "project-binding/runtime.json"
    saved = member.read_bytes()
    try:
        member.unlink()
        run("missing file", "membership changed")
    finally:
        member.write_bytes(saved)
    legacy = fixture / ".local/maintenance/active.json"
    legacy.parent.mkdir()
    legacy.write_bytes(original.read_bytes())
    run("split selection", "Conflicting installation")
    run("split selection override", "Conflicting installation", ("-SelectionPath", file))
    legacy.unlink()
    run("outside override", "inside this installation", ("-SelectionPath", source / "installations/maintenance/active.json"))
    run("after")
    return failures
