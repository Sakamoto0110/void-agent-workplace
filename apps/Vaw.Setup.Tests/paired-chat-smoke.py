"""Offline pairing through the actual Setup launcher, local CLI doubles and real MCP peers."""

import argparse
import contextlib
import json
import os
from pathlib import Path
import runpy
import sqlite3
import sys
import tempfile
import time
import uuid

from smoke import Peer, run


LAB = runpy.run_path(str(Path(__file__).with_name("workspace-bridge-smoke.py")))
TITLE = "Workspace review 42 · aprovação"

# A real apphost preserves stdin, argument boundaries and the chosen checkout on Windows.
WRAPPER = r"""
using System.Diagnostics;
if (args is ["--desktop", "--resume", string id])
{
    if (Console.IsOutputRedirected || Console.IsInputRedirected || !Guid.TryParseExact(id, "D", out _))
        return 42;
    File.WriteAllText("handoff.txt", id);
    return 0;
}
var start = new ProcessStartInfo(PYTHON) { UseShellExecute=false, CreateNoWindow=true,
    RedirectStandardInput=true, RedirectStandardOutput=true, StandardInputEncoding=new System.Text.UTF8Encoding(false) };
foreach (var arg in new[] { "-B", SCRIPT, "--stub", Path.GetFileNameWithoutExtension(Environment.ProcessPath),
                            AppContext.BaseDirectory }.Concat(args)) start.ArgumentList.Add(arg);
using var child = Process.Start(start)!;
_ = Task.Run(async () => {
    using var input = new StreamReader(Console.OpenStandardInput());
    while (await input.ReadLineAsync() is string line) {
        await child.StandardInput.WriteLineAsync(line);
        await child.StandardInput.FlushAsync();
    }
    child.StandardInput.Close();
});
while (await child.StandardOutput.ReadLineAsync() is string response) Console.WriteLine(response);
await child.WaitForExitAsync();
return child.ExitCode;
"""

