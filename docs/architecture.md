# Architecture

## Baseline management

The opt-in `baseline-management/1` capability owns the operational baseline
lifecycle: immutable captured snapshots, explicit approval, serialized activation
generations, workspace admission, consumer adoption and governed operation
receipts. Project policy supplies artifact identities, source constraints and
pinned inspectors/handlers. SDK formats, toolchains and compatibility judgments
remain with those integrations; the core does not depend on a named product.

Baseline records use their own closed `void.baseline/1` schemas. Existing
multi-agent record v1 types and workplace binding results retain their meanings.
Each checkout, worktree or test attempt is admitted separately, with immutable
artifact inputs and owned mutable outputs. Effective build settings and loaded
dependencies must be observed by a trusted integration; requested arguments are
not sufficient qualification evidence.

Activation uses an exclusive local-store critical section and monotonically new
generations, including rollback. It does not claim distributed multi-writer or
whole-agent containment. Baseline management works without execution-control and
does not unfreeze campaigns. Installed adapters resolve the selected policy and
live authority rather than embedding a competing product default. Source and
installed usage, operation boundaries and limitations are described in
[baseline management](baseline.md).

The separate `baseline-propagation/1` capability composes those operations into
an explicit activation/reconciliation call. Its closed plan, receipt and output
layout schemas belong to `void.baseline-propagation/1`; existing baseline policy,
snapshot and registration shapes keep their meanings. Consumer recipes cover
every enrolled current workspace, validate declared dependencies and preserve
step outcomes across bounded retries. Snapshot output layouts retain the original
parent ownership and source exclusions. The coordinator starts no watcher or
daemon and cannot introduce operations outside the pinned project policy.

## Execution control

The optional `execution-control/1` capability provides a shared PowerShell
controller and MCP stdio entrypoint. Trusted host policies supply finite operation
graphs and effect handlers; agents cannot grant their own prerequisites or change
limits through the tool interface. Recoverable navigation mistakes return concrete
next actions within the same session. Terminal failures prevent later dispatch.
See [execution control](execution-controller.md) for the implemented boundary.

This capability is an implementation candidate pending independent qualification.
Its author tests do not grant acceptance. Native drivers own provider setup and
restriction of alternate tools; this version does not claim whole-session agent
containment or native-agent qualification.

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

Default compatibility checks all routes and retains the `bound` result. Explicit
Common and Routes scopes return `bound_scoped` and identify checked/unchecked
route IDs. Common required paths and authority always apply; Routes adds every
selected route. Unsafe declared paths and ambiguous selection remain errors.
Catalog commands use Common; agents check applicable routes before task work.
Common registration is an explicit bootstrap option, while full installation
and default registration/resolution retain their stricter boundary. Scope checks
are recomputed from current files and never cached in the binding registry.

A profile revision change is fail-closed: it requires an explicit binding
update. Binding proves identity and compatibility only. It grants no authority
to modify source, commit, push, publish, change visibility, or contact an
external service.

## Workplace binding

A workplace binding treats one folder of one or more independent repositories as
an aligned unit. It sits on top of project binding: each member keeps its remote
identity, profile, and history, and resolves as an ordinary project.

A versioned definition in `workplaces/<id>/workplace.json` declares the members
and pins the platform version and the one profile revision they share. Alignment
also requires identical capability selections and, when package roots are given,
matching installed packages. It does not compare commits, branches, product
versions, or dependencies.

