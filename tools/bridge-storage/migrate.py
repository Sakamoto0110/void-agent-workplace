"""Offline RC1 rehearsal. The PowerShell controller holds the maintenance lease.

Rebuild each database from its own rows. Never clone a multi-owner file and
delete rows, as private text could remain recoverable from SQLite free pages.
"""
import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import sys
import tempfile
import uuid


class Blocked(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Blocked(reason)


def unique(keys):
    result = dict(keys)
    require(len(keys) == len(result), "Duplicate JSON property.")
    return result


def document(path):
    require(regular(path), "Missing configuration or recovery file.")
    return json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=unique)


def encode(obj):
    return json.dumps(obj, sort_keys=True, separators=(",", ":")).encode("utf-8")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def canonical_id(value, compact=False):
    parsed = uuid.UUID(value)
    require(parsed.int and value == (parsed.hex if compact else str(parsed)), "Invalid identifier.")
    return value


def absolute(name):
    path = Path(name)
    require(path.is_absolute() and ".." not in path.parts and len(path.parts) > 1
            and ".local" not in {p.lower() for p in path.parts},
            "Expected an absolute local path without traversal.")
    if os.name == "nt":
        require(len(path.drive) == 2 and not any(
            ":" in part or part.endswith((" ", ".")) for part in path.parts[1:]),
            "Unsupported Windows path.")
    return path


def inspect(path, directory=False):
    for node in [*reversed(path.parents), path]:
        try:
            info = node.lstat()
        except FileNotFoundError:
            return False
        require(not stat.S_ISLNK(info.st_mode) and
                not getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT,
                "Linked paths are unsupported.")
        if directory or node != path:
            require(stat.S_ISDIR(info.st_mode), "Expected directory.")
        else:
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "Expected private regular file.")
    return True


def regular(path):
    return inspect(path)


def no_sidecars(path):
    for suffix in ("-wal", "-shm", "-journal"):
        require(not regular(path.with_name(path.name + suffix)), "Checkpoint and close SQLite before migration.")


def require_barrier(lock):
    require(regular(lock), "The offline controller must hold the Bridge lock.")
    if os.name == "nt":
        # CPython's ordinary open() conflates sharing violations and ACL
        # denials. Request a shared read and accept only ERROR_SHARING_VIOLATION.
        import _winapi
        try:
            handle = _winapi.CreateFile(str(lock), _winapi.GENERIC_READ, 7, 0, _winapi.OPEN_EXISTING, 0, 0)
        except OSError as error:
            if error.winerror == 32:
                return
            raise
        _winapi.CloseHandle(handle)
        raise Blocked("Bridge lock is not held. Run Invoke-Transition.ps1.")


