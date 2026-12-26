"""Exercise packaged VAW Setup against isolated Git repositories and MCP peers."""

from concurrent.futures import ThreadPoolExecutor
import contextlib
import json
import os
from pathlib import Path
import queue
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import uuid


class Peer:
    def __init__(self, binary, role, runtime):
        self.role = role
        self.responses = queue.Queue()
        self.errors = []
        self.next_id = 0
        self.process = subprocess.Popen(
            [binary, role, runtime],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        )
        threading.Thread(target=self.read, daemon=True).start()
        threading.Thread(target=self.read_errors, daemon=True).start()
        self.request("initialize", {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "VAW Setup smoke", "version": "1"},
        })
        self.write({"method": "notifications/initialized"})
        tools = self.request("tools/list")["tools"]
        assert {tool["name"] for tool in tools} == {
            "bridge_connect", "bridge_ask", "bridge_wait", "bridge_reply", "bridge_leave"
        }

    def read(self):
        for line in self.process.stdout:
            self.responses.put(json.loads(line))

    def read_errors(self):
        for line in self.process.stderr:
            self.errors.append(line)

    def write(self, message):
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        self.process.stdin.flush()

    def request(self, method, params=None):
        self.next_id += 1
        message = {"id": self.next_id, "method": method}
        if params is not None:
            message["params"] = params
        self.write(message)
        try:
            answer = self.responses.get(timeout=30)
        except queue.Empty as error:
            raise AssertionError((self.role, method, self.process.poll(), "".join(self.errors))) from error
        assert answer["id"] == self.next_id and "error" not in answer, answer
        return answer["result"]

    def tool(self, name, expect_error=False, **arguments):
        result = self.request("tools/call", {"name": name, "arguments": arguments})
        assert bool(result.get("isError")) == expect_error, result
        if expect_error:
            return result
        return result.get("structuredContent") or json.loads(result["content"][0]["text"])

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()
        self.process.stderr.close()


def run(args, **options):
    return subprocess.run(args, encoding="utf-8", capture_output=True, timeout=120, **options)


def wait_for_file(path, process, *, ready=None, timeout=35):
    # Startup and navigation can span several 28-second UI steps on a busy host.
    # Keep a per-step deadline and a hard cap even when controls keep changing.
    start = time.monotonic()
    until = start + timeout
    progress = Path(f"{ready}.progress") if ready else None
    last_step = None
    while time.monotonic() < until:
        try:
            value = path.read_text(encoding="utf-8")
            if value:
                return value
        except (FileNotFoundError, PermissionError):
            pass  # The fixture may still be writing its acknowledgement.
        if process.poll() is not None:
            raise AssertionError(process.communicate()[0])
        if progress and progress.is_file():
            step = progress.stat().st_mtime_ns
            if step != last_step:
                last_step = step
                until = min(start + 120, time.monotonic() + timeout)
        time.sleep(0.15)
    raise AssertionError(f"Timed out waiting for {path.name}")


def stop_diagnostics(process, ready):
    if process.poll() is None:
        # Allow the PowerShell finally block to close its copy of the Control Center.
        Path(f"{ready}.cancel").touch()
        try:
            process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            process.kill()


def verify_desktop_dispatch(package, folder, runtime, scope, project, native_fixture):
    receipt = folder / "claude-dispatch.txt"
    ready = folder / "claude-retry-ready.txt"
    script = Path(__file__).resolve().parent / "diagnostics-smoke.ps1"
    # Match only the fixture window, never an existing user's Desktop profile.
    profile = folder / "desktop-profile"
    sessions = profile / "Claude" / "claude-code-sessions" / "account" / "scope"
    sessions.mkdir(parents=True)
    session = "local_4f1e8552-4d92-48da-b43b-96afc1ef951e"
    (sessions / f"{session}.json").write_text(json.dumps({
        "recordKind": "ccd", "sessionId": session, "cliSessionId": str(uuid.uuid4()),
        "cwd": str(project), "originCwd": str(project),
    }), encoding="utf-8")
    with contextlib.ExitStack() as stack:
        host = stack.enter_context(subprocess.Popen([native_fixture, "host", receipt], creationflags=subprocess.CREATE_NO_WINDOW))
        stack.callback(lambda: host.kill() if host.poll() is None else None)
        wait_for_file(receipt.with_suffix(".txt.ready"), host)
        desktop = stack.enter_context(subprocess.Popen(
            ["pwsh", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script,
             "-PackageRoot", package, "-RuntimeRoot", runtime, "-InstallationId", scope,
             "-ClaudeDispatch", "-ReadyPath", ready],
            env=os.environ | {"APPDATA": str(profile), "LOCALAPPDATA": str(profile)},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding="utf-8",
        ))
        stack.callback(stop_diagnostics, desktop, ready)
        sent = wait_for_file(receipt, desktop, ready=ready)
        first = re.search(r"invitation code ([0-9A-F]{32}), chat UUID ([0-9a-f-]+), .*request ([0-9a-f-]+) from VAW Setup", sent)
        assert first, sent
        code, chat, first_request = first.groups()
        receipt.unlink()
        assert wait_for_file(Path(f"{ready}.initial"), desktop, ready=ready) == first_request
        peer = Peer(package / "bridge" / "Vaw.Bridge.exe", "claude", runtime)
        stack.callback(peer.close)
        peer.tool("bridge_connect", chat=chat, code=code, worktree=str(project))
        assert peer.tool("bridge_wait", chat=chat, waitSeconds=0)["requestId"] == first_request
        peer.tool("bridge_reply", chat=chat, requestId=first_request, message="ACK")
        assert wait_for_file(ready, desktop, ready=ready) == first_request
        retry = wait_for_file(receipt, desktop, ready=ready)
        second = re.search(r"with an empty code, chat UUID ([0-9a-f-]+), .*request ([0-9a-f-]+) from VAW Setup", retry)
        assert second and second[1] == chat and second[2] != first_request, retry
        peer.tool("bridge_connect", chat=chat, code="", worktree=str(project))
        assert peer.tool("bridge_wait", chat=chat, waitSeconds=0)["requestId"] == second[2]
        peer.tool("bridge_reply", chat=chat, requestId=second[2], message="ACK")
        output = desktop.communicate(timeout=35)[0]
        assert desktop.returncode == 0, output
        assert not receipt.with_suffix(".txt.draft").exists()
        print(output.strip(), flush=True)


