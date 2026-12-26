"""Exercise a narrow named profile without changing any live registration."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def exercise(package, folder, source):
    runtime = folder / "vaw"
    shutil.copytree(package / "runtime", runtime)
    project = folder / "Example"
    project.mkdir()
    subprocess.run(["git", "-C", project, "init", "--quiet"], check=True)
    shell = package / "powershell/pwsh.exe"
    env = os.environ | {"VAW_SETUP_SETTINGS_DIR": str(folder / "settings"),
                        "LOCALAPPDATA": str(folder / "appdata"),
                        "PATH": str(shell.parent) + os.pathsep + os.environ["PATH"]}
    profile = json.loads((source / "profile.json").read_text(encoding="utf-8-sig"))
    key = profile["id"]
    named = runtime / "profiles" / key
    assert not named.exists()
    shutil.copytree(source, named)
    for filename in profile["compatibility"]["requiredPaths"]:
        path = project / filename
        assert path.resolve().is_relative_to(project)
        if filename == ".governance" or not path.suffix:
            path.mkdir(parents=True, exist_ok=True)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
    composition = named / profile["composition"]
    original = composition.read_bytes()
    old = [item["id"] for item in json.loads(original)["capabilities"]]
    options = dict(path=str(project), agents=["codex", "claude"], local=True, profileId=key, activationId=key)

    def request(operation, error=False, **data):
        run = subprocess.run([shell, "-NoProfile", "-File", package / "Support/setup-backend.ps1",
                              "-RuntimeRoot", runtime], input=json.dumps(options | data | {"operation": operation}),
                             cwd=folder, env=env, capture_output=True, encoding="utf-8", timeout=180)
        answer = json.loads(run.stdout)
        assert (answer["status"] == "error") == error, (operation, answer.get("message"), run.stderr)
        return answer

    setup = request("activate-project", capabilities=old, expectedProfile=key, expectedRevision=profile["revision"])
    assert setup["status"] == "completed", setup.get("setup", {}).get("failure")
    marker = project / ".governance/profile.json"
    record = json.loads(marker.read_bytes())
    assert record["id"] == key == record["profileId"] and record["infrastructureRoot"] == str(runtime)
    subprocess.run(["git", "-C", project, "check-ignore", "-q", ".governance/profile.json"], check=True)
    before = request("discover")
    assert set(before["capabilityIds"]) == set(old)
    skills = [x for x in before["referenceCatalog"]["skills"] if x["agent"] == "codex"]
    assert sum(x["state"] == "available" for x in skills) == 12
    assert {x["name"] for x in skills if x["state"] == "incompatible"} == {"void-changelog"}
    assert {x["state"] for x in skills} == {"available", "incompatible"}
    # The deployment hold applies to the capability. Its retired skill has no catalog row.
    assert next(x for x in before["referenceCatalog"]["capabilities"] if x["id"] == "deployment")["state"] == "frozen"
    print("PASS: project locator and existing selection preserved, 12 eligible skills per adapter", flush=True)
    workflow = next(x for x in skills if x["name"] == "void-workflow")
    disabled = sorted(set(before["disabledCapabilities"]) - set(workflow["capabilityIds"]))
    draft = request("discover", draftRoot=str(project), draftProfile=key, replace=True,
                    disabledCapabilities=disabled, excludedSkills=["claude/void-workflow"])
    assert set(draft["profileAdditions"]) == set(workflow["capabilityIds"])
    assert composition.read_bytes() == original
    edits = dict(replace=True, capabilities=draft["capabilityIds"], excludedSkills=draft["excludedSkills"],
                 expectedProfile=key, expectedRevision=profile["revision"], reviewToken=draft["reviewToken"])
    composition.write_bytes(original + b" ")
    assert "Review" in request("activate-project", error=True, **edits)["message"]
    composition.write_bytes(original)
    applied = request("activate-project", **edits)
    assert applied["status"] == "completed", applied.get("setup", {}).get("failure")
    assert {x["id"] for x in json.loads(composition.read_bytes())["capabilities"]} == set(edits["capabilities"])
    again = request("discover")
    for row in again["adapters"]:
        assert ("void-workflow" in row["skills"]) == (row["id"] == "codex")
    assert (source / profile["composition"]).read_bytes() == original
    print("PASS: stale review rejected, named profile extended, Codex and Claude independently verified")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="vaw-profile-test-") as temp:
        exercise(Path(sys.argv[1]).resolve(), Path(temp), Path(sys.argv[2]).resolve())
