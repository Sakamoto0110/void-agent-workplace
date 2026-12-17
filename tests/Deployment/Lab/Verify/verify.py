"""Independent read-only observations for the local physical deployment rehearsal.


Execute trusted source with python -I -S -B. No imports from the lab. Never
start a consumer, build, Git hook or provider from this verifier. Output JSON on
stdout. The host, outside the child write boundary, preserves this evidence.
"""
import argparse
from collections import Counter
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
from xml.etree import ElementTree
import zipfile


LAB = Path.home() / "VAW-Deployment-Lab"
GIT = Path(os.environ["ProgramFiles"]) / "Git/cmd/git.exe"


def require(ok, message):
    if not ok:
        raise ValueError(str(message))


def exact(left, right, context):
    require(left == right, f"{context} differs")


def safe(path):
    path = Path(path)
    require(path.is_relative_to(LAB) and ".." not in path.parts and
            all(not any(c in p for c in (":", "*", "?", "\x00")) and
                p == p.rstrip(" .") for p in path.relative_to(LAB).parts), "Unsafe lab path")
    for parent in (*reversed(path.parents), path):
        require(not parent.lstat().st_file_attributes &
                stat.FILE_ATTRIBUTE_REPARSE_POINT, f"Linked path {parent}")
    return path


def sha(path):
    with safe(path).open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def wire(value):
    # Identities of snapshots, package file lists and record addresses use only
    # ASCII paths, Git ids, hashes and labels. Journal hashes use the exact bytes.
    text = json.dumps(value, ensure_ascii=True, separators=(",", ":")).replace('\\"', '\\u0022')
    for char in "<>&'+":
        text = text.replace(char, "\\u%04X" % ord(char))
    return hashlib.sha256(text.encode("ascii")).hexdigest()


def unique(entries):
    result = dict(entries)
    require(len(entries) == len(result), "Duplicate key")
    return result


def read(path):
    return json.loads(safe(path).read_bytes(), object_pairs_hook=unique)


def one(items):
    value, = items
    return value


def git(directory, *args):
    env = {k: os.environ[k] for k in ("SYSTEMROOT", "WINDIR", "COMSPEC", "PATHEXT") if k in os.environ}
    env.update(PATH=os.pathsep.join([str(GIT.parent), os.environ["SYSTEMROOT"] + r"\System32"]),
               GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="NUL", GIT_TERMINAL_PROMPT="0",
               GIT_NO_LAZY_FETCH="1", GIT_OPTIONAL_LOCKS="0", GIT_LFS_SKIP_SMUDGE="1",
               GIT_ATTR_NOSYSTEM="1", GIT_NO_REPLACE_OBJECTS="1", LC_ALL="C")
    command = [str(GIT), "--no-optional-locks", "--no-lazy-fetch", "-c", "core.hooksPath=NUL",
               "-c", "core.fsmonitor=false", "-c", "core.autocrlf=false", "-c",
               "submodule.recurse=false", "-c", "protocol.allow=never", *args]
    return subprocess.check_output(command, cwd=safe(directory), env=env,
                                   timeout=180).decode("utf-8").rstrip("\n")


def check_repo(repo, bare=False):
    data = safe(repo if bare else repo / ".git")
    require(data.is_dir(), "Unexpected git file")
    config = safe(data / "config").read_text(encoding="utf-8")
    require(not re.search(r"(?im)^\s*\[(filter|include|includeif|diff|credential|alias)\b", config),
            f"Untrusted Git configuration at {repo}")
    for item in ("objects/info/alternates", "objects/info/http-alternates", "commondir", "info/grafts"):
        require(not os.path.lexists(data / item), "External object/reference source")
    for item in ("objects", "refs", "HEAD"):
        safe(data / item)


def checkout(repo, expected):
    check_repo(repo)
    dirty = git(repo, "status", "--porcelain=v1", "-z", "--untracked-files=all",
                "--no-renames", "--ignore-submodules=all", "--", ".", ":(exclude).governance")
    pending = {}
    for row in filter(None, dirty.split("\0")):
        path = repo / row[3:]
        require(path.is_relative_to(repo) and ".." not in path.parts, "Unexpected pending file")
        pending[row] = sha(path) if path.is_file() else "absent"
    actual = dict(head=git(repo, "rev-parse", "HEAD"),
                  refs=git(repo, "for-each-ref", "--format=%(refname) %(objectname)").splitlines(),
                  worktrees=git(repo, "worktree", "list", "--porcelain").splitlines(),
                  index=hashlib.sha256(git(repo, "ls-files", "--stage", "-z").encode()).hexdigest(),
                  pending=pending)
    for field in actual:
        exact(actual[field], expected[field], f"{repo.name} checkout {field}")
    return actual


def commit(repo, oid, expected_tree=None):
    require(re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})", oid), "Malformed object id")
    obj = git(repo, "cat-file", "commit", oid)
    tree = obj.splitlines()[0].removeprefix("tree ")
    if expected_tree:
        exact(tree, expected_tree, f"Git tree for {oid}")
    return tree


def endpoint(remote, branch):
    require(re.fullmatch("[a-z0-9/-]+", branch), "Unexpected branch")
    return git(remote, "rev-parse", "--verify", f"refs/heads/{branch}")