RETIRED_WORKSPACE = {"workspace-deployment": "1", "workspace-cleanup": "2"}


def check_current_catalog(catalog):
    assert not RETIRED_WORKSPACE.keys() & {row["id"] for row in catalog["capabilities"]}
    assert all(row["name"] not in {f"void-{name}" for name in RETIRED_WORKSPACE}
               and not RETIRED_WORKSPACE.keys() & set(row["capabilityIds"]) for row in catalog["skills"])
    assert [row["version"] for row in catalog["capabilities"] if row["id"] == "build-artifacts"] == ["1"]
    artifacts = [row for row in catalog["skills"] if row["name"] == "void-build-artifacts"]
    assert artifacts and {row["agent"] for row in artifacts} == {row["agent"] for row in catalog["skills"]}
    for row in artifacts:
        assert row["capabilityIds"] == ["build-artifacts"]
        assert set(row["readContracts"]) == {"void.build-artifacts/1", "void.validation-workspace/1"}
        assert row["writeContracts"] == ["void.build-artifacts/1"]
    # A portable copy has neither the source runtime's private release nor an installation grant.
    deployment = next(row for row in catalog["capabilities"] if (row["id"], row["version"]) == ("deployment", "1"))
    assert deployment["state"] == "frozen"
    assert [row["version"] for row in catalog["capabilities"] if row["id"] == "changelog"] == ["1"]
    changelogs = [row for row in catalog["skills"] if row["name"] == "void-changelog"]
    assert {row["agent"] for row in changelogs} == {row["agent"] for row in catalog["skills"]}
    for row in changelogs:
        assert row["capabilityIds"] == ["changelog"]
        assert row["readContracts"] == ["void.changelog/1"] and row["writeContracts"] == []


def check_single_adapter_catalogs(runtime, project, request):
    for missing, available in (("claude", "codex"), ("codex", "claude")):
        manifest = runtime / "adapters" / missing / "manifest.json"
        parked = manifest.with_suffix(".unavailable")
        manifest.rename(parked)
        try:
            catalog = request("catalog")
            check_current_catalog(catalog)
            assert {row["agent"] for row in catalog["skills"]} == {available}
            plan = request("discover", path=str(project), local=True)
            assert plan["foundationAdapters"] == [available], plan
            adapters = {row["id"]: row for row in plan["adapterCatalogs"]}
            assert adapters[available]["available"] and not adapters[missing]["available"]
            assert "Missing adapter manifest" in adapters[missing]["reason"]
            check_current_catalog(plan["referenceCatalog"])
            assert {row["agent"] for row in plan["referenceCatalog"]["skills"]} == {available}
            assert not (project / ".governance").exists()
        finally:
            parked.rename(manifest)


