"""Exercise persistent joins, listeners, retention and scope changes with real MCP processes."""
import argparse
import contextlib
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import time
import uuid

from smoke import Peer, run


def uid():
    return str(uuid.uuid4())


def eventually(read, seconds=10):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if read():
            return
        time.sleep(.1)
    raise AssertionError("Expected state was never observed")


def exercise(folder, bridge, fixture, previous):
    runtime = folder / "runtime"
    scripts = runtime / "scripts"
    scripts.mkdir(parents=True)
    (runtime / "vaw.ps1").touch()
    source = Path(__file__).resolve().parents[2] / "scripts/bridge-scope.ps1"
    (scripts / source.name).write_bytes(source.read_bytes())
    # Use the shipping PowerShell guard with a disposable activation catalog.
    module = runtime / "src/VoidAgent.Activation/VoidAgent.Activation.psm1"
    module.parent.mkdir(parents=True)
    module.write_text(r"""
function Get-VoidAgentScopeCatalog($InfrastructureRoot, $Path) {
    [IO.File]::WriteAllText("$InfrastructureRoot/$PID.checked", 'catalog')
    if (Test-Path "$InfrastructureRoot/slow") {
        [IO.File]::WriteAllText("$InfrastructureRoot/checking", 'busy')
        Start-Sleep -Seconds 25
    }
    foreach ($child in 'Engine','Studio','Editor','CLI') {
        $root=Join-Path $Path $child
        @{
            type='project'; status='resolved'; setup='workspace'; root=$root
            ownerRoot=$Path; ownerId='workspace'; skillsEnabled=$true
            rules=@(if (Test-Path "$root/blocked") { 'deny/bridge' })
        }
    }
}
function Resolve-VoidAgentScope($InfrastructureRoot,$Path) {
    Get-VoidAgentScopeCatalog $InfrastructureRoot (Split-Path -Parent $Path) |
        Where-Object { $_.root -eq $Path }
}
""", encoding="utf-8")
    root = folder / "Example Workspace"
    projects = [root / name for name in ("Engine", "Studio", "Editor", "CLI")]
    for project in projects:
        project.mkdir(parents=True)
        run(["git", "init", "--quiet", project], check=True)

    database = runtime / "mcp/bridge.sqlite"

    def db(sql, *args):
        with contextlib.closing(sqlite3.connect(database, timeout=5)) as connection:
            with connection:
                return connection.execute(sql, args).fetchall()

    def admin(*args):
        return json.loads(run(["dotnet", fixture, runtime, *args], check=True).stdout)

    def list_pair(identity):
        return next(row for row in admin("list", *owner) if row["Id"] == identity)

    owner = ("workspace", root)
    assert admin("enable", *owner, "true")
    assert "Denied" in admin("workspace-invite", *owner, projects[0], folder)
    invite = admin("workspace-invite", *owner, *projects)
    pair = invite["Id"]
    c, a = uid(), uid()

    def join(client, role_id, path, code=""):
        return client.tool("bridge_connect", chat=role_id, worktree=str(path), code=code)

    # Seed an original 1.2 database before any 1.3 listener table exists.
    if previous:
        with contextlib.closing(Peer(previous, "codex", runtime)) as old:
            assert join(old, c, projects[0], invite["Code"])["state"] == "connected"
        assert not db("select 1 from sqlite_master where name='bridge_listener'")
    with contextlib.ExitStack() as stack:
        def peer(role):
            return stack.enter_context(contextlib.closing(Peer(bridge, role, runtime)))

        codex, claude = peer("codex"), peer("claude")
        first = join(codex, c, projects[0], "" if previous else invite["Code"])
        second = join(claude, a, projects[3], invite["Code"])
        assert first["scope"] == second["scope"] and len(first["scope"]["repositories"]) == 4
        assert first["checkout"] != second["checkout"]
        db("update pairing set invite_until='2000-01-01' where id=?", pair)
        assert join(codex, c, projects[0])["scope"] == first["scope"]
        print("PASS existing database, distinct checkouts, four-member scope and completed join after expiry", flush=True)

        # The idle loop must not fork one verifier per repository every second.
        count = lambda: len(list(runtime.glob("*.checked")))
        before = count()
        assert codex.tool("bridge_wait", chat=c, waitSeconds=3)["state"] == "idle"
        assert count() == before + 1
        assert not db("select 1 from bridge_listener")
        print("PASS one catalog validation for an idle four-member wait", flush=True)

        with ThreadPoolExecutor(max_workers=2) as workers:
            # Deliver a queued item just as external policy slows down. The
            # deadline must cancel that verifier without acknowledging the item.
            slow = workers.submit(claude.tool, "bridge_wait", chat=a, waitSeconds=10)
            eventually(lambda: db("select 1 from bridge_listener where role='claude'"))
            marker = runtime / "slow"
            marker.touch()
            injected = uid()
            db("""insert into message(id,pair,sender,queued,question,question_hash)
                  values(?,?,'codex',datetime('now'),'slow test','synthetic')""", injected, pair)
            eventually(lambda: (runtime / "checking").exists())
            time.sleep(6.2)
            assert db("select 1 from bridge_listener where julianday(expires)>julianday('now')")
            assert slow.result(timeout=6)["state"] == "idle"
            assert db("select read_at from message where id=?", injected) == [(None,)]
            marker.unlink()
            assert claude.tool("bridge_wait", chat=a, waitSeconds=0)["requestId"] == injected
            claude.tool("bridge_reply", chat=a, requestId=injected, message="late")
            print("PASS slow policy refresh respects wait deadline, renews lease and leaves unread work intact", flush=True)
            claude.write({"id": 91, "method": "tools/call", "params": {
                "name": "bridge_wait", "arguments": {"chat": a, "waitSeconds": 24}}})
            eventually(lambda: db("select 1 from bridge_listener where pair=? and role='claude'", pair))
            row = list_pair(pair)
            assert row["ClaudeListening"] and not row["CodexListening"]
            assert Path(row["ClaudeCheckout"]) == projects[3] and Path(row["CodexCheckout"]) == projects[0]
            # Simulate an abrupt client loss while blocked without bridge_leave.
            claude.process.kill()
            claude.process.wait(timeout=5)
            eventually(lambda: not db("select 1 from bridge_listener where julianday(expires) > julianday('now')"), 9)
            row = list_pair(pair)
            assert row["Enabled"] and not row["Closed"] and not row["ClaudeListening"]
            outgoing = uid()
            assert codex.tool("bridge_ask", chat=c, requestId=outgoing, message="delayed", waitSeconds=0)["state"] == "pending"
            claude = peer("claude")
            join(claude, a, projects[3])
            incoming = claude.tool("bridge_wait", chat=a, waitSeconds=0)
            assert incoming["requestId"] == outgoing and incoming["message"] == "delayed"
            claude.tool("bridge_reply", chat=a, requestId=outgoing, message="received")
            received = codex.tool("bridge_wait", chat=c, requestId=outgoing, waitSeconds=0)
            assert received["message"] == "received"
            print("PASS killed listener expires, queued work survives, same chat reconnects and answers", flush=True)

            db("update message set collected=datetime('now','-2 hours') where id=?", outgoing)
            codex.tool("bridge_wait", chat=c, requestId=outgoing, waitSeconds=0, expect_error=True)
            assert db("select question,answer from message where id=?", outgoing) == [(None, None)]
            codex.tool("bridge_ask", chat=c, requestId=outgoing, message="different", waitSeconds=0, expect_error=True)
            assert db("select count(*) from message where id=?", outgoing) == [(1,)]
            print("PASS transient text expires on MCP activity without Setup and cannot be replayed as a null answer", flush=True)

            # Two outstanding asks must not wait forever for each other to yield.
            left, right = uid(), uid()
            one = workers.submit(codex.tool, "bridge_ask", chat=c, requestId=left, message="left", waitSeconds=15)
            two = workers.submit(claude.tool, "bridge_ask", chat=a, requestId=right, message="right", waitSeconds=15)
            assert one.result(timeout=22)["requestId"] == right and two.result(timeout=22)["requestId"] == left
            codex.tool("bridge_reply", chat=c, requestId=right, message="two")
            claude.tool("bridge_reply", chat=a, requestId=left, message="one")
            assert codex.tool("bridge_wait", chat=c, requestId=left, waitSeconds=0)["message"] == "one"
            assert claude.tool("bridge_wait", chat=a, requestId=right, waitSeconds=0)["message"] == "two"
            print("PASS simultaneous asks, two replies and exact request routing", flush=True)

            wait = workers.submit(claude.tool, "bridge_wait", chat=a, waitSeconds=18, expect_error=True)
            eventually(lambda: db("select 1 from bridge_listener where role='claude'"))
            assert not admin("enable", owner[0], str(root).upper(), "false")
            wait.result(timeout=6)
            assert not admin("linked-projects")
            assert admin("enable", *owner, "true")
            # Role permissions can change between waiting and delivery.
            before = uid()
            (projects[2] / "blocked").touch()
            codex.tool("bridge_ask", chat=c, requestId=before, message="blocked", waitSeconds=0, expect_error=True)
            assert not db("select 1 from message where id=?", before)
            (projects[2] / "blocked").unlink()
            assert list_pair(pair)["Enabled"]
            print("PASS case-insensitive suspension wakes both roles and selection-wide policy refusal writes nothing", flush=True)

            wait = workers.submit(codex.tool, "bridge_wait", chat=c, waitSeconds=20, expect_error=True)
            eventually(lambda: db("select 1 from bridge_listener where role='codex'"))
            assert claude.tool("bridge_leave", chat=a)["state"] == "disconnected"
            wait.result(timeout=6)
            assert not db("select 1 from bridge_listener")
            assert not db("select 1 from message where pair=? and (question is not null or answer is not null)", pair)
            row = list_pair(pair)
            assert row["Closed"] and not row["Enabled"] and not admin("linked-projects")
            codex.tool("bridge_connect", chat=c, worktree=str(projects[0]), code="", expect_error=True)
            print("PASS bilateral closure interrupts the other wait and prevents reconnect", flush=True)

        stale = admin("workspace-invite", *owner, *projects[:2])
        join(codex, c, projects[0], stale["Code"])
        db("update pairing set invite_until='2000-01-01' where id=?", stale["Id"])
        assert list_pair(stale["Id"])["Expired"] and not admin("linked-projects")
        codex.tool("bridge_wait", chat=c, waitSeconds=0, expect_error=True)
        good = admin("workspace-invite", *owner, *projects[:2])
        join(codex, c, projects[0], good["Code"])
        assert join(codex, c, projects[0])["state"] == "connected"
        damaged = admin("workspace-invite", *owner, *projects[2:])
        join(claude, a, projects[-1], damaged["Code"])
        db("delete from pairing_project where pair=? and project=?", damaged["Id"], str(projects[-1]))
        assert not list_pair(damaged["Id"])["Enabled"]
        assert set(map(Path, admin("linked-projects"))) == set(projects[:2])
        claude.tool("bridge_wait", chat=a, waitSeconds=0, expect_error=True)
        assert admin("close", owner[0], damaged["Id"]) and list_pair(damaged["Id"])["Closed"]
        assert list_pair(good["Id"])["Enabled"]
        ack = admin("desktop-probe", owner[0], owner[1], good["Id"], "fixture", a)
        join(claude, a, projects[1], good["Code"])
        assert claude.tool("bridge_wait", chat=a, waitSeconds=0)["requestId"] == ack
        claude.tool("bridge_reply", chat=a, requestId=ack, message="ACK")
        admin("close", owner[0], good["Id"])
        admin("desktop-collect", owner[0], good["Id"])
        assert db("select result,collected from desktop_probe d join message m on m.id=d.request where m.id=?", ack) == [(None, None)]
        assert db("pragma quick_check") == [("ok",)]
        print("PASS expired and damaged records isolated, no stale Desktop collection after close", flush=True)


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("bridge", type=Path)
    args.add_argument("fixture", type=Path)
    args.add_argument("--previous", type=Path)
    args.add_argument("--scratch", type=Path)
    options = args.parse_args()
    if not __debug__:
        args.error("Tests require assertions.")
    for key in list(os.environ):
        if key.startswith("GIT_"):
            del os.environ[key]
    with tempfile.TemporaryDirectory(prefix="bridge-life-", dir=options.scratch) as temporary:
        exercise(Path(temporary).resolve(), options.bridge.resolve(), options.fixture.resolve(),
                 options.previous.resolve() if options.previous else None)