def owners_from(plan, registry):
    require(set(plan) == {"schemaVersion", "installations"} and type(plan["schemaVersion"]) is int
            and plan["schemaVersion"] == 1 and isinstance(plan["installations"], list)
            and plan["installations"], "Expected a nonempty version 1 installation plan.")
    owners = {}
    roots = {}
    identifiers = set()
    for entry in plan["installations"]:
        require(set(entry) == {"installationId", "governanceId", "scope", "root", "kind", "projects"},
                "Invalid installation plan fields.")
        installation = canonical_id(entry["installationId"])
        origin = canonical_id(entry["governanceId"], compact=True)
        scope, kind = entry["scope"], entry["kind"]
        root = absolute(entry["root"])
        require(re.fullmatch("[a-z0-9][a-z0-9._-]{0,79}", scope) and kind in ("workspace", "project")
                and scope not in owners and installation.replace("-", "") not in identifiers
                and origin not in identifiers and installation.replace("-", "") != origin,
                "Ambiguous scope or installation identity.")
        identifiers.update((installation.replace("-", ""), origin))
        require(isinstance(entry["projects"], list), "Expected project list.")
        projects = {absolute(p) for p in entry["projects"]}
        require(projects and len(projects) == len(entry["projects"]) and
                (projects == {root} if kind == "project" else all(p.parent == root for p in projects)),
                "Invalid project membership.")
        record = registry[scope]
        activation = root / ".governance/state/activation.json"
        require(not record.get("deleted") and not record.get("deletionId") and not record.get("workspaceId")
                and record["type"] == kind and record["governanceId"] == origin
                and absolute(record["activationPath"]) == activation and regular(activation),
                "Plan does not match the registered owner.")
        proof = document(activation.with_name("governance-origin.json"))
        require(proof["id"] == scope and proof["governanceId"] == origin,
                "The governance folder does not match the registration.")
        for path in projects | {root}:
            require(path not in roots and inspect(path, directory=True), "Missing or ambiguous owner or project.")
            roots[path] = scope
        owners[scope] = entry

    # A workspace member may have its own registration, but no separate store.
    seen = set()
    for key, record in registry.items():
        if record.get("deleted"):
            continue
        activation = absolute(record["activationPath"])
        root = activation.parents[2]
        require(root not in seen and root in roots and activation == root / ".governance/state/activation.json",
                "Plan must cover each active registration exactly once.")
        seen.add(root)
        if key != roots[root]:
            owner = owners[roots[root]]
            require(record["type"] == "project" and owner["kind"] == "workspace"
                    and root != Path(owner["root"]) and record.get("workspaceId", roots[root]) == roots[root]
                    and not record.get("deletionId"), "Ambiguous member registration.")
    return owners, roots


# Only this known RC1 schema is executed. Never evaluate DDL from an input file.
TABLES = {
    "bridge_scope": "scope TEXT,root TEXT,enabled INTEGER NOT NULL,PRIMARY KEY(scope,root)",
    "bridge_member": "scope TEXT,root TEXT,project TEXT,enabled INTEGER NOT NULL,PRIMARY KEY(scope,root,project)",
    "pairing": """id TEXT PRIMARY KEY,scope TEXT NOT NULL,scope_root TEXT NOT NULL,project TEXT NOT NULL,
                  repository TEXT NOT NULL,invite_hash TEXT UNIQUE,invite_until TEXT NOT NULL,keep_text INTEGER NOT NULL,
                  days INTEGER NOT NULL,enabled INTEGER NOT NULL DEFAULT 1""",
    "member": """pair TEXT NOT NULL,role TEXT NOT NULL,chat TEXT NOT NULL,checkout TEXT NOT NULL,
                 seen TEXT NOT NULL,PRIMARY KEY(pair,role)""",
    "message": """id TEXT PRIMARY KEY,pair TEXT NOT NULL,sender TEXT NOT NULL,queued TEXT NOT NULL,
                  read_at TEXT,replied TEXT,collected TEXT,question TEXT,question_hash TEXT NOT NULL,
                  answer TEXT,answer_hash TEXT""",
    "bridge_error": "pair TEXT NOT NULL,time TEXT NOT NULL,role TEXT NOT NULL,operation TEXT NOT NULL,detail TEXT NOT NULL",
    "pairing_project": "pair TEXT NOT NULL,project TEXT NOT NULL,repository TEXT NOT NULL,PRIMARY KEY(pair,project),UNIQUE(pair,repository)",
    "bridge_listener": "id TEXT PRIMARY KEY,pair TEXT NOT NULL,role TEXT NOT NULL,chat TEXT NOT NULL,expires TEXT NOT NULL",
    "desktop_link": "pair TEXT PRIMARY KEY,conversation TEXT NOT NULL,chat TEXT NOT NULL",
    "desktop_probe": "request TEXT PRIMARY KEY,pair TEXT NOT NULL,result TEXT",
    "pending_launch": "pair TEXT PRIMARY KEY",
    "paired_launch": """pair TEXT PRIMARY KEY,title TEXT NOT NULL,codex TEXT NOT NULL,claude TEXT NOT NULL,
                        codex_root TEXT NOT NULL,claude_root TEXT NOT NULL""",
    "workspace_launch": "pair TEXT PRIMARY KEY REFERENCES paired_launch(pair) ON DELETE CASCADE",
    "native_claude_launch": """pair TEXT PRIMARY KEY REFERENCES paired_launch(pair) ON DELETE CASCADE,
                               desktop_id TEXT NOT NULL,cli_id TEXT NOT NULL,environment_id TEXT NOT NULL""",
    "pairing_removal": "pair TEXT PRIMARY KEY,title TEXT,reason TEXT NOT NULL,removed_at TEXT NOT NULL,deleted_at TEXT",
}
REQUIRED = {"bridge_scope", "bridge_member", "pairing", "member", "message", "bridge_error"}