def check_stale_composition(request, options, composition):
    original = composition.read_bytes()
    try:
        stale = json.loads(original)
        entries = [{"id": name, "version": version} for name, version in RETIRED_WORKSPACE.items()]
        stale["capabilities"].extend(entries)
        composition.write_text(json.dumps(stale), encoding="utf-8")
        before = composition.read_bytes()
        discovered = request("discover", **options)
        check_current_catalog(discovered["referenceCatalog"])
        assert not RETIRED_WORKSPACE.keys() & set(discovered["capabilityIds"])
        assert "build-artifacts" in discovered["capabilityIds"]
        assert set(discovered["foundationAdapters"]) == {"codex", "claude"}
        for adapter in discovered["adapters"]:
            assert adapter["available"] and "void-build-artifacts" in adapter["skills"]
            assert not any(f"void-{name}" in adapter["skills"] for name in RETIRED_WORKSPACE)
        for name in RETIRED_WORKSPACE:
            rejected = request("preview", **(options | {"capabilities": [name]}))
            assert rejected["status"] == "error" and "retired" in rejected["message"].lower(), rejected
        assert composition.read_bytes() == before

        # Only the exact retired version is compatible with historical profiles.
        for entry in entries:
            version = entry["version"]
            entry["version"] = str(int(version) + 1)
            composition.write_text(json.dumps(stale), encoding="utf-8")
            invalid = request("discover", **options)
            assert invalid["status"] == "error" and f"{entry['id']}/{entry['version']}" in invalid["message"], invalid
            entry["version"] = version
        stale["capabilities"].append({"id": "build-artifacts", "version": "1"})
        composition.write_text(json.dumps(stale), encoding="utf-8")
        invalid = request("discover", **options)
        assert invalid["status"] == "error" and "multiple artifact" in invalid["message"], invalid
    finally:
        composition.write_bytes(original)


def check_historical_review(request, target, manifest):
    # Simulate an already mounted manifest without installing or running any historical code.
    original = manifest.read_bytes()
    try:
        historical = json.loads(original)
        for name, version in RETIRED_WORKSPACE.items():
            historical["capabilities"].append({"id": name, "version": version})
            historical["skills"].append(f"void-{name}")
        manifest.write_text(json.dumps(historical), encoding="utf-8")
        before = manifest.read_bytes()
        reviewed = request("review-configuration", **target)["members"][0]
        for name, version in RETIRED_WORKSPACE.items():
            capability = next(row for row in reviewed["capabilities"] if row["id"] == name)
            skill = next(row for row in reviewed["skills"] if row["name"] == f"void-{name}")
            assert capability["version"] == version and skill["agent"] == historical["agentId"]
            assert all(row["state"] == "unavailable" and row["selection"] == "Enabled" for row in (capability, skill))
        assert next(row for row in reviewed["capabilities"] if row["id"] == "build-artifacts")["selection"] == "Disabled"
        assert manifest.read_bytes() == before
    finally:
        manifest.write_bytes(original)


