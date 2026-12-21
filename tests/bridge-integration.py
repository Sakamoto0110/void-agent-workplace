"""RC1 fixture, actual managed v3 instances and a simulated interrupted switch."""
import argparse
import json
from pathlib import Path
import runpy
import subprocess
import sys
import unittest
from unittest.mock import patch
import uuid


fixture = runpy.run_path(str(Path(__file__).with_name("bridge-migration.py")))
script = fixture["SCRIPT"].with_name("integrate.py")
sys.path.insert(0, str(script.parent))
import integrate


class Integration(unittest.TestCase):
    def setUp(self):
        self.lab = lab = fixture["Migration"]()
        self.addCleanup(lab.doCleanups)
        lab.setUp()
        write = fixture["write"]
        self.definitions = []
        routes = []
        for owner in lab.owners:
            key, root = owner["scope"], Path(owner["root"])
            self.register(key, root, owner["kind"], None, routes)
            scopes = [dict(id=key + "-docs", repository=root.name, root=str(root))]
            if owner["kind"] == "workspace":
                for path in lab.projects:
                    self.register(path.name.lower(), path, "project", key, routes)
                    scopes.append(dict(id=path.name.lower(), repository=path.name, root=str(path)))
            self.definitions.append(dict(directory=str(root / ".governance/databases"),
                                         definition=dict(kind=owner["kind"], id=key, scopes=scopes)))
        write(lab.registry, dict(schemaVersion=1, activations=lab.entries))
        self.definitions.append(dict(directory=str(lab.runtime / "databases"),
                                     definition=dict(kind="global", id="global", scopes=[], routes=routes)))
        self.instances("create")
        self.databases = [Path(d["directory"]) / "main.sqlite" for d in self.definitions]
        self.original = [path.read_bytes() for path in self.databases]
        self.archive = lab.runtime / "recovery" / ("bridge-" + lab.operation) / "bridge.sqlite"

    def register(self, key, root, kind, parent, routes):
        lab = self.lab
        path = root / ".governance/state/activation.json"
        origin = lab.entries.get(key, {}).get("governanceId", uuid.uuid4().hex)
        field = "projectPath" if kind == "project" else "workplacePath"
        fixture["write"](path, {"id": key, "type": kind, "infrastructureRoot": str(lab.runtime), field: str(root)})
        fixture["write"](path.with_name("governance-origin.json"), dict(id=key, governanceId=origin))
        lab.entries[key] = dict(type=kind, activationPath=str(path), governanceId=origin)
        if parent:
            lab.entries[key]["workspaceId"] = parent
        routes.append(dict(id=key, kind=kind, parentId=parent, governanceId=origin))

    def instances(self, action):
        identities = {}
        if self.lab.manifest.exists():
            identities = {o["scope"]: o["installationId"] for o in json.loads(self.lab.manifest.read_bytes())["installations"]}
        for spec in self.definitions:
            definition = spec["definition"].copy()
            if definition["id"] in identities:
                definition["bridgeId"] = identities[definition["id"]]
            result = subprocess.run([runner], input=json.dumps(dict(spec, action=action, definition=definition)), capture_output=True,
                                    text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)

    def cli(self, action, expected=0, *options):
        result = subprocess.run([sys.executable, "-B", str(script), action, str(self.lab.runtime), self.lab.operation, *options],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, expected, result.stderr or result.stdout)

    def test_round_trip(self):
        lab = self.lab
        # A live owner can already have an FTS projection. It must stay local
        # and survive the addition of the independent Bridge tables.
        with fixture["connect"](self.databases[0]) as db:
            db.execute("CREATE VIRTUAL TABLE existing_index USING fts5(body)")
            db.execute("INSERT INTO existing_index VALUES('team-document')")
            db.commit()
        self.original[0] = self.databases[0].read_bytes()
        args = argparse.Namespace(runtime=str(lab.runtime), operation=lab.operation, action="apply", lease=None,
                                  initialize_empty=False)
        replace = integrate.os.replace

        def interrupt(src, dst):
            replace(src, dst)
            if dst == self.databases[0]:
                raise InterruptedError("First owner published")

        with patch.object(integrate.os, "replace", interrupt), self.assertRaises(InterruptedError):
            integrate.run(args)
        self.assertTrue(lab.marker.exists() and not lab.manifest.exists())
        self.cli("verify", 2)
        self.cli("apply")
        self.cli("verify")
        self.instances("check")
        self.assertEqual(self.archive.read_bytes(), lab.original)
        self.assertFalse(lab.source.exists())
        self.assertEqual(self.original[-1], self.databases[-1].read_bytes())
        self.assertNotIn(b"private-team", self.databases[1].read_bytes())
        self.assertNotIn(b"private-solo", self.databases[0].read_bytes())
        self.assertNotIn(b"team-document", self.databases[-1].read_bytes())
        self.assertNotIn(b"team-document", self.archive.read_bytes())
        with fixture["connect"](self.databases[0]) as db:
            self.assertEqual(db.execute("SELECT body FROM existing_index WHERE existing_index MATCH 'team'").fetchall(),
                             [("team-document",)])
        self.assertFalse(any((p / ".governance/databases").exists() for p in lab.projects))
        mapping = json.loads(lab.manifest.read_bytes())
        self.assertEqual(mapping["schemaVersion"], 2)
        identities = {o["scope"]: o["installationId"] for o in mapping["installations"]}
        with fixture["connect"](self.archive) as source:
            for table in fixture["TABLES"]:
                actual = []
                for path, owner in zip(self.databases[:-1], lab.owners):
                    with fixture["connect"](path) as store:
                        self.assertEqual(store.execute("SELECT * FROM bridge_identity").fetchall(),
                                         [(identities[owner["scope"]], owner["scope"], owner["kind"], 1)])
                        actual.extend(store.execute(f"SELECT rowid,* FROM {table}"))
                expected = [] if table == "bridge_listener" else list(source.execute(f"SELECT rowid,* FROM {table}"))
                self.assertCountEqual(actual, expected)
        next_lease = str(uuid.uuid4())
        lab.pause.rename(lab.pause.with_name(f"bridge-{lab.operation}.released"))
        lab.pause.write_text(next_lease, encoding="ascii")
        self.cli("rollback", 2)
        self.cli("rollback", 0, "--lease", next_lease)
        self.assertEqual(self.original, [p.read_bytes() for p in self.databases])
        self.assertEqual(lab.original, lab.source.read_bytes())
        self.assertFalse(lab.manifest.exists() or lab.marker.exists())
        self.instances("check")

    def test_registration_changed(self):
        self.lab.entries["engine"]["workspaceId"] = "other"
        fixture["write"](self.lab.registry, dict(schemaVersion=1, activations=self.lab.entries))
        self.cli("apply", 2)
        self.assertFalse(self.lab.manifest.exists() or self.lab.marker.exists() or self.archive.exists())
        self.assertEqual(self.original, [p.read_bytes() for p in self.databases])

    def test_refuse_new_writes(self):
        self.cli("apply")
        with fixture["connect"](self.databases[0]) as db:
            db.execute("UPDATE bridge_scope SET enabled=0")
            db.commit()
        changed = [p.read_bytes() for p in self.databases]
        self.cli("rollback", 2)
        self.assertEqual(changed, [p.read_bytes() for p in self.databases])
        self.assertTrue(self.lab.manifest.exists() and self.lab.marker.exists())

    def test_explicit_empty_installation(self):
        self.cli("apply", 2, "--initialize-empty")
        self.lab.source.unlink()
        self.cli("apply", 2)
        self.cli("apply", 0, "--initialize-empty")
        self.cli("verify")
        self.instances("check")
        for path in self.databases[:-1]:
            with fixture["connect"](path) as db:
                self.assertEqual(db.execute("SELECT count(*) FROM bridge_scope").fetchone(), (0,))
        self.cli("rollback")
        self.assertFalse(self.lab.source.exists() or self.archive.exists())
        self.assertEqual(self.original, [p.read_bytes() for p in self.databases])


if __name__ == "__main__":
    runner = sys.argv.pop(1)
    unittest.main()
