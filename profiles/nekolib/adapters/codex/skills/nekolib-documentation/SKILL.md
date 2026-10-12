---
name: nekolib-documentation
description: Design, migrate, populate, or validate NekoLib module-first documentation through the external shared authoring contract, with additional source, architecture, public API, and implementation emphasis.
---

# Maintain NekoLib documentation

Resolve the active `nekolib` profile through `project-binding`. Derive
`<project-root>` from `repositoryRoot` and `<profile-root>` from `profilePath`.
Read `<profile-root>/contracts/documentation-authoring.md` and each of these
mandatory references completely before inspecting project content, in every mode:

- `<profile-root>/references/documentation/authority-traversal.md`
- `<profile-root>/references/documentation/self-review.md`
- `<profile-root>/references/documentation/stop-rules.md`

Use direct file reads at these declared paths; discovery searches are unnecessary.
An empty Glob or search result does not prove absence and does not waive a read.
Keep each reference pending until complete content is returned, with its tool
receipt or returned line ranges. If a direct read fails, stop and report the
exact unresolved path. Never report orientation complete with pending reads.

Use exactly one requested mode:

- `inventory/design`
- `migrate-structure`
- `populate-module <boundary>`
- `validate-module <boundary>`

One mode does not authorize the next. For module work, require an explicit
boundary and read its routed `MANIFEST.md`, `REFERENCE.md`, affected source,
projects, tests, accepted API manifests, and relevant evidence according to the
shared authority traversal.

Apply an additional source, architecture, public API, ownership,
implementation, compatibility, and failure-behavior lens. This emphasis must
not weaken evidence requirements or change the shared document vocabulary,
authority model, stop conditions, or Claude interoperability.

Preserve historical provenance and unrelated work. Stop on source/reference or
assembly/API-baseline conflicts. Run the target repository's documentation and
diff validation, plus external adapter verification when shared profile
procedures change. Report each evidence layer separately.

For durable handoffs, read the shared multi-agent record contract and emit
`recordType: documentation` with the exact platform payload. Supply
`<profile-root>/schemas/documentation-record.schema.json` as
`DocumentationSchemaPath` to `New-VoidAgentRecordEnvelope`,
`Save-VoidAgentRecord`, and `Read-VoidAgentRecord` (or `read-record.ps1`).
Keep the module name in `boundary`, separate from `mode`. Read Claude's output
through the same checks; never infer authority from a proposed next action.
