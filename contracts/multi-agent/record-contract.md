# Multi-agent record contract

Contract ID: `void.multi-agent-record/1`

This contract defines the interoperable output boundary for Codex, Claude, and
future agent adapters. It governs durable coordination records, not the
internal wording or execution order of an agent skill.

## Universal rules

1. Every agent reads the native skills applicable to the requested operation
   before performing it. Skills available to its adapter but unrelated to that
   operation are not mandatory reads.
2. Native skills may differ in structure, wording, sequencing, tools, and role
   emphasis.
3. A durable coordination record must declare its contract ID, contract
   version, exact four-component platform version, record type, producer,
   scope, revision, and timestamps.
4. Every writer emits the exact shared record shape for the declared version.
5. Every reader validates the record before interpreting it and rejects an
   unsupported version or unknown field instead of guessing.
6. Agent identity does not change field meaning, authority, state, provenance,
   evidence, or continuation semantics.
7. A record never grants authority that was absent from the user request,
   project policy, or another accepted authority source.

The complete machine-readable contract is
`schemas/records/multi-agent-record.schema.json`. It dispatches by `recordType`
to closed schemas for workflow-state, continuity-checkpoint, campaign-state,
premise-evaluation, validation, documentation, and package. Unknown types,
versions, missing required fields, and additional fields fail validation.
`multi-agent-envelope.schema.json` is a structural building block only: passing
it alone never establishes record compatibility. Schema references resolve from
local files; validation does not require a schema host or product checkout.

## Read and write boundary

Use `New-VoidAgentRecordEnvelope` to construct validated records,
`Read-VoidAgentRecord` (or `scripts/read-record.ps1`) to validate a snapshot before
interpretation, and `Save-VoidAgentRecord` for validation, documentation, and
package records. These functions live in `VoidAgent.Contracts`. State,
checkpoint, and premise writes retain their capability-specific APIs and
semantics. Campaign writes remain frozen. Generic record validation does not
authorize a state transition, prove checkpoint freshness, or restore campaigns.

For workflow records, shared validation also verifies the semantic trajectory
against the runtime's workflow definition, or an explicitly supplied trusted
`StateMachineDefinitionPath`. JSON Schema validation remains a separate
structural check and is not sufficient to establish a possible state history.
Persistence stale-write checks and live checkpoint content comparisons remain
the responsibilities of their capability-specific APIs.

For documentation, pass `DocumentationSchemaPath` selected from the trusted
active profile, never a path supplied by an incoming record. Both the platform
shape and profile authoring constraints must pass before writing or reading.
Profiles declare these paths under their shared contract's `schemaPaths` in
the adapter registry; packaging rejects missing or unreadable declarations.
An unknown authoring contract or unsupported mode stops interpretation; do not
translate it into a known mode. A profile may narrow fields but cannot add
agent-specific fields outside the closed platform shape.

## Validation payload

`recordType: validation` uses `validation-record.schema.json`. All fields are
required: `validationId` identifies the procedure, `outcomeScope` identifies one
evidence layer, `status` reports its bounded result, `checks` contains the
individual observations, and `limitations` records evidence gaps. Empty
limitations means no limitations were reported, not that all product behavior
was verified. A check has exactly `id`, `status`, `summary`, and
`evidenceReferences`. Check IDs are unique within the record.

Status vocabulary is `passed`, `failed`, `blocked`, or `not-run`. A passed record
has at least one check and every check passed. A failed record contains a failed
check. A blocked record contains a blocked check and no failed check. A not-run
record contains only not-run checks. Mixed passed/not-run checks must be
reported as blocked with an explicit blocked check explaining the incomplete
gate, not as a pass. Passed and failed checks require evidence references.
References identify actual inspectable evidence; schemas do not verify that
the evidence exists or proves the summary. Readers must still inspect it.

Emit separate records for platform, profile, source, build, test, API,
documentation, runtime, package, publication, and consumer evidence. A pass in
one scope cannot imply another. CLI diagnostic objects such as the default
`verify-platform.ps1` result are not durable multi-agent records; preserve their
actual observations in this shape when recording a validation handoff.

## Documentation payload

`recordType: documentation` uses `documentation-record.schema.json` plus the
active profile's schema. The exact fields are:

- `authoringContract`: the profile-owned authoring contract ID/version;
- `mode` and `boundary`: the selected operation and explicit boundary (or null
  where the profile allows a non-module operation);
- `baseline`: exactly `commit` and `treeState`, identifying the observed source
  baseline and whether uncommitted changes existed;
- `documentPaths`: the scoped project-relative document paths, not a new store;
- `status`: `completed`, `paused`, or `blocked` for this operation only;
- `summary`: the bounded result, not a substitute for authoritative documents;
- `authorityReferences` and `evidenceReferences`: separate authority and evidence;
- `validationRecordIds`: references to separately validated validation records;
- `limitations`: explicit gaps, including unavailable evidence;
- `stopReason` and `nextAction`: why this operation ended and a proposed next
  action, or null when none is identified. A next action grants no authority.

All fields are required; unknown fields fail. A dirty baseline and references
alone are not sufficient proof of safe resumption. Apply the separate continuity
contract when resuming. This coordination record neither replaces documentary
metadata nor specifies the deferred `.docs/` versus `docs/` topology.

## Package payload

`recordType: package` uses `package-record.schema.json`. Its payload is exactly
the existing package manifest shape, not an agent-defined installation summary.
Payload platform version, profile ID, and profile revision must match the outer
record. The producer may differ from the packaged agent. Provenance is not
validation evidence; record checks separately as validation records.

## Records and project artifacts

A coordination record may reference source, documentation, evidence, packages,
or other project artifacts. Those artifacts retain the authority assigned by
their owning project. The record is not a substitute for the referenced
artifact and does not make agent infrastructure product authority.

## Storage neutrality

This contract does not prescribe `.docs/`, `docs/`, or another storage layout.
The active profile and filesystem policy select an allowed store. This keeps
the contract independent from the deferred AI-documentation topology.

## Interoperability requirement

An adapter is compatible only when it can both read every shared record type it
claims and write records that validate against the same exact contract version.
Similarity between native skill files is neither required nor evidence of
record compatibility.
