# Baseline management

`baseline-management/1` adds a generic operational baseline authority under
[`void.baseline/1`](../contracts/baseline/baseline-contract.md). It captures exact
artifact inputs, records approval, activates one generation, admits execution
workspaces and checks consumer operations through project-selected integrations.

VAW owns lifecycle and evidence semantics. A project's policy supplies its
artifacts, supported combinations, source constraints, inspectors and operation
handlers. Product versions are labels rather than artifact identity. The core has
no SDK format, product name, build-system or fixed repository count built in.

## Enrollment and package delivery

Select `baseline-management/1` in the project's capability composition alongside
project binding and skill discovery. Both native adapters provide `void-baseline`
with the same shared contract. Profile changes use the normal explicit revision,
package and binding update; enrolling a workplace must preserve its required
equal capability selections across members.

The source command is `vaw.ps1 baseline <action>` or
`scripts/baseline.ps1 -Action <action>`. Installed packages provide the same route
under `project-binding/vaw.ps1` and `project-binding/scripts/baseline.ps1`, with
self-contained runtime modules, contracts and schemas. An installed package that
does not select the capability cannot use that entrypoint. Existing non-enrolled
profiles retain their previous binding and skill-discovery behavior.

Every baseline command names `-PolicyPath` and `-LocationsPath`. The trusted
profile/workplace routes to those project-owned inputs; installed VAW packages do
not embed another mutable product baseline. A routine baseline generation change
does not require reinstalling the packages. Relocating or changing the authority
or integration code is a separate policy transition. The baseline runtime requires
PowerShell 7.5 or later.

## Policy, inputs and commands

The policy identifies the scope/store and required evidence, consumers, source
anchors, pinned inspectors and bounded operations. Each inspector/handler path is
relative to that policy and pinned by SHA-256. Locations map named roots to local
absolute paths; those mappings locate inputs, not choose a different approved SDK.
All baseline record shapes are closed under `schemas/baseline/`; they do not add
new types to the existing multi-agent v1 envelope.

| Action | Additional inputs | Result |
|---|---|---|
| `status` | none | Current selection and recorded consumer/workspace state. |
| `capture` | `-CandidatePath` | Immutable snapshot containing exact inventoried inputs and evidence hashes. |
| `approve` | `-SnapshotId`, `-ApprovalReference` | Approval receipt for that exact snapshot and existing decision document. |
| `activate` | `-SnapshotId`, `-ExpectedGeneration`, `-Reason` | Serialized transition to a new monotonically numbered generation. |
| `register` | `-WorkspacePath` | Distinct execution-workspace registration; this alone is not adoption. |
| `retire` | `-WorkspaceId`, `-Reason` | Retires a registration, for example after its folder moved. The registration stays as written. Register the workspace again under a new ID. |
| `sync` | `-WorkspaceId` | Inspect effective inputs and record adoption/projection only on success. |
| `invoke` | `-WorkspaceId`, `-Operation`, optional `-ArgumentsPath` | Declared operation, actual pre/post inspection and an attributed receipt. |
| `verify` | `-SnapshotId` | Recheck captured artifact/evidence content. |
| `propagate` | `-PlanPath`, `-PlanSha256`, `-ExpectedGeneration`, optional `-SnapshotId` and `-Reason` | Activate an approved target when needed and reconcile declared consumer recipes; requires the separate propagation capability. |

Commands print structured JSON; failed, blocked, rejected or superseded operations
return failure. The CLI has no arbitrary shell-command route or force override.
For example, a read-only selection query is:

```powershell
pwsh ./vaw.ps1 baseline status `
    -PolicyPath C:/workspace/governance/baseline-policy.json `
    -LocationsPath C:/workspace/local/baseline-locations.json
```

Approving a snapshot requires explicit owner authority or a previously authorized
promotion policy. A build pass, decision filename or actor name does not provide
that authority by itself. Local approval records record a trusted host decision;
they do not authenticate a human or prevent an unrestricted writer from bypassing
the system. Applying an already approved declared mechanical operation need not
ask for the same approval again.

Capture may retain a candidate before all required qualification evidence exists.
Approval and activation require the complete evidence set declared by policy.
Adding evidence requires capturing a new immutable snapshot; it does not modify
the earlier candidate's identity or receipts.

## Relocating historical evidence and approvals

Keep durable inputs outside disposable directories. Preserve the exact bytes of a previously recorded file in private storage. In the machine's locations map, use a key consisting of `pinned-` followed by the lowercase SHA-256 of the UTF-8 recorded absolute path, one zero byte and the UTF-8 recorded SHA-256 string. The value is the full path of the retained file. This binds the move to a single path and digest pair. Verify each snapshot and its approval before removing the original. The mapped file must pass the original integrity check, even if the old file still exists. Snapshots, approvals and generation IDs stay unchanged.

## Execution workspaces and SDK tests

Each checkout, worktree, clone, CI directory or validation attempt has a distinct
workspace ID, resolved root, consumer, purpose, dimensions and owned output roots.
Two worktrees sharing a Git remote are separate consumers of their configured
SDK/cache state. Workplace binding does not admit either build automatically.

`current` uses the active selection. Candidate and historical purposes name their
snapshot explicitly, and isolation qualification must retain its declared
artifact context. Source constraints can permit ordinary development changes
while retaining the required starting ancestry. Candidate code must be tested
through its captured candidate SDK; an old installed SDK's successful test does
not qualify that change.

The policy-selected inspector reads effective settings and artifacts actually in
use. For a particular build system, its integration must inspect resolved imports,
package/cache paths, configuration/toolchain and loaded provider as appropriate.
The core independently hashes observed artifact roots against the snapshot and
rejects missing/extra artifacts or dimension differences. It cannot infer runtime
loading from an intended launch argument or assess the semantic sufficiency of
an inspector's evidence. The integration owns that observation.