DRIVER = r"""
param([string]$Assembly,[string]$Bridge,[string]$Title,[string]$Action='launch')
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$dir=Split-Path -Parent $Assembly
$env:PATH="$dir;$dir\runtimes\win-x64\native;$env:PATH"
$assemblyFile=[Reflection.Assembly]::LoadFrom($Assembly)
$runtime=[IO.Path]::Combine($PSScriptRoot,'runtime')
$owner=[IO.Path]::Combine($PSScriptRoot,'Test Workspace')
$engine=[IO.Path]::Combine($owner,'Engine')
$editor=[IO.Path]::Combine($owner,'Editor')
$tools=[IO.Path]::Combine($owner,'Tools')
$cli=[IO.Path]::Combine($owner,'CLI')
$store=[Activator]::CreateInstance($assemblyFile.GetType('Vaw.Bridge.BridgeStore',$true),[object[]]@($runtime))
$store.SetEnabled('test',$owner,$true)
$launcher=$assemblyFile.GetType('Vaw.Setup.PairedChatLauncher',$true)
# Test the two CLI transports without touching a real Desktop window. The public
# workspace entry must reject this missing preflight before any invitation.
$entry=$launcher.GetMethod('LaunchAsync',[Reflection.BindingFlags]'Public,NonPublic,Static')
$launch=$launcher.GetMethod('LaunchCoreAsync',[Reflection.BindingFlags]'Public,NonPublic,Static')
$stop=[Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(75))
$workspaceStart=[bool](Test-Path -LiteralPath "$PSScriptRoot\workspace-start")
$values=[object[]]@($store,'test',$owner,[string[]]@($engine,$editor),$engine,$editor,$Title,$false,30,
    "$PSScriptRoot\clients\codex.exe","$PSScriptRoot\clients\claude.exe",$Bridge,$stop.Token,$true,$workspaceStart,$null)
if ($workspaceStart) {
    try { $null=$entry.Invoke($null,$values); throw 'Missing environment accepted' }
    catch { if ($_.Exception.GetBaseException().Message -notlike 'Verify the workspace environment*') { throw } }
} else { $launch=$entry }
if (Test-Path -LiteralPath "$PSScriptRoot\shared-root") {
    $values[3]=[string[]]@($engine)
    $values[5]=$engine
    $values[13]=$false
} elseif (Test-Path -LiteralPath "$PSScriptRoot\subset") {
    $values[3]=[string[]]@($engine,$editor,$cli)
    $values[13]=$false
} elseif (Test-Path -LiteralPath "$PSScriptRoot\four-roots") {
    $values[3]=[string[]]@($engine,$editor,$tools,$cli)
}
try {
    $read=$store.GetType().GetMethod('LaunchedChats',[Reflection.BindingFlags]'NonPublic,Instance')
    $reopen=$store.GetType().GetMethod('CheckReopen',[Reflection.BindingFlags]'NonPublic,Instance')
    if ($Action -eq 'interrupt') {
        # End the host without a receipt or a catch block, as after an unexpected exit.
        $begin=$store.GetType().GetMethod('LaunchInvitationAsync',[Reflection.BindingFlags]'NonPublic,Instance')
        $pending=$begin.Invoke($store,[object[]]@('test',$owner,[string[]]@($engine,$editor),$false,30,$stop.Token))
        $pending.GetAwaiter().GetResult() | ConvertTo-Json -Compress
        return
    }
    if ($Action -eq 'inventory') {
        $pairs=$store.List('test',$owner)
        $saved=$read.Invoke($store,[object[]]@(,$pairs))
        $closed=@{}
        foreach($item in $pairs) {
            if ($item.Closed -and $item.SavedTitle) { $closed[$item.Id]=$item.SavedTitle }
        }
        @{launches=@($saved.Keys); closed=$closed; starting=@($pairs | Where-Object Starting | ForEach-Object Id)} | ConvertTo-Json -Compress
        return
    }
    $check=$launcher.GetMethod('CheckSignInAsync',[Reflection.BindingFlags]'NonPublic,Static')
    $null=$check.Invoke($null,[object[]]@($values[9],$values[10],$stop.Token)).GetAwaiter().GetResult()
    $work=$launch.Invoke($null,$values)
    if ($Action -eq 'cancel') {
        while (!$work.IsCompleted -and !(Test-Path -LiteralPath "$PSScriptRoot\joined-both")) {
            Start-Sleep -Milliseconds 50
        }
        $stop.Cancel()
    }
    $pair=$work.GetAwaiter().GetResult()
    $saved=$read.Invoke($store,[object[]]@(,$store.List('test',$owner)))
    if (!$pair.Equals($saved[$pair.PairId])) {throw 'Missing or inconsistent launch metadata'}
    $pair=$saved[$pair.PairId]
    $flags=[Reflection.BindingFlags]'Public,NonPublic,Instance'
    $workspace=$pair.GetType().GetProperty('WorkspaceRoot',$flags).GetValue($pair)
    $codexCwd=$pair.GetType().GetProperty('CodexDirectory',$flags).GetValue($pair)
    $claudeCwd=$pair.GetType().GetProperty('ClaudeDirectory',$flags).GetValue($pair)
    $expectedRoot=if ($workspaceStart) { $owner } else { $null }
    if ($workspace -ne $expectedRoot -or $pair.CodexRoot -ne $values[4] -or $pair.ClaudeRoot -ne $values[5] -or
        $codexCwd -ne ($expectedRoot ?? $values[4]) -or $claudeCwd -ne ($expectedRoot ?? $values[5])) {
        throw 'Saved launch mixed the workspace location with a Git checkout'
    }
    $allowed=$reopen.Invoke($store,[object[]]@('test',$owner,$pair,$stop.Token))
    if ($allowed -isnot [string[]] -or $allowed.Length -ne $values[3].Length -or
        (Compare-Object -ReferenceObject $values[3] -DifferenceObject $allowed)) {
        throw 'Reopen lost or widened the authorized roots'
    }
    $store.SetEnabled('test',$owner,$false,$engine)
    try {
        $null=$reopen.Invoke($store,[object[]]@('test',$owner,$pair,$stop.Token))
        throw 'Reopen accepted a disabled member'
    } catch {
        if ($_.Exception.GetBaseException().Message -notmatch 'Enable') {throw}
    } finally {
        $store.SetEnabled('test',$owner,$true,$engine)
    }
    $desktop=$assemblyFile.GetType('Vaw.Setup.ClaudePairedChat',$true)
    $open=$desktop.GetMethod('OpenAsync',[Reflection.BindingFlags]'NonPublic,Static')
    $null=$open.Invoke($null,[object[]]@($values[10],$claudeCwd,$pair.ClaudeSession,$stop.Token)).GetAwaiter().GetResult()
    if((Get-Content -Raw (Join-Path $claudeCwd 'handoff.txt')) -ne $pair.ClaudeSession.ToString()) {
        throw 'Wrong session or working directory for desktop handoff'
    }
    $pair | Select-Object PairId,CodexThread,ClaudeSession,Title | ConvertTo-Json -Compress
} catch {
    @{failure=$_.Exception.GetBaseException().Message; timeout=$stop.IsCancellationRequested} | ConvertTo-Json -Compress
} finally { $stop.Dispose() }
"""


