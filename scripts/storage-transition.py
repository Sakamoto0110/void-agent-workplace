"""Inventory legacy authorities and stage a single family in a new, offline directory.

No switch, overwrite or removal command is provided. A snapshot cannot authorize a
new runtime. Supply a private destination with independently managed permissions.
"""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import sqlite3
import stat

CONTRACT = Path(__file__).resolve().parents[1] / "contracts/storage/layout.json"


def checked(path):
    path = Path(os.path.abspath(path))
    for item in (*reversed(path.parents), path):
        try:
            info = item.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ValueError(f"Linked path: {item}")
        if not (stat.S_ISREG(info.st_mode) or stat.S_ISDIR(info.st_mode)):
            raise ValueError(f"Unsupported file type: {item}")
    return path


def digest(file):
    with checked(file).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def walk(path):
    if checked(path).is_dir():
        for item in sorted(path.iterdir()):
            yield from walk(item)
    elif path.is_file():
        yield path
    else:
        raise ValueError(f"Missing state: {path}")


def layout():
    contract = json.loads(CONTRACT.read_text(encoding="utf8"))
    if contract["contract"] != "vaw.storage/1" or contract["productionCutover"] is not False:
        raise ValueError("Unsupported storage contract")
    return {row["id"]: row for row in contract["families"]}


def inventory(root):
    local = checked(root / ".local")
    families = layout()
    observed = []
    accounted = set()
    for key, row in families.items():
        origins = [name for name in row["legacy"] if (local / name).exists()]
        accounted.update(name.split("/")[0] for name in origins if "/" not in name)
        observed.append(dict(family=key, authority=row["authority"], legacy=origins,
                             destinationExists=(root / row["authority"]).exists(),
                             recovery=row["recovery"]))
    residual = sorted(p.name for p in local.iterdir() if p.name not in accounted) if local.exists() else []
    return dict(action="inventory", families=observed, preserveIncludingPartialFamilies=residual, cutover=False)


def sources(local, family, unit=None):
    spec = layout()[family]
    files = {}
    names = spec["legacy"]
    if unit:
        if family not in ("distribution", "installations") or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", unit):
            raise ValueError("Only a direct release or generation directory can be selected")
        parent = "deployments" if family == "installations" else "vaw-setup/windows-x64"
        names = [parent + "/" + unit]
    for name in names:
        base = checked(local / name)
        if not base.exists():
            continue
        if family == "bridge":
            if not base.is_file() or Path(str(base) + "-journal").exists():
                raise ValueError("Expected a closed SQLite database without a rollback journal")
            # SHM is a volatile lock/index file and is never copied or opened.
            for suffix in ("", "-wal"):
                file = checked(Path(str(base) + suffix))
                if file.exists():
                    files[file.relative_to(local).as_posix()] = digest(file)
        else:
            for file in walk(base):
                files[file.relative_to(local).as_posix()] = digest(file)
    if not files:
        raise ValueError("No eligible input files")
    return files


def stage_sqlite(capture, output):
    # Only open a private copy with SQLite. Opening even a read-only WAL source
    # directly can modify shared-memory files. Rebuild shared memory locally.
    if capture.stat().st_size < 100:
        raise ValueError("Invalid SQLite source")
    db = sqlite3.connect(capture.as_uri() + "?mode=rw", uri=True)
    try:
        db.execute("PRAGMA trusted_schema=OFF")
        if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise ValueError("Source integrity failure")
        names = {r[0] for r in db.execute("SELECT name FROM sqlite_schema WHERE type='table'")}
        if not {"bridge_scope", "pairing", "message", "member"} <= names:
            raise ValueError("Unsupported Bridge database")
        target = sqlite3.connect(output)
        try:
            target.execute("PRAGMA trusted_schema=OFF")
            db.backup(target)
            target.execute("PRAGMA journal_mode=DELETE").fetchone()
            if target.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
                raise ValueError("Snapshot integrity failure")
            if target.execute("PRAGMA foreign_key_check").fetchone():
                raise ValueError("Invalid Bridge relationships")
        finally:
            target.close()
    finally:
        db.close()
    return len(names)


def manifest(folder):
    return {path.relative_to(folder).as_posix(): digest(path) for path in walk(folder)}


def stage(root, family, output, unit=None):
    if root == output or root in output.parents or output in root.parents:
        raise ValueError("An independent staging location is required")
    local = checked(root / ".local")
    spec = layout()[family]
    before = sources(local, family, unit)
    output.mkdir(mode=0o700, parents=False, exist_ok=False)
    destination = output / "candidate" / spec["authority"]
    destination.mkdir(mode=0o700, parents=True)
    report = dict(family=family, unit=unit, source=before, cutover=False, contract=digest(CONTRACT))
    for name, expected in before.items():
        source = checked(local / name)
        if family == "bridge":
            target = output / "sqlite-input" / source.name
        elif family == "distribution":
            target = destination / Path(name).relative_to("vaw-setup")
        else:
            target = destination / name
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with source.open("rb") as src, checked(target).open("xb") as dst:
            shutil.copyfileobj(src, dst)
        if digest(target) != expected:
            raise ValueError("Source changed during copy")
    if family == "bridge":
        report["tables"] = stage_sqlite(output / "sqlite-input/bridge.sqlite", destination / "bridge.sqlite")
    if sources(local, family, unit) != before:
        raise ValueError("Source drift, preserve the incomplete copy and retry in a fresh location")
    report["candidate"] = manifest(output / "candidate")
    pending = output / "pending.json"
    with pending.open("x", encoding="utf8") as stream:
        json.dump(report, stream, sort_keys=True, indent=2)
        stream.flush()
        os.fsync(stream.fileno())
    pending.rename(output / "receipt.json")
    return verify(root, output)


def verify(root, output):
    receipt = checked(output / "receipt.json")
    record = json.loads(receipt.read_text(encoding="utf8"))
    if record["contract"] != digest(CONTRACT) or record["cutover"] is not False:
        raise ValueError("Unexpected receipt")
    if sources(checked(root / ".local"), record["family"], record.get("unit")) != record["source"]:
        raise ValueError("Source drift")
    if manifest(checked(output / "candidate")) != record["candidate"]:
        raise ValueError("Candidate drift")
    return dict(action="verified", family=record["family"], files=len(record["candidate"]),
                tables=record.get("tables"), receipt=digest(receipt), cutover=False)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("inventory", "stage", "verify"))
    parser.add_argument("root", type=checked)
    parser.add_argument("--family", choices=("distribution", "bridge", "registry", "installations", "protections"))
    parser.add_argument("--unit", help="One release or deployment folder name")
    parser.add_argument("--output", type=checked)
    args = parser.parse_args()
    if not args.root.is_dir():
        parser.error("A valid runtime root is required")
    if args.action == "inventory":
        result = inventory(args.root)
    elif not args.output:
        parser.error("Supply an offline --output folder")
    elif args.action == "stage":
        if not args.family:
            parser.error("Select one --family")
        result = stage(args.root, args.family, args.output, args.unit)
    else:
        result = verify(args.root, args.output)
    print(json.dumps(result, indent=2))
