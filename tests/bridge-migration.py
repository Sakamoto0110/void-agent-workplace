"""Physical, offline RC1 rehearsal in private synthetic directories only."""
import contextlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import uuid


REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "tools/bridge-storage/migrate.py"
TABLES = """bridge_scope bridge_member pairing member message bridge_error pairing_project bridge_listener
            desktop_link desktop_probe pending_launch paired_launch workspace_launch native_claude_launch pairing_removal""".split()


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data), encoding="utf-8")


def connect(path):
    return contextlib.closing(sqlite3.connect(path))


def create_rc1(db):
    # Exercise both applications' real RC1 declarations independently of the copier.
    sources = "\n".join((REPO / "apps" / app / f"BridgeStore{suffix}.cs").read_text(encoding="utf-8")
                        for app, suffix in [("Vaw.Bridge", ""), ("Vaw.Bridge", ".Workspace"),
                                            ("Vaw.Bridge", ".Activity"), ("Vaw.Bridge", ".Desktop"), ("Vaw.Bridge", ".Audit"),
                                            ("Vaw.Setup", ".Launch"), ("Vaw.Setup", ".Sessions")])
    db.execute("PRAGMA journal_mode=WAL")
    for name in TABLES:
        sql = re.search(rf'CREATE TABLE IF NOT EXISTS {name}\(.*?\)(?=;|\s*""")', sources, re.S)
        if not sql:
            raise AssertionError(f"Missing RC1 declaration for {name}")
        db.execute(sql.group())