def pin(base, item):
    path = safe(base / item["path"])
    require(path.is_relative_to(base), "Pin outside its root")
    exact(path.stat().st_size, item.get("length", item.get("size")), f"Length {path.name}")
    exact(sha(path), item["sha256"].lower(), f"SHA-256 {path.name}")
    return path


def as_slot(file):
    return "V:\\" + str(file.relative_to(LAB))


def local_path(value):
    name = Path(value)
    if name.drive.upper() == "V:":
        name = LAB / name.relative_to("V:\\")
    return safe(name)


def timestamp(value):
    return datetime.datetime.fromisoformat(value)


def elapsed(start, stop):
    return round((timestamp(stop) - timestamp(start)).total_seconds(), 6)


class Inspection:
    def __init__(self, scope, session, expected):
        self.solo = scope == "StandaloneProject"
        self.session, self.expected = session, expected
        require(re.fullmatch("[a-z][a-z0-9-]{0,30}", session), "Invalid rehearsal")
        self.root = safe(LAB / scope / ".governance/state/rehearsal" / session)
        self.policy, self.request = self.get("policy.json"), self.get("request.json")
        self.scope = "project" if self.solo else "pixie-deployment-lab"
        self.key = f"{session}-1"
        self.reference = self.get("verifier/reference.json")
        self.checkout_ref = read(LAB / "Evidence/checkout-reference.json")
        self.report = {"session": session, "scope": scope, "expected": expected,
                       "checkoutReference": sha(LAB / "Evidence/checkout-reference.json"),
                       "sentinelCoverage": "post-run observation" if session == "solo02" else "pre-run reference"}
        self.artifacts = {}
        self.members = {m["id"]: m for m in self.policy["members"]}
        self.names = ({"project": "StandaloneProject"} if self.solo else
                      {k: "Pixie" + k.capitalize() for k in ("engine", "lib", "inspector", "editor")})
        exact(set(self.members), set(self.names), "Membership")
        exact(self.request["key"], self.key, "Attempt")
        exact(self.policy["scope"], self.scope, "Scope")
        exact(self.request["policyHash"], sha(self.root / "policy.json"), "Policy")
        exact(self.request["previousSnapshot"], wire(self.reference["snapshot"]), "Previous snapshot")
        exact(self.reference["generation"], 1, "Initial generation")
        exact(self.get("baseline/prior-approval.json"), self.request["previousSnapshot"], "Prior approval")
        qualification = LAB / ("Recovery/standalone-build/qualification.json" if self.solo
                               else "Evidence/inside/pixie/q01/qualification.json")
        self.manifest = read(qualification)
        for recipe in self.policy["recipes"]:
            path = safe(self.root / recipe["path"])
            tools = "PixieRecipe" if path.name in ("Probe.cs", "qualify.py") else "Baseline"
            source = qualification if path.name == "qualification.json" else LAB / "BuildInputs" / tools / path.name
            exact(sha(path), recipe["sha256"], "Recipe pin")
            if session == "solo02" and path.name == "Native.ps1" and sha(source) != sha(path):
                self.report["historicalRecipe"] = dict(file=path.name, recorded=sha(path), current=sha(source))
            else:
                exact(sha(source), sha(path), f"Source recipe {path.name}")
        self.report["qualification"] = sha(qualification)

    def get(self, name):
        return read(self.root / name)

    def history(self):
        address = "workspace/.governance/state/deployments/" + self.key
        files = sorted(safe(self.root / address / "events").glob("*.json"))
        require(files, "Missing history")
        previous, events, confirmed = "", [], set()
        for index, file in enumerate(files, 1):
            exact(file.name, f"{index:08}.json", "Event filename")
            event = read(file)
            exact((event["sequence"], event["previous"]), (index, previous), "History continuity")
            state = event.pop("data")
            exact(state["policy"], self.policy, "Recorded policy")
            exact(state["request"], self.request, "Recorded request")
            exact(state["prior"], self.reference, "Recorded reference")
            if event["event"].startswith("confirmed/"):
                require(event["event"] not in confirmed, "Duplicate confirmation")
                confirmed.add(event["event"])
            events.append(event)
            previous = sha(file)
        mark = "Recovery/deployment/watermarks/" + wire(address) + ".json"
        exact(self.get(mark), {"sequence": len(files), "hash": previous}, "Durable watermark")
        exact(self.get("Recovery/deployment/reservations/" + wire(address) + ".json")["keys"], [], "Resource release")
        exact(state["status"], self.expected, "Final coordinator status")
        exact(state["intent"], None, "Outstanding intent")
        self.state, self.events = state, events
        self.report["history"] = dict(records=len(events), digest=previous, retries=state["retries"],
                                      confirmed=len(confirmed), final=state["status"])

    def project(self, project, name):
        member = self.members[project]
        source = one(s for s in self.request["sources"] if s["id"] == project)
        repo = safe(LAB / ("StandaloneProject" if self.solo else "PixieEngineWorkspace/" + name))
        remote = safe(LAB / f"GitRemotes/{name}.git")
        check_repo(remote, True)
        local = checkout(repo, self.checkout_ref[name])
        base = endpoint(remote, "main")
        exact(base, source["base"], f"{name} prior main")
        exact(base, endpoint(repo, "main"), f"{name} prior main source branch")
        if not self.solo:
            exact(base, read(LAB / "Evidence/copies.json")[name]["commit"], f"{name} original checkout pin")
        exact(endpoint(repo, member["sourceBranch"]), source["head"], f"{name} candidate")
        branch = "base/" + self.session
        tip = endpoint(remote, branch)
        plan = self.state["plans"][project]
        exact((plan["baseSha"], plan["sourceSha"], plan["baseBranch"]),
              (base, source["head"], branch), "Planned references")
        base_tree = commit(remote, base)
        commit(repo, source["head"], plan["treeSha"])
        tip_tree = commit(remote, tip)
        recovery = self.expected == "ROLLED_BACK"
        exact(tip_tree, base_tree if recovery else plan["treeSha"], "Destination tree")
        observed = dict(project=project, name=name, local=local, remote=branch, base=base, tip=tip,
                        source=source["head"], tree=tip_tree, priorTree=base_tree)
        stable_release = self.reference["snapshot"]["packages"][project]
        observed["priorRelease"] = dict(commit=stable_release["commit"], tree=stable_release["tree"],
                                        sameAsStartingBranch=stable_release["commit"] == base)
        if source["head"] != base:
            exact(endpoint(remote, "candidate/" + self.session), source["head"], "Remote candidate")
            prs = list(safe(self.root / "host" / project).glob("*.pr.json"))
            pr = read(one(prs))
            exact((pr["head"], pr["base"]), (source["head"], base), "PR identities")
            exact(pr, self.state["pulls"][project], "PR history")
            observed["pull"] = pr["number"]
        if source["head"] != base and tip != base:
            integrated = plan["integratedSha"]
            commit(remote, integrated, plan["treeSha"])
            for oid, parents in zip(plan["integratedCommits"], plan["integratedParents"], strict=True):
                commit(remote, oid)
                exact(git(remote, "rev-list", "--parents", "-n1", oid).split()[1:], parents, "Merge history")
            if recovery:
                exact(tip, self.state["reversions"][project], "Reversion identity")
                exact(git(remote, "rev-list", "--parents", "-n1", tip).split(), [tip, integrated], "Reversion parent")
            else:
                exact(tip, integrated, "Integration identity")
            observed["integrated"] = integrated
        elif source["head"] == base:
            exact(tip, base, "No-op source was changed")
        checks = []
        for run_key, items in self.state["checks"].items():
            stage, item_id, retry = run_key.split("/")
            if item_id != project:
                continue
            for item in items:
                path = f"host/{project}/runs/{item['run']}-{item['attempt']}.json"
                exact(item["evidence"], path, "CI evidence path")
                exact(self.get(path), item, "Hosted CI result")
                head = source["head"] if stage == "pre" else plan["integratedSha"]
                exact((item["head"], item["base"], item["state"]), (head, base, "success"), "CI verdict")
                exact({key: item[key] for key in ("publisher", "workflow", "name")}, one(member["checks"]), "CI publisher")
                checks.append(path)
        require(set(checks) == {str(p.relative_to(self.root)).replace("\\", "/")
                                for p in (self.root / "host" / project / "runs").glob("*.json")}, "Unexpected CI run")
        observed["ci"] = sorted(set(checks))
        return observed

    def packages(self):
        phases = {"stable": self.reference["snapshot"]["packages"],
                  "candidate": self.state["candidates"], "integrated": self.state["integrated"]}
        verified = {}
        for phase, items in phases.items():
            verified[phase] = {}
            if not items:
                continue
            label = "A" if phase == "stable" else "B"
            rebuilt = not self.solo and phase == "integrated" and self.session == "full01"
            manifest = read(LAB / "Evidence/inside/pixie/i01/qualification.json") if rebuilt else self.manifest
            data = manifest["generations"][label]
            by_name = {p["id"]: p for p in data["projects"]}
            exact(set(by_name), set(self.names.values()), "Qualification members")
            for project, package in items.items():
                name = self.names[project]
                proof = by_name[name]
                build = one(package["builds"])
                receipt_file = pin(self.root, build["evidence"])
                receipt = read(receipt_file)
                exact(read(pin(LAB, receipt["manifest"])), manifest, "Build manifest")
                exact(receipt["label"], label, "Build generation")
                exact(receipt["source"], proof["commit"], "Qualified source")
                exact(package["tree"], proof["tree"], f"{name} contract tree")
                exact((receipt["tree"], receipt["commit"]), (package["tree"], package["commit"]), "Proof binding")
                exact((build["sourceSha"], build["tree"]), (package["commit"], package["tree"]), "Build identity")
                if phase != "integrated" or rebuilt:
                    exact(package["commit"], proof["commit"], "Source revision")
                if phase == "integrated":
                    exact(package["commit"], self.state["plans"][project]["integratedSha"], "Release revision")
                if not self.solo:
                    exact(json.loads(build["abi"]), data["sdk"], "SDK qualification")
                member = self.members[project]
                commit(safe(LAB / (member["remote"] if rebuilt else member["repository"])), proof["commit"], proof["tree"])
                dependencies = [self.names[d] for d in member["dependsOn"]]
                exact(sorted(proof["requires"]), sorted(dependencies), "Product dependencies")
                consumed = {c["sha256"] for c in proof["consumed"]}
                available = [{c["sha256"] for c in by_name[d]["artifacts"]} for d in dependencies]
                require(all(consumed & parent for parent in available) and
                        consumed <= set().union(*available), f"Mixed provider for {name}")
                for group, key in (("artifacts", "pins"), ("consumed", "consumed"), ("tests", "tests")):
                    pins = proof[group]
                    require(group == "consumed" or pins, "Missing build inputs")
                    for item in pins:
                        pin(LAB, item)
                    exact(sorted((a["path"].replace("\\", "/"), a["size"], a["sha256"].lower()) for a in pins),
                          sorted((a["path"], a["length"], a["sha256"]) for a in receipt[key]), f"{group} binding")
                entry = one(build["artifacts"])
                archive = pin(self.root, entry)
                with zipfile.ZipFile(archive) as zip_file:
                    names = [a["path"] for a in receipt["pins"]]
                    exact(sorted(zip_file.namelist()), sorted(set(names)), "Archive inventory")
                    for claim in receipt["pins"]:
                        exact(zip_file.getinfo(claim["path"]).file_size, claim["length"], "Archived length")
                        with zip_file.open(claim["path"]) as stream:
                            exact(hashlib.file_digest(stream, "sha256").hexdigest(), claim["sha256"], "Archived data")
                digest = wire([dict(name=archive.name, sha256=entry["sha256"], length=entry["length"])])
                verified[phase][project] = dict(file=entry["path"], sha256=entry["sha256"], digest=digest,
                                                commit=package["commit"], tree=package["tree"], tests=len(proof["tests"]),
                                                files=len(receipt["pins"]), consumed=build["consumed"])
            for project, info in verified[phase].items():
                expected = {d: verified[phase][d]["digest"] for d in self.members[project]["dependsOn"]}
                exact(info["consumed"], expected, "Physical dependency digests")
                exact(self.get(f"proofs/{phase}/{project}.json")["deps"], expected, "Proof dependency digests")
        self.artifacts = verified
        self.report["packages"] = verified

    def releases(self):
        releases = {}
        for project in self.members:
            folder = safe(self.root / "registry" / project)
            current = self.get(f"registry/{project}/current.json")
            observed = {}
            for directory in sorted(folder.iterdir()):
                if not safe(directory).is_dir():
                    continue
                version = directory.name
                require(version in ("1.0.0", "2.0.0"), "Duplicate or unrelated release")
                proof = self.artifacts["stable" if version == "1.0.0" else "integrated"][project]
                release = read(directory / "release.json")
                withdrawn = version == "2.0.0" and self.expected == "ROLLED_BACK"
                expected = "withdrawn" if withdrawn else "published"
                exact((release["target"], release["digest"], release["version"], release["visibility"]),
                      (proof["commit"], proof["digest"], version, expected), "Release identity or visibility")
                exact(release["tag"], "v" + version, "Release tag")
                exact(read(directory / "staged.json"), proof["digest"], "Staged digest")
                if withdrawn:
                    exact(read(directory / "withdrawn.json"), proof["digest"], "Compensation")
                exact(release["assets"], {project + ".zip": proof["sha256"]}, "Published inventory")
                exact(sha(one(directory.glob("*.zip"))), proof["sha256"], "Release bytes")
                observed[version] = release
            exact(self.get(f"registry/{project}/prior.json"), observed["1.0.0"], "Prior release")
            exact(current, observed["1.0.0" if self.expected == "ROLLED_BACK" else "2.0.0"], "Selected release")
            releases[project] = observed
        self.report["releases"] = releases

    def native(self):
        current = self.get("baseline/current.json")
        exact(self.get("baseline/blocked.json"), False, "Consumer barrier")
        generation = current["generation"]
        identity = wire(current["snapshot"])
        initial = self.request["previousSnapshot"]
        exact(identity == initial, self.expected == "ROLLED_BACK", "Final snapshot")
        if self.expected == "ROLLED_BACK":
            exact(current["snapshot"], self.reference["snapshot"], "Restored prior snapshot")
        paths = sorted(safe(self.root / "native/store/activations").glob("*.json"))
        acts = [read(p)["payload"] for p in paths]
        exact(sorted(a["generation"] for a in acts), list(range(1, generation + 1)), "Activation history")
        require(generation <= 3, "Duplicate activation")
        exact(self.get("native/store/current.json")["payload"],
              one(a for a in acts if a["generation"] == generation), "Native current")
        ready = self.get("native/ready.json")
        for key in ("policy", "locations", "plan"):
            exact(sha(self.root / "native" / (key + ".json")), ready[key].lower(), "Native baseline pin")
        records = []
        for act in sorted(acts, key=lambda value: value["generation"]):
            n = act["generation"]
            label = "b" if n == 2 else "a"
            selection = self.get(f"native/pending-{n}.json")
            expected_id = wire(selection["snapshot"])
            exact(act["previousGeneration"], n - 1, "Activation predecessor")
            exact(expected_id == initial, label == "a", "Activation cycle")
            if label == "b":
                exact(self.get(f"approvals/{self.key}.json"), dict(scope=self.scope, attempt=self.key,
                      snapshot=expected_id, policy=self.request["policyHash"], authority="lab-only"), "Approval")
            link = self.get(f"native/link-{label}.json")
            snapshot = act["snapshotId"]
            exact(link, dict(identity=expected_id, snapshotId=snapshot), "Native snapshot linkage")
            exact(act["policyHash"], ready["policy"].lower(), "Activation policy")
            anchor = self.root / "native/store/approvals" / (snapshot + ".json")
            exact((as_slot(anchor), sha(anchor)), (act["approval"]["path"], act["approval"]["sha256"]), "Authority")
            proof = read(anchor)["payload"]
            exact(proof["snapshotId"], snapshot, "Approval target")
            evidence = self.root / f"native/approval-{label}.json"
            exact(sha(evidence), proof["reference"]["sha256"], "Approval pin")
            exact(read(evidence)["identity"], expected_id, "Approval identity")
            package_source = "stable" if label == "a" else "integrated"
            packages = self.artifacts[package_source]
            native = self.get(f"native/store/snapshots/{snapshot}.json")
            exact(native["snapshotId"], snapshot, "Snapshot id")
            exact(set(p["id"] for p in native["artifacts"]), set(self.members), "Native inventory")
            for artifact in native["artifacts"]:
                item = packages[artifact["id"]]
                exact(one(artifact["files"])["sha256"], item["sha256"], "Native artifact digest")
                exact(artifact["source"]["commit"], item["commit"], "Native artifact source")
            request = self.get(f"native/request-{n}.json")
            exact(request["identity"], expected_id, "Native request")
            exact({item["id"]: item["digest"] for item in request["products"]},
                  {k: item["digest"] for k, item in packages.items()}, "Native package selection")
            records.append(dict(generation=n, snapshot=snapshot, identity=expected_id, phase=package_source))
        active = records[-1]
        exact(identity, active["identity"], "Active baseline")
        report = self.get(f"native/verify-{generation}.json")
        exact((report["generation"], report["snapshotId"], report["propagation"], report["status"]),
              (generation, active["snapshot"], "fully-adopted", "active"), "Propagation status")
        clients = {}
        for c in self.policy["consumers"]:
            name = c["id"]
            client = f"native/clients/{name}"
            effective = self.root / client / "output/effective.json"
            value = read(effective)
            native = self.get(client + "/.vaw/baseline.json")
            adoption = self.get(f"native/store/workspaces/{name}/adoption.json")["payload"]
            exact((adoption["status"], adoption["generation"], adoption["snapshotId"]),
                  ("current", generation, active["snapshot"]), "Adoption receipt")
            exact((one(adoption["evidence"])["path"], one(adoption["evidence"])["sha256"]),
                  (as_slot(effective), sha(effective)), "Effective evidence")
            exact(adoption["observation"]["status"], "passed", "Consumer observation")
            exact((native["generation"], native["snapshotId"]), (generation, active["snapshot"]), "Client baseline")
            exact((value["generation"], value["identity"]), (generation, identity), "Client output")
            slots = {}
            for item in value["artifacts"]:
                product = item["id"]
                pkg = self.artifacts[active["phase"]][product]
                file = safe(self.root / pkg["file"])
                exact((item["root"], item["name"], item["sha256"]),
                      (as_slot(file.parent), file.name, sha(file)), "Effective package")
                selected = one(a for a in native["artifacts"] if a["id"] == product)
                exact((selected["root"], one(selected["files"])["sha256"]),
                      (item["root"], item["sha256"]), "Selected output")
                slots[product] = pkg["digest"]
            exact(sorted(slots), sorted(c["products"]), "Consumer input set")
            exact(self.get(f"consumers/{name}.json"), dict(generation=str(generation), **slots), "Provider receipt")
            clients[name] = slots
        propagated = []
        for path in safe(self.root / "native/store/propagation/runs").glob("*/receipt.json"):
            receipt = read(path)
            n = receipt["targetGeneration"]
            exact((receipt["status"],receipt["targetSnapshotId"],receipt["missingConsumers"]),
                  ("completed", records[n-1]["snapshot"], []), "Propagation proof")
            for child in path.parent.glob("workspaces/*/adopt/*/receipt.json"):
                entry = read(child)["payload"]
                digest = one(entry["evidence"])["sha256"]
                exact(sha(child.parent / "evidence" / (digest + ".bin")), digest, "Consumer observation archive")
            propagated.append(n)
        require(generation in propagated, "No current propagation receipt")
        self.report["native"] = dict(history=records, propagated=sorted(propagated), consumers=clients)
        if self.solo:
            probes = Counter()
            for file in safe(self.root / "probes").glob("*.json"):
                data = read(file)
                n = data["generation"]
                require("smoke passed" in data["output"], "Consumer self-test failed")
                exact(data["sha256"], self.artifacts[records[n-1]["phase"]]["project"]["sha256"], "Probe pin")
                probes[n] += 1
            require(probes[generation] > 0, "Missing final self-test")
            self.report["consumerProbes"] = dict(probes)

    @staticmethod
    def sdk_binding(data, label):
        sdk = safe(LAB / data["sdkRoot"])
        editor = safe(LAB / data["editorRoot"])
        exe = safe(LAB / data["consumerExe"])
        observed = read(pin(LAB, data["probes"]["editor"]))
        consumer = read(pin(LAB, data["probes"]["consumer"]))
        sdk_manifest = read(sdk / "sdk.json")
        profile = one(p for p in sdk_manifest["profiles"]
                      if p["profile"] == "authoring" and p["configuration"] == "Release")
        config = safe(sdk / profile["manifest"])
        exact(sha(config), profile["manifestSha256"], "SDK profile pin")
        detail = read(config)
        identity = dict(sdkId=sdk_manifest["sdkId"], sdkBuildId=profile["sdkBuildId"],
                        manifestSha256=sha(sdk / "sdk.json"), abi=detail["cApiVersion"])
        exact(identity, data["sdk"], f"SDK {label}")
        exact(observed["generation"], label, "Editor generation")
        for key in ("sdkId", "sdkBuildId", "manifestSha256"):
            exact(observed[key], identity[key], f"Editor {key}")
        core = sdk / "profiles/authoring/Release/bin/pixie.dll"
        exact(local_path(observed["enginePath"]), core, "Loaded runtime path")
        exact(observed["engineSha256"], sha(core), "Editor DLL")
        for name in ("PixieEditor", "PixieInspector", "PixieInspector.ImGui", "PixieLib"):
            exact(observed["assemblies"][name], sha(editor / (name + ".dll")), f"Loaded {name} assembly")
        managed = {}
        for product in data["projects"]:
            for item in product["artifacts"]:
                if not item["path"].lower().endswith(".nupkg"):
                    continue
                with zipfile.ZipFile(pin(LAB, item)) as package:
                    spec = one(p for p in package.infolist() if p.filename.lower().endswith(".nuspec"))
                    require(spec.file_size < 1024 * 1024, "Oversized package metadata")
                    document = ElementTree.fromstring(package.read(spec))
                    repository = document.find("./{*}metadata/{*}repository")
                    exact(repository.attrib["commit"], product["commit"], "NuGet source revision")
                    for member in package.namelist():
                        name = Path(member).stem
                        if member == f"lib/net10.0/{name}.dll" and name in observed["assemblies"]:
                            require(name not in managed, "Duplicate managed provider")
                            with package.open(member) as stream:
                                managed[name] = hashlib.file_digest(stream, "sha256").hexdigest()
                            exact(managed[name], observed["assemblies"][name], "Assembly / NuGet bytes")
        exact(set(managed), {"PixieLib", "PixieInspector", "PixieInspector.ImGui"}, "Managed provider set")
        if label == "B":
            exact(observed["contract"], "Editor/2:Inspector/2:Lib/2", "Managed generation B contract")
        run = consumer["identity"]
        exact(run["headerSdkId"], identity["sdkId"], "SDK headers")
        exact(run["headerBuildId"], identity["sdkBuildId"], "SDK build")
        exact(run["apiVersion"], identity["abi"], "ABI")
        for key in ("sdkId", "sdkBuildId", "cApiVersion"):
            exact(run["sdk"][key], detail[key], f"Loaded native {key}")
        exact(run["entityLifecycle"], "passed", "SDK entity lifecycle")
        if "native3D" in run:
            exact(run["native3D"], "passed", "Additional native 3D probe")
        exact(local_path(run["runtimePath"]), exe.parent / "pixie.dll", "SDK consumer runtime path")
        exact((consumer["runtime"], consumer["consumer"]), (sha(core), sha(exe)), "SDK binary receipts")
        exact(sha(exe.parent / "pixie.dll"), sha(core), "Consumer runtime")
        for item in sdk_manifest["files"]:
            pin(sdk, item)
        for name, folder in (("PixieEditor", editor), ("PixieEngine", sdk)):
            product = one(p for p in data["projects"] if p["id"] == name)
            path = pin(LAB, one(product["artifacts"]))
            with zipfile.ZipFile(path) as archive:
                require(len(archive.namelist()) == len(set(archive.namelist())), "Duplicate ZIP members")
                for item in archive.infolist():
                    dest = safe(folder / item.filename)
                    require(dest.is_relative_to(folder), "Unexpected archive member")
                    if item.is_dir():
                        continue
                    exact(item.file_size, dest.stat().st_size, "ZIP file size")
                    with archive.open(item) as stream:
                        exact(hashlib.file_digest(stream, "sha256").hexdigest(), sha(dest), f"Unpacked {item.filename}")
        return dict(generation=label, sdk=data["sdk"], editor=observed, consumer=consumer)

    @staticmethod
    def mixed(data, stable, live):
        original = stable["editor"]
        candidate = live["editor"]
        path = pin(LAB, data["negative"])
        negative = read(path)
        require(stable["sdk"]["sdkBuildId"] != live["sdk"]["sdkBuildId"], "Identical SDK fixtures")
        for name in ("PixieInspector", "PixieLib"):
            report = negative[name]
            exact(report["rejected"], "incompatible-managed-contract", "Wrong mixed managed result")
            exact(report["assemblies"], {**candidate["assemblies"], name: original["assemblies"][name]},
                  f"Mixed {name} observation")
            require(name.lower() in report["reason"].lower(), f"No {name} rejection")
        editor = negative["editorSdk"]
        exact((editor["rejected"], editor["observed"], editor["expected"]),
              ("incompatible-sdk", original["manifestSha256"], candidate["manifestSha256"]), "SDK crossover")
        sdk = negative["sdkConsumer"]["identity"]
        exact((sdk["headerBuildId"],sdk["sdk"]["sdkBuildId"],sha(local_path(sdk["runtimePath"]))),
              (candidate["sdkBuildId"], original["sdkBuildId"], original["engineSha256"]), "Stale native provider")
        exact(negative["sdkConsumer"]["admission"], "rejected-header-provider-mismatch", "SDK rejection")
        process = negative["staleProcess"]
        event = process["afterSelectionChange"]
        require(event["stillLoaded"] and event["pid"] > 0 and process["admission"] == "rejected-still-bound-to-B",
                "Missing stale process exclusion")
        exact((event["observed"], event["requested"], event["assemblies"], event["contract"], event["engineSha256"]),
              (candidate["manifestSha256"], original["manifestSha256"], candidate["assemblies"],
               candidate["contract"], candidate["engineSha256"]), "Still-running process")
        altered = negative["sameVersion"]
        correct, other = (pin(LAB, altered[k]) for k in ("actual", "other"))
        require(correct.name == other.name and sha(correct) != sha(other) and
                altered["rejected"] == "restored archive differs", "No same-version substitution detection")
        return dict(sha256=sha(path), cases=sorted(negative))

    def pixie_qualification(self):
        snapshot = read(pin(LAB, self.manifest["stableSnapshot"]))
        exact(snapshot["snapshotId"], self.manifest["stableSnapshotId"], "Approved Pixie reference")
        stable_files = 0
        for artifact in snapshot["artifacts"]:
            for entry in artifact["files"]:
                pin(LAB / "BuildInputs/Stable" / artifact["id"], entry)
                stable_files += 1
        for name in ("source", "stableSource", "sourceAudit", "hiddenScene", "tools", "commands"):
            pin(LAB, self.manifest[name])
        for item in self.manifest["recipe"]:
            pin(LAB, item)
        require(read(pin(LAB, self.manifest["hiddenScene"]))["passed"] > 0, "No hidden scene tests")
        original = self.sdk_binding(self.manifest["generations"]["A"], "A")
        candidate = self.sdk_binding(self.manifest["generations"]["B"], "B")
        negatives = self.mixed(self.manifest, original, candidate)
        self.report["pixie"] = dict(stableFiles=stable_files, stableSnapshot=snapshot["snapshotId"],
                                     mixed=negatives, prior=original["sdk"], candidate=candidate["sdk"],
                                     editorContract=candidate["editor"]["contract"])
        return original, candidate

    def pixie(self):
        original, candidate = self.pixie_qualification()
        if self.session == "full01":
            integrated = read(LAB / "Evidence/inside/pixie/i01/qualification.json")
            active = self.sdk_binding(integrated["generations"]["B"], "B")
            self.report["integratedNegative"] = self.mixed(integrated, original, active)
        else:
            active = candidate
        probes = Counter()
        generations = self.report["native"]["history"]
        for file in safe(self.root / "probes").glob("*.json"):
            probe = read(file)
            number = probe["generation"]
            expected = original if generations[number - 1]["phase"] == "stable" else active
            exact(probe["observed"], expected, f"Fresh process generation {number}")
            probes[number] += 1
        require(probes[1] and probes[len(generations)], "No fresh consumer evidence for initial or active selection")
        self.report["consumerProbes"] = dict(probes)
        self.report["pixie"]["integrated"] = active["sdk"]

    def observed_cuts(self, filename):
        require(self.session == "mixed01" and re.fullmatch(r"mixed01-cuts-[a-f0-9]{32}\.jsonl", filename),
                "Expected a host-owned mixed01 observation file")
        path = safe(LAB / "Evidence/containment" / filename)
        cuts = [json.loads(line, object_pairs_hook=unique) for line in path.read_bytes().splitlines()]
        order = ["engine", "lib", "inspector", "editor"]
        labels = ["after/merge/inspector", *["published/" + p for p in order], "adopted/inspector",
                  "after/recover/git/editor"]
        exact([row["marker"]["label"] for row in cuts], labels, "Observed interruption order")
        exact([row["label"] for row in self.report["measurement"]["interruptions"]], labels, "Durable interruptions")
        final = {row["project"]: row for row in self.report["repositories"]}
        records = self.report["native"]["history"]
        proof = []
        for index, row in enumerate(cuts):
            label = labels[index]
            require(row["observed"], f"Missing destination observation for {label}")
            record = self.get("interruptions/" + wire(label) + ".json")
            exact(row["marker"], record, "Interrupted process marker")
            event = int(row["event"])
            require(1 <= event < len(self.events), "Unexpected cut sequence")
            exact(row["digest"], self.events[event]["previous"], "Interrupted journal digest")
            require(timestamp(record["at"]) <= timestamp(row["at"]) <= timestamp(self.events[event]["at"]),
                    "Observation outside the stopped interval")
            gated = label in ("adopted/inspector", "after/recover/git/editor")
            gen = 2 if gated else 1
            exact((row["barrierClosed"], row["generation"], row["snapshot"]),
                  (gated, gen, records[gen - 1]["snapshot"]), "Interrupted barrier and selection")
            clients = {k: v["generation"] for k, v in row["clients"].items()}
            expected = {name: gen if name != "editor" else 1 for name in [*order, "sdk"]}
            exact(clients, expected, "Observed partial adoption")
            for name, result in row["clients"].items():
                exact(result["identity"], records[expected[name] - 1]["identity"], "Consumer snapshot")
            published = order[:min(index, 4)] if index != 6 else order[:3]
            for project in order:
                repo = final[project]
                target = self.state["plans"][project]["integratedSha"]
                if project == "editor" and index in (0, 6):
                    target = repo["base" if index == 0 else "tip"]
                exact(row["tip"][project], target, f"Observed {project} branch at {label}")
                version = "2.0.0" if project in published else "1.0.0"
                expected_release = self.report["releases"][project][version]
                exact(row["releases"][project], {**expected_release, "visibility": "published"},
                      f"Observed {project} release at {label}")
            proof.append(dict(label=label, readsAfterSeconds=elapsed(record["at"], row["at"]),
                              barrierClosed=gated, activeGeneration=gen, clients=clients,
                              publishedB=published, interruptedEvent=event))
        self.report["destinationObservations"] = dict(file=filename, digest=sha(path), cuts=proof)

    def measure(self, repeated):
        observations = sorted([read(p) for p in safe(self.root / "observations").glob("*.json")],
                              key=lambda r: timestamp(r["at"]))
        final = [r for r in observations if r["status"] == self.expected]
        require(len(final) >= (2 if repeated else 1), "Missing terminal observation or replay")
        for result in final:
            last = self.report["native"]["history"][-1]
            exact((result["generation"], result["identity"], result["closed"], result["intent"]),
                  (last["generation"], last["identity"], False, None), "Terminal result")
        clocks = [timestamp(e["at"]) for e in self.events]
        exact(clocks, sorted(clocks), "Monotonic observed wall time")
        require(clocks[-1] <= timestamp(final[0]["at"]), "Replay appended another transition")
        markers = [read(p) for p in (self.root / "interruptions").glob("*.json")]
        cuts = []
        for marker in sorted(markers, key=lambda value: timestamp(value["at"])):
            next_event = next(e for e in self.events if timestamp(e["at"]) > timestamp(marker["at"]))
            cuts.append(dict(label=marker["label"], at=marker["at"], nextEvent=next_event["event"],
                             untilNextJournalEntrySeconds=elapsed(marker["at"], next_event["at"]),
                             untilTerminalSeconds=elapsed(marker["at"], self.events[-1]["at"])))
        start = recovery = None
        closed = []
        for event in self.events:
            code = event["event"]
            if code in ("intent/promote/close", "intent/recover/close"):
                start = start or event["at"]
            if code in ("confirmed/promote/open", "confirmed/recover/open"):
                require(start, "Unmatched reopening")
                closed.append(elapsed(start, event["at"]))
                start = None
            if code == "ROLLING_BACK":
                recovery = recovery or event["at"]
        require(start is None, "No durable reopen")
        usage = Counter()
        for base, dirs, files in os.walk(self.root):
            safe(base)
            for directory in dirs:
                safe(Path(base) / directory)
            for name in files:
                file = safe(Path(base) / name)
                usage[file.relative_to(self.root).parts[0]] += file.stat().st_size
        self.report["measurement"] = dict(interruptions=cuts, terminalObservations=len(final),
            replayObserved=len(final) > 1, logicalBytes=sum(usage.values()), logicalBySubtree=dict(usage),
            totalJournalSeconds=elapsed(self.events[0]["at"], self.events[-1]["at"]),
            recoverySeconds=elapsed(recovery, self.events[-1]["at"]) if recovery else None,
            barrierWindowsUpperBoundSeconds=closed,
            clockBasis="UTC markers to next durable journal entry. Includes process restart and operator delay.",
            sizeBasis="Logical file lengths for the retained rehearsal, not allocated bytes or shared external inputs.")

    def verify(self, repeated, cuts=None):
        self.history()
        self.packages()
        self.releases()
        self.native()
        self.report["repositories"] = [self.project(k, v) for k, v in self.names.items()]
        self.measure(repeated)
        if cuts:
            self.observed_cuts(cuts)
        if not self.solo:
            self.pixie()
        self.report["result"] = "passed"
        return self.report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scope", choices=["StandaloneProject", "PixieEngineWorkspace"])
    parser.add_argument("session")
    parser.add_argument("--expected", choices=["COMPLETED", "ROLLED_BACK"], default="ROLLED_BACK")
    parser.add_argument("--cuts", help="Host-side JSONL file name from the mixed01 observer")
    parser.add_argument("--repeated", action="store_true", help="Require multiple observations and no repeated effect.")
    args = parser.parse_args()
    result = Inspection(args.scope, args.session, args.expected).verify(args.repeated, args.cuts)
    print(json.dumps(result, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
