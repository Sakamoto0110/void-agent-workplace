import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from native_return import check_delta, project_registry


class ReturnTests(unittest.TestCase):
    def setUp(self):
        self.before = {"schemaVersion": 1, "activations": {
            "workspace": {"type": "workspace", "activationPath": "new/owner"},
            "project": {"type": "project", "activationPath": "new/member", "ownerPolicy": ["protectRemoval"]}}}
        self.after = copy.deepcopy(self.before)
        self.old = copy.deepcopy(self.before)
        for entry in self.old["activations"].values():
            entry["activationPath"] = entry["activationPath"].replace("new/", "legacy/")

    def project(self):
        return project_registry(self.before, self.after, self.old)

    def test_only_compatible_controls_cross_the_boundary(self):
        self.after["activations"]["workspace"]["paused"] = True
        self.after["activations"]["project"].update(ownerPolicy=["protectPackages"], skillsDisabled=True)
        result = self.project()
        self.assertTrue(result["activations"]["workspace"]["paused"])
        self.assertEqual(result["activations"]["project"], {
            "type": "project", "activationPath": "legacy/member", "ownerPolicy": ["protectPackages"], "skillsDisabled": True})
        self.assertEqual(self.project(), result)
        self.assertNotIn("paused", self.old["activations"]["workspace"])

    def test_cannot_drop_or_invent_controls(self):
        for item in [{"ownerPolicy": ["hide/codex/example"]}, {"memberPolicies": {}},
                     {"ownerPolicy": ["deny/unverified"]}, {"paused": 1}, {"deleted": True},
                     {"activationPath": "other"}, {"workspaceId": "different"}, {"ownerPolicy": ["unknown"]}]:
            with self.subTest(item=item):
                self.after = copy.deepcopy(self.before)
                self.after["activations"]["project"].update(item)
                with self.assertRaises(ValueError):
                    self.project()

    def test_stale_prior_checkpoint_and_registration_drift(self):
        self.after["activations"].pop("project")
        with self.assertRaises(ValueError):
            self.project()
        self.after = copy.deepcopy(self.before)
        self.old["activations"]["project"]["ownerPolicy"] = []
        with self.assertRaises(ValueError):
            self.project()

    def test_out_of_band_state_changes_stop_the_return(self):
        self.assertEqual(check_delta({"a": "before"}, {"a": "after"}, {"a"}), ["a"])
        for old, new in [({"p": "1"}, {}), ({}, {"p": "1"}), ({"p": "1"}, {"p": "2"})]:
            with self.assertRaises(ValueError):
                check_delta(old, new, {"a"})


if __name__ == "__main__":
    unittest.main()