class Migration(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="vaw-rc1-")
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        self.runtime = root / "VAW"
        self.pause = self.runtime / "installations/bridge.pause"
        self.pause.parent.mkdir(parents=True)
        self.flag = self.runtime / "bridge-rehearsal.flag"
        self.flag.touch()
        self.operation = str(uuid.uuid4())
        self.pause.write_text(self.operation, encoding="ascii")
        self.mcp = self.runtime / "mcp"
        self.mcp.mkdir()
        self.lock = self.mcp / "bridge.lock"
        self.lock.touch()
        if os.name == "nt":
            import _winapi
            self.handle = _winapi.CreateFile(str(self.lock), _winapi.GENERIC_READ | _winapi.GENERIC_WRITE,
                                            0, 0, _winapi.OPEN_EXISTING, 0, 0)
            self.addCleanup(self.release_lock)
        self.source = self.mcp / "bridge.sqlite"
        self.marker = self.mcp / "bridge-scoped.required"
        self.manifest = self.mcp / "bridge-scopes.json"
        self.plan = root / "migration.json"
        self.registry = self.runtime / "registry/activations.json"
        self.owners, self.entries, self.local = [], {}, []
        self.team = root / "Workspace"
        self.solo = root / "Standalone/Engine"
        self.projects = [self.team / name for name in ("Engine", "Editor", "CLI", "Studio")]
        for scope, folder in [("team", self.team), ("solo", self.solo), ("unused", root / "Unused")]:
            kind = "workspace" if scope == "team" else "project"
            projects = self.projects if scope == "team" else [folder]
            for path in projects:
                path.mkdir(parents=True)
            activation = folder / ".governance/state/activation.json"
            write(activation, {"id": scope})
            origin = uuid.uuid4().hex
            write(activation.with_name("governance-origin.json"), {"id": scope, "governanceId": origin})
            self.owners.append(dict(scope=scope, kind=kind, root=str(folder), projects=list(map(str, projects)),
                                    installationId=str(uuid.uuid4()), governanceId=origin))
            self.entries[scope] = dict(type=kind, governanceId=origin, activationPath=str(activation))
            self.local.append(folder / ".governance/mcp/bridge.sqlite")
        self.entries["engine"] = dict(type="project", workspaceId="team",
                                      activationPath=str(self.projects[0] / ".governance/state/activation.json"))
        write(self.registry, dict(schemaVersion=1, activations=self.entries))
        write(self.plan, dict(schemaVersion=1, installations=self.owners))
        with connect(self.source) as db:
            create_rc1(db)
            team, solo = str(self.team), str(self.solo)
            engine, editor = map(str, self.projects[:2])
            db.executemany("INSERT INTO bridge_scope VALUES(?,?,?)",
                           [("team", team, 1), ("solo", solo, 1), ("engine", engine, 0)])
            db.execute("INSERT INTO bridge_member VALUES('team',?,?,0)", (team, editor))
            db.executemany("INSERT INTO pairing VALUES(?,?,?,?,?,NULL,'old',?,?,?)",
                           [("open", "team", team, team, "vaw:workspace/1:fixture", 0, 30, 1),
                            ("closed", "team", team, engine, "engine.git", 0, 1, 0),
                            ("removed", "solo", solo, solo, "solo.git", 1, 42, 0),
                            ("pending", "solo", solo, solo, "solo.git", 1, 10, 1)])
            db.executemany("INSERT INTO pairing_project VALUES('open',?,?)", [(engine, "engine.git"), (editor, "editor.git")])
            db.execute("INSERT INTO member VALUES('open','codex','chat',?,'old')", (engine,))
            db.executescript("""
                INSERT INTO message VALUES('q','open','codex','now',NULL,NULL,NULL,'private-team','qh',NULL,NULL);
                INSERT INTO message VALUES('r','open','claude','old','read','replied','collected',NULL,'qh',NULL,'ah');
                INSERT INTO message VALUES('c','closed','claude','old',NULL,NULL,NULL,NULL,'qh',NULL,NULL);
                INSERT INTO message VALUES('s','removed','claude','old','read','reply','got','private-solo','qh','answer','ah');
                INSERT INTO bridge_error VALUES('closed','old','codex','send','private-error');
                INSERT INTO bridge_error SELECT * FROM bridge_error;
                INSERT INTO desktop_link VALUES('open','conversation','chat');
                INSERT INTO desktop_probe VALUES('r','open','ok');
                INSERT INTO pending_launch VALUES('pending');
                INSERT INTO paired_launch VALUES('open','title','codex','claude','engine','editor');
                INSERT INTO workspace_launch VALUES('open');
                INSERT INTO native_claude_launch VALUES('open','desktop','cli','environment');
                INSERT INTO pairing_removal VALUES('removed','private-solo-title','manual','old',NULL);
                INSERT INTO bridge_listener VALUES('expired','open','codex','chat','2000-01-01T00:00:00Z');
            """)
        self.original = self.source.read_bytes()

    def release_lock(self):
        if self.handle is not None:
            import _winapi
            _winapi.CloseHandle(self.handle)
            self.handle = None

    def cli(self, action="apply", expected=0, *options):
        result = subprocess.run([sys.executable, "-B", str(SCRIPT), action, "--runtime", str(self.runtime),
                                 "--plan", str(self.plan), "--operation", self.operation, *options],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, expected, result.stderr or result.stdout)
        return result.stdout

    @unittest.skipUnless(os.name == "nt", "Qualify the Windows PowerShell maintenance lease.")
    def test_real_maintenance_controller(self):
        self.release_lock()
        self.pause.unlink()
        (self.runtime / "vaw.ps1").touch()
        write(self.runtime / "version.json", {"version": "0.17.0.0"})

        def controller(action, expected, *options):
            result = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-File",
                                     str(SCRIPT.with_name("Invoke-Transition.ps1")), "-RuntimeRoot", str(self.runtime),
                                     "-Plan", str(self.plan), "-Operation", self.operation, "-Action", action,
                                     "-Python", sys.executable, *options], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, expected, result.stderr or result.stdout)

        controller("apply", 3, "-StopAfter", "6")
        self.assertEqual(self.pause.read_text(), self.operation)
        self.cli("apply", 2)  # The durable pause alone does not grant a lease.
        controller("apply", 0)
        self.assertTrue(self.manifest.exists())
        self.assertFalse(self.pause.exists())
        controller("rollback", 0, "-Lease", str(uuid.uuid4()))
        self.assertFalse(self.pause.exists() or self.manifest.exists())
        self.assertEqual(self.source.read_bytes(), self.original)

    def test_interrupt_every_step_then_reacquire_and_rollback(self):
        total = 2 * (len(self.owners) + 2)
        for step in range(1, total + 1):
            report = json.loads(self.cli("apply", 3, "--stop-after", "1"))
            self.assertEqual(report["step"], step)
            self.assertEqual(self.manifest.exists(), step == total)
            self.assertEqual(self.marker.exists(), step >= total - 1)
        self.cli()
        self.assertEqual(self.original, self.source.read_bytes())
        self.assertEqual(json.loads(self.manifest.read_bytes()), json.loads(self.plan.read_bytes()))
        self.assertFalse(any((p / ".governance/mcp/bridge.sqlite").exists() for p in self.projects))
        self.assertNotIn(b"private-solo", self.local[0].read_bytes())
        self.assertNotIn(b"private-team", self.local[1].read_bytes())
        for scope, path in zip(self.owners, self.local):
            with connect(path) as db:
                self.assertEqual(db.execute("SELECT * FROM bridge_identity").fetchall(),
                                 [(scope["installationId"], scope["scope"], scope["kind"], 1)])
                self.assertEqual(db.execute("SELECT count(*) FROM bridge_listener").fetchone(), (0,))
                if scope["scope"] == "unused":
                    self.assertTrue(all(db.execute(f"SELECT count(*) FROM {t}").fetchone() == (0,) for t in TABLES))
        with connect(self.source) as src:
            for table in set(TABLES) - {"bridge_listener"}:
                original = src.execute(f"SELECT rowid,* FROM {table} ORDER BY rowid").fetchall()
                copies = []
                for path in self.local:
                    with connect(path) as db:
                        copies.extend(db.execute(f"SELECT rowid,* FROM {table}"))
                self.assertEqual(original, sorted(copies), table)
        self.pause.rename(self.pause.with_name(f"bridge-{self.operation}.released"))
        lease = str(uuid.uuid4())
        self.pause.write_text(lease, encoding="ascii")
        self.cli("rollback", 2)
        for step in reversed(range(total)):
            report = json.loads(self.cli("rollback", 3, "--lease", lease, "--stop-after", "1"))
            self.assertEqual(report["step"], step)
        self.cli("rollback", 0, "--lease", lease)
        self.assertEqual(self.source.read_bytes(), self.original)
        self.assertFalse(any(p.exists() for p in [*self.local, self.manifest, self.marker]))
        if os.name == "nt":
            self.release_lock()
            self.cli("apply", 2)
        self.assertFalse(list(self.runtime.parent.rglob("*.stage")))

    def test_reject_after_write(self):
        self.cli()
        audit = self.mcp / "bridge-audit.sqlite"
        with connect(audit) as db:
            db.execute("CREATE TABLE events(id TEXT)")
        self.cli("rollback", 2)
        audit.unlink()
        with connect(self.local[0]) as db:
            db.execute("UPDATE message SET answer='new reply' WHERE id='q'")
            db.commit()
        self.cli("rollback", 2)
        self.cli("apply", 2)
        self.assertTrue(self.manifest.exists() and self.marker.exists())
        with connect(self.local[0]) as db:
            self.assertEqual(db.execute("SELECT answer FROM message WHERE id='q'").fetchone(), ("new reply",))

    def test_rollback_partial_switch_without_optional_tables(self):
        with connect(self.source) as db:
            for table in reversed(TABLES[6:]):
                db.execute(f"DROP TABLE {table}")
        self.cli("apply", 3, "--stop-after", "7")
        self.cli("rollback")
        self.assertFalse(any(path.exists() for path in self.local))
        self.assertFalse(list(self.runtime.parent.rglob("*.stage")))

    def test_interrupted_partial_stage(self):
        self.cli("apply", 3, "--stop-after", "1")
        stage, = self.runtime.parent.rglob("*.stage")
        first = stage.read_bytes()
        stage.write_bytes(b"foreign")
        self.cli("apply", 2)
        self.assertEqual(stage.read_bytes(), b"foreign")
        stage.write_bytes(first[:512])
        self.cli()
        self.assertEqual(self.local[0].read_bytes(), first)
        self.cli("rollback")
        self.assertFalse(list(self.runtime.parent.rglob("*.stage")))

    def test_refuse_unresolved_or_unsafe_inputs(self):
        marker = self.team / ".governance/state/governance-origin.json"
        expected = marker.read_bytes()
        write(marker, {"id": "team", "governanceId": uuid.uuid4().hex})
        self.cli("apply", 2)
        marker.write_bytes(expected)
        self.flag.unlink()
        self.cli("apply", 2)
        self.flag.touch()
        self.pause.write_text("wrong", encoding="ascii")
        self.cli("apply", 2)
        self.pause.write_text(self.operation, encoding="ascii")
        for name in ["bridge.sqlite-wal", "bridge.sqlite-shm", "bridge.sqlite-journal", "bridge-scopes.json"]:
            path = self.mcp / name
            path.write_bytes(b"preserve")
            self.cli("apply", 2)
            self.assertEqual(path.read_bytes(), b"preserve")
            path.unlink()
        self.local[0].parent.mkdir()
        os.link(self.source, self.local[0])
        self.cli("apply", 2)
        self.local[0].unlink()
        for key, value in [("root", str(self.team / "Engine/..")), ("governanceId", uuid.uuid4().hex),
                           ("installationId", self.owners[1]["installationId"]), ("projects", [str(self.solo)])]:
            write(self.plan, dict(schemaVersion=1, installations=[dict(self.owners[0], **{key: value}), *self.owners[1:]]))
            self.cli("apply", 2)
        write(self.plan, dict(schemaVersion=1, installations=self.owners[:2]))
        self.cli("apply", 2)
        write(self.plan, dict(schemaVersion=1, installations=self.owners))
        for sql in ["CREATE VIEW hidden AS SELECT * FROM message", "CREATE TABLE unknown(id)",
                    "CREATE TRIGGER unexpected AFTER INSERT ON message BEGIN DELETE FROM member; END",
                    "UPDATE pairing_project SET project=? WHERE repository='editor.git'",
                    "INSERT INTO pending_launch VALUES('orphan')"]:
            with connect(self.source) as db:
                db.execute(sql, (str(self.solo),) if "?" in sql else ())
                db.commit()
            self.cli("apply", 2)
            self.source.write_bytes(self.original)
        self.assertFalse(any(p.exists() for p in [*self.local, self.manifest, self.marker]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
