"""Offline RC1 to managed v3 migration under Enter-VawBridgeMaintenance.

Check the complete switch before releasing maintenance or allowing a new
writer. A rollback cannot discard a later change, even in an unrelated table.
"""
import argparse
from contextlib import closing, contextmanager
import os
from pathlib import Path
import sqlite3
import sys
import uuid

from migrate import (Blocked, REQUIRED, TABLES, absolute, canonical_id, digest, document, encode, flush_directory,
                     image, inspect, no_sidecars, owners_from, partition, regular, require,
                     require_barrier, save_journal, write_stage)


def cold(path):
    no_sidecars(path)
    require(regular(path), "Missing cold database.")
    return digest(path.read_bytes())


@contextmanager
def reader(path):
    if path is None:
        # Explicit bootstrap only. Empty scopes grant no Bridge access.
        with closing(sqlite3.connect(":memory:")) as db:
            for name, definition in TABLES.items():
                if name in REQUIRED:
                    db.execute(f"CREATE TABLE {name}({definition})")
            yield db
        return
    cold(path)
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA query_only=ON")
        require(db.execute("PRAGMA integrity_check").fetchall() == [("ok",)] and
                not db.execute("PRAGMA foreign_key_check").fetchall(), "Invalid cold database.")
        yield db


def identity(db, kind, key):
    expected = None if kind == "global" else key
    require(db.execute("PRAGMA user_version").fetchone() == (3,) and
            db.execute("SELECT kind,installation FROM instance_meta").fetchall() == [(kind, key)] and
            db.execute("SELECT owner FROM store_meta").fetchall() == [(expected,)] and
            db.execute("SELECT slots FROM ring_config").fetchall() == [(5 if kind == "global" else 3,)],
            "Wrong managed instance.")
    canonical_id(db.execute("SELECT id FROM store_meta").fetchone()[0], compact=True)


def resolve(runtime, ids):
    registry = document(runtime / "registry/activations.json")
    require(registry["schemaVersion"] == 1, "Unsupported registration schema.")
    active = {k: v for k, v in registry["activations"].items() if not v.get("deleted")}
    router = runtime / "databases/main.sqlite"
    router_hash = cold(router)
    with reader(router) as db:
        identity(db, "global", "global")
        routes = db.execute("SELECT id,kind,parent_id,governance_id FROM installation_routes ORDER BY id").fetchall()
    require({row[0] for row in routes} == active.keys() and len(routes) == len(active),
            "The router and activation registry differ.")
    owners, members = {}, {}
    for key, kind, parent, origin in routes:
        record = active[key]
        activation = absolute(record["activationPath"])
        root = activation.parents[2]
        state = document(activation)
        proof = document(activation.with_name("governance-origin.json"))
        field = "workplacePath" if kind == "workspace" else "projectPath"
        require(root != runtime and runtime not in root.parents and
                activation == root / ".governance/state/activation.json" and
                not record.get("deletionId") and record.get("workspaceId", parent) == parent and
                kind == record["type"] == state["type"] and origin == record["governanceId"] == proof["governanceId"] and
                key == state["id"] == proof["id"] and absolute(state[field]) == root and
                absolute(state["infrastructureRoot"]) == runtime, "Inconsistent installation authority.")
        canonical_id(origin, compact=True)
        if parent is not None:
            require(kind == "project", "Invalid member type.")
            members.setdefault(parent, []).append(str(root))
            continue
        owners[key] = dict(installationId=ids[key] if ids is not None else str(uuid.uuid4()),
                           governanceId=origin, scope=key, root=str(root), kind=kind,
                           projects=[str(root)] if kind == "project" else [])
    for key, projects in members.items():
        require(owners[key]["kind"] == "workspace", "Invalid parent route.")
        owners[key]["projects"] = projects
    plan = dict(schemaVersion=1, installations=list(owners.values()))
    owners, roots = owners_from(plan, registry["activations"])
    plan["schemaVersion"] = 2
    return owners, roots, encode(plan), router_hash, digest(encode(registry))