def inventory(source):
    names = set()
    for kind, name, sql in source.execute("SELECT type,name,sql FROM sqlite_schema"):
        if kind == "index" and (sql is None or name in ("message_pair", "desktop_probe_pair")):
            continue
        require(kind == "table" and name in TABLES and sql.upper().startswith("CREATE TABLE "),
                "Unsupported RC1 schema object.")
        names.add(name)
    require(REQUIRED <= names and source.execute("PRAGMA integrity_check").fetchall() == [("ok",)],
            "Incomplete or damaged RC1 database.")
    return [table for table in TABLES if table in names]


def partition(source, owners, roots):
    tables = inventory(source)
    rows = {scope: {table: [] for table in tables} for scope in owners}
    pairs = {}
    messages = {}
    counts = {}
    for table in tables:
        count = 0
        for row in source.execute(f"SELECT rowid,* FROM {table} ORDER BY rowid"):
            count += 1
            if table in ("bridge_scope", "bridge_member"):
                # Keep all case aliases and independent member denials together.
                root = absolute(row[2])
                scope = roots[root]
                if table == "bridge_member":
                    require(roots[absolute(row[3])] == scope, "Foreign member switch.")
            elif table == "pairing":
                pair, scope, root, project = row[1:5]
                require(pair and pair not in pairs and absolute(root) == Path(owners[scope]["root"])
                        and roots[absolute(project)] == scope, "Unresolved RC1 pairing.")
                pairs[pair] = scope
            else:
                pair = row[2] if table in ("message", "bridge_listener", "desktop_probe") else row[1]
                scope = pairs[pair]
                if table == "pairing_project":
                    require(roots[absolute(row[2])] == scope and owners[scope]["kind"] == "workspace"
                            and absolute(row[2]) != Path(owners[scope]["root"]), "Foreign pairing route.")
                if table == "message":
                    require(row[1] and row[1] not in messages, "Duplicate request.")
                    messages[row[1]] = pair
                if table == "desktop_probe":
                    require(messages.get(row[1], pair) == pair, "Foreign Desktop probe.")
                if table == "bridge_listener":
                    # The exclusive pause ended every wait. Never recreate a lease.
                    continue
            rows[scope][table].append(row)
        counts[table] = count
        if table != "bridge_listener":
            require(sum(len(group[table]) for group in rows.values()) == count, "Incomplete partition.")
    return rows, counts