def stub(role, folder, args):
    if role == "claude" and args == ["auth", "status", "--json"]:
        print(json.dumps(dict(loggedIn=not (folder / "signed-out-claude").exists())))
        return
    if role == "codex" and args == ["login", "status"]:
        sys.exit(1 if (folder / "signed-out-codex").exists() else 0)
    bridge = (folder / "bridge.txt").read_text(encoding="utf-8")
    runtime = folder / "runtime"
    cwd = Path.cwd()
    workspace = folder / "Test Workspace"
    shared = (folder / "shared-root").exists()
    subset = (folder / "subset").exists()
    workspace_start = (folder / "workspace-start").exists()
    checkout = workspace / ("Engine" if role == "codex" or shared else "Editor")
    assert cwd == (workspace if workspace_start else checkout)
    names = ["Engine"] if shared else ["Engine", "Editor"]
    if subset:
        names.append("CLI")
    elif (folder / "four-roots").exists():
        names.extend(["Tools", "CLI"])
    roots = [str(workspace / name) for name in names]

    def join(text, chat):
        payload, = [json.loads(line) for line in text.splitlines() if line.startswith("{")]
        assert payload["chat"] == chat and Path(payload["worktree"]) == checkout
        assert payload["code"] and all(payload["code"] not in arg for arg in args)
        assert "scope.repositories" in text and "requestId" in text
        if role == "codex" and not (folder / "terminal-reply").exists():
            refs = dict(threadId=thread["id"], turnId=turn["id"])
            item = dict(type="mcpToolCall", server="vaw_bridge", tool="bridge_connect", arguments=payload)
            print(json.dumps(dict(method="item/started", params=dict(refs, item=item))), flush=True)
            changed = (folder / "wrong-approval").exists()
            meta = dict(codex_approval_kind="mcp_tool_call", tool_name="bridge_connect",
                        tool_params=dict(payload, chat=str(uuid.uuid4())) if changed else payload)
            approval = dict(refs, mode="form", serverName="vaw_bridge", _meta=meta,
                            requestedSchema=dict(type="object", properties={}))
            print(json.dumps(dict(method="mcpServer/elicitation/request", id=0, params=approval)), flush=True)
            if (folder / "early-approval").exists():
                mismatch = (folder / "wrong-turn").exists()
                reply_turn = dict(turn, id=str(uuid.uuid4())) if mismatch else turn
                print(json.dumps(dict(id=msg["id"], result=dict(turn=reply_turn))), flush=True)
                if mismatch:
                    if not sys.stdin.buffer.readline():
                        (folder / "refused-turn").touch()
                    sys.exit(0)
            reply = sys.stdin.buffer.readline()
            if changed:
                if not reply:
                    (folder / "refused").touch()
                sys.exit(0)
            assert json.loads(reply) == dict(jsonrpc="2.0", id=0, result=dict(action="accept", content={}, _meta=None))
            if (folder / "second-approval").exists():
                print(json.dumps(dict(method="mcpServer/elicitation/request", id=1, params=approval)), flush=True)
                if not sys.stdin.buffer.readline():
                    (folder / "refused-second").touch()
                sys.exit(0)
        if not (folder / f"skip-{role}").exists():
            with contextlib.closing(Peer(bridge, role, runtime)) as peer:
                response = LAB["connect"](peer, chat, checkout, payload["code"])
                projects = set(map(Path, roots))
                LAB["check_scope"](response, ("test", workspace), checkout, checkout, projects)
                if role == "codex" and (folder / "withdraw-editor").exists():
                    (workspace / "Editor" / "deny-bridge").touch()
                if role == "claude" and (folder / "cancel-after-join").exists():
                    peer.tool("bridge_wait", chat=chat, waitSeconds=0, expect_error=True)
                    (folder / "joined-both").touch()
                    time.sleep(90)

    if role == "claude":
        assert "-p" in args
        assert args[args.index("--name") + 1] == TITLE
        assert args[args.index("--tools") + 1] == "" and "--strict-mcp-config" in args
        extra = [path for path in roots if Path(path) != cwd]
        if extra:
            assert args.count("--add-dir") == 1
            assert args[args.index("--add-dir") + 1:args.index("--tools")] == extra
        else:
            assert "--add-dir" not in args
        assert args[args.index("--allowedTools") + 1:args.index("--disallowedTools")] == ["mcp__vaw_bridge__bridge_connect"]
        server = json.loads(args[args.index("--mcp-config") + 1])["mcpServers"]["vaw_bridge"]
        assert Path(server["command"]) == Path(bridge) and server["args"] == ["claude", str(runtime)]
        chat = args[args.index("--session-id") + 1]
        join(sys.stdin.buffer.read().decode("utf-8-sig"), chat)
        print(json.dumps(dict(type="result", subtype="success", session_id=chat, is_error=False, result="OK")))
    else:
        assert role == "codex" and args[0] == "app-server"
        assert 'mcp_servers.vaw_bridge.enabled_tools=["bridge_connect"]' in args
        assert 'sandbox_mode="read-only"' in args
        def project(name, paths):
            return dict(id=str(uuid.uuid4()), name=name, roots=[dict(path=path) for path in paths])

        # The familiar name points to a larger scope. Find the exact match by
        # roots on a later page even when the paths are in another order.
        collision = project(workspace.name, roots + [str(workspace / "Unselected")])
        parent = project(workspace.name, [str(workspace)])
        exact = project("Different display name", list(reversed(roots)))
        fallback = (folder / "parent-only").exists()
        duplicate = (folder / "duplicate-exact").exists()
        unavailable = (folder / "project-error").exists()
        second_page = [] if shared or subset or fallback else [exact]
        if duplicate:
            second_page.append(project("Duplicate", roots))
        expected = None
        if not (shared or subset or unavailable or duplicate):
            expected = parent["id"] if fallback or workspace_start else exact["id"]
        environments = [dict(environmentId="local", cwd=str(cwd), runtimeWorkspaceRoots=list(reversed(roots)))]
        thread = dict(id=str(uuid.uuid4()), cwd=str(cwd), ephemeral=False, projectId=expected, environments=environments)
        turn = dict(id=str(uuid.uuid4()), status="inProgress")
        sequence = [(1, "initialize"), (None, "initialized"), (10, "project/list")]
        if not unavailable:
            sequence.append((11, "project/list"))
        sequence.extend([(2, "thread/start"), (3, "turn/start"), (4, "thread/name/set"), (5, "thread/read")])
        for rpc_id, name in sequence:
            msg = json.loads(sys.stdin.buffer.readline())
            assert msg["method"] == name and msg.get("id") == rpc_id
            if name == "initialized":
                continue
            result = {}
            if name == "initialize":
                assert msg["params"]["capabilities"]["experimentalApi"] is True
            elif name == "project/list":
                assert msg["params"] == dict(limit=100, cursor=None if rpc_id == 10 else "more")
                if unavailable:
                    error = dict(code=-32601, message="Project listing unavailable")
                    print(json.dumps(dict(id=rpc_id, error=error)), flush=True)
                    continue
                result = dict(data=[collision, parent], nextCursor="more") if rpc_id == 10 else dict(
                    data=second_page, nextCursor=None)
            elif name == "thread/start":
                params = dict(cwd=str(cwd), ephemeral=False, runtimeWorkspaceRoots=roots)
                if expected:
                    params["projectId"] = expected
                assert msg["params"] == params
                result = dict(thread=thread, cwd=str(cwd), runtimeWorkspaceRoots=roots,
                              sandbox=dict(type="readOnly", networkAccess=False))
                if (folder / "wrong-start-roots").exists():
                    result["runtimeWorkspaceRoots"] = roots[:-1]
                    (folder / "issued-wrong-start-roots").touch()
            elif name == "turn/start":
                assert msg["params"]["threadId"] == thread["id"]
                result = dict(turn=turn)
            elif name == "thread/name/set":
                thread["name"] = msg["params"]["name"]
            elif name == "thread/read":
                assert thread["name"] == TITLE
                if (folder / "wrong-read-roots").exists():
                    thread["environments"][0]["runtimeWorkspaceRoots"].append(str(workspace / "Unselected"))
                    (folder / "issued-wrong-read-roots").touch()
                if (folder / "wrong-project").exists():
                    thread["projectId"] = collision["id"]
                    (folder / "issued-wrong-project").touch()
                result = dict(thread=thread)
            early = name == "turn/start" and (folder / "early-approval").exists()
            if name == "turn/start" and (folder / "terminal-reply").exists():
                join(msg["params"]["input"][0]["text"], thread["id"])
                result = dict(turn=dict(turn, status="completed", error=None))
                print(json.dumps(dict(id=msg["id"], result=result)), flush=True)
                continue
            elif early:
                print(json.dumps(dict(method="turn/started", params=dict(threadId=thread["id"], turn=turn))), flush=True)
            else:
                print(json.dumps(dict(id=msg["id"], result=result)), flush=True)
            if name == "turn/start":
                join(msg["params"]["input"][0]["text"], thread["id"])
                completed = dict(threadId=thread["id"], turn=dict(turn, status="completed", error=None))
                print(json.dumps(dict(method="turn/completed", params=completed)), flush=True)
        chat = thread["id"]
    session_file = f"{role}-session.txt" if workspace_start else "session.txt"
    (cwd / session_file).write_text(chat, encoding="utf-8")


