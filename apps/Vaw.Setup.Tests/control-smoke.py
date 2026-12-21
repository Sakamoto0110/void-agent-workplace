"""Exercise owner restrictions and independent installed adapters in disposable checkouts."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def exercise(package, folder):
    runtime = folder / "vaw"
    shutil.copytree(package / "runtime", runtime)
    shell = package / "powershell/pwsh.exe"
    backend = package / "Support/setup-backend.ps1"
    workspace = folder / "workspace"
    project = workspace / "control-project"
    sibling = folder / "control-project-two"
    activity = folder / "preferences/activity"
    activity.mkdir(parents=True)
    env = os.environ | {"VAW_SETUP_SETTINGS_DIR": str(activity.parent), "LOCALAPPDATA": str(folder / "settings"),
                        "PATH": str(shell.parent) + os.pathsep + os.environ["PATH"]}
    for repo in project, sibling:
        repo.mkdir(parents=True)
        subprocess.run(["git", "-C", repo, "init", "--quiet"], check=True)

    def request(operation, error=False, **arguments):
        result = subprocess.run([shell, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                                 "-File", backend, "-RuntimeRoot", runtime], env=env,
                                input=json.dumps(dict(operation=operation, **arguments)),
                                capture_output=True, encoding="utf-8", timeout=160)
        assert result.stdout.strip().startswith("{"), (result.stdout, result.stderr)
        answer = json.loads(result.stdout)
        assert (answer["status"] == "error") == error, (operation, answer.get("message"), answer.get("status"))
        return answer

    target = dict(path=str(project), local=True, agents=["codex", "claude"])
    workspace_id = request("activate-workspace", path=str(workspace), activationId="control-space")["activation"]["id"]
    policy = request("policy", id=workspace_id)
    restricted = request("policy", id=workspace_id, apply=True, token=policy["token"],
                         rules=["deny/documentation-tracking", "blockClaude", "protectRemoval"])
    assert len(restricted["own"]) == 3
    request("policy", error=True, id=workspace_id, apply=True, token=policy["token"], rules=[])
    draft = request("discover", **target)
    assert "documentation-tracking" not in draft["capabilityIds"] and draft["foundationAdapters"] == ["codex"]
    assert "documentation-tracking" in request("discover", path=str(sibling))["capabilityIds"]
    assert (project / ".governance").exists() is False
    intent = target | dict(expectedProfile=draft["profileId"], expectedRevision=draft["profileRevision"])
    request("activate-project", **intent, error=True, capabilities=draft["capabilityIds"])
    request("activate-project", **(intent | {"agents": ["codex"]}), error=True, capabilities=["documentation-tracking"])
    assert not (project / ".governance").exists()
    policy = request("policy", id=workspace_id, token=restricted["token"], rules=["protectRemoval"], apply=True)
    print("PASS: workspace policy, stale edit detection, sibling isolation and pre-write refusal", flush=True)

    exclude = ["codex/void-versioning", "claude/void-baseline"]
    plan = request("discover", **target, draftRoot=str(project), draftProfile=draft["profileId"], excludedSkills=exclude)
    skills = {row["id"]: row["skills"] for row in plan["adapters"]}
    assert "void-versioning" in skills["claude"] and "void-versioning" not in skills["codex"]
    assert "void-baseline-propagation" in skills["codex"] and "void-baseline-propagation" not in skills["claude"]
    intent |= dict(capabilities=plan["capabilityIds"], excludedSkills=exclude, expectedSkills=skills)
    request("activate-project", **(intent | {"excludedSkills": []}), error=True)
    request("activate-project", **(intent | {"excludedSkills": ["codex/project-binding"]}), error=True)
    assert not (project / ".governance").exists()
    request("activate-project", **intent, reviewToken="0" * 64, error=True)
    applied = request("activate-project", **intent, reviewToken=plan["reviewToken"])
    assert applied["status"] == "completed", applied.get("setup", {}).get("failure")
    project_id = applied["activation"]["id"]
    for agent, row in applied["setup"]["adapters"].items():
        path = Path(row["destinationRoot"])
        package_skills = json.loads((path / "void-package.json").read_text(encoding="utf-8"))["skills"]
        assert set(package_skills) == set(skills[agent])
        assert (path / "void-versioning/SKILL.md").exists() == (agent == "claude")
        assert (path / "void-baseline/SKILL.md").exists() == (agent == "codex")
    assert request("lifecycle", id=project_id, verb="check")["status"] == "working"
    again = request("discover", path=str(project))
    assert again["excludedSkills"] == exclude
    assert all(row["action"] == "reuse" for row in again["adapterCatalogs"])
    print("PASS: independent packages, installed checks, rediscovery and unchanged reuse", flush=True)

    for verb, enabled in [("hide-skills", False), ("show-skills", True)]:
        request("lifecycle", id=project_id, verb=verb)
        row = next(item for item in request("list")["activations"] if item["id"] == project_id)
        assert row["skillsEnabled"] == enabled and not row["paused"]
    own = request("policy", id=project_id)
    assert own["own"] == [] and own["inherited"] == ["protectRemoval"]
    own = request("policy", id=project_id, apply=True, token=own["token"], rules=["protectPackages"])
    assert set(own["effective"]) == {"protectRemoval", "protectPackages"}
    request("activate-project", **intent, replace=True, error=True)
    removal = dict(id=project_id, path=str(project), purge=False)
    preview = request("removal", **removal, apply=False)
    denied = request("removal", **removal, apply=True, confirmed=True, token=preview["previewToken"], error=True)
    assert "Owner policy protects this installation against removal" in denied["message"], denied
    own = request("policy", id=project_id, apply=True, token=own["token"], rules=["readOnly"])
    assert request("discover", path=str(project))["status"] == "selection_blocked"
    own = request("policy", id=project_id, apply=True, token=own["token"], rules=[])
    assert own["effective"] == ["protectRemoval"]
    request("policy", id=workspace_id, apply=True, token=policy["token"], rules=[])
    assert request("policy", id=project_id)["effective"] == []
    full = request("discover", **target, draftRoot=str(project), draftProfile=draft["profileId"], excludedSkills=[], replace=True)
    replacement = intent | {"excludedSkills": [], "replace": True,
                            "expectedSkills": {row["id"]: row["skills"] for row in full["adapters"]}}
    result = request("activate-project", **replacement)
    assert result["status"] == "completed", result.get("setup", {}).get("failure")
    assert "void-versioning" in result["setup"]["adapters"]["codex"]["skills"]
    assert "void-baseline" in result["setup"]["adapters"]["claude"]["skills"]
    print("PASS: project policy, inherited uninstall protection, read-only mode and reviewed package changes", flush=True)

    command = project / ".governance/state/packages/codex/project-binding/scripts/new-workflow-state.ps1"
    subprocess.run([shell, "-NoProfile", "-File", command, "-RecordId", "workflow-control", "-AgentId", "test",
                    "-AdapterId", "codex", "-OutputPath", project / "demo.json", "-Reason", "PRIVATE_DETAIL"],
                   env=env, stdout=subprocess.DEVNULL, check=True)
    rows = [json.loads(line) for file in activity.glob("*.jsonl") for line in file.read_text(encoding="utf-8").splitlines()]
    assert any(row["Operation"] == "Activate Project" and row["State"] == "Completed" for row in rows), rows[:2]
    assert any(row["Operation"] == "skills list" and row["State"] == "Completed" for row in rows)
    assert any(row["Source"] == "Workflow" and "initialize" in row["Operation"] for row in rows)
    assert "PRIVATE_DETAIL" not in str(rows)
    assert all(row["Runtime"] == str(runtime) for row in rows)
    assert not any("token" in json.dumps(row).lower() for row in rows)
    print("PASS: CLI activity and embedded runtime reporting")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="vaw-owner-smoke-") as tmp:
        exercise(Path(sys.argv[1]).resolve(), Path(tmp))
