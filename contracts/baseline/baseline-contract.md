# Baseline management

Contract ID: `void.baseline/1`

VAW owns local approved-baseline activation, consumer/workspace admission and
operation receipts. Projects own artifact interpretation and effective-input
inspection. Selecting this capability does not make unrestricted shells or
unintegrated applications subject to these checks. It does not authorize a
baseline promotion, source change, publication or migration.

## Authority and immutable identity

The closed schemas under `schemas/baseline/` define policy, locations,
candidate, snapshot, workspace, observation, operation-result and state. These
are capability-specific records; the existing multi-agent envelope v1 remains
unchanged. Product version labels have no platform-defined comparison rule.

A trusted policy selects a scope, store location key, required evidence,
consumers, source admission anchors, inspectors, operation handlers and argument
schemas. Script/schema paths are policy-relative and pinned by SHA-256. Paths
through reparse points and overlapping store/artifact/output roots are rejected.
The location map translates keys to absolute roots; it is not a version choice.

Capture inventories explicit files or every file below an artifact root. Full
inventories reject extra or missing files on verification. Artifacts are hashed
from ordered paths, lengths and SHA-256 values; a snapshot additionally binds
its policy, dimensions, source declarations and evidence. A provided producer
source location captures actual repository content and checks declared values.
Without that location, packaged source provenance remains a declaration whose
meaning must be qualified by the project, not a fresh source-match claim.

Snapshots are immutable and identified by canonical content. Capture permits
incomplete qualification evidence so an explicit candidate workspace can test
the captured artifacts. Every supplied evidence file must exist and is pinned
by hash. Approval and activation require every policy-required evidence ID;
verification alone does not establish eligibility for approval. Completed
qualification produces a new immutable snapshot that includes the evidence.
Presence and schema validity do not establish
semantic acceptance of the evidence. Explicit approval records a trusted-host
decision reference for that exact snapshot and policy. Local caller/record
identity is provenance, not authentication against an unrestricted local writer.

## Atomic local activation

Activation requires approval, unchanged artifacts/evidence/policy, an exact
expected generation and an exclusive authority file lock. It creates a complete
immutable activation history record before atomically replacing `current.json`.
Interrupted preparation cannot make a partial record current. A losing writer
gets a generation conflict; it cannot overwrite the winner. File locks have a
bounded wait and are released by process disposal/exit.

Workspace synchronization and operation completion acquire the authority lock
for the final generation check and adoption/receipt write. Publish operations
hold that same lock throughout dispatch. Lock order is workspace/output first,
then authority; publication does not acquire the authority lock twice.

Rollback uses the same activation API with a previously approved snapshot and
a new generation. It never rewrites history, migrates project files or deletes
old inputs. Filesystem atomicity is a local-filesystem contract, not distributed
multi-writer or network-share qualification. Mutation outside these APIs is not
contained by the capability.

## Execution workspaces and cache ownership

A workplace binding is not execution-workspace admission. Every checkout,
worktree, clone or test fixture has its own workspace ID, root, consumer,
purpose, dimensions and output roots. Registration pins that definition and
policy. Conflicting definitions, a reused root under another ID, overlapping
writable outputs and outputs containing source roots are rejected. Registration
alone does not establish adoption.

Current workspaces follow the active snapshot. Candidate contexts explicitly
select an unpromoted snapshot; historical/isolation contexts require an approved
snapshot. Those contexts never implicitly become the current baseline.
Source anchors require repository identity/ancestry and the selected dirty-tree
policy. Normal permitted edits between operations remain developable. A source
fingerprint change during an operation prevents acceptance. A workspace with no
source anchor may be a standalone non-Git consumer. Its exact workspace files
are content-fingerprinted independently of any parent repository, excluding
only owned outputs and the VAW projection. Git head/branch/remote remain null;
the content fingerprint does not claim repository provenance.

Cache stamps bind workspace/root, exact artifact contents, dimensions and
policy. They are not selected by product version or baseline generation alone.
Valid incremental source edits can reuse a slot. Trusted preparation plus
successful effective-input inspection is required to adopt or reconcile a slot;
ordinary execution rejects stale/unadopted stamps. Per-workspace and output
leases reject concurrent writers. Verified immutable SDKs may be shared.