def integrated(legacy, owner, rows, original):
    # Only the selected partition enters the local image. The schema copied
    # below comes from the reviewed constant declarations in migrate.image.
    with reader(original) as src, closing(sqlite3.connect(":memory:")) as target, \
            closing(sqlite3.connect(":memory:")) as selected:
        identity(src, owner["kind"], owner["scope"])
        src.backup(target)
        target.execute("PRAGMA trusted_schema=OFF")
        target.execute("PRAGMA foreign_keys=ON")
        selected.deserialize(image(legacy, owner, rows))
        with target:
            for table in ["bridge_identity", *rows]:
                definition = selected.execute("SELECT sql FROM sqlite_schema WHERE type='table' AND name=?",
                                              (table,)).fetchone()[0]
                target.execute(definition)
                records = selected.execute(f"SELECT rowid,* FROM {table} ORDER BY rowid").fetchall()
                if records:
                    columns = ",".join(row[1] for row in selected.execute(f"PRAGMA table_info({table})"))
                    values = ",".join("?" * len(records[0]))
                    target.executemany(f"INSERT INTO {table}(rowid,{columns}) VALUES({values})", records)
                require(target.execute(f"SELECT rowid,* FROM {table} ORDER BY rowid").fetchall() == records,
                        "A Bridge row changed during integration.")
            for (sql,) in selected.execute("SELECT sql FROM sqlite_schema WHERE type='index' AND sql IS NOT NULL"):
                target.execute(sql)
        identity(target, owner["kind"], owner["scope"])
        require(target.execute("PRAGMA integrity_check").fetchall() == [("ok",)] and
                not target.execute("PRAGMA foreign_key_check").fetchall(), "Invalid integrated database.")
        return target.serialize()


def materialize(path, data):
    # A crash during a private staging write can leave a prefix. Resume only
    # that exact prefix, and never truncate an existing recovery file.
    if regular(path):
        existing = path.read_bytes()
        require(data.startswith(existing), "Unexpected recovery file contents.")
        if len(existing) < len(data):
            with path.open("ab") as stream:
                stream.write(data[len(existing):])
                stream.flush()
                os.fsync(stream.fileno())
    else:
        write_stage(path, data)
    require(path.read_bytes() == data, "Recovery write verification failed.")


