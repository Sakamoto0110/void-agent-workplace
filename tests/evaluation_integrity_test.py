import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("integrity", Path(__file__).resolve().parents[1] / "scripts/evaluation_integrity.py")
integrity = importlib.util.module_from_spec(spec)
spec.loader.exec_module(integrity)


class QualificationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="vaw-integrity-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / "source"
        self.config = self.root / "configuration"
        self.package = self.root / "package"
        for folder in (self.source, self.config, self.package):
            folder.mkdir()
            (folder / "input.txt").write_text("qualified", encoding="utf-8")
        self.inputs = integrity.inventory([self.source, self.config])
        self.packages = integrity.inventory([self.package])
        self.log = self.root / "check.log"
        self.log.write_text("PASS: negative checker probe rejects invalid work", encoding="utf-8")
        self.checks = [{"command": ["checker", "negative"], "exitCode": 0, "log": str(self.log), "sha256": integrity.digest(self.log)}]
        self.receipt = integrity.write_receipt(self.root / "receipt.json", self.inputs, self.packages, self.checks)

    def test_unchanged(self):
        integrity.verify_receipt(self.receipt)

    def test_all_input_and_artifact_changes(self):
        for folder in (self.source, self.config, self.package):
            with self.subTest(folder=folder):
                path = folder / "input.txt"
                path.write_text("changed after tests", encoding="utf-8")
                with self.assertRaises(ValueError):
                    integrity.verify_receipt(self.receipt)
                path.write_text("qualified", encoding="utf-8")

    def test_addition_and_removal(self):
        for folder in (self.source, self.config, self.package):
            extra = folder / "unqualified.txt"
            extra.write_text("extra", encoding="utf-8")
            with self.assertRaises(ValueError):
                integrity.verify_receipt(self.receipt)
            extra.unlink()
            path = folder / "input.txt"
            path.unlink()
            with self.assertRaises(ValueError):
                integrity.verify_receipt(self.receipt)
            path.write_text("qualified", encoding="utf-8")

    def test_logs_results_and_missing_checks(self):
        self.log.write_text("rewritten log", encoding="utf-8")
        with self.assertRaises(ValueError):
            integrity.verify_receipt(self.receipt)
        self.checks[0]["sha256"] = integrity.digest(self.log)
        self.checks[0]["exitCode"] = 1
        with self.assertRaises(ValueError):
            integrity.verify_receipt(self.receipt)
        self.receipt["checks"] = []
        with self.assertRaises(ValueError):
            integrity.verify_receipt(self.receipt)

    def test_drift_during_tests_cannot_be_sealed(self):
        (self.config / "input.txt").write_text("changed during run", encoding="utf-8")
        with self.assertRaises(ValueError):
            integrity.write_receipt(self.root / "new.json", self.inputs, self.packages, self.checks)
        self.assertFalse((self.root / "new.json").exists())

    def test_receipts_cannot_be_overwritten(self):
        with self.assertRaises(FileExistsError):
            integrity.write_receipt(self.root / "receipt.json", self.inputs, self.packages, self.checks)


if __name__ == "__main__":
    unittest.main()
