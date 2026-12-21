"""Isolated scoped Bridge tests. Optional RC1 input is read as bytes only."""
import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import time
import tempfile
import uuid

from smoke import Peer, run
from concurrent.futures import ThreadPoolExecutor


ROOT = Path(__file__).resolve().parents[2]
TRANSITION = ROOT / "tools/bridge-storage/Invoke-Transition.ps1"


def save(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value), encoding="utf-8")


def create_runtime(folder):
    runtime = folder / "runtime"
    (runtime / "mcp").mkdir(parents=True)
    (runtime / "scripts").mkdir()
    (runtime / "vaw.ps1").touch()
    (runtime / "bridge-rehearsal.flag").touch()
    save(runtime / "version.json", {"version": "0.17.0.0"})
    return runtime


def register(runtime, definitions):
    entries = {}
    owners = []
    for scope, root, projects in definitions:
        kind = "project" if projects == [root] else "workspace"
        origin = uuid.uuid4().hex
        activation = root / ".governance/state/activation.json"
        save(activation, {"id": scope, "type": kind})
        save(activation.with_name("governance-origin.json"), {"id": scope, "governanceId": origin})
        entries[scope] = dict(type=kind, activationPath=str(activation), governanceId=origin)
        owners.append(dict(installationId=str(uuid.uuid4()), governanceId=origin, scope=scope,
                           kind=kind, root=str(root), projects=list(map(str, projects))))
    save(runtime / "registry/activations.json", dict(schemaVersion=1, activations=entries))
    save(runtime.parent / "plan.json", dict(schemaVersion=1, installations=owners))
    return owners


def transition(runtime, operation, action="apply", *, lease=None, stop=None, expected=0):
    args = ["pwsh", "-NoProfile", "-File", TRANSITION, "-Action", action, "-RuntimeRoot", runtime,
            "-Plan", runtime.parent / "plan.json", "-Operation", operation]
    if lease:
        args.extend(["-Lease", lease])
    if stop:
        args.extend(["-StopAfter", str(stop)])
    result = run(args)
    assert result.returncode == expected, (result.returncode, result.stderr)
    assert (runtime / "installations/bridge.pause").exists() == (expected != 0)
    if not expected:
        return json.loads(result.stdout)


def local(root, integrated=False):
    return root / (".governance/databases/main.sqlite" if integrated else ".governance/mcp/bridge.sqlite")


def bind_fixture(file, kind="global", scope="global"):
    # Minimal VAW Data contract for a disposable host test, not a migration path.
    with contextlib.closing(sqlite3.connect(file)) as db, db:
        db.executescript("""
            CREATE TABLE store_meta(singleton INTEGER PRIMARY KEY, id TEXT, owner TEXT);
            CREATE TABLE instance_meta(singleton INTEGER PRIMARY KEY, kind TEXT, installation TEXT);
            PRAGMA user_version=3;
        """)
        db.execute("INSERT INTO store_meta VALUES(1,?,?)", (uuid.uuid4().hex, None if kind == "global" else scope))
        db.execute("INSERT INTO instance_meta VALUES(1,?,?)", (kind, scope))


def integrated_fixture(runtime, owners):
    for entry in owners:
        root = Path(entry["root"])
        main = local(root, True)
        main.parent.mkdir()
        shutil.copyfile(local(root), main)
        bind_fixture(main, entry["kind"], entry["scope"])
    save(runtime / "mcp/bridge-scopes.json", dict(schemaVersion=2, installations=owners))
    return runtime / "databases/main.sqlite"


def check_outbox(runtime, audit, owners, admin):
    # A missing, unrelated or unregistered router must never cause an
    # implicit create, redirect to the old audit, or lose the local event.
    root = Path(owners[0]["root"])
    db = local(root, True)
    queued = live_rows(db, "SELECT id FROM bridge_outbox")
    assert len(queued) == 1 and not audit.exists()
    audit.parent.mkdir()
    bind_fixture(audit)
    with contextlib.closing(sqlite3.connect(audit)) as router:
        router.executescript("""
            CREATE TABLE bridge_audit(id TEXT PRIMARY KEY, installation TEXT, pair TEXT, action TEXT, time TEXT);
            CREATE TABLE installation_routes(id TEXT PRIMARY KEY, kind TEXT, parent_id TEXT, governance_id TEXT);
        """)
        def blocked():
            router.commit()
            admin("list", "team", root)
            assert live_rows(db, "SELECT id FROM bridge_outbox") == queued
            assert not live_rows(audit, "SELECT id FROM bridge_audit")
        blocked()
        router.executemany("INSERT INTO installation_routes VALUES(?,?,NULL,?)",
                           [(entry["scope"], entry["kind"], entry["governanceId"]) for entry in owners])
        router.execute("UPDATE instance_meta SET kind='project'")
        blocked()
        router.execute("UPDATE instance_meta SET kind='global'")
        router.execute("CREATE TABLE message(body TEXT)")
        blocked()
        router.execute("DROP TABLE message")
        router.commit()
    admin("list", "team", root)
    assert not live_rows(db, "SELECT id FROM bridge_outbox")
    assert live_rows(audit, "SELECT id FROM bridge_audit") == queued
    assert not (runtime / "mcp/bridge-audit.sqlite").exists()


