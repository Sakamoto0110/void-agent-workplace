"""Test one Bridge pairing across independent local repositories and real stdio peers."""

import argparse
import contextlib
import json
import os
from pathlib import Path
import sqlite3
import tempfile
import uuid

from smoke import Peer, run


# Isolate the transport from the machine registry. The third repository belongs
# to this workspace but is deliberately excluded from the group invitation.
GUARD = r"""
param([string]$ScopeId, [string]$ScopeRoot, [string]$ProjectRoot)
$ErrorActionPreference = 'Stop'
$folder = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$workspace = Join-Path $folder 'Test Workspace'
if ($ScopeId -ceq 'solo' -and $ScopeRoot -eq (Join-Path $folder 'Outside') -and $ProjectRoot -eq $ScopeRoot) {
    'allowed'
    exit 0
}
$allowed = @('Engine','Editor','Tools','CLI','Unselected') | ForEach-Object { Join-Path $workspace $_ }
if ($ScopeId -cne 'test' -or $ScopeRoot -ne $workspace -or $ProjectRoot -notin $allowed -or
    (Test-Path -LiteralPath (Join-Path $ProjectRoot 'deny-bridge'))) { exit 1 }
'allowed'
"""


def connect(peer, chat, path, code="", *, denied=False):
    response = peer.tool("bridge_connect", chat=chat, code=code, worktree=str(path), expect_error=denied)
    if not denied:
        assert response["state"] == "connected", response
    return response


def check_scope(response, owner, checkout, member, selected):
    scope = response["scope"]
    assert scope["id"] == owner[0] and Path(scope["root"]) == owner[1]
    assert scope["kind"] == ("project" if owner[1] == member else "workspace")
    assert Path(response["checkout"]) == checkout and Path(response["project"]) == member
    repos = scope["repositories"]
    assert len(repos) == len(selected) and {Path(row["root"]) for row in repos} == selected
    assert all(row["name"] == Path(row["root"]).name for row in repos)
    assert ".git" not in json.dumps(scope)
    return scope


def exchange(sender, origin, receiver, destination):
    request = str(uuid.uuid4())
    question = f"From {sender.role} to {receiver.role}"
    pending = sender.tool("bridge_ask", chat=origin, requestId=request, message=question, waitSeconds=0)
    assert pending["state"] == "pending", pending
    incoming = receiver.tool("bridge_wait", chat=destination, waitSeconds=0)
    assert (incoming["requestId"], incoming["message"]) == (request, question), incoming
    receiver.tool("bridge_reply", chat=destination, requestId=request, message="ACK")
    answer = sender.tool("bridge_wait", chat=origin, requestId=request, waitSeconds=0)
    assert (answer["state"], answer["message"]) == ("answered", "ACK"), answer


