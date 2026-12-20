"""Exercise confirmed Setup removals in disposable Git projects and a private runtime."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def write(path, value):
    path.write_text(json.dumps(value, indent=2), encoding="utf-8")


def exercise(package, source, folder):
    runtime = folder / "runtime"
    shutil.copytree(package / "runtime", runtime)
    assert all(not (runtime / name).exists() for name in ("registry", "installations", ".local"))
    assert (runtime / "policies/frozen-capabilities/worktree-closure").is_file()
    support = package / "Support"
    if source:
        support = source / "apps/Vaw.Setup/Support"
        for module in ("Activate.ps1", "src/VoidAgent.Registration/Registration.ps1",
                       "src/VoidAgent.ProjectActivation/VoidAgent.ProjectActivation.psm1",
                       "src/VoidAgent.Activation/VoidAgent.Activation.psm1",
                       "src/VoidAgent.Activation/Lifecycle.ps1", "src/VoidAgent.Activation/Teardown.ps1",
                       "src/VoidAgent.Activation/WorkspaceTeardown.ps1", "src/VoidAgent.Activation/Resolution.ps1"):
            shutil.copyfile(source / module, runtime / module)
    shell = package / "powershell/pwsh.exe"
    env = os.environ | {"LOCALAPPDATA": str(folder / "appdata"), "VAW_SETUP_SETTINGS_DIR": str(folder / "settings"),
                        "PATH": str(shell.parent) + os.pathsep + os.environ["PATH"],
                        "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}

    def run(script, *args, request=None):
        command = [shell, "-NoProfile", "-NonInteractive", "-File", script, *args]
        response = subprocess.run(command, input=json.dumps(request) if request else None,
                                  cwd=folder, env=env, capture_output=True, encoding="utf-8", timeout=180)
        assert response.stdout, response.stderr
        return json.loads(response.stdout)

    registry = runtime / "registry/activations.json"
    version = runtime / "version.json"
    current = version.read_bytes()

    def install(ident, legacy):
        project = folder / ident
        subprocess.run(["git", "init", "-q", project], cwd=folder, env=env, check=True)
        # Start with a registered definition so uninstall must preserve it.
        definition = runtime / "profiles" / ident
        definition.mkdir()
        for name in ("profile.json", "composition.json", "adapter-registry.json"):
            part = read(runtime / "profiles/managed-project" / name)
            part["id" if name == "profile.json" else "profileId"] = ident
            write(definition / name, part)
        if legacy:
            # Use current code with an older stamp. Never run historical packages.
            write(version, read(version) | {"version": "0.16.0.0"})
        setup = run(runtime / "Activate.ps1", "-Root", project, "-Type", "Project", "-Local",
                    "-ProfileId", ident, "-ActivationId", ident, "-Adapter", "codex,claude",
                    "-Capability", "project-binding,skill-discovery,versioning")
        version.write_bytes(current)
        assert setup["status"] == "completed", setup
        governance = project / ".governance"
        state = governance / "state"
        if legacy:
            # Move the registration, receipt and both package locators together.
            previous = state
            state = previous.rename(governance / ".local")
            (governance / "profile.json").unlink()
            before, after = (json.dumps(str(p))[1:-1].encode() for p in (previous, state))
            for path in (registry, state / "project-setup.json", state / "activation.json",
                         *state.glob("packages/*/project-binding/runtime.json")):
                path.write_bytes(path.read_bytes().replace(before, after))
        (project / "product.txt").write_bytes(b"unrelated source")
        (governance / "TRACKED.md").write_bytes(b"authored governance")
        subprocess.run(["git", "add", "--", ".governance/TRACKED.md"], cwd=project, env=env, check=True)
        return state

    for ident, legacy, purge in (("legacy-purge", True, True), ("current-uninstall", False, False),
                                 ("legacy-uninstall", True, False), ("current-purge", False, True)):
        state = install(ident, legacy)
        governance, project = state.parent, state.parent.parent
        profile = runtime / "profiles" / ident / "profile.json"
        receipt = state / "project-setup.json"
        packages = {Path(adapter["destinationRoot"]) for adapter in read(receipt)["adapters"].values()}
        assert len(packages) == 2 and all(p.is_relative_to(state) for p in packages)
        untouched = {p: p.read_bytes() for p in (registry, receipt, profile, state / "activation.json",
                     governance / "TRACKED.md", project / "product.txt", project / ".git/index",
                     *(p / "void-package.json" for p in packages))}

        def removal(**args):
            request = dict(operation="removal", id=ident, path=str(project), purge=purge, apply=False) | args
            return run(support / "setup-backend.ps1", "-RuntimeRoot", runtime, request=request)

        preview = removal()
        assert preview["status"] == "preview" and not preview["inspectionOnly"], preview
        assert Path(preview["governancePath"]) == governance
        assert set(map(Path, preview["packagePaths"])) == packages, preview
        assert {receipt, state / "activation.json"}.issubset(map(Path, preview["managedFiles"])), preview
        apply = dict(apply=True, confirmed=True, token=preview["previewToken"])
        if purge:
            apply.update(phrase="PURGE " + ident, confirmedPath=str(governance))
        if legacy and purge:
            for invalid in ({"path": ident}, {"apply": "true"}, {"purge": "false"},
                            {"confirmed": False}, {"confirmed": "false"}, {"token": ""}, {"path": str(folder)},
                            {"purge": False}, {"phrase": "PURGE other"}, {"confirmedPath": str(project)}):
                denied = removal(**(apply | invalid))
                assert denied["status"] in {"error", "cancelled"}, (invalid, denied)
            receipt.write_bytes(untouched[receipt] + b" ")
            stale = removal(**apply)
            assert stale["status"] == "error" and "changed" in stale["message"], stale
            assert receipt.read_bytes() == untouched[receipt] + b" "
            receipt.write_bytes(untouched[receipt])
            print("PASS Explicit consent, target, action, both purge answers and stale preview", flush=True)
        if purge and not legacy:
            # A new authored file outside managed records requires a new approval.
            late = governance / "after-review.md"
            late.write_bytes(b"new documentation")
            stale = removal(**apply)
            assert stale["status"] == "error" and "changed" in stale["message"], stale
            assert late.read_bytes() == b"new documentation"
            apply["token"] = removal()["previewToken"]
            assert apply["token"] != preview["previewToken"]
        if legacy:
            index = read(registry)
            index["activations"][ident]["ownerPolicy"] = ["protectRemoval" if purge else "readOnly"]
            write(registry, index)
            protected = registry.read_bytes()
            plan = removal()
            denied = removal(**(apply | {"token": plan["previewToken"]})) if plan["status"] == "preview" else plan
            assert denied["status"] == "error" and "policy" in denied["message"].lower(), denied
            assert registry.read_bytes() == protected
            registry.write_bytes(untouched[registry])
            apply["token"] = removal()["previewToken"]
        assert all(p.read_bytes() == expected for p, expected in untouched.items())
        assert (governance / "profile.json").exists() == (not legacy)
        previous = read(registry)["activations"]
        result = removal(**apply)
        assert result["status"] == ("purged" if purge else "deleted"), result
        entries = read(registry)["activations"]
        if purge:
            assert not governance.exists() and ident not in entries
        else:
            assert entries.pop(ident)["deleted"] and not (governance / "profile.json").exists()
            assert (governance / "TRACKED.md").read_bytes() == b"authored governance"
            assert not receipt.exists() and not (state / "activation.json").exists()
            assert all(not (p / "void-package.json").exists() and not (p / "project-binding").exists() for p in packages)
        previous.pop(ident)
        assert entries == previous and (project / "product.txt").read_bytes() == b"unrelated source"
        if legacy and not purge:
            followup = removal(purge=True)
            assert followup["status"] == "preview" and Path(followup["governancePath"]) == governance, followup
            result = removal(purge=True, apply=True, confirmed=True, token=followup["previewToken"],
                             phrase="PURGE " + ident, confirmedPath=str(governance))
            assert result["status"] == "purged" and not governance.exists(), result
            assert read(registry)["activations"] == previous and (project / "product.txt").read_bytes() == b"unrelated source"
            print("PASS Permanent uninstall after ordinary uninstall", flush=True)
        assert profile.read_bytes() == untouched[profile]
        assert (project / ".git/index").read_bytes() == untouched[project / ".git/index"]
        print(f"PASS {ident}, both adapters, expected governance and unrelated data preserved", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("package", type=Path)
    parser.add_argument("--source", type=Path, help="Use Setup and lifecycle sources with the packaged runtime.")
    parser.add_argument("--fixture-parent", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="vaw-remove-", dir=options.fixture_parent) as temporary:
        exercise(options.package.resolve(), options.source and options.source.resolve(), Path(temporary).resolve())
