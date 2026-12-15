"""Offline transition verification. Uses only disposable input and staging folders."""
from pathlib import Path
import importlib.util
import sqlite3
import tempfile
import unittest

module_path = Path(__file__).resolve().parents[2] / "scripts/storage-transition.py"
spec = importlib.util.spec_from_file_location("storage", module_path)
storage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(storage)


class TransitionTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name) / "runtime"
        self.local = self.root / ".local"
        self.local.mkdir(parents=True)
        self.output = self.root.parent / "staging"

    def test_wal_committed_frames_and_conflicting_writer(self):
        source = self.local / "setup-bridge/bridge.sqlite"
        source.parent.mkdir()
        db = sqlite3.connect(source)
        self.addCleanup(db.close)
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA wal_autocheckpoint=0")
        for table in ("bridge_scope", "pairing", "message", "member"):
            db.execute(f"CREATE TABLE {table}(id INTEGER PRIMARY KEY)")
        db.execute("INSERT INTO message VALUES(1)")
        db.commit()
        db.execute("INSERT INTO message VALUES(2)")
        before = storage.sources(self.local, "bridge")
        result = storage.stage(self.root, "bridge", self.output)
        self.assertEqual(result["tables"], 4)
        self.assertEqual(before, storage.sources(self.local, "bridge"))
        copy = sqlite3.connect(self.output / "candidate/mcp/bridge.sqlite")
        self.addCleanup(copy.close)
        self.assertEqual(copy.execute("SELECT id FROM message").fetchall(), [(1,)])
        db.commit()
        with self.assertRaisesRegex(ValueError, "Source drift"):
            storage.verify(self.root, self.output)

    def test_retains_sources_and_refuses_overwrite(self):
        (self.local / "activations.json").write_text("{}")
        before = storage.manifest(self.local)
        storage.stage(self.root, "registry", self.output)
        self.assertEqual(before, storage.manifest(self.local))
        with self.assertRaises(FileExistsError):
            storage.stage(self.root, "registry", self.output)
        (self.output / "candidate/registry/unexpected").write_text("changed")
        with self.assertRaisesRegex(ValueError, "Candidate drift"):
            storage.verify(self.root, self.output)

    def test_placements_and_incomplete_capture(self):
        with self.assertRaises(ValueError):
            storage.stage(self.root, "registry", self.root / "another")
        with self.assertRaises(ValueError):
            storage.stage(self.root, "distribution", self.output, "../other")
        with self.assertRaises(FileNotFoundError):
            storage.verify(self.root, self.output)
        (self.local / "setup-bridge").mkdir()
        (self.local / "setup-bridge/bridge.sqlite").write_bytes(b"invalid")
        with self.assertRaises(ValueError):
            storage.stage(self.root, "bridge", self.output)
        self.assertFalse((self.output / "receipt.json").exists())


if __name__ == "__main__":
    unittest.main()
