"""Read-only source inventory and isolated, local-only Git materialization for the Pixie rehearsal."""
import argparse
import hashlib
import json
import os
import shutil
import stat
import subprocess
from pathlib import Path

MEMBERS = ("PixieEngine", "PixieEditor", "PixieInspector", "PixieLib")


def require(ok, message):
    if not ok:
        raise ValueError(str(message))


def plain(path):
    require(path.is_absolute() and ".." not in path.parts, path)
    for p in [path, *path.parents]:
        if os.path.lexists(p):
            require(not p.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT, p)
    return path


def sha(path):
    with plain(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def read(path):
    return json.loads(plain(path).read_bytes())


def git(root, *args):
    env = {k: v for k, v in os.environ.items()
           if k.upper() in {"SYSTEMROOT", "WINDIR", "PATH", "COMSPEC", "PATHEXT", "TEMP", "TMP"}}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="NUL",
               GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0", GIT_NO_LAZY_FETCH="1",
               GIT_OPTIONAL_LOCKS="0", GIT_LFS_SKIP_SMUDGE="1", GIT_ATTR_NOSYSTEM="1",
               LC_ALL="C")
    cmd = ["git", "--no-optional-locks", "-c", "core.hooksPath=NUL", "-c",
           "core.fsmonitor=false", "-c", "core.autocrlf=false", "-c", "submodule.recurse=false",
           "-c", "protocol.allow=never", "-c", "protocol.file.allow=always", *args]
    return subprocess.check_output(cmd, cwd=plain(root), env=env, timeout=240).decode("utf-8").rstrip("\n")


def inventory(vaw, workspace):
    repos = {}
    for repo in (vaw, *(workspace / name for name in MEMBERS)):
        plain(repo / ".git")
        require((repo / ".git").is_dir(), repo)
        dirty = git(repo, "status", "--porcelain=v1", "-z", "--untracked-files=all",
                    "--no-renames", "--ignore-submodules=all")
        pending = {}
        for row in dirty.split("\0"):
            if not row:
                continue
            path = repo / row[3:]
            require(path.is_relative_to(repo), path)
            plain(path)
            pending[row] = sha(path) if path.is_file() else "absent"
        repos[repo.name] = dict(head=git(repo, "rev-parse", "HEAD"),
                                refs=git(repo, "for-each-ref", "--format=%(refname) %(objectname)").splitlines(),
                                worktrees=git(repo, "worktree", "list", "--porcelain").splitlines(),
                                index=hashlib.sha256(git(repo, "ls-files", "--stage", "-z").encode()).hexdigest(),
                                pending=pending)
    config = {}
    links = {}
    def pin(path):
        config[str(path)] = sha(path)
    for marker in ("worktree-closure", "workspace-deployment", "worktree-closure-legacy-acls.json"):
        pin(vaw / "policies/frozen-capabilities" / marker)
    registry = vaw / "registry/activations.json"
    pin(registry)
    for scope, entry in read(registry)["activations"].items():
        if scope == "dungeon":
            continue
        activation = Path(entry["activationPath"])
        pin(activation)
        gov = activation.parents[1]
        for p in (vaw / "profiles" / scope / "profile.json", gov / "profile.json",
                  gov / "state/project-setup.json", gov / "state/baseline/store/current.json",
                  gov / "state/baseline/locations.json", gov / "vaw/baseline/policy.json"):
            if p.exists():
                pin(p)
        selected = read(activation)
        if selected.get("packageInventoryPath"):
            inv = Path(selected["packageInventoryPath"])
            pin(inv)
            require(config[str(inv)] == selected["packageInventorySha256"], inv)
            for file, expected in read(inv)["files"].items():
                pin(Path(file))
                require(config[file] == expected, file)
        for agent in (".agents", ".claude"):
            p = gov.parent / agent / "skills"
            if os.path.isjunction(p) or p.is_symlink():
                links[str(p)] = os.readlink(p)
    for folder in ("profiles", "policies", "registry"):
        for p in (vaw / folder).rglob("*.json"):
            pin(p)
    for p in (vaw / "installations/installation.json", vaw / "installations/maintenance-window.json"):
        if p.is_file():
            pin(p)
    return dict(repos=repos, protectedFiles=config, links=links)


