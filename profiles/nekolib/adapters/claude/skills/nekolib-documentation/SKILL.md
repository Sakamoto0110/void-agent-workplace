---
name: nekolib-documentation
description: Design, migrate, populate, or validate NekoLib module-first documentation through the external shared authoring contract, with additional tests, traceability, and evidence emphasis.
---

# Maintain NekoLib documentation

Resolve the active `nekolib` profile through `project-binding`. Derive
`<project-root>` from `repositoryRoot` and `<profile-root>` from `profilePath`.
Read `<profile-root>/contracts/documentation-authoring.md` and the relevant
references under `<profile-root>/references/documentation/` before acting.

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
