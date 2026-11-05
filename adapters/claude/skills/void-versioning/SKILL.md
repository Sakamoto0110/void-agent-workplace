---
name: void-versioning
description: Audit and maintain four-component Void product versions without conflating public display, internal provenance, or independent contract versions.
---

# Audit version classification

Read the shared versioning contract and verify the complete change set before
accepting a version increment. Apply the highest-impact category and confirm
that lower components reset according to the contract. While `MAJOR` is `0`,
a break increments `MINOR`; reaching `1.0.0.0` is an explicit decision.

Use the installed version scripts rather than rewriting the version document.
Require `-VersionPath` to identify the intended product's canonical file outside
the installed package. Preserve the package's runtime and manifest versions.
Require the exact prior version, retain four components in internal evidence,
and treat the three-component form as a display projection only.

Reject `REVISION` when external behavior changes. A version update does not
authorize source changes, Git operations, packaging, publication, or release.