def make_copies(lab, workspace, before):
    """Copy committed history without importing source configuration or external references."""
    records = {}
    for name in MEMBERS:
        src = workspace / name
        dest = plain(lab / "PixieEngineWorkspace" / name)
        remote = plain(lab / "GitRemotes" / (name + ".git"))
        head = before["repos"][name]["head"]
        require(git(src, "rev-parse", "HEAD") == head, f"{name} changed")
        require(not (src / ".git/objects/info/alternates").exists(), src)
        require(not git(src, "ls-files", "--", ".gitmodules"), name)
        require(not any(row.startswith(("120000", "160000")) for row in
                        git(src, "ls-tree", "-r", head).splitlines()), "link in tree")
        require(not any(s.lower().endswith((".pfx", ".p12", ".key", ".env", ".pem")) for s in
                        git(src, "ls-tree", "-r", "--name-only", head).splitlines()), "review sensitive file")
        if not dest.exists():
            git(lab, "clone", "--quiet", "--no-local", "--no-hardlinks", "--no-checkout",
                "--no-tags", "--single-branch", "--branch", "main", str(src), str(dest))
            git(dest, "remote", "remove", "origin")
            git(dest, "config", "user.name", "VAW Deployment Lab")
            git(dest, "config", "user.email", "deployment-fixture@example.invalid")
            git(dest, "config", "commit.gpgsign", "false")
            git(dest, "config", "core.autocrlf", "false")
            git(dest, "restore", "--source=HEAD", "--staged", "--worktree", "--", ".")
        require(git(dest, "rev-parse", "HEAD") == head, name)
        require(not git(dest, "status", "--porcelain"), f"unexpected files in {dest}")
        if not remote.exists():
            git(lab, "clone", "--bare", "--no-local", "--no-hardlinks", "--quiet",
                str(dest), str(remote))
            git(remote, "config", "--remove-section", "remote.origin")
        if not git(dest, "remote"):
            git(dest, "remote", "add", "origin", str(remote))
        require(git(dest, "remote") == "origin" and not git(remote, "remote"), name)
        require(Path(git(dest, "remote", "get-url", "--push", "origin")) == remote, name)
        require(git(remote, "rev-parse", "refs/heads/main") == head, name)
        for d in (dest, remote):
            require(not (d / "objects/info/alternates").exists(), d)
            require(not (d / ".git/objects/info/alternates").exists(), d)
            for base, dirs, files in os.walk(d):
                for k in dirs + files:
                    p = Path(base) / k
                    meta = p.lstat()
                    require(not meta.st_file_attributes & 1024, p)
                    if stat.S_ISREG(meta.st_mode):
                        require(meta.st_nlink == 1, p)
            git(d, "fsck", "--connectivity-only", "--no-dangling")
        records[name] = {"clone": str(dest), "origin": str(remote), "commit": head,
                         "commits": int(git(dest, "rev-list", "--count", "HEAD")),
                         "pendingIncluded": False, "links": 0}
        print(name, head, flush=True)
    return records


if __name__ == "__main__":
    cli = argparse.ArgumentParser()
    cli.add_argument("action", choices=("baseline", "clone", "compare"))
    cli.add_argument("lab", type=Path)
    cli.add_argument("vaw", type=Path)
    cli.add_argument("workspace", type=Path)
    cli.add_argument("--report", default="production-after.json")
    args = cli.parse_args()
    require(args.report == Path(args.report).name and args.report.endswith(".json"), args.report)
    for path in (args.lab, args.vaw, args.workspace):
        plain(path)
    require(args.lab == Path.home() / "VAW-Deployment-Lab" and
            not any(x.is_relative_to(args.lab) or args.lab.is_relative_to(x)
                    for x in (args.vaw, args.workspace)), args.lab)
    ev = plain(args.lab / "Evidence")
    def write(name, value):
        with plain(ev / name).open("x", encoding="utf8") as stream:
            json.dump(value, stream, indent=2)
    if args.action == "baseline":
        write("production-before.json", inventory(args.vaw, args.workspace))
    else:
        baseline = read(ev / "production-before.json")
        if args.action == "clone":
            write("copies.json", make_copies(args.lab, args.workspace, baseline))
        else:
            after = inventory(args.vaw, args.workspace)
            write(args.report, after)
            require(after == baseline, "Inspect drift in the recorded source inventories.")
            print("Unchanged repository, configuration, adapter inventory and link observations.")
