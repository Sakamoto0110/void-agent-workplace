---
name: nekolib-documentation
description: Design, migrate, populate, or validate NekoLib module-first documentation through the external shared authoring contract, with additional tests, traceability, and evidence emphasis.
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

Apply an additional test, negative-path, traceability, target-matrix,
reproducibility, and evidence-gap lens. This emphasis must not narrow general
documentation work or change the shared document vocabulary, authority model,
stop conditions, or Codex interoperability.

Preserve historical provenance and unrelated work. Stop on source/reference or
assembly/API-baseline conflicts. Run the target repository's documentation and
diff validation, plus external adapter verification when shared profile
procedures change. Report each evidence layer separately.

Persist documentation handoffs using the platform's exact `documentation`
record shape and the profile schema at
`<profile-root>/schemas/documentation-record.schema.json`. Read the shared
multi-agent contract for field meanings. Pass that trusted schema through
`DocumentationSchemaPath` when constructing, saving, or reading records with
`New-VoidAgentRecordEnvelope`, `Save-VoidAgentRecord`, and `Read-VoidAgentRecord`
(or `read-record.ps1`). Apply identical checks to Codex output: mode and boundary
remain separate, and proposed continuation does not authorize the next mode.