def rows(file, query, args=()):
    # Offline snapshots only. Even mode=ro can materialize WAL sidecars.
    with contextlib.closing(sqlite3.connect(file.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        return db.execute(query, args).fetchall()


def digest(file):
    return hashlib.sha256(file.read_bytes()).digest()


def live_rows(path, sql, args=()):
    with contextlib.closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        return db.execute(sql, args).fetchall()


def exercise(folder, bridge, fixture, integrated):
    runtime = create_runtime(folder)
    root, solo = folder / "Workspace", folder / "Engine"
    members = [root / name for name in ("Engine", "Editor", "CLI", "Studio")]
    for p in [*members, solo]:
        p.mkdir(parents=True)
        subprocess.run(["git", "init", "--quiet", p], check=True)
    owners = register(runtime, [("team", root, members), ("solo", solo, [solo])])
    # Isolate policy input. Real git, stdio, SQLite and lifecycle barrier are used.
    (runtime / "scripts/bridge-scope.ps1").write_text("""
param([string]$ScopeId,[string]$ScopeRoot,[string]$ProjectRoot)
$plan = Get-Content (Join-Path $PSScriptRoot '../../plan.json') -Raw | ConvertFrom-Json
$target = $plan.installations | Where-Object scope -CEQ $ScopeId
if (!$target -or $ScopeRoot -ne $target.root -or $ProjectRoot -notin $target.projects -or
    (Test-Path -LiteralPath (Join-Path $ProjectRoot 'deny-bridge'))) { exit 1 }
'allowed'
""", encoding="utf-8")

    def admin(*args):
        result = run([fixture, runtime, *args])
        assert result.returncode == 0, (args[0], result.stderr)
        return json.loads(result.stdout)

    for scope, checkout in (("team", root), ("solo", solo)):
        assert admin("enable", scope, checkout, "true")
    original = runtime / "mcp/bridge.sqlite"
    prior = digest(original)
    operation = str(uuid.uuid4())
    transition(runtime, operation)
    legacy = {local(p): digest(local(p)) for p in (root, solo)}
    workspace_db, project_db = local(root, integrated), local(solo, integrated)
    audit = integrated_fixture(runtime, owners) if integrated else runtime / "mcp/bridge-audit.sqlite"
    invite = admin("workspace-invite", "team", root, *members)
    if integrated:
        check_outbox(runtime, audit, owners, admin)
    independent = admin("invite", "solo", solo, solo, "false")
    first, second, other = (str(uuid.uuid4()) for _ in range(3))
    with contextlib.closing(Peer(bridge, "codex", runtime)) as codex, \
            contextlib.closing(Peer(bridge, "claude", runtime)) as claude:
        def join(peer, chat, path, code="", denied=False):
            return peer.tool("bridge_connect", chat=chat, code=code, worktree=str(path), expect_error=denied)

        join(codex, first, solo, invite["Code"], True)
        for peer, chat, checkout in ((codex, first, members[0]), (claude, second, members[1])):
            link = join(peer, chat, checkout, invite["Code"])
            assert link["scope"]["id"] == "team" and Path(link["checkout"]) == checkout
            assert {Path(r["root"]) for r in link["scope"]["repositories"]} == set(members)
        assert join(codex, other, solo, independent["Code"])["scope"]["id"] == "solo"
        assert not any(local(member, integrated).exists() for member in members)
        for sender, origin, receiver, destination in ((codex, first, claude, second), (claude, second, codex, first)):
            req = str(uuid.uuid4())
            with ThreadPoolExecutor(max_workers=1) as pool:
                waiting = pool.submit(receiver.tool, "bridge_wait", chat=destination, waitSeconds=20)
                deadline = time.monotonic() + 12
                while time.monotonic() < deadline:
                    if live_rows(workspace_db, "SELECT 1 FROM sqlite_master WHERE name='bridge_listener'") and \
                            live_rows(workspace_db, "SELECT 1 FROM bridge_listener WHERE chat=?", (destination,)):
                        break
                    time.sleep(0.1)
                else:
                    raise AssertionError("No local listener.")
                sent = sender.tool("bridge_ask", chat=origin, requestId=req, message="Private fixture", waitSeconds=0)
                assert sent["state"] == "pending"
                incoming = waiting.result(timeout=25)
                assert incoming["requestId"] == req and incoming["message"] == "Private fixture"
            receiver.tool("bridge_reply", chat=destination, requestId=req, message="Fixture answer")
            received = sender.tool("bridge_wait", chat=origin, requestId=req, waitSeconds=0)
            assert received["state"] == "answered" and received["message"] == "Fixture answer"
            assert not live_rows(project_db, "SELECT id FROM message")
        assert live_rows(workspace_db, "SELECT count(*) FROM message WHERE collected IS NOT NULL") == [(2,)]
        assert not live_rows(workspace_db, "SELECT 1 FROM bridge_listener")
        with contextlib.closing(sqlite3.connect(workspace_db)) as db, db:
            db.execute("INSERT INTO bridge_listener VALUES(?,?,?,?,?)",
                       (uuid.uuid4().hex, invite["Id"], "codex", first, "2020-01-01T00:00:00Z"))
        assert not admin("list", "team", root)[0]["CodexListening"]
        # Revocation of a different selected repository invalidates the entire pairing.
        revoked = members[3] / "deny-bridge"
        revoked.touch()
        codex.tool("bridge_wait", chat=first, waitSeconds=0, expect_error=True)
        revoked.unlink()
        # A lost workspace must not poison the other conversation on the same pipe.
        offline = workspace_db.with_suffix(".offline")
        workspace_db.rename(offline)
        codex.tool("bridge_wait", chat=first, waitSeconds=0, expect_error=True)
        assert not workspace_db.exists()
        assert codex.tool("bridge_wait", chat=other, waitSeconds=0)["state"] == "idle"
        shutil.copyfile(project_db, workspace_db)
        codex.tool("bridge_wait", chat=first, waitSeconds=0, expect_error=True)
        assert digest(workspace_db) == digest(project_db)
        offline.replace(workspace_db)
        if integrated:
            for invalid, restore in (("PRAGMA user_version=2", "PRAGMA user_version=3"),
                                     ("UPDATE store_meta SET owner=NULL", "UPDATE store_meta SET owner='team'"),
                                     ("UPDATE instance_meta SET kind='project'", "UPDATE instance_meta SET kind='workspace'")):
                with contextlib.closing(sqlite3.connect(workspace_db)) as db:
                    db.execute(invalid)
                    db.commit()
                    codex.tool("bridge_wait", chat=first, waitSeconds=0, expect_error=True)
                    db.execute(restore)
                    db.commit()
        marker = root / ".governance/state/governance-origin.json"
        proof = marker.read_bytes()
        save(marker, dict(id="team", governanceId=uuid.uuid4().hex))
        codex.tool("bridge_wait", chat=first, waitSeconds=0, expect_error=True)
        assert codex.tool("bridge_wait", chat=other, waitSeconds=0)["state"] == "idle"
        marker.write_bytes(proof)
        assert join(codex, first, members[0])["state"] == "connected"
        assert claude.tool("bridge_leave", chat=second)["state"] == "disconnected"
        assert not admin("list", "team", root)[0]["Enabled"]
    assert digest(original) == prior and not any(local(member, integrated).exists() for member in members)
    assert not live_rows(project_db, "SELECT 1 FROM pairing WHERE scope='team'")
    assert not live_rows(workspace_db, "SELECT 1 FROM pairing WHERE scope='solo'")
    expected = {"bridge_audit"}
    if integrated:
        expected.update(["store_meta", "instance_meta", "installation_routes"])
        assert all(digest(path) == original_hash for path, original_hash in legacy.items())
        assert all(live_rows(db, "PRAGMA user_version") == [(3,)] for db in (audit, project_db, workspace_db))
        assert not (runtime / "mcp/bridge-audit.sqlite").exists()
    assert {r[0] for r in live_rows(audit, "SELECT name FROM sqlite_master WHERE type='table'")} == expected
    assert live_rows(audit, "SELECT action,count(*) FROM bridge_audit GROUP BY action ORDER BY action") == [
        ("closed", 1), ("created", 2), ("joined", 3)]
    assert {v[0] for v in live_rows(audit, "SELECT DISTINCT installation FROM bridge_audit")} == {
        owner["installationId"] for owner in owners}
    assert not any(secret in audit.read_bytes() for secret in
                   [b"Private fixture", b"Fixture answer", first.encode(), invite["Code"].encode()])
    if not integrated:
        transition(runtime, operation, "rollback", lease=str(uuid.uuid4()), expected=1)
    assert workspace_db.exists() and project_db.exists() and digest(original) == prior
    print("PASS bidirectional stdio, same-name scopes, member denial, listener expiry, swapped/lost store,"
          " private audit,", "integrated identity and outbox replay" if integrated else "post-write rollback refusal")


def rehearse(folder, source):
    # A cold snapshot cannot use a live WAL. Never open the supplied file in SQLite.
    def snapshot():
        if source.is_symlink() or any(Path(str(source) + s).exists() for s in ("-shm", "-wal", "-journal")):
            raise RuntimeError("Supply one checkpointed regular RC1 file.")
        return source.read_bytes()

    runtime = create_runtime(folder)
    original = snapshot()
    rc1 = runtime / "mcp/bridge.sqlite"
    rc1.write_bytes(original)
    assert snapshot() == original
    assert not rows(rc1, "SELECT 1 FROM sqlite_master WHERE type IN ('trigger','view')")
    assert not rows(rc1, "SELECT 1 FROM pairing WHERE enabled<>0"), "Use a closed-pair fixture."
    definitions = []
    # Only locations used for destination selection change in this throwaway input.
    # Opaque routing keys, payloads, timestamps, row IDs and all status fields stay intact.
    with contextlib.closing(sqlite3.connect(rc1)) as db, db:
        db.execute("PRAGMA trusted_schema=OFF")
        for i, (scope, old) in enumerate(db.execute("SELECT scope,root FROM bridge_scope").fetchall()):
            root = folder / f"owner-{i}"
            children = db.execute("SELECT DISTINCT pairing_project.project FROM pairing_project JOIN pairing "
                                  "ON pairing.id=pairing_project.pair WHERE scope=?", (scope,)).fetchall()
            mapping = {old: root}
            projects = []
            for j, (child,) in enumerate(children):
                project = root / f"repo-{j}"
                project.mkdir(parents=True)
                mapping[child] = project
                projects.append(project)
            for prior, new in mapping.items():
                for table, column in (("bridge_scope", "root"), ("bridge_member", "root"),
                                      ("bridge_member", "project"), ("pairing", "scope_root"),
                                      ("pairing", "project"), ("pairing_project", "project")):
                    db.execute(f"UPDATE {table} SET {column}=? WHERE {column}=?", (str(new), prior))
            definitions.append((scope, root, projects or [root]))
    register(runtime, definitions)
    baseline = digest(rc1)
    operation = str(uuid.uuid4())
    transition(runtime, operation, stop=len(definitions) + 3, expected=3)
    report = transition(runtime, operation)
    for table in report["sourceRows"]:
        assert table.isidentifier()
        original_rows = rows(rc1, f"SELECT rowid,* FROM {table} ORDER BY rowid")
        moved = sorted(row for _, root, _ in definitions for row in rows(local(root), f"SELECT rowid,* FROM {table}"))
        assert (not moved if table == "bridge_listener" else moved == original_rows), table
    for scope, root, _ in definitions:
        assert not rows(local(root), "SELECT 1 FROM pairing WHERE scope<>? OR enabled<>0", (scope,))
    rollback = str(uuid.uuid4())
    transition(runtime, operation, "rollback", lease=rollback, stop=1, expected=3)
    transition(runtime, operation, "rollback", lease=rollback)
    assert digest(rc1) == baseline and snapshot() == original
    assert all(not local(root).exists() for _, root, _ in definitions)
    print("PASS interrupted switch, exact row comparison and interrupted offline rollback",
          len(definitions), "owners", report["sourceRows"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--closed-rc1", type=Path)
    parser.add_argument("--bridge", type=Path)
    parser.add_argument("--fixture", type=Path)
    args = parser.parse_args()
    if not __debug__:
        parser.error("Enable Python assertions.")
    if bool(args.bridge) != bool(args.fixture) or not (args.bridge or args.closed_rc1):
        parser.error("Supply --bridge and --fixture, or --closed-rc1.")
    if args.bridge:
        for key in list(os.environ):
            if key.startswith("GIT_"):
                del os.environ[key]
        os.environ.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                          GIT_ALLOW_PROTOCOL="", GIT_TERMINAL_PROMPT="0")
        for integrated in (False, True):
            with tempfile.TemporaryDirectory(prefix="vaw-scoped-") as folder:
                exercise(Path(folder).resolve(), args.bridge.resolve(), args.fixture.resolve(), integrated)
    if args.closed_rc1:
        with tempfile.TemporaryDirectory(prefix="vaw-cold-") as folder:
            rehearse(Path(folder).resolve(), args.closed_rc1.absolute())