An optional [root Git history](../contracts/binding/workspace-composition.md)
stores the reviewed integration. The seven integration files and optional
[shared documentation](../contracts/binding/workspace-composition.md#shared-documentation)
are independent of the private installation. Discovery checks the exact root and declaration
before resolving members. The root has no product binding. Private
`.governance` remains excluded, including any historical local Git repository.
Other immediate child folders containing `.git` are the member candidates. A
repository that is not a declared member blocks the workplace, while an ordinary
folder is ignored. The local registry pins remote identities, never a folder path,
so the folder can move.

Misalignment is fail-closed for all members and has no override. Scoped resolution
narrows only route authority, never alignment. Member scripts add or remove a
project by incrementing the definition's revision after verifying the resulting state.
Removing a member preserves its independent project binding, whether or not another
workplace uses it. Registration still creates a project binding for every member.
See the [workplace binding contract](../contracts/binding/workplace-binding-contract.md).

The contract is part of the `project-binding` capability rather than a new one. Any
profile may become a member, and selecting a capability per profile would make
members differ over the feature that requires them to agree.

## Native skill discovery

The capability registry gives every platform capability a stable ID and exact
version. A profile composition selects those IDs and versions. Each agent
manifest maps the selected set to authored native skills; every required
capability must be covered exactly once.

Composition defines availability rather than a mandatory reading set. Binding
returns project identity and authority routes; the skill catalog returns names
and descriptions. Agents load a skill for a matching task or explicit request,
then follow the contracts and references required by that operation. Already
available, still-valid session content does not require a new read.

`vaw.ps1 skills list` and `skills show <name>` share the installer's selection
logic. Discovery validates selection metadata without running full platform
validation or returning unrelated skill bodies. Installed discovery reconciles
the selected inventory with its pinned package and reads native installed
skills, not alternate copies in the runtime. The full installation checks stay
separate. Existing installed packages retain their previous instructions until
explicitly replaced by a new installation.

Discovery rejects duplicate capability selections and identity ambiguity.
Unreadable skill headers yield a partial catalog with diagnostics. Inspection
reports missing dependency files without withholding the selected instructions;
it does not validate operation readiness. Record persistence continues to
validate its schema before writing. Required prose reads remain procedural,
and full binding still checks every declared authority route. Scoped discovery
defers only unselected route existence, with an explicit limited result.

Setup uses existing project configuration and common authority documents. Native
bootstrap instructions ask for task-relevant missing choices, persist accepted
answers there, and reuse explicit settings in later sessions. This is a guided
procedure, not a new initializer or platform settings format.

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

## User-owned instances

Each user creates and owns their instances locally. A fresh clone or release
must start with no instances and no knowledge of any user's installations.
For storage, distribute only generic schemas, templates and scripts for
creation and migration. Tests must generate their own synthetic instances
locally, including empty databases.

The global SQLite database holds installation identifiers, membership,
critical infrastructure codes and administrative Bridge events. Resolve
paths through the private registry. Keep documents, search indexes, message
content, validation details and local catalogs in one main database per
workspace or standalone project. A document namespace can differ from its
owner. Bind its ID, repository and directory together before indexing.
See the [instance lifecycle](../tools/databases/README.md). Diagnostic
capture does not authorize transmission to a remote.

Keep all instances and derived data out of Git, release packages and uploaded
test artifacts, even in private repositories. This includes buffers, journals,
backups, exports and diagnostic traces. Use synthetic identifiers and paths
in published examples. Only the user decides whether to transfer their own
data separately. VAW must never include it in a publication.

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

## Validation workspaces

Repeated attempts on a frozen input should cost its bytes once. The
`validation-workspace` capability seals a commit's tree, a tool, restored packages,
or a fixture into a content-addressed store, and `mount` gives each attempt real
directories whose large files are hard links to the same blobs. `snapshot` uses a
private Git index, so a frozen repository's index, `HEAD`, and worktree list stay
untouched. Files are read-only, so an accidental overwrite fails, and `unlock`
isolates a deliberate change to one file of one attempt.

Prevention cannot reach copies made by a project's own build or test harness.
`adopt` covers those after an attempt finishes: duplicates at or above a threshold
become links to one blob at the same paths, and `-WhatIf` reports the reclaimable
bytes while writing nothing. Byte identity cannot reclaim native intermediates that
embed their build path, so the contract also requires a reason for each new build
tree.

Profiles opt in through their composition. Selecting the capability is a profile
change, and it requires a profile revision and an explicit binding update.

## Workspace cleanup

The [build artifact lifecycle](../contracts/cleanup/build-artifacts.md) separates
the intended build from its observed result. A producer registers a durable
seed with `build-artifacts.ps1 new-item -SeedPath` before generating build or
publish intermediates. Each consumer records a `use` and ends it with
`release`. Ordinary scratch still uses `new-item` and `close-item`.

After successful validation the original producer can explicitly request
`finish-output -Apply` for one open item in an authorized dedicated root.
The runtime rechecks the seed, directory identity, readers, evidence,
delivery and owner grants. Claims and receipts support recovery. Pending
receipts survive maintenance. The optional ledger stays with the local
owner. Failed or cancelled output awaits explicit review.

The [artifact report](workspace-cleanup.md#reports) preserves the version 2
inventory format for Control Center. The retired `workspace-cleanup.ps1`
route provides historical plans and identity inspection only. No sweep,
timer or storage budget initiates deletion.

## Packaging and validation

Installation validates schemas, capability versions, agent coverage,
project-specific adapters, contract references, skill entrypoints, and all
destination names before exposing content. It stages a self-contained runtime,
copies the pinned profile, writes `void-package.json`, and refuses overwrite unless
`-Replace` explicitly targets an existing package for the same agent and profile.

Generic tests use the `sample` synthetic profile. Named project tests are kept
as integration evidence only, so the platform remains independently verifiable.

## Deferred boundaries

This architecture intentionally leaves five subjects open: reusable templates,
forced-interruption recovery, project generation, the `.docs/` and `docs/`
documentation topology, and a universal code-writing standard. No implemented
capability may require one of these subjects as a hidden prerequisite.
