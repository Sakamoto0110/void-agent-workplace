"""Exercise live VAW MCP transports with disposable chats, Git roots and authority."""

import argparse
import contextlib
import json
import os
from pathlib import Path
import queue
import sqlite3
import subprocess
import tempfile
import threading
import time
import uuid


GUARD = r"""
param([string]$ScopeId, [string]$ScopeRoot, [string]$ProjectRoot)
$ErrorActionPreference = 'Stop'
if ($ScopeId -cne 'test' -or $ProjectRoot -ne $ScopeRoot) { exit 1 }
if (Test-Path "$PSScriptRoot/hold") {
    [IO.File]::WriteAllText("$PSScriptRoot/ready", [string]$PID)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (Test-Path "$PSScriptRoot/hold") {
        if ($timer.Elapsed.TotalSeconds -gt 20) { throw 'Guard fixture timed out.' }
        Start-Sleep -Milliseconds 50
    }
}
'allowed'
"""


def uid():
    return str(uuid.uuid4())


def until(predicate, label, seconds=12):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(.05)
    raise AssertionError(f"Timed out waiting for {label}")


class Pipe:
    """Use the real stdio server and correlate concurrent responses by request ID."""

    def __init__(self, binary, role, runtime):
        self.process = subprocess.Popen(
            [binary, role, runtime], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, encoding="utf-8", cwd=runtime,
        )
        self.responses = queue.Queue()
        self.pending = {}
        self.errors = []
        self.reader = threading.Thread(target=self.read, daemon=True)
        self.reader.start()
        self.diagnostics = threading.Thread(target=self.errors.extend, args=(self.process.stderr,), daemon=True)
        self.diagnostics.start()

    def read(self):
        for line in self.process.stdout:
            self.responses.put(line)
        self.responses.put(None)

    def close(self):
        self.process.stdin.close()
        try:
            code = self.process.wait(timeout=8)
        finally:
            if self.process.poll() is None:
                self.process.kill()
                self.process.wait()
            self.reader.join(timeout=2)
            self.diagnostics.join(timeout=2)
            self.process.stdout.close()
            self.process.stderr.close()
        assert code == 0, (code, self.errors)
        assert not self.errors, self.errors
        while not self.responses.empty():
            line = self.responses.get_nowait()
            if line:
                assert json.loads(line)["jsonrpc"] == "2.0"

    def send(self, method, params=None, *, notify=False):
        body = {"jsonrpc": "2.0", "method": method}
        if not notify:
            body["id"] = uid()
        if params is not None:
            body["params"] = params
        self.process.stdin.write(json.dumps(body, ensure_ascii=False) + "\n")
        self.process.stdin.flush()
        return body.get("id")

    def result(self, identifier, seconds=15):
        deadline = time.monotonic() + seconds
        while identifier not in self.pending:
            try:
                line = self.responses.get(timeout=max(0, deadline - time.monotonic()))
            except queue.Empty as error:
                raise AssertionError((identifier, self.process.poll(), self.errors)) from error
            assert line, (identifier, self.process.poll(), self.errors)
            response = json.loads(line)
            assert response["jsonrpc"] == "2.0"
            if "id" not in response:
                assert response["method"].startswith("notifications/")
                continue
            assert response["id"] not in self.pending
            self.pending[response["id"]] = response
        return self.pending.pop(identifier)["result"]

    def start(self, name, **arguments):
        return self.send("tools/call", {"name": "bridge_" + name, "arguments": arguments})

    def finish(self, identifier, *, denied=False):
        result = self.result(identifier)
        assert bool(result.get("isError")) == denied, result
        text = result["content"][0]["text"]
        if denied:
            return text
        data = json.loads(text)
        if self.protocol >= "2025-06-18":
            assert data == result["structuredContent"], result
        return data

    def call(self, name, *, denied=False, **arguments):
        return self.finish(self.start(name, **arguments), denied=denied)

    def cancel(self, identifier):
        self.send("notifications/cancelled", {"requestId": identifier, "reason": "offline test"}, notify=True)

    def initialize(self, protocol, version):
        self.protocol = protocol
        info = self.result(self.send("initialize", {
            "protocolVersion": protocol, "capabilities": {}, "clientInfo": {"name": "VAW transport test", "version": "1"},
        }))
        assert info["protocolVersion"] == protocol and info["serverInfo"]["version"] == version
        self.send("notifications/initialized", notify=True)
        tools = self.result(self.send("tools/list"))["tools"]
        assert {tool["name"] for tool in tools} == {
            "bridge_connect", "bridge_ask", "bridge_wait", "bridge_reply", "bridge_leave",
        }
        for tool in tools:
            assert "cancellationToken" not in tool["inputSchema"]["properties"]
            if protocol >= "2025-06-18":
                assert tool["outputSchema"]["type"] == "object"