def image(source, owner, tables):
    with contextlib.closing(sqlite3.connect(":memory:")) as db:
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("""CREATE TABLE bridge_identity(installation TEXT PRIMARY KEY,scope TEXT NOT NULL,
                    kind TEXT NOT NULL,version INTEGER NOT NULL)""")
        db.execute("INSERT INTO bridge_identity VALUES(?,?,?,1)",
                   (owner["installationId"], owner["scope"], owner["kind"]))
        for table, records in tables.items():
            db.execute(f"CREATE TABLE {table}({TABLES[table]})")
            columns = db.execute(f"PRAGMA table_xinfo({table})").fetchall()
            require([c[1] for c in columns] == [c[1] for c in source.execute(f"PRAGMA table_xinfo({table})")],
                    "Unsupported RC1 columns.")
            columns_sql = ",".join(c[1] for c in columns)
            values = ",".join(["?"] * (1 + len(columns)))
            db.executemany(f"INSERT INTO {table}(rowid,{columns_sql}) VALUES({values})", records)
            require(db.execute(f"SELECT rowid,* FROM {table} ORDER BY rowid").fetchall() == records,
                    "Row or retention data changed during copy.")
        db.execute("CREATE INDEX message_pair ON message(pair,sender,replied)")
        if "desktop_probe" in tables:
            db.execute("CREATE INDEX desktop_probe_pair ON desktop_probe(pair)")
        db.commit()
        require(not db.execute("PRAGMA foreign_key_check").fetchall()
                and db.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "Invalid local copy.")
        return db.serialize()


def flush_directory(path):
    if os.name != "nt":
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)


def save_journal(path, data):
    # Only counts, hashes and operation progress go in the journal temp file.
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        file.write(data)
        file.flush()
        os.fsync(file.fileno())
    os.replace(file.name, path)
    flush_directory(path.parent)


def write_stage(path, data):
    # The stage has a journaled name from the first byte. Do not leave a
    # second, undiscoverable copy of retained text if the process is killed.
    with open(path, "xb", opener=lambda name, flags: os.open(name, flags, 0o600)) as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())


def state_of(files, step, partial=False):
    # The first N steps stage private files. The next N publish them one at
    # a time, with the fail-closed marker immediately before the manifest.
    for i, (stage, final, data) in enumerate(files):
        staged = i < step <= len(files) + i
        published = step > len(files) + i
        if partial and i == step:
            if not regular(stage) or regular(final):
                return False
            prefix = stage.read_bytes()
            if len(prefix) >= len(data) or not data.startswith(prefix):
                return False
            continue
        if regular(stage) != staged or regular(final) != published:
            return False
        if (staged or published) and (stage if staged else final).read_bytes() != data:
            return False
    return True


def transition(args, files, journal, binding, guard):
    size = len(files)
    total = 2 * size
    if regular(journal):
        saved = document(journal)
        require(saved["binding"] == binding, "Migration inputs or audit changed. Manual reconciliation required.")
        step, phase = saved["step"], saved["phase"]
        require(type(step) is int and 0 <= step <= total and phase in ("apply", "rollback"),
                "Invalid recovery journal.")
        require(phase == "apply" or args.action == "rollback", "Rollback started. Use a fresh migration ID.")
        # A process can die after changing the filesystem but before advancing
        # the journal. Accept exactly one additional completed action.
        if phase == "apply" and step < size and state_of(files, step, partial=True):
            guard()
            files[step][0].unlink()
            flush_directory(files[step][0].parent)
        elif not state_of(files, step):
            step += 1 if phase == "apply" else -1
            require(0 <= step <= total and state_of(files, step),
                    "A scoped file changed or is missing. Refusing to overwrite or discard writes.")
    else:
        require(args.action == "apply" and state_of(files, 0), "Expected a fresh destination or a recovery journal.")
        step = 0

    def checkpoint():
        save_journal(journal, encode(dict(binding=binding, phase=args.action, step=step, total=total)))

    guard()
    checkpoint()
    forward = args.action == "apply"
    target = total if forward else 0
    executed = 0
    while step != target:
        guard()
        index = step if forward else step - 1
        stage, final, data = files[index % size]
        if index < size:
            if forward:
                stage.parent.mkdir(exist_ok=True)
                require(not regular(stage) and not regular(final), "Unexpected migration target.")
                write_stage(stage, data)
            else:
                require(regular(stage) and stage.read_bytes() == data, "Changed staging file.")
                stage.unlink()
        else:
            src, dst = (stage, final) if forward else (final, stage)
            require(regular(src) and src.read_bytes() == data and not regular(dst), "Changed publication target.")
            src.rename(dst)
        flush_directory(stage.parent)
        step += 1 if forward else -1
        executed += 1
        if args.stop_after == executed:
            print(json.dumps({"interrupted": True, "step": step, "total": total}))
            return 3
        checkpoint()
    guard()
    require(state_of(files, target), "Final verification failed.")
    print(json.dumps({"action": args.action, "step": step, "total": total, "sourceRows": binding["sourceRows"]}))
    return 0


