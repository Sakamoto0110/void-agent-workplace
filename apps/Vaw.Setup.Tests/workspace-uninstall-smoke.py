"""Exercise the Setup workspace removal contract against private disposable registrations."""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import runpy
import shutil
import sqlite3
import subprocess
import tempfile
import uuid


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def seed_bridge(bridge, runtime, registry, owner, root, projects):
    assert bridge.is_file() and bridge.name == "Vaw.Bridge.exe", bridge
    shutil.copytree(bridge.parent, runtime / "tools/bridge")
    index = read(registry)
    entry = index["activations"][owner]
    origin = root / ".governance/state/governance-origin.json"
    governance = entry.get("governanceId") or (read(origin)["governanceId"] if origin.exists() else uuid.uuid4().hex)
    if not origin.exists():
        origin.write_text(json.dumps(dict(id=owner, governanceId=governance)), encoding="utf-8")
    assert read(origin)["governanceId"] == governance and read(origin)["id"] == owner
    entry["governanceId"] = governance
    registry.write_text(json.dumps(index), encoding="utf-8")
    installation, pair = str(uuid.uuid4()), uuid.uuid4().hex
    mcp = runtime / "mcp"
    mcp.mkdir()
    descriptor = dict(installationId=installation, governanceId=governance, scope=owner, kind="workspace",
                      root=str(root), projects=list(map(str, projects)))
    (mcp / "bridge-scopes.json").write_text(json.dumps(dict(schemaVersion=1, installations=[descriptor])), encoding="utf-8")
    (mcp / "bridge-scoped.required").write_text(str(uuid.uuid4()), encoding="utf-8")
    local = root / ".governance/mcp/bridge.sqlite"
    local.parent.mkdir()
    # Seed from the same RC1 table declarations used by the offline rehearsal.
    schema = runpy.run_path(str(Path(__file__).resolve().parents[2] / "tools/bridge-storage/migrate.py"))
    with closing(sqlite3.connect(local)) as db, db:
        for name in sorted(schema["REQUIRED"] | {"bridge_listener"}):
            db.execute(f"CREATE TABLE {name}({schema['TABLES'][name]})")
        db.execute("CREATE TABLE bridge_identity(installation TEXT PRIMARY KEY, scope TEXT, kind TEXT, version INTEGER)")
        db.execute("INSERT INTO bridge_identity VALUES(?,?, 'workspace',1)", (installation, owner))
        db.execute("INSERT INTO bridge_scope VALUES(?,?,1)", (owner, str(root)))
        db.execute("INSERT INTO pairing VALUES(?,?,?,?,?,?,'2099-01-01',0,30,1)",
                   (pair, owner, str(root), str(projects[0]), str(projects[0] / ".git"), "private invite hash"))
        db.execute("INSERT INTO bridge_listener VALUES(?,?,'codex',?,'2099-01-01')",
                   (uuid.uuid4().hex, pair, str(uuid.uuid4())))

    def verify(purged):
        audit = mcp / "bridge-audit.sqlite"
        assert audit.is_file(), "Expected durable administrative audit"
        with closing(sqlite3.connect(audit.as_uri() + "?mode=ro", uri=True)) as db:
            assert db.execute("SELECT installation,pair,action FROM bridge_audit ORDER BY rowid").fetchall() == [
                (installation, pair, "closed"), (installation, "", "uninstalled")]
        if purged:
            assert not list(local.parent.glob("bridge.sqlite*"))
        else:
            assert local.is_file()
            with closing(sqlite3.connect(local.as_uri() + "?mode=ro", uri=True)) as db:
                assert db.execute("SELECT installation,version FROM bridge_identity").fetchall() == [(installation, -1)]
                assert db.execute("SELECT id,enabled,invite_hash FROM pairing").fetchall() == [(pair, 0, None)]
                assert db.execute("SELECT enabled FROM bridge_scope").fetchall() == [(0,)]
                assert not db.execute("SELECT * FROM bridge_listener").fetchall()
                assert not db.execute("SELECT * FROM bridge_outbox").fetchall()
        print("PASS Scoped Bridge audit survives " + ("permanent removal" if purged else "ordinary retirement"), flush=True)

    return verify


def exercise(package, source, folder, direct, bridge=None):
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
    if bridge:
        verify_bridge = seed_bridge(bridge, runtime, registry, owner, root, [fresh, existing])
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
        if bridge:
            verify_bridge(False)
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
    if bridge:
        verify_bridge(True)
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
    parser.add_argument("--scoped-bridge", type=Path, help="Use a built Vaw.Bridge.exe with a disposable local store")
    args = parser.parse_args()
    for direct in (False, True):
        with tempfile.TemporaryDirectory(prefix="vaw-ws-", dir=args.fixture_parent) as temporary:
            exercise(args.package.resolve(), args.source and args.source.resolve(), Path(temporary).resolve(), direct,
                     args.scoped_bridge and args.scoped_bridge.resolve())