def exercise(folder, assembly, bridge, shell):
    runtime = folder / "runtime"
    (runtime / "scripts").mkdir(parents=True)
    (runtime / "vaw.ps1").touch()
    (runtime / "scripts" / "bridge-scope.ps1").write_text(LAB["GUARD"], encoding="utf-8")
    engine, editor, tools, cli, excluded = (
        folder / "Test Workspace" / name for name in ("Engine", "Editor", "Tools", "CLI", "Unselected"))
    for project in engine, editor, tools, cli, excluded:
        project.mkdir(parents=True)
        run(["git", "init", "--quiet", project], check=True)
    (folder / "bridge.txt").write_text(str(bridge), encoding="utf-8")
    (folder / "launch.ps1").write_text(DRIVER, encoding="utf-8")
    (folder / "stub.csproj").write_text(
        '<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net10.0</TargetFramework>'
        '<ImplicitUsings>enable</ImplicitUsings><OutputType>Exe</OutputType></PropertyGroup></Project>')
    src = WRAPPER.replace("PYTHON", json.dumps(sys.executable)).replace("SCRIPT", json.dumps(str(Path(__file__).resolve())))
    (folder / "Program.cs").write_text(src, encoding="utf-8")
    (folder / "NuGet.Config").write_text("<configuration><packageSources><clear/></packageSources></configuration>")
    built = run(["dotnet", "build", "stub.csproj", "-o", "clients", "-p:NuGetAudit=false",
                 "-p:ImportDirectoryBuildProps=false", "-p:ImportDirectoryBuildTargets=false",
                 "-p:UseSharedCompilation=false", "-p:RestoreConfigFile=NuGet.Config"], cwd=folder)
    assert built.returncode == 0, built.stdout + built.stderr
    clients = folder / "clients"
    for role in ("codex", "claude"):
        (clients / f"{role}.exe").write_bytes((clients / "stub.exe").read_bytes())

    def launch(action="launch"):
        result = run([shell, "-STA", "-NoProfile", "-NonInteractive", "-File", folder / "launch.ps1",
                      assembly, bridge, TITLE, action], cwd=folder)
        assert result.returncode == 0, result.stderr
        return json.loads(result.stdout)

    for role in ("claude", "codex"):
        missing = folder / ("signed-out-" + role)
        missing.touch()
        error = launch()
        assert role in error["failure"].lower() and "No chats were created" in error["failure"], error
        missing.unlink()
    with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
        assert db.execute("SELECT count(*) FROM pairing").fetchone() == (0,)
    print("PASS signed-out Claude or Codex stopped before issuing an invitation", flush=True)
    (folder / "workspace-start").touch()
    (folder / "subset").touch()
    rejected = launch()
    (folder / "subset").unlink()
    (folder / "workspace-start").unlink()
    assert "failure" in rejected and not rejected["timeout"], rejected
    with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
        assert db.execute("SELECT count(*) FROM pairing").fetchone() == (0,)
    print("PASS partial workspace rejected before issuing a workspace-root invitation", flush=True)
    pair = launch()
    assert "failure" not in pair and pair["Title"] == TITLE, pair
    first, second = pair["CodexThread"], pair["ClaudeSession"]
    assert first != second and [first, second] == [(p / "session.txt").read_text() for p in (engine, editor)]
    print("PASS named sessions, actual joins, distinct checkouts and interactive Claude handoff to the expected ID", flush=True)
    (folder / "skip-claude").touch()
    (folder / "terminal-reply").touch()
    (editor / "session.txt").unlink()
    failure = launch()
    assert "failure" in failure and not failure["timeout"] and (editor / "session.txt").exists(), failure
    (folder / "terminal-reply").unlink()
    with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
        active, revoked = db.execute("SELECT id,enabled,invite_hash FROM pairing ORDER BY rowid")
        assert active == (pair["PairId"], 1, None) and revoked[1:] == (0, None)
        assert db.execute("SELECT pair FROM pending_launch").fetchall() == []
        receipt, = db.execute("SELECT pair,title,codex,claude,codex_root,claude_root FROM paired_launch")
        assert receipt[:4] == (pair["PairId"], TITLE, first, second)
        assert (Path(receipt[4]), Path(receipt[5])) == (engine, editor)
        rows = db.execute("SELECT role,chat,checkout FROM member WHERE pair=?", (active[0],))
        assert {(role, chat, Path(path)) for role, chat, path in rows} == {
            ("codex", first, engine), ("claude", second, editor)}
        assert db.execute("SELECT role FROM member WHERE pair=?", (revoked[0],)).fetchall() == [("codex",)]
    with contextlib.closing(Peer(bridge, "codex", runtime)) as codex, \
            contextlib.closing(Peer(bridge, "claude", runtime)) as claude:
        LAB["connect"](codex, first, engine)
        LAB["connect"](claude, second, editor)
        LAB["exchange"](codex, first, claude, second)
        LAB["connect"](codex, first, editor)
        assert pair["PairId"] not in launch("inventory")["launches"]
        LAB["connect"](codex, first, engine)
        assert pair["PairId"] in launch("inventory")["launches"]
    print("PASS false OK revoked only the partial pair and the earlier pair still exchanges messages")
    (folder / "skip-claude").unlink()
    (folder / "skip-codex").touch()
    (editor / "session.txt").unlink()
    failure = launch()
    assert "failure" in failure and not failure["timeout"] and not (editor / "session.txt").exists(), failure
    (folder / "skip-codex").unlink()
    (folder / "withdraw-editor").touch()
    failure = launch()
    assert "failure" in failure and not failure["timeout"] and (editor / "deny-bridge").exists(), failure
    assert not (editor / "session.txt").exists()
    (editor / "deny-bridge").unlink()
    (folder / "withdraw-editor").unlink()
    print("PASS terminal turn reply and permission withdrawal before starting the second chat", flush=True)
    (folder / "shared-root").touch()
    (folder / "early-approval").touch()
    (folder / "wrong-turn").touch()
    failure = launch()
    assert "failure" in failure and not failure["timeout"] and (folder / "refused-turn").exists(), failure
    (folder / "wrong-turn").unlink()
    same = launch()
    (folder / "early-approval").unlink()
    assert "failure" not in same and same["PairId"] != pair["PairId"], same
    with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
        rows = db.execute("SELECT checkout FROM member WHERE pair=?", (same["PairId"],))
        assert [Path(row[0]) for row in rows] == [engine, engine]
        assert db.execute("SELECT count(*) FROM pairing WHERE enabled=1").fetchone() == (2,)
    print("PASS missing first join stopped Claude, early approval, checkout changes and disabled reopen guard")
    (folder / "wrong-approval").touch()
    failure = launch()
    assert "failure" in failure and not failure["timeout"] and (folder / "refused").exists(), failure
    (folder / "wrong-approval").unlink()
    (folder / "second-approval").touch()
    failure = launch()
    assert "failure" in failure and not failure["timeout"] and (folder / "refused-second").exists(), failure
    (folder / "second-approval").unlink()
    print("PASS rejected another chat UUID and a second approval during bootstrap", flush=True)
    (folder / "cancel-after-join").touch()
    failure = launch("cancel")
    (folder / "cancel-after-join").unlink()
    assert (folder / "joined-both").exists() and "Canceled" in failure["failure"], failure
    with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
        assert db.execute("SELECT count(*) FROM pairing WHERE enabled=1").fetchone() == (2,)
        assert db.execute("SELECT count(*) FROM pending_launch").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM paired_launch").fetchone() == (2,)
    print("PASS cancellation with both members joined revoked only the unconfirmed pair", flush=True)

    pending = launch("interrupt")
    assert launch("inventory")["starting"] == [pending["Id"]]
    with contextlib.closing(Peer(bridge, "codex", runtime)) as codex, \
            contextlib.closing(Peer(bridge, "claude", runtime)) as claude:
        left, right = str(uuid.uuid4()), str(uuid.uuid4())
        LAB["connect"](codex, left, engine, pending["Code"])
        LAB["connect"](claude, right, editor, pending["Code"])
        codex.tool("bridge_ask", chat=left, requestId=str(uuid.uuid4()), message="blocked before confirmation",
                   waitSeconds=0, expect_error=True)
        claude.tool("bridge_wait", chat=right, waitSeconds=0, expect_error=True)
        with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
            assert db.execute("SELECT count(*) FROM message WHERE pair=?", (pending["Id"],)).fetchone() == (0,)
            db.execute("UPDATE pairing SET invite_until='2001-01-01T00:00:00.0000000+00:00' WHERE id=?", (pending["Id"],))
            db.commit()
        inventory = launch("inventory")
        assert not inventory["starting"] and set(inventory["launches"]) == {pair["PairId"], same["PairId"]}
        LAB["connect"](codex, left, engine, denied=True)
        LAB["connect"](claude, right, editor, denied=True)
        with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
            assert db.execute("SELECT enabled,invite_hash FROM pairing WHERE id=?", (pending["Id"],)).fetchone() == (0, None)
            assert db.execute("SELECT count(*) FROM pending_launch").fetchone() == (0,)
    print("PASS interrupted launcher blocked traffic until expiry and left confirmed sessions untouched")
    with contextlib.closing(Peer(bridge, "codex", runtime)) as codex:
        LAB["connect"](codex, pair["CodexThread"], engine)
        assert codex.tool("bridge_leave", chat=pair["CodexThread"])["state"] == "disconnected"
    final = launch("inventory")
    assert final["closed"] == {pair["PairId"]: TITLE}
    assert final["launches"] == [same["PairId"]]
    print("PASS closed chat keeps its title without a reopen target and a second pair stays available")

    (folder / "shared-root").unlink()
    (folder / "four-roots").touch()
    confirmed = {same["PairId"]}
    for mode in ("exact", "parent-only", "subset", "duplicate-exact", "project-error", "workspace-start"):
        marker = folder / mode
        marker.touch()
        candidate = launch()
        marker.unlink()
        assert "failure" not in candidate and candidate["Title"] == TITLE, (mode, candidate)
        confirmed.add(candidate["PairId"])
        expected = {engine, editor, cli} if mode == "subset" else {engine, editor, tools, cli}
        with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
            rows = db.execute("SELECT project FROM pairing_project WHERE pair=?", (candidate["PairId"],))
            assert {Path(path) for path, in rows} == expected
            if mode == "workspace-start":
                workspace = engine.parent
                assert not (workspace / ".git").exists()
                assert (workspace / "codex-session.txt").read_text() == candidate["CodexThread"]
                assert (workspace / "claude-session.txt").read_text() == candidate["ClaudeSession"]
                members = db.execute("SELECT role,checkout FROM member WHERE pair=?", (candidate["PairId"],))
                assert {role: Path(path) for role, path in members} == {"codex": engine, "claude": editor}
        print(f"PASS {mode}: Codex grouping, Claude bootstrap, MCP and reopen authorized {len(expected)} roots", flush=True)

    for mode in ("wrong-start-roots", "wrong-read-roots", "wrong-project"):
        (editor / "session.txt").unlink(missing_ok=True)
        marker = folder / mode
        marker.touch()
        rejected = launch()
        marker.unlink()
        assert (folder / f"issued-{mode}").exists(), mode
        assert "failure" in rejected and not rejected["timeout"], (mode, rejected)
        assert not (editor / "session.txt").exists(), "Claude started after a native Codex mismatch"
        with contextlib.closing(sqlite3.connect(runtime / "mcp" / "bridge.sqlite")) as db:
            assert db.execute("SELECT count(*) FROM pending_launch").fetchone() == (0,)
            assert {row[0] for row in db.execute("SELECT id FROM pairing WHERE enabled=1")} == confirmed
            assert db.execute("SELECT enabled,invite_hash FROM pairing ORDER BY rowid DESC LIMIT 1").fetchone() == (0, None)
        print(f"PASS {mode}: rejected native mismatch before Claude and revoked only its invitation", flush=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--stub"]:
        stub(sys.argv[2], Path(sys.argv[3]).parent, sys.argv[4:])
        sys.exit(0)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("assembly", type=Path)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("--scratch", type=Path)
    parser.add_argument("--pwsh", default="pwsh")
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run without Python assertion optimization.")
    with tempfile.TemporaryDirectory(prefix="paired-chats-", dir=args.scratch) as temporary:
        root = Path(temporary).resolve()
        for key in list(os.environ):
            if key.startswith("GIT_"):
                del os.environ[key]
        os.environ.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_ALLOW_PROTOCOL="",
                          GIT_TERMINAL_PROMPT="0", CODEX_HOME=str(root / "codex"), CLAUDE_CONFIG_DIR=str(root / "claude"),
                          DOTNET_CLI_HOME=str(root), DOTNET_CLI_TELEMETRY_OPTOUT="1", DOTNET_NOLOGO="1")
        exercise(root, args.assembly.resolve(), args.bridge.resolve(), args.pwsh)
