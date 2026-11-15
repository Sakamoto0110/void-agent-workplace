---
name: void-baseline
description: Resolve the approved baseline before governed work, admit each development or test workspace, and verify the SDKs actually consumed by operations and their results.
---

# Govern baseline use in each workspace

Start with the discovered `void.baseline/1` contract and the project's baseline
policy. The installed command is `../project-binding/scripts/baseline.ps1`.
Use this package's runtime and its policy-selected inspectors/operations; project
SDK formats and compatibility rules are supplied by those integrations.

Resolve the active generation when starting or resuming a task and before each
governed build, test, launch, export or promotion. Compare the actual inputs with
that selection. Report a mismatch with the expected and observed identities.
Neither a valid project binding, an equal version label, a cached path nor an
earlier chat's report replaces this check. Do not silently choose another SDK or
rewrite project requirements to make the check pass.

Each checkout, worktree, clone, CI directory and validation attempt is a separate
execution workspace. Admit its source identity, purpose, selected inputs and
mutable output ownership. Development changes can retain pinned dependencies;
qualifying changed producer code requires building/capturing its candidate SDK
and testing a consumer against that candidate. Results against the older installed
SDK remain evidence for that older artifact. Name historical and intentional
incompatibility contexts explicitly.

Ask the selected integration for effective build settings and actual loaded
artifact identities. A requested SDK argument does not prove consumption. Check
existing cache/toolchain/profile/configuration identity before reuse; preserve
dirty or conflicting files and prevent concurrent writers to the same output slot.
Verified immutable inputs may be shared. An installed-SDK independence claim also
requires proving that the fixture did not obtain dependencies from producer or
sibling source.

Keep proposals, approval, activation, adoption and the artifacts still in use by a
running process separate. Notification delivery and process exit zero are not
consumer acceptance. Execute through the governed operation interface and retain
its exact input/output receipt. If selection advances during execution, the result
still belongs to its pinned generation; re-resolve before reporting it as current.

A new promotion requires owner authority or a previously authorized policy and
the exact candidate/evidence. A successful build does not let the agent approve
itself. Already approved mechanical propagation can proceed without repeating
approval. Rollback creates a new generation while retaining history. For an
application still using old native dependencies, use its supported restart/reload;
do not force adoption by replacing loaded binaries or terminating it.

These controls apply at integrated operations. They do not disable arbitrary
shell tools, authorize cleanup/publication, migrate project data or unfreeze
campaigns. Record pending consumers and entrypoints outside that coverage.
