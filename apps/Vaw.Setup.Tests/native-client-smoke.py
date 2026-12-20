"""Check native CLI discovery in fresh profiles without submitting a chat or creating a pairing."""

import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time


NAME = "vaw_bridge"
TOOLS = {"bridge_ask", "bridge_wait", "bridge_reply", "bridge_connect", "bridge_leave"}


def codex_status(codex, options):
    process = subprocess.Popen(
        [codex, "-c", "analytics.enabled=false", "app-server"], stdin=subprocess.PIPE,
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, **options,
    )
    pending = queue.Queue()

    def listen():
        for line in process.stdout:
            pending.put(json.loads(line))
        pending.put(None)

    def rpc(method, params, request_id=None):
        body = {"method": method, "params": params}
        if request_id is not None:
            body["id"] = request_id
        process.stdin.write(json.dumps(body) + "\n")
        process.stdin.flush()
        if request_id is None:
            return
        deadline = time.monotonic() + 40
        while time.monotonic() < deadline:
            response = pending.get(timeout=max(0, deadline - time.monotonic()))
            assert response is not None, "Codex closed its output."
            if response.get("id") == request_id:
                assert "result" in response, (method, response.get("error", {}).get("code"))
                return response["result"]
        raise TimeoutError(method)

    reader = threading.Thread(target=listen, daemon=True)
    reader.start()
    try:
        rpc("initialize", {"clientInfo": {"name": "vaw_offline_fixture", "version": "1.0.0"},
                           "capabilities": {"experimentalApi": True}}, 1)
        rpc("initialized", {})
        data = rpc("mcpServerStatus/list", {"detail": "toolsAndAuthOnly"}, 2)["data"]
        own = [server for server in data if server["name"] == NAME]
        assert len(own) == 1 and set(own[0]["tools"]) == TOOLS
        print("PASS Codex app-server reports five Bridge tools")
    finally:
        process.stdin.close()
        try:
            process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(timeout=5)
        reader.join(timeout=3)
        process.stdout.close()


def exercise(bridge, folder):
    # Match Setup's per-user discovery before switching to disposable homes.
    codex = shutil.which("codex.exe") or shutil.which(
        "codex.exe", path=str(Path(os.environ["LOCALAPPDATA"]) / "Programs/OpenAI/Codex/bin"))
    claude = shutil.which("claude.exe") or shutil.which("claude.exe", path=str(Path.home() / ".local/bin"))
    if not codex or not claude or not bridge.is_file():
        raise RuntimeError("Provide both native CLIs and the packaged Bridge executable.")
    env = {key: value for key, value in os.environ.items() if not key.upper().startswith(
        ("OPENAI_", "CODEX_", "CLAUDE_", "ANTHROPIC_"))}
    for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "USERPROFILE", "HOME", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP"):
        (folder / key).mkdir()
        env[key] = str(folder / key)
    for key in ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_AUTOUPDATER", "DISABLE_TELEMETRY",
                "DISABLE_ERROR_REPORTING", "GIT_CONFIG_NOSYSTEM"):
        env[key] = "1"
    env["GIT_CONFIG_GLOBAL"] = os.devnull
    options = dict(cwd=folder, env=env, encoding="utf-8", errors="replace")
    runtime = folder / "runtime"
    runtime.mkdir()
    (runtime / "vaw.ps1").write_text("# Disposable handshake fixture\n", encoding="utf-8")

    def invoke(*args):
        proc = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=45, **options)
        assert proc.returncode == 0, (Path(args[0]).stem, proc.returncode)
        return proc.stdout

    invoke(codex, "mcp", "add", NAME, "--", bridge, "codex", runtime)
    try:
        codex_status(codex, options)
    finally:
        invoke(codex, "mcp", "remove", NAME)
    invoke(claude, "mcp", "add", "--scope", "user", "--transport", "stdio", NAME, "--", bridge, "claude", runtime)
    try:
        output = invoke(claude, "--setting-sources", "user", "mcp", "list")
        assert any(NAME in line and "Connected" in line for line in output.splitlines())
        print("PASS Claude Code reports a connected server")
    finally:
        invoke(claude, "mcp", "remove", "--scope", "user", NAME)
    assert not (runtime / "mcp/bridge.sqlite").exists() and not (runtime / ".local/setup-bridge/bridge.sqlite").exists()
    print("PASS no pairing database created")


if __name__ == "__main__":
    if not __debug__ or len(sys.argv) != 2:
        raise SystemExit("Run python -B native-client-smoke.py <packaged-bridge-executable> with assertions enabled.")
    with tempfile.TemporaryDirectory(prefix="vaw-client-test-") as name:
        exercise(Path(sys.argv[1]).resolve(), Path(name))
