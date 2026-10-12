# NekoLib documentation authoring contract

Contract ID: `nekolib.documentation-authoring/1`

This contract lets different agent adapters create, review, and continue
NekoLib documentation without tool-specific formats or authority rules.

The resolved project profile supplies `<project-root>` and `<profile-root>`.
All paths below are relative to `<project-root>` unless stated otherwise.

## Authority at rest

The repository document remains authoritative according to its declared role,
not according to the agent that authored it.

- Source and project files establish implementation, build, package, and target
  facts.
- Compiled assemblies establish the actual public API; accepted manifests under
  `eng/public-api/` establish its reviewed baseline.
- `docs/modules/<Boundary>/REFERENCE.md` owns the current documented technical
  contract.
- `ROADMAP.md` owns direction, intentions, guardrails, and freezes.
- `TODO.md` alone schedules formally promoted work.
- Tests, runtime scenarios, and evidence records demonstrate bounded claims;
  they do not define behavior.
- Audits and history preserve their recorded baseline and provenance.
- Findings and proposals remain non-authoritative until a decision is accepted
  and promoted through the repository's normal process.

Agent procedures and this external profile are never product or implementation
authority.

## Coordination records

When an agent persists the result of a documentation operation for another
agent to continue, the outer record must satisfy `void.multi-agent-record/1`
exactly and the documentation payload must satisfy this contract. Codex,
Claude, and future adapters may use different native procedures, but they must
not rename fields, change their meaning, or require an agent-specific
translation layer.

Use `recordType: documentation` and the closed platform documentation shape in
`schemas/records/documentation-record.schema.json` under the infrastructure
root. Also validate against `<profile-root>/schemas/documentation-record.schema.json`
through `DocumentationSchemaPath` on the shared record read/write functions.
This profile schema fixes `authoringContract` to
`nekolib.documentation-authoring/1`, requires the bound NekoLib profile identity,
and rejects unsupported modes. Read the complete platform record contract for
field meanings and separate validation records; envelope-only validation is
insufficient.

Persist `mode` as exactly `inventory/design`, `migrate-structure`,
`populate-module`, or `validate-module`. The last two require the explicit
module name in `boundary`, not embedded in the mode string. The bound profile
revision and project identity belong in the outer scope. An operation marked
`completed` does not authorize the next mode or close a release. The record
references repository documentation without choosing a new documentation store.

## Shared modes

- `inventory/design`: read-only discovery, authority classification, boundary
  modeling, and migration planning.
- `migrate-structure`: apply only an explicitly accepted source-to-destination
  map and indispensable link, schema, template, index, or verifier updates.
- `populate-module <boundary>`: reconcile and author one module boundary from
  current source, public API, tests, evidence, and history.
- `validate-module <boundary>`: perform structural self-review and
  proportionate repository validation without expanding the boundary.

One mode never authorizes the next. Preserve the requested boundary and stop
point.

## Shared document semantics

Use the current vocabulary and templates under `docs/schemas/` and
`docs/templates/`. Preserve these invariants:

- `MANIFEST.md` routes identity and knowledge; it does not reproduce public
  symbols.
- Module `README.md` stays concise and `REFERENCE.md` owns the normative
  technical contract.
- Metadata, vocabulary, authority, lifecycle, mutation, indexing, provenance,
  and evidence meanings remain identical across adapters.
- Documents remain understandable without private prompts or knowledge of the
  producing agent.
- Historical bodies are not rewritten to match later truth. Later outcomes are
  recorded separately.
- Requirement classification and executed evidence remain separate.
- A work campaign coordinates already-authorized work but creates no authority
  to mutate, commit, push, package, publish, or release.
- A scoped premise can reduce repeated investigation only while the project's
  own policy reports it effective; it never replaces evidence or validation.

## Adapter emphasis

The Codex adapter gives additional attention to source ownership,
architecture, public API, implementation invariants, and compatibility. The
Claude adapter gives additional attention to tests, traceability, negative
paths, reproducibility, and evidence gaps.

These emphases may change depth or sequencing. They must not change document
meaning, authority, scope, authorization, stop conditions, or evidence claims.

## Handoff

Every changed document must be continuable by either registered adapter from
its repository metadata, links, baseline, and evidence alone. Do not require a
private prompt, hidden conversation, or agent-specific translation layer.

In every mode, read these profile-owned references completely before inspecting
project content, using paths relative to the directory containing `profilePath`:

- `references/documentation/authority-traversal.md`
- `references/documentation/self-review.md`
- `references/documentation/stop-rules.md`

Read the declared files directly. Empty search results are not evidence of
absence and cannot remove a required reference from the read checklist. Record
a complete returned-content receipt for each file. A failed or incomplete read
leaves that path pending and stops dependent work; it cannot support completion.