def exercise(package, folder, fixture, native_fixture):
    runtime = folder / "vaw"
    shutil.copytree(package / "runtime", runtime)
    shell = package / "powershell" / "pwsh.exe"
    backend = package / "Support" / "setup-backend.ps1"
    binary = package / "bridge" / "Vaw.Bridge.exe"
    env = os.environ | {"PATH": str(shell.parent) + os.pathsep + os.environ["PATH"],
                        "LOCALAPPDATA": str(folder / "local-app-data")}
    env["VAW_SETUP_SETTINGS_DIR"] = str(folder / "settings")
    assert (runtime / "policies/frozen-capabilities/worktree-closure").is_file()
    assert (runtime / "policies/frozen-capabilities/workspace-deployment").is_file()
    assert not (runtime / ".local" / "frozen-capabilities").exists()
    retired = json.loads((runtime / "capabilities/retired.json").read_bytes())
    for name, version in RETIRED_WORKSPACE.items():
        assert (name, version) in {(row["id"], row["version"]) for row in retired["capabilities"]}
        skill = next(row for row in retired["skills"] if row["name"] == f"void-{name}")
        assert set(skill["agents"]) == {"codex", "claude"} and skill["capabilityIds"] == [name]

    def request(operation, **arguments):
        command = run(
            [shell, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", backend, "-RuntimeRoot", runtime],
            input=json.dumps({"operation": operation, **arguments}, ensure_ascii=False), env=env,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        assert command.stdout.strip().startswith("{"), (operation, command.stdout, command.stderr)
        answer = json.loads(command.stdout)
        assert command.returncode == (1 if answer.get("status") == "error" else 0), (operation, answer, command.stderr)
        return answer

    def administer(*args):
        result = run(["dotnet", fixture, runtime, *args])
        assert result.returncode == 0, result.stderr
        return json.loads(result.stdout)

    workspace = folder / "Synthetic Workspace"
    project = workspace / "Example project"
    second = workspace / "Member two"
    project.mkdir(parents=True)
    second.mkdir()
    global_catalog = request("catalog")
    check_current_catalog(global_catalog)
    catalog_entries = {(row["id"], row["version"]): row for row in global_catalog["capabilities"]}
    registered = json.loads((runtime / "capabilities" / "registry.json").read_text(encoding="utf-8"))["capabilities"]
    assert {(row["id"], row["version"]) for row in registered} == catalog_entries.keys()
    assert {row["id"] for row in catalog_entries.values() if row["state"] == "available"} == {"project-binding", "skill-discovery"}
    for agent in ("codex", "claude"):
        entries = {row["name"]: row for row in global_catalog["skills"] if row["agent"] == agent}
        manifest = json.loads((runtime / "adapters" / agent / "manifest.json").read_text(encoding="utf-8"))
        assert {row["declaredName"] for row in manifest["skills"]} == entries.keys()
        assert entries["project-binding"]["state"] == "available"
        for name in RETIRED_WORKSPACE:
            retired_skill = runtime / "adapters" / agent / "skills" / f"void-{name}"
            assert not any(path.is_file() for path in retired_skill.rglob("*"))
        assert entries["void-build-artifacts"]["state"] == "unavailable"
        assert entries["void-versioning"]["state"] == "unavailable"
    # Use the same redirected UTF-8 pipes as the desktop host, including on OEM consoles.
    unicode_root = folder / "Review · café 日本語"
    unicode_root.mkdir()
    assert Path(request("probe", path=str(unicode_root), type="Project")["root"]) == unicode_root
    assert request("probe", path=str(project), type="Project")["status"] == "git_required"
    assert request("initialize-git", path=str(project), confirmed=True)["status"] == "initialized"
    assert Path(request("probe", path=str(project), type="Project")["repositoryRoot"]) == project
    assert request("initialize-git", path=str(second), confirmed=True)["status"] == "initialized"
    assert run(["git", "-C", project, "rev-parse", "--verify", "HEAD"]).returncode != 0
    assert len(request("probe", path=str(workspace), type="Workspace")["members"]) == 2

    check_single_adapter_catalogs(runtime, project, request)
    options = {"path": str(project), "local": True, "agents": ["codex", "claude"], "capabilities": ["versioning"]}
    discovery = request("discover", path=str(project), local=True)
    assert discovery["profileId"] == "managed-project", discovery
    check_current_catalog(discovery["referenceCatalog"])
    assert set(discovery["capabilityIds"]) == {row["id"] for row in registered} - {"deployment", "changelog"}
    planned = {adapter["id"]: {skill["name"] for skill in adapter["catalog"]["skills"]}
               for adapter in discovery["adapterCatalogs"]}
    for agent in options["agents"]:
        manifest = json.loads((runtime / "adapters" / agent / "manifest.json").read_text(encoding="utf-8"))
        assert planned[agent] == {row["declaredName"] for row in manifest["skills"]} - {"void-changelog"}
        for name in RETIRED_WORKSPACE:
            assert request("catalog-detail", **options, key=f"{agent}/void-{name}/platform")["status"] == "error"
        assert request("catalog-detail", **options, key=f"{agent}/void-build-artifacts/platform")["content"]
    assert not (project / ".governance").exists()
    draft = request("discover", path=str(project), local=True, draftRoot=str(project),
                    draftProfile=discovery["profileId"], disabledCapabilities=["versioning"])
    assert set(draft["capabilityIds"]) == set(discovery["capabilityIds"]) - {"versioning"}
    assert draft["disabledCapabilities"] == ["versioning"]
    assert all("void-versioning" not in {skill["name"] for skill in adapter["catalog"]["skills"]}
               for adapter in draft["adapterCatalogs"])
    assert next(row for row in draft["referenceCatalog"]["capabilities"] if row["id"] == "versioning")["state"] == "available"
    legacy = request("discover", path=str(project), local=True, profileId="local-project")
    outside = next(row for row in legacy["referenceCatalog"]["capabilities"] if row["id"] == "baseline-propagation")
    assert outside["state"] == "available" and outside["addition"]
    assert "baseline-propagation" in legacy["profileAdditions"]
    assert all(skill["description"] for adapter in discovery["adapterCatalogs"] for skill in adapter["catalog"]["skills"])
    skills = discovery["referenceCatalog"]["skills"]
    assert all(isinstance(skill["capabilityIds"], list) for skill in skills)
    version_skill = next(skill for skill in skills if skill["agent"] == "codex" and "versioning" in skill["capabilityIds"])
    assert version_skill["state"] == "available"
    assert request("catalog-detail", **options, key=version_skill["key"])["content"]
    assert {skill["name"] for skill in legacy["referenceCatalog"]["skills"]
            if skill["state"] == "incompatible"} == {"void-changelog"}
    temporary_hold = runtime / "policies" / "frozen-capabilities" / "versioning"
    temporary_hold.write_text("Synthetic hold", encoding="utf-8")
    frozen_plan = request("discover", **options)
    assert "versioning" not in frozen_plan["capabilityIds"]
    reloaded = frozen_plan["referenceCatalog"]
    assert next(row for row in reloaded["capabilities"] if row["id"] == "versioning")["state"] == "frozen"
    assert next(row for row in reloaded["skills"] if row["key"] == version_skill["key"])["state"] == "frozen"
    assert request("preview", **options)["status"] == "error"
    temporary_hold.unlink()
    profile_id = "fixture-local"
    definition_root = project / ".governance" / "profiles"
    definition = definition_root / profile_id
    definition.mkdir(parents=True)
    for filename in ("profile.json", "composition.json", "adapter-registry.json"):
        document = json.loads((runtime / "profiles" / "local-project" / filename).read_text(encoding="utf-8"))
        document["id" if filename == "profile.json" else "profileId"] = profile_id
        (definition / filename).write_text(json.dumps(document), encoding="utf-8")
    options |= {"profileId": profile_id, "profilesPath": str(definition_root)}
    composition = definition / "composition.json"
    original = composition.read_bytes()
    try:
        enabled = json.loads(original)
        enabled["capabilities"].append({"id": "changelog", "version": "1"})
        composition.write_text(json.dumps(enabled), encoding="utf-8")
        opted_in = request("preview", **(options | {"capabilities": ["changelog"]}))
        assert {adapter["id"] for adapter in opted_in["adapters"]
                if "void-changelog" in adapter["skills"]} == {"codex", "claude"}
    finally:
        composition.write_bytes(original)
    check_stale_composition(request, options, definition / "composition.json")
    preview = request("preview", **options)
    assert not (project / ".governance" / "state").exists()
    packages = project / ".governance/state/packages"
    destinations = {agent: str(packages / "current" / agent) for agent in options["agents"]}
    activation = request("activate-project", **options, destinations=destinations, expectedProfile=preview["profileId"],
                         expectedRevision=preview["profileRevision"])
    assert activation["status"] == "completed", activation
    receipt = project / ".governance/state/project-setup.json"
    receipt_before = receipt.read_bytes()
    manifest = Path(destinations["claude"]) / "void-package.json"
    stale_directory = packages / "claude"
    stale_directory.mkdir()
    stale_manifest = stale_directory / "void-package.json"
    stale = json.loads(manifest.read_text(encoding="utf-8"))
    stale["profileId"] = "local-project"
    stale_manifest.write_text(json.dumps(stale), encoding="utf-8")
    reviewed = request("preview", **options)
    assert {row["id"]: row["destination"] for row in reviewed["adapterCatalogs"]} == destinations
    assert all(row["action"] == "reuse" for row in reviewed["adapterCatalogs"])
    stale_options = options | {"destinations": {"claude": str(stale_directory)}, "replace": True}
    refused = request("preview", **stale_options)
    assert next(row for row in refused["adapterCatalogs"] if row["id"] == "claude")["action"] == "blocked"
    assert request("activate-project", **stale_options, expectedProfile=reviewed["profileId"],
                   expectedRevision=reviewed["profileRevision"])["status"] == "error"
    assert request("activate-project", **options, expectedProfile=reviewed["profileId"],
                   expectedRevision=reviewed["profileRevision"],
                   expectedDestinations=destinations | {"claude": str(stale_directory)})["status"] == "error"
    assert receipt.read_bytes() == receipt_before and stale_manifest.is_file()
    existing = request("discover", path=str(project))
    assert existing["profileId"] == profile_id and existing["profileRevision"] == preview["profileRevision"], existing["profileId"]
    assert Path(existing["profilesPath"]) == runtime / "profiles"
    marker = json.loads((project / ".governance/profile.json").read_bytes())
    assert marker["profileId"] == profile_id and Path(marker["infrastructureRoot"]) == runtime
    assert set(existing["installedAgents"]) == {"codex", "claude"}
    assert set(existing["capabilityIds"]) == {"project-binding", "skill-discovery", "versioning"}
    assert "validation-workspace" in existing["disabledCapabilities"]
    assert receipt.read_bytes() == receipt_before
    wrong_root = request("discover", path=str(project), profilesPath=str(folder / "unknown"))
    assert wrong_root["status"] == "error"
    profile_file = runtime / "profiles" / profile_id / "profile.json"
    original_profile = profile_file.read_bytes()
    try:
        drifted_profile = json.loads(original_profile)
        drifted_profile["revision"] = "999"
        profile_file.write_text(json.dumps(drifted_profile), encoding="utf-8")
        rejected = request("discover", path=str(project))
        assert rejected["status"] == "error" and "identity or revision" in rejected["message"], rejected.get("message")
        assert receipt.read_bytes() == receipt_before
        assert json.loads((project / ".governance/profile.json").read_bytes()) == marker
        assert json.loads(profile_file.read_bytes()) == drifted_profile
    finally:
        profile_file.write_bytes(original_profile)
    preferred_root = runtime / "profiles"
    assert (preferred_root / profile_id / "profile.json").read_bytes() == (definition / "profile.json").read_bytes()
    preferred = request("discover", path=str(project))
    assert Path(preferred["profilesPath"]) == preferred_root
    explicit = request("discover", path=str(project), profilesPath=str(definition_root))
    assert Path(explicit["profilesPath"]) == definition_root
    ident = activation["activation"]["id"]
    target = {"id": ident, "path": str(project)}
    activation_path = project / ".governance/state/activation.json"
    activation_before = activation_path.read_bytes()
    installed = next(row for row in request("list")["activations"] if row["id"] == ident)
    assert installed["platformVersion"] == global_catalog["version"]
    configuration = request("review-configuration", **target)["members"][0]
    saved = {(row["id"], row["version"]): row for row in configuration["capabilities"]}
    assert saved["versioning", "2"]["selection"] == "Enabled"
    assert saved["validation-workspace", "1"]["selection"] == "Disabled"
    check_current_catalog(configuration)
    assert saved.keys() == catalog_entries.keys()
    assert any(skill["name"] == "void-versioning" and skill["selection"] == "Enabled" for skill in configuration["skills"])
    check_historical_review(request, target, manifest)
    assert receipt.read_bytes() == receipt_before and activation_path.read_bytes() == activation_before
    assert request("lifecycle", **target, verb="check")["status"] == "working"
    assert request("inventory", **target)["repositories"][0]["worktrees"]
    assert request("list")["activations"][0]["adapters"]
    outputs = project / ".local" / "runs"
    outputs.mkdir(parents=True)
    output = outputs / "retained.txt"
    output.write_text("synthetic artifact", encoding="utf-8")
    cleanup = folder / "cleanup.json"
    cleanup.write_text(json.dumps({
        "schemaVersion": 2, "contractId": "void.workspace-cleanup/2", "mode": "delete",
        "projects": [{"root": str(project), "workRoots": [".local/runs"]}],
    }), encoding="utf-8")
    assert request("artifacts", **target, policy=str(cleanup)).get("status") != "error"
    assert output.read_text(encoding="utf-8") == "synthetic artifact"

    group = {"path": str(workspace), "activationId": "smoke-workspace", "members": [str(second)], "agents": ["codex"]}
    group_plan = request("workspace-members-preview", **group)
    assert group_plan["status"] == "planned", group_plan
    assert not (second / ".governance").exists()
    assert request("workspace-members-apply", **group, token="wrong")["status"] == "error"
    group_apply = request("workspace-members-apply", **group, token=group_plan["token"])
    assert group_apply["status"] == "completed", group_apply
    workspace_config = request("review-configuration", id=group["activationId"], path=str(workspace))
    assert {Path(member["root"]) for member in workspace_config["members"]} == {second}
    assert all(member["capabilities"] and member["skills"] for member in workspace_config["members"])
    for member in workspace_config["members"]:
        check_current_catalog(member)
    print("PASS: project and workspace activation", flush=True)

    def revoke_during_poll(peer, chat, scope, root, pair):
        # Stop the copied verifier after its real scope check. The owner must be
        # able to disable the scope while it waits, before the poll touches seen.
        guard = runtime / "scripts/bridge-scope.ps1"
        original = guard.read_bytes()
        ready = guard.parent / "check-ready"
        release = guard.parent / "check-release"
        gate = b"""
    [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'check-ready'), 'ready')
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'check-release'))) {
        if ($timer.Elapsed.TotalSeconds -gt 10) { throw 'Fixture timeout.' }
        Start-Sleep -Milliseconds 25
    }
"""
        def last_seen():
            with contextlib.closing(sqlite3.connect(runtime / "mcp/bridge.sqlite")) as db:
                return db.execute("SELECT seen FROM member WHERE pair=? AND chat=?", (pair, chat)).fetchone()[0]

        seen = last_seen()
        try:
            # On a denial the verifier exits early. The server must still wait
            # for successful process exit before committing an authorized poll.
            guard.write_bytes(original + b"\n" + gate)
            with ThreadPoolExecutor(max_workers=1) as pool:
                poll = pool.submit(peer.tool, "bridge_wait", expect_error=True, chat=chat, waitSeconds=0)
                try:
                    until = time.monotonic() + 18
                    while not ready.exists() and not poll.done() and time.monotonic() < until:
                        time.sleep(.05)
                    assert ready.exists(), "Authorization did not reach the barrier."
                    assert not administer("enable", scope, root, "false")
                finally:
                    release.touch()
                result = poll.result()
                assert "Enable the Claude and Codex bridge" in json.dumps(result), result
            assert last_seen() == seen
        finally:
            guard.write_bytes(original)
            assert administer("enable", scope, root, "true")
        print("PASS: concurrent revocation before poll commit", flush=True)

    def round_trip(scope, root, retain, project, other, target, refuse_member=False):
        invite = administer("invite", scope, root, project, str(retain))
        with contextlib.ExitStack() as stack:
            codex = Peer(binary, "codex", runtime)
            stack.callback(codex.close)
            claude = Peer(binary, "claude", runtime)
            stack.callback(claude.close)
            codex_chat, claude_chat, request_id = (str(uuid.uuid4()) for _ in range(3))
            if refuse_member:
                assert not administer("member", scope, root, project, "false")
                codex.tool("bridge_connect", expect_error=True, chat=codex_chat, code=invite["Code"], worktree=str(project))
                assert administer("member", scope, root, project, "true")
            codex.tool("bridge_connect", chat=codex_chat, code=invite["Code"], worktree=str(project))
            claude.tool("bridge_connect", expect_error=True, chat=claude_chat, code=invite["Code"], worktree=str(other))
            claude.tool("bridge_connect", chat=claude_chat, code=invite["Code"], worktree=str(project))
            if refuse_member:
                revoke_during_poll(codex, codex_chat, scope, root, invite["Id"])
            text = "tracked ping" if retain else "temporary ping"
            assert codex.tool("bridge_ask", chat=codex_chat, requestId=request_id, message=text, waitSeconds=0)["state"] == "pending"
            queued = administer("history", scope, invite["Id"])[0]
            assert queued["Queued"] and queued["Read"] is None and queued["Collected"] is None
            assert claude.tool("bridge_wait", chat=claude_chat, waitSeconds=0)["message"] == text
            assert administer("history", scope, invite["Id"])[0]["Read"]
            claude.tool("bridge_reply", chat=claude_chat, requestId=request_id, message="pong")
            reply = administer("history", scope, invite["Id"])[0]
            assert reply["Replied"] and reply["Collected"] is None
            assert codex.tool("bridge_wait", chat=codex_chat, requestId=request_id, waitSeconds=0)["message"] == "pong"
            assert codex.tool("bridge_wait", chat=codex_chat, requestId=request_id, waitSeconds=0)["message"] == "pong"
            finished = administer("history", scope, invite["Id"])[0]
            timeline = [finished[key] for key in ("Queued", "Read", "Replied", "Collected")]
            assert all(timeline) and timeline == sorted(timeline), timeline
            if not retain:
                reverse = str(uuid.uuid4())
                assert claude.tool("bridge_ask", chat=claude_chat, requestId=reverse, message="reverse diagnostic ping",
                                   waitSeconds=0)["state"] == "pending"
                with contextlib.ExitStack() as ui:
                    if native_fixture:
                        ready = folder / "diagnostics-ready.txt"
                        script = Path(__file__).resolve().parent / "diagnostics-smoke.ps1"
                        desktop = ui.enter_context(subprocess.Popen(
                            ["pwsh", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script,
                             "-PackageRoot", package, "-RuntimeRoot", runtime, "-InstallationId", scope,
                             "-RequestId", reverse, "-OppositeRequestId", request_id, "-ReadyPath", ready],
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, encoding="utf-8",
                        ))
                        ui.callback(stop_diagnostics, desktop, ready)
                        assert wait_for_file(ready, desktop, ready=ready, timeout=40) == reverse
                    assert codex.tool("bridge_wait", chat=codex_chat, waitSeconds=0)["requestId"] == reverse
                    codex.tool("bridge_reply", chat=codex_chat, requestId=reverse, message="ACK")
                    assert claude.tool("bridge_wait", chat=claude_chat, requestId=reverse, waitSeconds=0)["message"] == "ACK"
                    if native_fixture:
                        output = desktop.communicate(timeout=36)[0]
                        assert desktop.returncode == 0, output
                        print(output.strip(), flush=True)
            status = administer("list", scope, root)[0]
            assert status["Id"] == invite["Id"] and status["CodexSeen"] and status["ClaudeSeen"]
            assert request("lifecycle", **target, verb="pause")["status"] == "paused"
            blocked = request("discover", path=str(project))
            assert blocked["status"] == "selection_blocked" and "adapterCatalogs" not in blocked
            assert {row["state"] for row in blocked["referenceCatalog"]["capabilities"] if row["required"]} == {"blocked"}
            if not retain:
                paused = request("review-configuration", **target)["members"][0]["capabilities"]
                active_versioning = next(row for row in paused if row["id"] == "versioning" and row["version"] == "2")
                assert active_versioning["selection"] == "Enabled" and active_versioning["state"] == "blocked"
            codex.tool("bridge_wait", expect_error=True, chat=codex_chat, waitSeconds=0)
            assert request("lifecycle", **target, verb="resume")["status"] in {"resumed", "active"}
        return invite["Id"]

    private = round_trip(ident, project, False, project, second, target)
    recorded = round_trip(group["activationId"], workspace, True, second, project,
                          {"id": group_apply["members"][0]["activationId"], "path": str(second)}, refuse_member=True)
    desktop = administer("invite", ident, project, project, "false")
    claude_chat = str(uuid.uuid4())
    session = "https://claude.ai/epitaxy/local_" + str(uuid.uuid4())
    probe = administer("desktop-probe", ident, project, desktop["Id"], session, claude_chat)
    with contextlib.ExitStack() as stack:
        claude = Peer(binary, "claude", runtime)
        stack.callback(claude.close)
        claude.tool("bridge_connect", expect_error=True, chat=str(uuid.uuid4()), code=desktop["Code"], worktree=str(project))
        claude.tool("bridge_connect", chat=claude_chat, code=desktop["Code"], worktree=str(project))
        assert administer("desktop-probe", ident, project, desktop["Id"]) == probe
        incoming = claude.tool("bridge_wait", chat=claude_chat, waitSeconds=0)
        assert incoming["requestId"] == probe and "VAW Setup ping" in incoming["message"]
        claude.tool("bridge_reply", chat=claude_chat, requestId=probe, message="ACK")
        observed = administer("desktop-collect", ident, desktop["Id"])[0]
        assert observed["SetupProbe"] and observed["ProbeResult"] == "ack" and observed["Collected"]
        assert observed["Question"] is None and observed["Answer"] is None
        second_probe = administer("desktop-probe", ident, project, desktop["Id"])
        assert second_probe != probe
        assert claude.tool("bridge_wait", chat=claude_chat, waitSeconds=0)["requestId"] == second_probe
        claude.tool("bridge_reply", chat=claude_chat, requestId=second_probe, message="other reply")
        assert administer("desktop-collect", ident, desktop["Id"])[0]["ProbeResult"] == "unexpected"
    print("PASS: setup-origin probes, target chat guard and ACK collection without a Codex chat", flush=True)
    snapshot = Path(administer("snapshot"))
    assert snapshot.parent == runtime / "mcp" / "exports"
    with contextlib.closing(sqlite3.connect(snapshot)) as db:
        assert db.execute("SELECT question,answer FROM message WHERE pair=?", (private,)).fetchone() == (None, None)
        assert db.execute("SELECT question,answer FROM message WHERE pair=?", (recorded,)).fetchone() == ("tracked ping", "pong")
        assert db.execute("SELECT sender,probe_result,question,answer FROM message WHERE id=?", (probe,)).fetchone() == ("setup", "ack", None, None)
        assert "invite_hash" not in [column[1] for column in db.execute("PRAGMA table_info(pairing)")]
    print("PASS: bidirectional MCP transport, pause enforcement and validated archive", flush=True)
    if native_fixture:
        verify_desktop_dispatch(package, folder, runtime, ident, project, native_fixture)

    assert request("lifecycle", **target, verb="disable")["status"] == "paused_all"
    assert request("lifecycle", **target, verb="resume")["status"] in {"resumed", "active"}
    for destructive in (False, True):
        plan = request("removal", **target, purge=destructive, apply=False)
        assert plan["status"] == "preview" and not plan["inspectionOnly"], plan
        assert Path(plan["governancePath"]) == project / ".governance"
        apply = dict(**target, purge=destructive, apply=True, token=plan["previewToken"])
        if destructive:
            apply.update(phrase="PURGE " + ident, confirmedPath=plan["governancePath"])
        assert request("removal", **apply)["status"] == "error"
        apply["confirmed"] = True
        assert request("removal", **(apply | {"token": "0" * 64}))["status"] == "error"
        assert request("removal", **(apply | {"path": str(second)}))["status"] == "error"
        if destructive:
            for wrong in ({"phrase": "PURGE other"}, {"confirmedPath": str(project)}):
                assert request("removal", **(apply | wrong))["status"] in {"cancelled", "error"}
        assert (project / ".governance").exists() and (project / ".git").exists()
        assert receipt.read_bytes() == receipt_before and activation_path.read_bytes() == activation_before
    print("PASS: uninstall requires confirmation, matching target, current plan and both purge answers", flush=True)
    registry = runtime / "capabilities" / "registry.json"
    current = json.loads(registry.read_text(encoding="utf-8"))
    current["capabilities"].append({"id": "fixture-catalog-addition", "version": "1", "contractIds": []})
    registry.write_text(json.dumps(current), encoding="utf-8")
    updated = next(row for row in request("catalog")["capabilities"] if row["id"] == "fixture-catalog-addition")
    assert updated["state"] == "unavailable"


if __name__ == "__main__":
    script_root = Path(__file__).resolve().parent
    built = run(["dotnet", "build", script_root / "BridgeFixture.csproj", "--nologo"])
    assert built.returncode == 0, built.stdout + built.stderr
    helper = script_root / "bin" / "Debug" / "net10.0" / "BridgeFixture.dll"
    native = None
    if "--diagnostics-ui" in sys.argv[2:]:
        native_root = script_root / "ClaudeDesktopFixture"
        built = run(["dotnet", "build", native_root / "ClaudeDesktopFixture.csproj", "--nologo"])
        assert built.returncode == 0, built.stdout + built.stderr
        native = native_root / "bin" / "Debug" / "net10.0-windows" / "Claude.exe"
    with tempfile.TemporaryDirectory(prefix="vaw-setup-smoke-") as name:
        exercise(Path(sys.argv[1]).resolve(), Path(name), helper, native)
    print("PASS: packaged runtime, project and workspace setup, lifecycle, Git inventory, MCP pairing, retention and SQLite snapshot")