def exercise(folder, binary, fixture):
    runtime = folder / "runtime"
    scripts = runtime / "scripts"
    scripts.mkdir(parents=True)
    (runtime / "vaw.ps1").touch()
    (scripts / "bridge-scope.ps1").write_text(GUARD, encoding="utf-8")
    project = folder / "Project with spaces"
    subprocess.run(["git", "init", "--quiet", project], check=True)
    command = ["dotnet", fixture] if fixture.suffix.lower() == ".dll" else [fixture]

    def invite():
        receipt = subprocess.check_output([*command, runtime, "invite", "test", project, project, "false"],
                                          timeout=30, encoding="utf-8")
        return json.loads(receipt)["Code"]

    def query(sql, *arguments):
        with contextlib.closing(sqlite3.connect(runtime / "mcp/bridge.sqlite")) as db:
            return db.execute(sql, arguments).fetchall()

    def connect(peer, chat, code=None):
        args = {"chat": chat, "worktree": str(project)}
        if code:
            args["code"] = code
        assert peer.call("connect", **args)["state"] == "connected"

    version = subprocess.check_output([binary, "--version"], encoding="utf-8").strip()
    assert version == "VAW Bridge 1.3.0"
    version = version.split()[-1]
    pause = runtime / "installations/bridge.pause"
    pause.parent.mkdir()
    pause.touch()
    for role, expected in (("codex", 75), ("other", 2)):
        startup = subprocess.run([binary, role, runtime], capture_output=True, timeout=10)
        assert not startup.stdout and startup.returncode == expected and startup.stderr
    pause.unlink()
    print("PASS invalid startup and maintenance refusal leave stdout clean", flush=True)

    first, second, other = uid(), uid(), uid()
    join, independent = invite(), invite()
    with contextlib.closing(Pipe(binary, "codex", runtime)) as a, contextlib.closing(Pipe(binary, "claude", runtime)) as b:
        a.initialize("2025-11-25", version)
        b.initialize("2024-11-05", version)
        a.process.stdin.write('{"bad-frame":}\n')
        a.process.stdin.flush()
        assert a.result(a.send("ping")) == {}, "Bad input poisoned the next JSON-RPC frame"
        private = uid()
        invalid = a.call("ask", chat=first, requestId="bad-id", message=private, denied=True)
        assert private not in invalid
        connect(a, first, join)
        connect(b, second, join)
        connect(a, other, independent)
        assert a.call("wait", chat=first, waitSeconds=0)["state"] == "idle"
        assert a.call("wait", chat=other, waitSeconds=0)["state"] == "idle"
        assert a.call("wait", chat=first, waitSeconds=46, denied=True)
        assert a.call("wait", chat=first, waitSeconds=-1, denied=True)
        invalid = a.call("connect", chat=first, worktree=str(project), code="invalid-invitation", denied=True)
        assert "invalid-invitation" not in invalid
        assert not query("SELECT 1 FROM bridge_error WHERE operation='connect'")
        print("PASS independent chat bindings, old and current clients, and structured JSON parity", flush=True)

        # Hold an actual authorization process. Neither cancellation nor ping can wait behind its stdout.
        hold, ready = scripts / "hold", scripts / "ready"
        hold.touch()
        request = uid()
        try:
            blocked = a.start("ask", chat=first, requestId=request, message="cancel before send", waitSeconds=0)
            until(lambda: ready.is_file() and ready.stat().st_size, "blocked verifier")
            assert a.result(a.send("ping"), seconds=4) == {}
            a.cancel(blocked)
            verifier = int(ready.read_text())
            subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command",
                            f"$p=Get-Process -Id {verifier} -ErrorAction Ignore; "
                            "if ($p -and !$p.WaitForExit(5000)) { exit 1 }; exit 0"],
                           check=True, timeout=9)
        finally:
            hold.unlink(missing_ok=True)
        assert not query("SELECT 1 FROM message WHERE id=?", request)
        print("PASS ping and pre-send cancellation while a real authority check is blocked", flush=True)

        outgoing = uid()
        text = "Teste de acentuação\n日本語 🙂"
        sent = a.start("ask", chat=first, requestId=outgoing, message=text, waitSeconds=45)
        until(lambda: query("SELECT 1 FROM message WHERE id=?", outgoing), "committed request")
        a.cancel(sent)
        assert b.call("wait", chat=second, waitSeconds=0)["message"] == text
        assert b.call("reply", chat=second, requestId=outgoing, message="ACK")["state"] == "replied"
        answer = a.call("ask", chat=first, requestId=outgoing, message=text, waitSeconds=0)
        assert (answer["state"], answer["message"]) == ("answered", "ACK")
        assert len(query("SELECT 1 FROM message WHERE id=?", outgoing)) == 1
        assert a.call("ask", chat=first, requestId=outgoing, message="changed", waitSeconds=0, denied=True)
        assert not query("SELECT 1 FROM bridge_error e JOIN member m ON m.pair=e.pair WHERE m.chat=?", other)
        print("PASS post-send cancellation, Unicode framing and idempotent retry", flush=True)

        def waiting(chat):
            def listening():
                return (query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='bridge_listener'")
                        and query("SELECT 1 FROM bridge_listener WHERE chat=?", chat))

            assert not listening(), "Previous listener not released"
            identifier = a.start("wait", chat=chat, waitSeconds=45)
            until(listening, "authorized listener")
            return identifier

        a.cancel(waiting(first))
        until(lambda: not query("SELECT 1 FROM bridge_listener"), "cancelled listener release", seconds=4)
        old = waiting(first)
        replacement = invite()
        ready.unlink(missing_ok=True)
        hold.touch()
        try:
            connecting = a.start("connect", chat=first, worktree=str(project), code=replacement)
            until(ready.is_file, "second invitation verification")
            assert "connecting or leaving" in a.call("leave", chat=first, denied=True)
            assert "connecting or leaving" in a.call("wait", chat=first, waitSeconds=0, denied=True)
            assert "connecting or leaving" in a.call("connect", chat=first, worktree=str(project), denied=True)
        finally:
            hold.unlink(missing_ok=True)
        assert a.finish(connecting)["state"] == "connected"
        assert a.finish(old, denied=True)
        active = waiting(first)
        assert a.call("leave", chat=first)["state"] == "disconnected"
        assert a.finish(active, denied=True)
        a.call("wait", chat=first, waitSeconds=0, denied=True)
        assert a.call("wait", chat=other, waitSeconds=0)["state"] == "idle"
        waiting(other)
    assert not query("SELECT 1 FROM bridge_listener"), "EOF left a listener behind"
    print("PASS replacing and leaving a pairing cancels its own wait, EOF drains a second chat", flush=True)

    with contextlib.closing(Pipe(binary, "codex", runtime)) as restored:
        restored.initialize("2025-06-18", version)
        connect(restored, other)
        connect(restored, first)
        assert restored.call("leave", chat=first)["state"] == "disconnected"
        assert restored.call("leave", chat=other)["state"] == "disconnected"
    assert query("SELECT count(*) FROM pairing WHERE enabled=1") == [(0,)]
    print("PASS restart, reconnect without invitation and explicit close across all sessions", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", type=Path)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--scratch", type=Path)
    args = parser.parse_args()
    if not __debug__:
        parser.error("Run with assertions enabled.")
    for key in list(os.environ):
        if key.startswith("GIT_"):
            del os.environ[key]
    os.environ.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                      GIT_ALLOW_PROTOCOL="", GIT_TERMINAL_PROMPT="0")
    with tempfile.TemporaryDirectory(prefix="stdio-", dir=args.scratch) as temporary:
        exercise(Path(temporary).resolve(), args.bridge.resolve(), args.fixture.resolve())
