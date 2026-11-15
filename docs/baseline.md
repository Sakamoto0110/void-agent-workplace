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
| `sync` | `-WorkspaceId` | Inspect effective inputs and record adoption/projection only on success. |
| `invoke` | `-WorkspaceId`, `-Operation`, optional `-ArgumentsPath` | Declared operation, actual pre/post inspection and an attributed receipt. |
| `verify` | `-SnapshotId` | Recheck captured artifact/evidence content. |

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