### Retiring a registration

Registrations are immutable, and an ID is never registered twice with a
different root. A workspace that moved, or that is no longer used, is retired
with `retire -WorkspaceId <id> -Reason <text>`. Retirement writes an immutable
`retirement.json` record beside the registration. The record holds the
registration's SHA-256 and the reason. The registration itself stays as it was
written. The root does not need to exist.

A retired registration is shown with status `retired` and no longer counts for
its consumer. It refuses `sync` and `invoke`, and propagation skips it. Its root
and outputs no longer conflict with new registrations, so the same folder can
be registered again under a new ID. A retired ID cannot be used again. Retiring
twice keeps the first record. A changed registration invalidates its
retirement, and the store reports it.

## Trusted integration boundary

An inspector or operation is launched in a separate PowerShell process with
`-RequestPath` and `-ResponsePath`. It receives the registered workspace,
resolved snapshot, structured arguments, operation ID and phase. The phases
are `inspect-before`, `run` and `inspect-after`. Standard streams are logs;
only the closed response document determines the result. A missing/invalid
response, nonzero exit, timeout or changed pinned adapter fails the operation.

Inspectors must read actual effective inputs: package/configuration selection,
build cache, compile/link inputs and loaded-provider evidence when relevant.
They must not merely echo requested locations. The generic core independently
inventories their reported artifact roots and compares exact content and
dimensions. Project code owns semantic interpretation of build-system and
runtime evidence. A null in-use snapshot does not prove a running application's
adoption. An observed different in-use snapshot blocks admission.

Handlers and argument schemas come only from the trusted policy. Arbitrary
command dispatch is not part of this interface. `prepare` operations may repair
an initially blocked effective configuration, while all artifact/source/policy
checks still apply and final inspection must pass. `execute` and `publish`
require passing pre- and post-inspection; publish requires current context and
holds the authority lock through its check/dispatch/result boundary. Those
handlers must not recursively invoke authority mutation.

Handlers report actual outputs under the registered owned output roots. The
core hashes outputs and cited evidence. Source mutation is not an initial
handler operation. Pinned scripts are checked before and after execution;
these checks do not guarantee that a hostile local writer cannot mutate and
restore files between checks. Immutable input materialization and trusted
effect paths remain necessary when a stronger guarantee is required.

## Propagation and result attribution

Sync inspects a consumer, checks its actual artifact roots and source state,
then writes only its VAW-owned selection projection/cache stamps and adoption
receipt. Existing unowned files are not overwritten. Configurations needing
changes use a declared prepare operation. Failed consumers remain pending or
stale; no global atomic update across repositories or running processes is
claimed. Source/artifact upgrades do not hot-swap a live native provider.

Every invocation writes a receipt before effects, retaining exact generation,
snapshot, source fingerprint and subsequent observations, outputs and evidence.
A failure leaves its receipt and logs. If activation advances during an ordinary
operation, completed work remains attributed to the old inputs and returns
`superseded`, not current acceptance. Retrying an uncertain effect requires
inspection through the trusted integration, not blind replay.

Status describes recorded adoption and explicitly requires sync/invoke for
fresh effective-input verification. A test against an old SDK cannot qualify
new producer changes. Installed-SDK/source-isolation claims additionally need
project evidence with producer lookup unavailable; the platform never infers
that result from a successful exit code or an artifact hash alone.

The store and all referenced artifacts/history are retention dependencies.
This capability performs no cleanup. No campaign or execution controller is
required. Native adapters share the same contract and installed entrypoint;
packages not selecting `baseline-management/1` cannot invoke that entrypoint.

## Interfaces

`scripts/baseline.ps1` exposes `status`, `capture`, `approve`, `activate`,
`verify`, `register`, `sync` and `invoke`. All require explicit policy and
locations paths. Activate requires `ExpectedGeneration`, including explicit
zero for first activation. There is no force switch or fallback baseline.

The PowerShell module exports corresponding `*-VoidAgentBaseline*` functions.
Argument and response schemas are closed; unsupported versions/properties are
rejected. JSON uses strict UTF-8 with no duplicate or case-ambiguous properties.
PowerShell 7.5 or newer is required. Passing a schema or platform test does not
certify a project's integration, SDK compatibility or GUI behavior.
