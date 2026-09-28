# Architecture

## Canonical ownership

Void Agent Workplace uses topology C: shared platform semantics with authored,
native agent adapters.

`contracts/`, `schemas/`, and `capabilities/` are canonical for interoperable
meaning. `adapters/codex/` and `adapters/claude/` are canonical for how each
agent performs that work. A project profile composes exact capability versions,
routes to project authority, and may add complete native project skills.

An agent's wording, tool sequence, and role emphasis may differ. Any persisted
coordination record it produces must validate against the same shared contract
and preserve field meaning one-for-one. Platform validation checks that every
writer contract can be read by every native adapter implementing the same
capability.

Registry coverage alone does not prove payload compatibility. Complete record
validation dispatches to a closed schema per record type, and documentation
also requires the authoring schema selected by the trusted profile. Shared
read/write helpers reject incompatible records before interpretation or
persistence. Tests exchange identical payloads under different producer
identities through both installed native packages; native skill wording may
still differ. This does not adopt a new documentation storage topology.

## Dependency direction

```text
contracts + schemas
        ^
        |
capability registry + state definitions
        ^
        |
agent manifests ---- project composition
        ^                    ^
        |                    |
native global skills   project profile + native project skills
        \____________________/
                  |
          materialized package
```

Dependencies point toward shared contracts. Profiles select capabilities; they
do not redefine their record fields, state transitions, or evidence semantics.
NekoLib is an integration profile and cannot be a dependency of platform
modules or generic fixtures.

## Project identity and binding

A binding requires a Git repository and an explicitly selected configured
remote. Filesystem paths are not an identity fallback. Equivalent HTTPS and SSH
addresses normalize to the same identity; credentials, query strings, and
fragments are excluded; non-default ports are preserved.

The machine-local registry maps a remote identity and remote name to a profile
ID and exact revision. It stores neither checkout paths nor raw remote URLs.
Resolution uses local Git configuration, performs compatibility checks against
project-owned authority paths, and does not contact or configure a remote.

A profile revision change is fail-closed: it requires an explicit binding
update. Binding proves identity and compatibility only. It grants no authority
to modify source, commit, push, publish, change visibility, or contact an
external service.

## Native skill discovery

The capability registry gives every platform capability a stable ID and exact
version. A profile composition selects those IDs and versions. Each agent
manifest maps the selected set to authored native skills; every required
capability must be covered exactly once.

Profiles may add native project-specific skills through their adapter registry.
Shared project contracts define durable output parity when Codex, Claude, or a
future agent uses different native procedures for the same logical skill.

Packaging copies authored skill files directly. It does not generate skill
prose and does not introduce a general template subsystem.

## Product versioning

The VAW product version is stored in `version.json` as
`MAJOR.MINOR.PATCH.REVISION`. Internal records, installed runtimes, and package
manifests retain the exact four-component value. Human-facing and public
surfaces may project it to `MAJOR.MINOR.PATCH` without changing the canonical
version.

The highest-impact change controls an increment. Breaking compatibility changes
`MAJOR`; compatible behavior changes `MINOR`; functional fixes change `PATCH`;
and externally non-semantic documentation or infrastructure work changes
`REVISION`. Every higher increment resets lower components.

Product versioning is independent from schema versions, contract versions,
capability versions, profile revisions, and state-machine versions. The
versioning capability never changes those axes automatically.

## Runtime and filesystem zones

There are four distinct storage zones:

1. Versioned platform definitions live in this repository.
2. Installed adapter packages are derived, self-contained copies in an
   explicit destination.
3. Bindings, workflow records, and continuity checkpoints are machine-local
   mutable state and are never product source.
4. Project content lives in independently versioned repositories, optionally
   grouped beneath the ignored local `projects/` family root.

All contract JSON is strict UTF-8. Durable writes use a temporary file followed
by atomic replacement. Paths declared by manifests are relative, normalized,
and contained within their owning root. Content fingerprints use SHA-256.

## State and continuity

Workflow changes use versioned state-machine definitions with one transition
per state and event. Records preserve revision, producer, timestamps, and
append-only transition history in the shared multi-agent envelope.
Semantic validation replays history under the selected machine definition;
schema acceptance alone does not establish a possible trajectory. Persistence
compares the expected revision with the stored state and preserves its history
prefix. This rejects stale writers but is not an atomic compare-and-swap or a
general concurrency guarantee.

Continuity covers an ordinary, cooperative pause. A valid checkpoint can be
written only after the workflow enters `paused`; resumption rechecks repository
root, branch, profile identity and revision, and whether the recorded commit is
still an ancestor of `HEAD`. Scoped snapshots compare owned file bytes,
existence, type, and directory membership with the actual pause baseline.
Independent pre-existing paths remain context; their changes alone do not block
resumption. Legacy checkpoints without snapshots cannot establish compatibility.
These checks do not provide an atomic repository snapshot, detect fully reverted
edits, validate permissions, or provide forced-process recovery.

## Campaigns and premises

Campaigns are temporarily frozen by owner decision. Planning, execution, and
new campaign records are blocked in the runtime and native skills. Existing
implementation, schemas, and catalog/profile references remain for historical
inspection and compatibility, not active use. See the campaign contract for
the operative stop. Campaign defects are deferred, not resolved by the freeze.
Generic workflows, continuity, and premises remain active independently.

A premise is an explicitly accepted statement whose shortcut is usable only
while its effective state is active. Current repository drift, expiry, or a
qualifying contradiction suspends reuse. Critical or independently repeated
contradictions break it at the declared threshold. Private memory and agent
confidence cannot activate or restore a premise.

## Packaging and validation

Installation validates schemas, capability versions, agent coverage,
project-specific adapters, contract references, skill entrypoints, and all
destination names before exposing content. It stages a self-contained runtime,
copies the pinned profile, writes `void-package.json`, and refuses overwrite.

Generic tests use the `sample` synthetic profile. Named project tests are kept
as integration evidence only, so the platform remains independently verifiable.

## Deferred boundaries

This architecture intentionally leaves five subjects open: reusable templates,
forced-interruption recovery, project generation, the `.docs/` and `docs/`
documentation topology, and a universal code-writing standard. No implemented
capability may require one of these subjects as a hidden prerequisite.