Output roots cannot overlap another workspace's writable outputs or artifact
roots. Operations lease their workspace/output slot. A valid incremental slot
can be reused for source edits, but changing SDK/toolchain/configuration requires
the integration to detect and reconcile the effective cache. Immutable inputs can
be shared. Conflicting authored files and old SDKs are retained rather than
overwritten or deleted.

## Operations and propagation

Inspectors and handlers run as separate PowerShell processes with structured
request/response files. The policy pins their code and argument schemas. Prepare
operations may reconcile initially blocked configuration, but final inspection
must pass; execute/publish operations require valid before and after observations.
Declared outputs are checked against owned roots and hashed in the receipt.

Activation is atomic at the local authority, not simultaneously across all
consumers. Each consumer remains pending until its actual state passes admission.
A VAW-owned selection projection is derived data, not a new authority. A running
application still using the previous native provider remains on that provider
until its supported reload/restart. Notification delivery is not adoption.

An operation retains its pinned generation. If selection changes while ordinary
work runs, the resulting receipt is superseded for current acceptance. Publish
uses the authority lock across its admission/dispatch boundary. Rollback selects a
previously approved snapshot through another activation with a new generation;
it does not rewind arbitrary source/data changes or erase old receipts.

## Explicit propagation

Select both `baseline-management/1` and `baseline-propagation/1` to discover the
native `void-baseline-propagation` skill. Its separate
[`void.baseline-propagation/1`](../contracts/baseline/propagation-contract.md)
contract and closed plan/receipt/output-layout schemas preserve the existing
baseline policy, snapshot and registration formats. Baseline-only packages retain
the earlier actions and reject `propagate`.

A manual baseline notice uses one call to activate an already approved snapshot
and apply the trusted propagation plan:

```powershell
pwsh ./vaw.ps1 baseline propagate `
    -PolicyPath C:/workspace/governance/baseline-policy.json `
    -LocationsPath C:/workspace/local/baseline-locations.json `
    -PlanPath C:/workspace/governance/propagation-plan.json `
    -PlanSha256 <trusted-plan-sha256> `
    -ExpectedGeneration 4 -SnapshotId <approved-snapshot-id> `
    -Reason 'Apply the approved baseline to current workspaces.'
```

Omit `SnapshotId` to reconcile the expected current generation. Selecting the
already-active snapshot does not create a redundant generation. An exact
interrupted activation request can recover its recorded intent/history; it
cannot replace an unrelated newer selection. Capture and approval remain
separate. A watcher added in the future can call this same interface, but this
implementation starts no watcher, heartbeat, daemon or polling loop.

The plan pins the existing policy hash. Each consumer recipe declares dependencies,
an output mode and ordered sync/operation steps. Recipes apply to all enrolled
current workspaces for that consumer, including clones and worktrees. Missing
required consumers or recipes prevent completion; noncurrent contexts are
explicitly skipped. Named operations and arguments must already be permitted by
the pinned policy. Propagation cannot add handlers or invoke publish operations.

`registered` output mode uses the workspace's existing roots. `snapshot` mode
records a separate layout and uses
`<registered-root>/.vaw-baseline-slots/<first-16-hex-of-snapshot-id>` for effective
outputs and caches. The compact directory name limits toolchain path length;
the ownership marker and receipts retain the full snapshot ID, and a prefix
collision is rejected. Registration, parent ownership and source exclusions remain unchanged.
The selected runtime applies the layout to later direct sync/invoke calls, too.
Partial propagation cannot silently revert to the old flat cache. Existing
outputs and snapshot slots remain intact.

The coordinator records per-workspace adopted, blocked, failed, deferred,
superseded or skipped outcomes. Its aggregate status is `completed`, `incomplete`,
`deferred` or `superseded`; only `completed` is a successful CLI result. An earlier
prepare step may have adopted inputs while a later test still fails. Completion
therefore requires the full declared recipe and fresh effective-input/result
evidence, beyond a cache stamp or adoption record alone.

When later successful steps declare the same canonical output path, the latest
fully validated writer defines its current bytes. Earlier receipts and copied
evidence remain intact. External changes, undeclared writes and failed later
steps cannot supersede that proof.

Failed or interrupted steps retry only when declared idempotent, with fresh
inspection and verification. Unknown effects under a manual retry policy remain
blocked across plan changes. Completed steps are reused only while their source,
artifact, output and evidence identities remain valid. Busy workspaces defer
without stealing their leases. Each step checks its
target generation/snapshot before dispatch, and the final result rechecks the
active selection and enrolled workspace set under the authority lock. New
enrollment keeps the run incomplete; an activation advance supersedes old work.

The coordinator owns a separate nonblocking lease, not a lock across all builds.
It preserves progress and receipts across retries without making consumer updates
atomic. A new baseline may be active while some consumers remain pending. Direct
executables and older retained runtimes are outside the selected operation route;
never use them as a fallback after an incomplete propagation.

## Limits and qualification

The implementation's lock and atomic-file boundary concerns one local authority
with multiple processes. It does not establish distributed or network-filesystem
consensus. A referenced file's hash establishes bytes, not the truth of its prose.
`status` records bounded state; effective SDK checks belong to `sync`/`invoke` and
snapshot checks to `verify`.

Installed adapter parity and generic fixtures are platform evidence. Real build,
SDK independence, Editor opening and export acceptance require the corresponding
product integration and tests. Direct executables or build commands that do not
consult VAW remain outside its enforced operation boundary. The optional
execution controller is not required and whole-session agent containment is not
claimed. Campaigns stay frozen. This capability grants no cleanup, remote
publication or project-migration authority.