def run(args):
    runtime = absolute(args.runtime)
    operation = canonical_id(args.operation)
    lease = canonical_id(args.lease or operation)
    require(args.action != "apply" or operation == lease, "Apply requires the original lease.")
    mcp = runtime / "mcp"
    pause = runtime / "installations/bridge.pause"
    recovery = runtime / "recovery" / ("bridge-" + operation)
    journal = recovery / "integration.json"
    marker = mcp / "bridge-scoped.required"
    manifest = mcp / "bridge-scopes.json"
    source = mcp / "bridge.sqlite"
    archived = recovery / "bridge.sqlite"

    def guard():
        require(regular(pause) and pause.read_bytes() == lease.encode("ascii") and
                not regular(pause.with_name(f"bridge-{lease}.released")), "A matching maintenance pause is required.")
        require_barrier(mcp / "bridge.lock")
        for path in (mcp / "bridge-audit.sqlite", runtime / ".local/setup-bridge/bridge.sqlite"):
            no_sidecars(path)
            require(not regular(path), "Another legacy Bridge database needs review.")

    guard()
    saved = document(journal) if regular(journal) else None
    if saved is None:
        require(args.action == "apply" and not inspect(recovery, directory=True) and
                not regular(marker) and not regular(manifest), "Expected a fresh transition or its journal.")
    else:
        require(saved["phase"] in ("apply", "applied", "rollback", "rolled-back") and
                (args.action == "rollback" or saved["phase"] in ("apply", "applied")),
                "Rollback already started. Use a fresh migration ID.")
    owners, roots, catalog, router_hash, registry_hash = resolve(runtime, saved["ids"] if saved else None)
    for path in (source, archived):
        no_sidecars(path)
    fresh = saved["source"] is None if saved else args.initialize_empty
    require(not args.initialize_empty or fresh and args.action == "apply", "Unexpected bootstrap option.")
    if fresh:
        require(not regular(source) and not regular(archived), "Bootstrap cannot replace an RC1 source.")
        legacy = source_hash = None
    else:
        require(regular(source) != regular(archived), "Expected exactly one cold RC1 source.")
        legacy = source if regular(source) else archived
        source_hash = cold(legacy)
    outputs = {}
    originals = {}
    backups = {}
    buffers = [cold(runtime / f"databases/buffers/b{i}.sqlite") for i in range(1, 6)]
    with reader(legacy) as db:
        rows, counts = partition(db, owners, roots)
        for key, owner in owners.items():
            gov = Path(owner["root"]) / ".governance"
            prior = gov / "mcp/bridge.sqlite"
            no_sidecars(prior)
            require(not regular(prior), "A separate local Bridge already exists.")
            live = gov / "databases/main.sqlite"
            backup = gov / "recovery" / recovery.name / "main.sqlite"
            no_sidecars(backup)
            require(saved or not inspect(backup.parent, directory=True), "A local recovery directory already exists.")
            current = cold(live)
            original = live if not saved or current == saved["before"][key] else backup
            require(regular(original), "Missing local recovery image.")
            originals[key] = original.read_bytes()
            require(not saved or digest(originals[key]) == saved["before"][key], "The original database changed.")
            outputs[live] = integrated(db, owner, rows[key], original)
            backups[live] = (key, backup)
            buffers.extend(cold(gov / f"databases/buffers/b{i}.sqlite") for i in range(1, 4))

    binding = dict(operation=operation, ids={k: v["installationId"] for k, v in owners.items()},
                   router=router_hash, registry=registry_hash, catalog=digest(catalog),
                   source=source_hash, sourceRows=counts, buffers=buffers,
                   before={k: digest(v) for k, v in originals.items()},
                   after={backups[p][0]: digest(v) for p, v in outputs.items()})
    if saved:
        require(saved == dict(binding, phase=saved["phase"]), "Migration inputs have changed. Keep maintenance active.")

    # A valid interrupted transition has exactly one boundary between the new
    # and old images. Never discard changes from a writer after cutover.
    steps = [marker, *outputs]
    if not fresh:
        steps.append(source)
    steps.append(manifest)
    outputs.update({marker: operation.encode("ascii"), manifest: catalog})

    def switched(path):
        if path == source:
            require(regular(source) != regular(archived) and cold(archived if regular(archived) else source) == source_hash,
                    "The RC1 archive changed.")
            return regular(archived)
        if path in backups:
            key, backup = backups[path]
            current = cold(path)
            if current == binding["before"][key]:
                return False
            require(current == binding["after"][key] and cold(backup) == binding["before"][key],
                    "Local writes or an invalid recovery file block rollback.")
            return True
        if not regular(path):
            return False
        require(path.read_bytes() == outputs[path], "The active Bridge selection has changed.")
        return True

    def position():
        if fresh:
            require(not regular(source) and not regular(archived), "Unexpected legacy database during bootstrap.")
        state = [switched(p) for p in steps]
        require(state == sorted(state, reverse=True), "Incomplete or inconsistent switch order.")
        return sum(state)

    step = position()
    if args.action == "verify":
        require(step == len(steps) and saved["phase"] == "applied", "The transition is not complete.")
    else:
        forward = args.action == "apply"
        require(not saved or saved["phase"] != "applied" or step == len(steps), "A published image was lost.")
        guard()
        recovery.mkdir(parents=True, exist_ok=True)
        save_journal(journal, encode(dict(binding, phase=args.action)))
        if forward:
            for key, backup in backups.values():
                backup.parent.mkdir(parents=True, exist_ok=True)
                materialize(backup, originals[key])
        target = len(steps) if forward else 0
        while step != target:
            guard()
            path = steps[step if forward else step - 1]
            require(switched(path) != forward, "The selected image changed.")
            if path == source:
                src, dst = (source, archived) if forward else (archived, source)
                src.rename(dst)
            elif not forward and path not in backups:
                path.unlink()
            else:
                stage_dir = backups[path][1].parent if path in backups else recovery
                stage = stage_dir / (path.name + "." + args.action + ".stage")
                materialize(stage, outputs[path] if forward else originals[backups[path][0]])
                require(switched(path) != forward, "The selected image changed during staging.")
                os.replace(stage, path)
            flush_directory(path.parent)
            step += 1 if forward else -1
        require(position() == target, "Final switch verification failed.")
        save_journal(journal, encode(dict(binding, phase="applied" if forward else "rolled-back")))
    guard()
    print(encode(dict(action=args.action, owners=len(owners), step=step, sourceRows=counts)).decode())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("apply", "verify", "rollback"))
    parser.add_argument("runtime")
    parser.add_argument("operation")
    parser.add_argument("--lease", help="New maintenance lease for a later verification or rollback.")
    parser.add_argument("--initialize-empty", action="store_true",
                        help="Explicitly bootstrap a new installation without a legacy RC1 file.")
    try:
        run(parser.parse_args())
        return 0
    except Blocked as error:
        print(str(error), file=sys.stderr)
    except (OSError, sqlite3.Error, KeyError, ValueError, AttributeError, TypeError, IndexError, OverflowError):
        print("Invalid, inaccessible or unmapped integration input. Keep writers paused.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