def run(args):
    runtime = absolute(args.runtime)
    sandbox = runtime.parent
    temporary = Path(tempfile.gettempdir())
    require(temporary in sandbox.parents and regular(runtime / "bridge-rehearsal.flag"),
            "Use a marked runtime in a private temporary rehearsal directory.")
    operation = canonical_id(args.operation)
    lease = canonical_id(args.lease or operation)
    require(args.action == "rollback" or lease == operation, "Apply requires the migration lease.")
    pause = runtime / "installations/bridge.pause"
    receipt = pause.with_name(f"bridge-{lease}.released")
    journal = pause.with_name(f"bridge-{operation}.migration.json")

    def guard():
        require(regular(pause) and pause.read_bytes() == lease.encode("ascii") and not regular(receipt),
                "The controller must hold this operation's maintenance pause.")
        require_barrier(runtime / "mcp/bridge.lock")

    guard()
    plan = document(absolute(args.plan))
    for entry in plan["installations"]:
        for name in [entry["root"], *entry["projects"]]:
            path = absolute(name)
            require(sandbox in path.parents and path != runtime and runtime not in path.parents,
                    "Every project must be in the same disposable fixture as the runtime.")
    registry = document(runtime / "registry/activations.json")
    owners, roots = owners_from(plan, registry["activations"])
    mcp = runtime / "mcp"
    source = mcp / "bridge.sqlite"
    audit = mcp / "bridge-audit.sqlite"
    legacy = runtime / ".local/setup-bridge/bridge.sqlite"
    require(regular(source) and not regular(legacy), "Expected one offline RC1 file in mcp.")
    for path in (source, legacy, audit):
        no_sidecars(path)
    original = digest(source.read_bytes())
    files = []

    def add(path, data):
        stage = path.with_name(f"{path.name}.{operation}.stage")
        if path.suffix == ".sqlite":
            no_sidecars(stage)
            no_sidecars(path)
        files.append((stage, path, data))

    with contextlib.closing(sqlite3.connect(source.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA query_only=ON")
        partitions, counts = partition(db, owners, roots)
        for scope, owner in owners.items():
            local = Path(owner["root"]) / ".governance/mcp/bridge.sqlite"
            add(local, image(db, owner, partitions[scope]))
    add(mcp / "bridge-scoped.required", operation.encode("ascii"))
    add(mcp / "bridge-scopes.json", encode(plan))
    binding = dict(schemaVersion=1, operation=operation, source=original, sourceRows=counts,
                   registry=digest(encode(registry)), audit=digest(audit.read_bytes()) if regular(audit) else None,
                   outputs=[digest(data) for _, _, data in files])
    require(digest(source.read_bytes()) == original, "RC1 changed under maintenance.")
    return transition(args, files, journal, binding, guard)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("apply", "rollback"))
    parser.add_argument("--runtime", required=True)
    parser.add_argument("--plan", required=True)
    parser.add_argument("--operation", required=True)
    parser.add_argument("--lease", help="New maintenance operation for offline rollback after release.")
    parser.add_argument("--stop-after", type=int, help="Rehearsal only. Exit before checkpointing step N.")
    try:
        return run(parser.parse_args())
    except Blocked as error:
        print(str(error), file=sys.stderr)
    except (OSError, sqlite3.Error, KeyError, ValueError, AttributeError, TypeError, IndexError, OverflowError):
        print("Invalid, inaccessible or unmapped migration input. Keep writers paused.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
