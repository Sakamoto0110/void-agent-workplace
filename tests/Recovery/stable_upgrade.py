"""Qualify the 0.17 -> 1.0 Windows package pair in new synthetic installations.

Run with the two unpacked, verified packages. There is deliberately no option
to select a real installation. Both readers run at the same absolute path.
The test switches only immutable program inputs and reviewed workspace files.
Mutable registration, policy, stores, freezes and project data stay in place.
"""
import argparse
import hashlib
import json
import multiprocessing
import os
from pathlib import Path
import shutil
import sqlite3
import stat
import subprocess
import tempfile


OLD, NEW = "0.17.0.0", "1.0.0.0"
HERE = Path(__file__).resolve().parent
FROZEN = {"worktree-closure", "workspace-deployment"}
AGENTS = ("codex", "claude")
PROGRAM = ("src", "adapters", "capabilities", "contracts", "docs", "examples",
           "operations", "schemas", "scripts", "Activate.ps1", "AGENTS.md",
           "README.md", "vaw.ps1", "version.json")


def read(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def record(path, value):
    temporary = path.with_suffix(".tmp")
    with temporary.open("x", encoding="utf-8") as f:
        json.dump(value, f)
        f.flush()
        os.fsync(f.fileno())
    temporary.replace(path)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def plain(path):
    if path.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        raise ValueError(f"Linked input {path}")


def inventory(path):
    plain(path)
    if path.is_file():
        return {"": digest(path)}
    rows = {}
    for base, folders, files in os.walk(path, onerror=fail):
        for name in folders + files:
            item = Path(base) / name
            plain(item)
            if name in files:
                rows[item.relative_to(path).as_posix()] = digest(item)
    return rows


def fail(error):
    raise error


def move(lab, source, destination):
    for item in (source, destination):
        if not item.resolve().is_relative_to(lab) or item == lab:
            raise ValueError("Unexpected move outside the fixture")
    if os.path.lexists(destination):
        raise ValueError(f"Occupied destination {destination}")
    plain(source)
    destination.parent.mkdir(parents=True, exist_ok=True)
    source.rename(destination)


def switch(lab, expected, source, target, stop=None):
    """Cold lab only. A fresh process can return any completed prefix to source."""
    journal = lab / "pending.json"
    if stop == "recover":
        assert read(journal) == [target, source]
    else:
        assert not journal.exists()
    changes = []
    for relative, pair in expected.items():
        live = lab / relative
        incoming = lab / target / relative
        outgoing = lab / source / relative
        # Missing, extra or altered inputs must stop before any move.
        if incoming.exists() and outgoing.exists() and not live.exists():
            assert stop == "recover"
        elif incoming.exists() and live.exists() and not outgoing.exists():
            assert inventory(live) == pair[source], relative
        elif outgoing.exists() and live.exists() and not incoming.exists() and stop == "recover":
            assert inventory(live) == pair[target] and inventory(outgoing) == pair[source]
            continue
        else:
            raise ValueError(f"Unexpected transition layout for {relative}")
        assert inventory(incoming) == pair[target], relative
        if outgoing.exists():
            assert inventory(outgoing) == pair[source], relative
        changes.append((live, incoming, outgoing))
    if stop != "recover":
        record(journal, [source, target])
    for index, (live, incoming, outgoing) in enumerate(changes):
        if live.exists():
            move(lab, live, outgoing)
        if stop == "gap" and index == 0:
            os._exit(73)
        move(lab, incoming, live)
        if stop == "selection" and live.name == "activation.json":
            os._exit(74)
    for relative, pair in expected.items():
        assert inventory(lab / relative) == pair[target], relative
        assert inventory(lab / source / relative) == pair[source], relative
    journal.unlink()


def interrupt(lab, expected, source, target, point):
    child = multiprocessing.get_context("spawn").Process(
        target=switch, args=(lab, expected, source, target, point))
    child.start()
    child.join(120)
    if child.is_alive():
        child.terminate()
        child.join()
    assert child.exitcode == {"gap": 73, "selection": 74}[point], child.exitcode
    assert read(lab / "pending.json") == [source, target]
    # Refuse a new transition when a journal is pending.
    try:
        switch(lab, expected, source, target)
    except AssertionError:
        pass
    else:
        raise AssertionError("Accepted a second transaction")
    switch(lab, expected, target, source, "recover")
    print("PASS interrupted", source, "to", target, point, "and returned to original reader", flush=True)


class Lab:
    def __init__(self, folder, packages):
        self.lab = folder.resolve(strict=True)
        self.packages = packages
        self.root = self.lab / "runtime"
        self.project = self.lab / "example"
        self.controls = self.project / ".governance" / "state"
        self.env = {k: v for k, v in os.environ.items()
                    if not k.upper().startswith(("GIT_", "VAW_", "CODEX_", "CLAUDE_"))}
        self.env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                        GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0")
        for key in ("HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "VAW_SETUP_SETTINGS_DIR"):
            (self.lab / key).mkdir()
            self.env[key] = str(self.lab / key)
        for version, bundle in packages.items():
            runtime = bundle / "runtime"
            assert read(runtime / "version.json")["version"] == version
            assert {p.name for p in runtime.iterdir()} == set(PROGRAM) | {"profiles", "policies"}
            assert {p.name for p in (runtime / "policies/frozen-capabilities").iterdir()} == FROZEN
            assert {p.name for p in (runtime / "profiles").iterdir()} == {"local-project", "managed-project"}
            inventory(runtime)
            destination = self.root if version == OLD else self.lab / NEW / "runtime"
            shutil.copytree(runtime, destination)
        for name in ("profiles", "policies"):
            assert inventory(self.root / name) == inventory(self.lab / NEW / "runtime" / name)
        self.images = {}
        for name in PROGRAM:
            self.pin("runtime/" + name)
        self.frozen = inventory(self.root / "policies")

    def pin(self, relative):
        self.images[relative] = {OLD: inventory(self.lab / relative),
                                 NEW: inventory(self.lab / NEW / relative)}

    def run(self, script, *args, body=None, code=0):
        assert not (self.lab / "pending.json").exists()
        version = read(self.root / "version.json")["version"]
        shell = self.packages[version] / "powershell/pwsh.exe"
        env = self.env | {"PATH": str(shell.parent) + os.pathsep + self.env["PATH"]}
        proc = subprocess.run([shell, "-NoProfile", "-NonInteractive", "-File", script, *args],
                              cwd=self.lab, env=env, capture_output=True, encoding="utf-8",
                              input=json.dumps(body) if body else None, timeout=240)
        if proc.returncode != code:
            raise RuntimeError((Path(script).name, proc.returncode, proc.stderr[-1200:], proc.stdout[-700:]))
        return json.loads(proc.stdout)

    def setup(self, **body):
        version = read(self.root / "version.json")["version"]
        return self.run(self.packages[version] / "Support/setup-backend.ps1",
                        "-RuntimeRoot", self.root, body=body)

    def check(self, identity, code=0):
        return self.run(self.root / "vaw.ps1", "check", "-Id", identity, code=code)

    def keep(self, *files):
        self.pins = {f: digest(f) for f in files}
        self.note = self.project / "local-work.txt"
        self.note.write_text("work in progress", encoding="utf-8")
        # A separate test database in the data directory records user writes.
        # Actual VAW schema, cold restore and Bridge exercises run independently.
        self.store = self.project / ".governance/databases/write-probe.sqlite"
        self.store.parent.mkdir(exist_ok=True)
        with sqlite3.connect(self.store) as db:
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("CREATE TABLE work(value TEXT PRIMARY KEY)")
            db.execute("INSERT INTO work VALUES (?)", (OLD,))
        db.close()

    def verify(self, *versions):
        assert all(digest(f) == expected for f, expected in self.pins.items())
        assert inventory(self.root / "policies") == self.frozen
        with sqlite3.connect(self.store.as_uri() + "?mode=ro", uri=True) as db:
            assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
            assert list(db.execute("SELECT value FROM work ORDER BY rowid")) == [(v,) for v in versions]
        db.close()
        assert self.note.read_text(encoding="utf-8") == ("work in progress" if NEW not in versions else "new work")

    def edit(self):
        self.note.write_text("new work", encoding="utf-8")
        with sqlite3.connect(self.store) as db:
            db.execute("INSERT INTO work VALUES (?)", (NEW,))
        db.close()
        self.verify(OLD, NEW)

    def standalone(self):
        self.project.mkdir()
        subprocess.run(["git", "init", "-q", self.project], cwd=self.lab, env=self.env, check=True)
        first = self.run(self.root / "Activate.ps1", "-Root", self.project, "-Type", "Project",
                         "-Local", "-ProfileId", "managed-project", "-ActivationId", "example",
                         "-Adapter", "codex,claude", "-Capability", "project-binding,skill-discovery,versioning",
                         "-ExcludedSkill", "claude/void-versioning")
        assert first["status"] == "completed"
        receipt = self.controls / "project-setup.json"
        prior = inventory(receipt)
        original = read(receipt)
        before = {a: inventory(Path(original["adapters"][a]["destinationRoot"])) for a in AGENTS}
        assert self.check("example")["status"] == "working"
        self.keep(self.controls / "activation.json", self.controls.parent / "profile.json",
                  self.root / "registry/activations.json")
        assert original["bindingKind"] == "local" and not Path(original["bindingsPath"]).exists()
        self.verify(OLD)
        print("PASS original standalone uses both prior adapters", flush=True)
        interrupt(self.lab, self.images, OLD, NEW, "gap")
        self.verify(OLD)
        assert inventory(receipt) == prior and self.check("example")["status"] == "working"
        switch(self.lab, self.images, OLD, NEW)
        query = dict(operation="update", id="example", path=str(self.project), apply=False)
        plan = self.setup(**query)
        assert plan["status"] == "review" and plan["canApply"] and plan["token"], plan
        assert (plan["fromVersion"], plan["toVersion"]) == (OLD, NEW)
        assert sorted(plan["agents"]) == sorted(AGENTS)
        assert inventory(receipt) == prior
        apply = query | dict(apply=True, token=plan["token"], additions=[])
        stale = b" " + receipt.read_bytes()
        receipt.write_bytes(stale)
        blocked = self.run(self.packages[NEW] / "Support/setup-backend.ps1",
                           "-RuntimeRoot", self.root, body=apply, code=1)
        assert blocked["status"] == "error" and "changed" in blocked["message"]
        assert receipt.read_bytes() == stale
        receipt.write_bytes(stale[1:])
        result = self.setup(**apply)
        assert result["status"] == "completed", result
        saved = Path(result["previousReceipt"])
        assert inventory(saved) == prior and saved.resolve().is_relative_to(self.controls / "packages")
        after = read(receipt)
        assert after["excludedSkills"] == original["excludedSkills"]
        for agent in AGENTS:
            previous = Path(original["adapters"][agent]["destinationRoot"])
            assert inventory(previous) == before[agent]
            package = Path(after["adapters"][agent]["destinationRoot"])
            assert previous != package and read(package / "void-package.json")["platformVersion"] == NEW
            assert sorted(after["adapters"][agent]["skills"]) == sorted(original["adapters"][agent]["skills"])
        assert self.setup(**query)["status"] == "current"
        assert self.check("example")["status"] == "working"
        self.verify(OLD)
        self.edit()
        print("PASS standalone stale review refused, real Setup update, exclusions and original packages", flush=True)
        relative = receipt.relative_to(self.lab).as_posix()
        destination = self.lab / OLD / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(saved, destination)
        self.images[relative] = {OLD: prior, NEW: inventory(receipt)}
        interrupt(self.lab, self.images, NEW, OLD, "gap")
        self.verify(OLD, NEW)
        assert self.check("example")["status"] == "working"
        switch(self.lab, self.images, NEW, OLD)
        assert inventory(receipt) == prior and self.check("example")["status"] == "working"
        self.verify(OLD, NEW)
        print("PASS standalone offline return preserved committed writes and new work", flush=True)

    def workspace(self):
        helper = HERE / "StableWorkspace.ps1"
        old = self.run(helper, "-Edition", "old")
        assert old["packages"] == 4 and old["version"] == OLD
        assert self.check("alpha")["status"] == "working"
        activation = self.controls / "activation.json"
        before = read(activation)
        original = inventory(self.root / "installations/deployments/old")
        self.keep(self.root / "installations/installation.json",
                  self.root / "registry/bindings/old/bindings.json",
                  self.root / "registry/bindings/old/workplace-bindings.json",
                  *(self.project / member / ".governance/profile.json" for member in ("alpha", "beta")))
        index = self.root / "registry/activations.json"
        starting_index = digest(index)
        self.verify(OLD)
        print("PASS workspace with two repositories and four previous adapters", flush=True)

        # Prepare on a blank, inactive runtime at the same absolute lab path.
        # The first runtime stays intact. Only new, separately named bindings
        # and packages are admitted beside the existing selection.
        stable = self.lab / NEW / "runtime"
        parked = self.lab / "offline"
        move(self.lab, self.root, parked)
        move(self.lab, stable, self.root)
        candidate = self.run(helper, "-Edition", "next")
        assert candidate["packages"] == 4 and candidate["version"] == NEW
        for area in ("registry/bindings/next", "installations/deployments/next"):
            move(self.lab, self.root / area, parked / area)
        move(self.lab, self.root, stable)
        move(self.lab, parked, self.root)
        assert digest(index) == starting_index and read(activation) == before
        self.verify(OLD)
        switch(self.lab, self.images, OLD, NEW)
        status = self.run(self.root / "operations/installation.ps1")
        assert status["status"] == "inspection_only" and status["verifiedManifests"] == 4
        report = self.check("alpha", 10)
        assert report["checks"]["packages"]["detail"]["files"] == old["files"]
        assert report["checks"]["skills"]["status"] == "older_adapters_not_executed"
        policy = dict(operation="policy", id="beta", path=str(self.project / "beta"))
        blocked = self.run(self.packages[NEW] / "Support/setup-backend.ps1", "-RuntimeRoot", self.root,
                           body=policy | dict(apply=True, token="invalid", rules=[]), code=1)
        assert "inspection only" in blocked["message"]
        assert digest(index) == starting_index and read(activation) == before
        switch(self.lab, self.images, NEW, OLD)
        print("PASS real 1.0 reader refused writes to the 0.17 selection", flush=True)

        for relative in ("example/.governance/workplaces/group/workplace.json",
                         "example/.governance/state/activation.json"):
            self.pin(relative)
        # Changing even one byte invalidates the complete plan before placement.
        staged = self.lab / NEW / activation.relative_to(self.lab)
        intended = staged.read_bytes()
        staged.write_bytes(intended + b" ")
        try:
            switch(self.lab, self.images, OLD, NEW)
        except AssertionError as exc:
            assert "activation.json" in str(exc)
        else:
            raise AssertionError("Admitted a changed selection")
        assert read(activation) == before and digest(index) == starting_index
        staged.write_bytes(intended)
        interrupt(self.lab, self.images, OLD, NEW, "selection")
        assert self.check("beta")["status"] == "working"
        self.verify(OLD)
        switch(self.lab, self.images, OLD, NEW)
        current = read(activation)
        assert current["platformVersion"] == NEW and current["workplaceRevision"] == "2"
        assert current["packages"] != before["packages"]
        for identity in ("alpha", "beta"):
            assert self.check(identity)["status"] == "working"
        for root in current["packages"]:
            package = Path(root)
            installed = read(package / "void-package.json")
            assert installed["platformVersion"] == NEW
            assert not {"worktree-closure", "workspace-deployment"} & {x["id"] for x in installed["capabilities"]}
            catalog = self.run(package / "project-binding/vaw.ps1", "skills", "list", "-RepositoryPath",
                               self.project / installed["profileId"], "-Json")
            assert catalog["complete"] and catalog["profileId"] == installed["profileId"]
        view = self.setup(**policy)
        assert "protectRemoval" in view["inherited"] and not view["own"]
        changed = self.setup(**policy, apply=True, token=view["token"], rules=["blockClaude"])
        assert "blockClaude" in changed["own"] and "protectRemoval" in changed["inherited"]
        latest_index = digest(index)
        assert latest_index != starting_index
        self.edit()
        print("PASS four candidate catalogs, inherited policy and durable 1.0 write", flush=True)
        interrupt(self.lab, self.images, NEW, OLD, "selection")
        assert read(activation) == current and digest(index) == latest_index
        self.verify(OLD, NEW)
        switch(self.lab, self.images, NEW, OLD)
        assert read(activation) == before and digest(index) == latest_index
        assert inventory(self.root / "installations/deployments/old") == original
        assert self.check("alpha")["status"] == "working"
        returned = self.setup(**policy)
        assert "blockClaude" in returned["own"] and "protectRemoval" in returned["inherited"]
        assert "blockClaude" not in self.setup(operation="policy", id="alpha", path=str(self.project / "alpha"))["effective"]
        self.verify(OLD, NEW)
        print("PASS 0.17 reader preserved 1.0 policy, work, data and original package inventory", flush=True)


if __name__ == "__main__":
    if os.name != "nt" or not __debug__:
        raise SystemExit("Use Windows with Python assertions enabled.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--only", choices=["standalone", "workspace"])
    args = parser.parse_args()
    pair = {OLD: args.previous.resolve(strict=True), NEW: args.candidate.resolve(strict=True)}
    for kind in [args.only] if args.only else ["standalone", "workspace"]:
        with tempfile.TemporaryDirectory(prefix="vaw-upgrade-") as temp:
            exercise = Lab(Path(temp), pair)
            getattr(exercise, kind)()
