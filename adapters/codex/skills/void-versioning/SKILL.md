---
name: void-versioning
description: Classify and apply four-component Void product versions while preserving exact internal provenance and a three-component public projection.
---

# Maintain product versions

Read the shared versioning contract before changing a product version. Inspect
the complete authorized change set and classify it by its highest-impact change:
breaking contract, compatible behavior, functional correction, or externally
non-semantic revision. While `MAJOR` is `0`, a break increments `MINOR`;
reaching `1.0.0.0` is an explicit decision.

Use the installed scripts under `../project-binding/scripts/` with an explicit
`-VersionPath` to the intended product's canonical version file and the exact
expected current version. Installed runtime version files are derived
provenance and must not be changed. Keep all four components in internal
records and packages; derive the three-component public projection rather than
storing a second mutable version.

Do not classify functional code as `REVISION`. Product version changes do not
alter schema, contract, capability, profile, or state-machine versions and do
not grant commit, tag, push, package, publish, or release authority.