def exercise(folder, bridge, fixture, legacy):
    runtime = folder / "runtime"
    (runtime / "scripts").mkdir(parents=True)
    (runtime / "vaw.ps1").touch()
    (runtime / "scripts" / "bridge-scope.ps1").write_text(GUARD, encoding="utf-8")
    workspace = folder / "Test Workspace"
    engine, editor, unselected = (workspace / name for name in ("Engine", "Editor", "Unselected"))
    outside = folder / "Outside"
    tools, cli = workspace / "Tools", workspace / "CLI"
    for project in engine, editor, tools, cli, unselected, outside:
        project.mkdir(parents=True)
        run(["git", "init", "--quiet", project], check=True)

    def administer(*args):
        command = ["dotnet", fixture] if fixture.suffix.lower() == ".dll" else [fixture]
        result = run([*command, runtime, *args])
        assert result.returncode == 0, (args[0], result.stderr)
        return json.loads(result.stdout)

    owner = ("test", workspace)
    assert administer("enable", *owner, "true")
    for second in (engine, outside):
        assert "Denied" in administer("workspace-invite", *owner, engine, second)
    assert administer("list", *owner) == [], "A rejected selection created a partial invitation"
    invitation = administer("workspace-invite", *owner, engine, editor)
    assert "Code" in invitation, invitation
    code = invitation["Code"]
    selected = {engine, editor}
    pair, = administer("list", *owner)
    assert pair["Id"] == invitation["Id"] and pair["Enabled"]
    assert len(pair["Projects"]) == 2 and set(map(Path, pair["Projects"])) == selected
    assert administer("linked-projects") == [], "An unused invitation exposed Bridge access"

    first, second = str(uuid.uuid4()), str(uuid.uuid4())
    with contextlib.closing(Peer(bridge, "codex", runtime)) as codex, \
            contextlib.closing(Peer(bridge, "claude", runtime)) as claude:
        hidden = json.dumps(connect(codex, first, unselected, "invalid", denied=True))
        assert "Engine" not in hidden and "Editor" not in hidden
        hint = json.dumps(connect(codex, first, unselected, code, denied=True))
        assert "Engine" in hint and "Editor" in hint and "Unselected" not in hint
        connect(codex, first, outside, code, denied=True)
        initial = check_scope(connect(codex, first, engine, code), owner, engine, engine, selected)
        assert set(map(Path, administer("linked-projects"))) == selected
        connect(claude, first, editor, code, denied=True)
        assert check_scope(connect(claude, second, editor, code), owner, editor, editor, selected) == initial
        exchange(codex, first, claude, second)
        exchange(claude, second, codex, first)
        history = administer("history", "test", pair["Id"])
        assert len(history) == 2 and all(row["Collected"] for row in history)
        print("PASS one invitation, two repositories, both directions and one shared history", flush=True)

    if legacy:
        with contextlib.closing(Peer(legacy, "codex", runtime)) as old:
            connect(old, first, engine, code, denied=True)
            connect(old, first, engine, denied=True)
        print("PASS old launcher rejected workspace code and reconnect", flush=True)

    with contextlib.closing(Peer(bridge, "codex", runtime)) as codex, \
            contextlib.closing(Peer(bridge, "claude", runtime)) as claude:
        newer = administer("invite", *owner, unselected, "false")
        check_scope(connect(codex, first, unselected, newer["Code"]), owner, unselected, unselected, {unselected})
        connect(claude, second, editor, newer["Code"], denied=True)
        assert check_scope(connect(codex, first, engine), owner, engine, engine, selected) == initial
        assert check_scope(connect(claude, second, editor), owner, editor, editor, selected) == initial
        exchange(codex, first, claude, second)
        assert len(administer("history", "test", pair["Id"])) == 3
        assert administer("history", "test", newer["Id"]) == []
        print("PASS single-repository isolation and reconnect past a newer unrelated pairing", flush=True)

        # Changing either repository must immediately block the other participant.
        for project, peer, chat in ((engine, claude, second), (editor, codex, first)):
            assert not administer("member", *owner, project, "false")
            peer.tool("bridge_wait", chat=chat, waitSeconds=0, expect_error=True)
            assert not selected.intersection(map(Path, administer("linked-projects")))
            assert administer("member", *owner, project, "true")
            denied = project / "deny-bridge"
            denied.touch()
            peer.tool("bridge_ask", chat=chat, requestId=str(uuid.uuid4()), message="Blocked",
                      waitSeconds=0, expect_error=True)
            denied.unlink()
        assert len(administer("history", "test", pair["Id"])) == 3
        exchange(claude, second, codex, first)
        assert claude.tool("bridge_leave", chat=second)["state"] == "disconnected"
        codex.tool("bridge_wait", chat=first, waitSeconds=0, expect_error=True)
        assert set(map(Path, administer("linked-projects"))) == {unselected}
        print("PASS member disable, policy revocation, restored access and leave", flush=True)

    # One Desktop probe covers all four repositories even if only Claude has joined.
    roots = {engine, editor, tools, cli}
    group = administer("workspace-invite", *owner, engine, editor, tools, cli)
    chat = str(uuid.uuid4())
    probe = administer("desktop-probe", *owner, group["Id"], "fixture", chat)
    with contextlib.closing(Peer(bridge, "claude", runtime)) as peer:
        connect(peer, str(uuid.uuid4()), cli, group["Code"], denied=True)
        check_scope(connect(peer, chat, cli, group["Code"]), owner, cli, cli, roots)
        assert roots.issubset(map(Path, administer("linked-projects")))
        incoming = peer.tool("bridge_wait", chat=chat, waitSeconds=0)
        assert incoming["requestId"] == probe
        peer.tool("bridge_reply", chat=chat, requestId=probe, message="ACK")
    administer("desktop-collect", "test", group["Id"])
    history, = administer("history", "test", group["Id"])
    assert history["ProbeResult"] == "ack"
    with contextlib.closing(sqlite3.connect(administer("snapshot"))) as db:
        rows = db.execute("SELECT project FROM pairing_project WHERE pair=?", (group["Id"],))
        assert {Path(row[0]) for row in rows} == roots
    print("PASS four repositories, scoped Desktop chat, ACK and snapshot", flush=True)
    solo = ("solo", outside)
    invite = administer("invite", *solo, outside, "false")
    with contextlib.closing(Peer(bridge, "codex", runtime)) as peer:
        response = connect(peer, str(uuid.uuid4()), outside, invite["Code"])
        check_scope(response, solo, outside, outside, {outside})
    print("PASS connect identifies standalone projects and exact one-, two- and four-member workspace scopes", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--legacy", type=Path)
    parser.add_argument("--scratch", type=Path)
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run without Python assertion optimization.")
    for key in list(os.environ):
        if key.startswith("GIT_"):
            del os.environ[key]
    os.environ.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                      GIT_ALLOW_PROTOCOL="", GIT_TERMINAL_PROMPT="0")
    with tempfile.TemporaryDirectory(prefix="bridge-repos-", dir=args.scratch) as temporary:
        exercise(Path(temporary).resolve(), args.bridge.resolve(), args.fixture.resolve(),
                 args.legacy.resolve() if args.legacy else None)
