"""Exercise Setup updates only against a disposable runtime and local Git checkout."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def write(path, data):
    path.write_text(json.dumps(data, indent=2), encoding="utf-8")


def inventory(path):
    return {f.relative_to(path): hashlib.sha256(f.read_bytes()).digest()
            for f in path.rglob("*") if f.is_file()}


def exercise(package, source, folder):
    runtime, project = folder / "runtime", folder / "Project"
    shutil.copytree(package / "runtime", runtime)
    assert not (runtime / "registry").exists() and not (runtime / "installations").exists()
    support = package / "Support"
    if source:
        support = source / "apps/Vaw.Setup/Support"
        module = Path("src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1")
        shutil.copyfile(source / module, runtime / module)
        shutil.copyfile(source / "scripts/inspect.ps1", runtime / "scripts/inspect.ps1")
    shell = package / "powershell/pwsh.exe"
    env = os.environ | {"LOCALAPPDATA": str(folder / "appdata"), "VAW_SETUP_SETTINGS_DIR": str(folder / "settings"),
                        "PATH": str(shell.parent) + os.pathsep + os.environ["PATH"],
                        "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
    project.mkdir()
    subprocess.run(["git", "init", "-q", project], cwd=folder, env=env, check=True)

    def run(script, *args, request=None):
        command = [shell, "-NoProfile", "-NonInteractive", "-File", script, *args]
        response = subprocess.run(command, input=json.dumps(request) if request else None,
                                  cwd=folder, env=env, capture_output=True, encoding="utf-8", timeout=180)
        assert response.stdout, response.stderr
        return json.loads(response.stdout)

    # Generate a genuine pair of packages with an older platform stamp, a
    # narrower catalog and independent skill choices. No historical code runs.
    version_path = runtime / "version.json"
    composition_path = runtime / "profiles/managed-project/composition.json"
    version, composition = read(version_path), read(composition_path)
    write(version_path, version | {"version": "0.16.0.0"})
    write(composition_path, composition | {"capabilities": [
        cap for cap in composition["capabilities"] if cap["id"] not in ("campaigns", "premises")]})
    setup = run(runtime / "Activate.ps1", "-Root", project, "-Type", "Project", "-Local", "-ProfileId",
                "managed-project", "-ActivationId", "example", "-Adapter", "codex,claude",
                "-Capability", "project-binding,skill-discovery,versioning,validation-workspace",
                "-ExcludedSkill", "claude/void-versioning")
    assert setup["status"] == "completed", setup
    write(version_path, version)
    # A previously installed capability left the authorized profile.
    write(composition_path, composition | {"capabilities": [
        cap for cap in composition["capabilities"] if cap["id"] != "validation-workspace"]})

    def update(**args):
        request = dict(operation="update", id="example", path=str(project), apply=False) | args
        return run(support / "setup-backend.ps1", "-RuntimeRoot", runtime, request=request)

    state = project / ".governance/state"
    receipt = state / "project-setup.json"
    marker = state.parent / "profile.json"
    registry = runtime / "registry/activations.json"
    untouched = {p: p.read_bytes() for p in [receipt, marker, registry, state / "activation.json", composition_path]}
    old_files = {agent: inventory(state / "packages" / agent) for agent in ("codex", "claude")}
    old_check = run(runtime / "vaw.ps1", "check", "-RepositoryPath", project, "-Id", "example")
    assert old_check["status"] == "broken" and old_check["checks"]["packages"]["status"] == "installed_platform_older", old_check
    plan = update()
    assert plan["status"] == "review" and plan["canApply"] and plan["token"], plan
    assert [cap["id"] for cap in plan["added"] if cap["selected"]] == ["campaigns", "premises"], plan
    assert [cap["id"] for cap in plan["removed"]] == ["validation-workspace"], plan
    assert plan["agents"] == ["claude", "codex"]
    preview = update(additions=["campaigns"])
    assert preview["status"] == "review" and preview["token"] != plan["token"], preview
    assert [cap["id"] for cap in preview["added"] if not cap["selected"]] == ["premises"]
    assert all(path.read_bytes() == expected for path, expected in untouched.items())
    print("PASS Two-adapter preview, new and removed capabilities, opt-out and no preview writes", flush=True)
    apply = dict(apply=True, token=preview["token"], additions=["campaigns"])
    # The selection metadata can stay identical while the installed command
    # or a source file for the proposed adapters changes after review.
    for path in (state / "packages/codex/project-binding/vaw.ps1",
                 runtime / "src/VoidAgent.Binding/VoidAgent.Binding.psm1"):
        prior = path.read_bytes()
        try:
            path.write_bytes(prior + b"\n# fixture drift\n")
            changed = update(additions=["campaigns"])
            assert changed["status"] == "review" and changed["token"] != preview["token"], path.name
            assert update(**apply)["status"] == "error"
            assert receipt.read_bytes() == untouched[receipt]
        finally:
            path.write_bytes(prior)
    assert update(additions=["campaigns"])["token"] == preview["token"]
    print("PASS Source and installed command drift require a new review", flush=True)
    assert update(**(apply | {"additions": ["project-binding"]}))["status"] == "blocked"
    assert update(**(apply | {"additions": ["premises"]}))["status"] == "error"
    receipt.write_bytes(untouched[receipt] + b" ")
    assert update(**apply)["status"] == "error"
    assert receipt.read_bytes() == untouched[receipt] + b" "
    receipt.write_bytes(untouched[receipt])
    entry = read(registry)
    entry["activations"]["example"]["ownerPolicy"] = ["protectPackages"]
    write(registry, entry)
    assert update(**apply)["status"] == "blocked"
    registry.write_bytes(untouched[registry])
    assert update(**(apply | {"path": str(folder)}))["status"] == "blocked"
    print("PASS Explicit additions, stale review and target and replacement policy guards", flush=True)

    # Recreate a legacy registration with the same paths and no project identity.
    legacy = state.with_name(".local")
    state.rename(legacy)
    marker.rename(folder / "saved-profile.json")
    before = json.dumps(str(state))[1:-1].encode()
    after = json.dumps(str(legacy))[1:-1].encode()
    for path in (registry, legacy / "project-setup.json"):
        path.write_bytes(path.read_bytes().replace(before, after))
    blocked = update()
    assert blocked["status"] == "blocked" and "legacy" in blocked["reason"] and blocked["added"], blocked
    assert update(**apply)["status"] == "blocked" and not marker.exists()
    legacy.rename(state)
    (folder / "saved-profile.json").rename(marker)
    registry.write_bytes(untouched[registry])
    receipt.write_bytes(untouched[receipt])
    print("PASS Legacy governance can compare but cannot apply or create an identity", flush=True)

    linked = project / ".agents/skills"
    linked.parent.mkdir()
    if os.name == "nt":
        subprocess.run([shell, "-NoProfile", "-NonInteractive", "-Command",
                        "New-Item -ItemType Junction -Path .agents/skills -Target (Resolve-Path .governance/state/packages/codex) "
                        "-ErrorAction Stop | Out-Null"], cwd=project, env=env, check=True)
    else:
        linked.symlink_to(state / "packages/codex", target_is_directory=True)
    try:
        refused = update(**apply)
        assert refused["status"] == "blocked" and "exposure" in refused["reason"], refused
    finally:
        if os.name == "nt":
            linked.rmdir()
        else:
            linked.unlink()
    locator = state / "packages/claude/project-binding/runtime.json"
    original = locator.read_bytes()
    write(locator, read(locator) | {"sourceRoot": str(folder)})
    assert update(**apply)["status"] == "blocked"
    locator.write_bytes(original)
    assert all(path.read_bytes() == expected for path, expected in untouched.items())
    print("PASS Skill exposure and damaged package leave original state intact", flush=True)

    result = update(**apply)
    assert result["status"] == "completed", result
    assert Path(result["previousReceipt"]).read_bytes() == untouched.pop(receipt)
    assert all(path.read_bytes() == expected for path, expected in untouched.items())
    current = read(receipt)
    for agent, old in old_files.items():
        assert inventory(state / "packages" / agent) == old
        dest = Path(current["adapters"][agent]["destinationRoot"])
        package_info = read(dest / "void-package.json")
        assert package_info["platformVersion"] == version["version"]
        assert ("void-versioning" in package_info["skills"]) == (agent == "codex")
        assert "void-campaigns" in package_info["skills"] and "void-premises" not in package_info["skills"]
        assert "void-validation-workspace" not in package_info["skills"]
    assert update(**apply)["status"] == "current"
    check = run(runtime / "vaw.ps1", "check", "-RepositoryPath", project, "-Id", "example")
    assert check["status"] == "working", check
    print("PASS Standalone update, original packages and binding preserved, both new adapters passed Check")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("package", type=Path)
    parser.add_argument("--source", type=Path, help="Test the source backend and module against a packaged runtime.")
    parser.add_argument("--fixture-parent", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vaw-update-", dir=options.fixture_parent) as temporary:
        exercise(options.package.resolve(), options.source and options.source.resolve(), Path(temporary).resolve())
