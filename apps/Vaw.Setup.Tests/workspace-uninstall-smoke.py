"""Exercise the Setup workspace removal contract against private disposable registrations."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def exercise(package, source, folder, direct):
    runtime = folder / "runtime"
    shutil.copytree(package / "runtime", runtime)
    assert all(not (runtime / name).exists() for name in ("registry", "installations", ".local"))
    assert (runtime / "policies/frozen-capabilities/worktree-closure").is_file()
    support = package / "Support"
    if source:
        support = source / "apps/Vaw.Setup/Support"
        for relative in ("Activate.ps1", "src/VoidAgent.Registration/Registration.ps1",
                         "src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1",
                         "src/VoidAgent.Activation/VoidAgent.Activation.psm1",
                         "src/VoidAgent.Activation/Lifecycle.ps1", "src/VoidAgent.Activation/Teardown.ps1",
                         "src/VoidAgent.Activation/WorkspaceTeardown.ps1", "src/VoidAgent.Activation/Resolution.ps1"):
            shutil.copyfile(source / relative, runtime / relative)
    shell = package / "powershell/pwsh.exe"
    env = os.environ | {"LOCALAPPDATA": str(folder / "appdata"), "VAW_SETUP_SETTINGS_DIR": str(folder / "settings"),
                        "PATH": str(shell.parent) + os.pathsep + os.environ["PATH"],
                        "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}

    def run(script, *args, request=None):
        result = subprocess.run([shell, "-NoProfile", "-NonInteractive", "-File", script, *args],
                                input=json.dumps(request) if request else None, env=env, cwd=folder,
                                capture_output=True, encoding="utf-8", timeout=180)
        assert result.stdout, result.stderr
        return json.loads(result.stdout)

    def request(operation, **kwargs):
        return run(support / "setup-backend.ps1", "-RuntimeRoot", runtime, request={"operation": operation, **kwargs})

    owner = "test-workspace"
    root = folder / "Synthetic Workspace"
    fresh, existing, foreign = (root / name for name in ("Fresh", "Existing", "Foreign"))
    outsider = (folder if direct else root) / "Outside"
    registry = runtime / "registry/activations.json"
    for project in fresh, existing, foreign, outsider:
        project.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", project], env=env, cwd=folder, check=True)
        (project / "product.txt").write_text(project.name, encoding="utf-8")
    for project in existing, foreign:
        (project / ".governance").mkdir()
        (project / ".governance/authored.md").write_bytes(b"original")
    separate = run(runtime / "Activate.ps1", "-Root", outsider, "-Type", "Project", "-Local",
                   "-ActivationId", "outside", "-ProfileId", "managed-project", "-Adapter", "codex",
                   "-Capability", "project-binding,skill-discovery")
    assert separate["status"] == "completed", separate
    outside_entry = read(registry)["activations"]["outside"]
    group = dict(path=str(root), activationId=owner, members=[str(fresh), str(existing)], agents=["codex"])
    proposal = request("workspace-members-preview", **group)
    assert proposal["status"] == "planned", proposal
    applied = request("workspace-members-apply", **group, token=proposal["token"])
    assert applied["status"] == "completed", applied
    projects = {item["activationId"]: Path(item["root"]) for item in applied["members"]}
    assert set(projects.values()) == {fresh, existing}
    before = read(registry)["activations"]
    assert all(before[key]["workspaceId"] == owner for key in projects)
    listed = {row["id"]: row for row in request("list")["activations"]}
    assert all(listed[key]["status"] == "resolved" and listed[key]["ownerId"] == owner for key in projects)
    for p in root, fresh:
        (p / ".governance/authored.md").write_bytes(b"added after setup")
    preserved = {p: p.read_bytes() for p in [existing / ".governance/authored.md",
                 foreign / ".governance/authored.md", outsider / ".governance/state/activation.json",
                 outsider / ".governance/state/project-setup.json",
                 *(p / "product.txt" for p in (fresh, existing, foreign, outsider))]}

    def remove(purge, **kwargs):
        return request("removal", id=owner, path=str(root), purge=purge, **kwargs)

    def review(purge, retired=False):
        plan = remove(purge, apply=False)
        assert plan["status"] == "preview" and not plan["inspectionOnly"], plan
        assert Path(plan["governancePath"]) == root / ".governance"
        members = plan.get("members")
        assert isinstance(members, list), "Workspace removal must list the registered member targets"
        assert len(members) == len({m["id"] for m in members})
        expected = {fresh} if retired else {fresh, existing}
        assert expected <= {Path(m["root"]) for m in members} <= set(projects.values()), members
        for m in members:
            p = projects[m["id"]]
            assert Path(m["root"]) == p and Path(m["governancePath"]) == p / ".governance", m
            if not retired:
                assert m["registered"] is True and m["packagePaths"], m
                assert all(Path(package).is_relative_to(p) for package in m["packagePaths"]), m
                assert p / ".governance/state/activation.json" in map(Path, m["managedFiles"]), m
            if purge and p == fresh:
                assert m["action"] == "purge", m
            else:
                assert m["action"] == "delete", m
        approval = dict(apply=True, confirmed=True, token=plan["previewToken"], reviewedMemberIds=[m["id"] for m in members])
        if purge:
            approval.update(phrase="PURGE " + owner, confirmedPath=plan["governancePath"])
        return approval

    def expect_refusal(purge, approval):
        unchanged = {p: p.read_bytes() for p in (registry, *(Path(v["activationPath"]) for v in before.values()),
                       *(p / ".governance/authored.md" for p in (root, fresh, existing, foreign)))}
        denied = remove(purge, **approval)
        assert denied["status"] in ("error", "cancelled"), denied
        assert all(p.read_bytes() == data for p, data in unchanged.items())

    if not direct:
        approval = review(False)
        expect_refusal(False, {k: v for k, v in approval.items() if k != "reviewedMemberIds"})
        expect_refusal(False, approval | {"reviewedMemberIds": approval["reviewedMemberIds"][:-1]})
        original = registry.read_bytes()
        member = next(k for k, p in projects.items() if p == fresh)
        for mutation in ("protection", "detachment"):
            current = read(registry)
            record = current["activations"][member]
            if mutation == "protection":
                record["ownerPolicy"] = ["protectRemoval"]
            else:
                del record["workspaceId"]
            registry.write_text(json.dumps(current), encoding="utf-8")
            expect_refusal(False, approval)
            if mutation == "protection":
                protected = remove(False, apply=False)
                if protected["status"] == "preview":
                    expect_refusal(False, approval | {"token": protected["previewToken"]})
                else:
                    assert protected["status"] == "error", protected
            registry.write_bytes(original)
        print("PASS Incomplete review, protected member and membership change leave the workspace intact", flush=True)
        result = remove(False, **approval)
        assert result["status"] == "deleted", result
        entries = read(registry)["activations"]
        assert entries[owner]["deleted"]
        assert all(k not in entries or entries[k].get("deleted") for k in projects)
        assert all((p / ".governance/authored.md").is_file() for p in (root, fresh, existing))
        assert all(not Path(before[k]["activationPath"]).exists() for k in (owner, *projects))
        after = {row["id"]: row for row in request("list")["activations"]}
        assert all(row["status"] != "error" for row in after.values())
        assert after["outside"]["status"] == "resolved" and not after["outside"]["paused"]
        assert after["outside"]["skillsEnabled"]
        print("PASS Workspace uninstall retires both projects without orphaning them", flush=True)

    approval = review(True, retired=not direct)
    if direct:
        member = next(k for k, p in projects.items() if p == fresh)
        expect_refusal(True, {k: v for k, v in approval.items() if k not in ("phrase", "confirmedPath")})
        for wrong in ({"phrase": "PURGE " + member}, {"confirmedPath": str(fresh / ".governance")},
                      {"reviewedMemberIds": [member, member]}, {"reviewedMemberIds": [member, "outside"]}):
            expect_refusal(True, approval | wrong)
        late = fresh / ".governance/late.md"
        late.write_bytes(b"new content")
        expect_refusal(True, approval)
        assert late.read_bytes() == b"new content"
        approval = review(True)
        print("PASS Exact workspace confirmation, reviewed members and fresh content required", flush=True)
        # Block only the parent's staging directory, after the child removals.
        obstruction = root / "recovery"
        with obstruction.open("xb") as stream:
            stream.write(b"fixture")
        interrupted = remove(True, **approval)
        assert interrupted["status"] == "error", interrupted
        assert obstruction.read_bytes() == b"fixture"
        obstruction.unlink()
        pending = read(registry)["activations"]
        assert pending[owner]["deletionId"] and (root / ".governance").is_dir()
        assert not (fresh / ".governance").exists()
        assert all(pending[k]["removalOwner"] == owner for k in projects)
        child = request("removal", id=member, path=str(fresh), purge=True, apply=False)
        assert child["status"] == "error", child
        assert remove(True, **approval)["status"] == "error"
        replacement = fresh / ".governance"
        replacement.mkdir()
        assert remove(True, apply=False)["status"] == "error" and replacement.is_dir()
        replacement.rmdir()
        approval = review(True)
        print("PASS Interrupted cascade requires re-review through the parent journal", flush=True)
    result = remove(True, **approval)
    assert result["status"] == "purged", result
    assert not (root / ".governance").exists() and not (fresh / ".governance").exists()
    assert not (existing / ".governance/state/activation.json").exists()
    assert not (existing / ".governance/state/project-setup.json").exists()
    entries = read(registry)["activations"]
    assert owner not in entries and entries["outside"] == outside_entry
    assert all(v.get("workspaceId") != owner for v in entries.values())
    assert all(k not in entries or entries[k].get("deleted") for k in projects)
    assert all(row["status"] != "error" for row in request("list")["activations"])
    assert all(p.read_bytes() == data for p, data in preserved.items())
    print("PASS Permanent removal " + ("directly" if direct else "after ordinary uninstall") +
          " preserves pre-existing governance, unregistered folders and unrelated installations", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("package", type=Path)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--fixture-parent", type=Path)
    args = parser.parse_args()
    for direct in (False, True):
        with tempfile.TemporaryDirectory(prefix="vaw-ws-", dir=args.fixture_parent) as temporary:
            exercise(args.package.resolve(), args.source and args.source.resolve(), Path(temporary).resolve(), direct)
