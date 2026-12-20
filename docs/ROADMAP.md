# VAW product roadmap

[Implementation tasks](TODO.md) · [Architecture](architecture.md) · [Storage and recovery](stabilization-017.md#authority-and-recovery)

## RC1 checkpoint

The owner closed the **v1.0-rc1** development milestone on 2026-12-20 at
`3bfcfa05b7b8d36b82c8b6dbe789245b18c61fb3`. The local Setup build identifies
itself as VAW `0.17.0.0`. The owner accepted **Bridge 1.3.0 as stable** for the
Codex and Claude workflows. The milestone leaves [product versioning](versioning.md)
unchanged.

| Area | What the candidate includes | Verification boundary |
| --- | --- | --- |
| Bridge | Workspace pairings, scoped chat discovery, listening indicators, saved chat handling and sequential batch actions | Local tests covered agent traffic in both directions. A saved pairing does not guarantee that either agent is listening. |
| Setup | Broken installation details, update review and confirmed uninstall | Disposable 0.16 and 0.17 registrations exercised both removal modes. No live project was removed during qualification. |
| Storage | One Bridge database per runtime and a filtered history export | [Current storage and recovery rules](stabilization-017.md#authority-and-recovery) still apply. Local collection per workspace or standalone project is pending. |

This is the first product roadmap. The checkpoint describes earlier work without
inventing a previous backlog. The [Bridge qualification notes](mcp-stabilization-plan.md)
cover their own revisions. The integration review added
[workspace removal](../apps/Vaw.Setup/README.md#uninstall-a-workspace) with one
confirmation for the workspace and its listed projects.

## What comes next

Start with one disposable workspace containing four repositories and one
standalone project. Give a repository in each scope the same display name.
Use that fixture to prove where the data goes and who can see it.

### Data and administration

| Order | Outcome | Starting point | Tasks |
| --- | --- | --- | --- |
| 1 | [Collect Bridge data locally](#bridge-storage) | Agree on installation identity and data ownership first. | [T01–T03](TODO.md#define-the-installation-boundary) |
| 2 | [Store logs and catalogs and export databases](#vaw-data) | Reuse the same identity and event format. | [T04–T05](TODO.md#model-logs-and-catalogs) |
| 3 | [Inspect databases in VAW](#database-access) | Add each view once its data source can enforce scope. | [T07](TODO.md#browse-and-export-from-the-main-application) |

### Documentation and retrieval

| Priority | Outcome | Tasks |
| --- | --- | --- |
| 1 | Index documentation, contracts, architecture decision records (ADRs), schemas and policies. | [T06](TODO.md#index-authorized-project-documents) |
| 2 | Find exact symbols, technical terms and decisions through full-text search. | [T08](TODO.md#find-technical-terms-and-decisions) |
| 3 | Retrieve a small set of relevant sources on demand for retrieval-augmented generation (RAG). | [T09](TODO.md#retrieve-context-on-demand) |
| 4 | Review documentation policy for two audiences, agents and people. | [T10](TODO.md#review-the-documentation-policy) · [T11](TODO.md#measure-agent-handoffs) |
| 5 | Produce a public changelog and a private change record for the same release. | [T12](TODO.md#qualify-release-notes) |

These are proposals for work after RC1. Existing installations keep their current
storage layout, documentation rules and enabled capabilities.

<!-- vaw-tracking:1 -->

## Bridge storage

**Work ID:** VAW-R01

**Parent:** none

**Status:** planned

**Acceptance:** A workspace uses one local Bridge database for all members. A standalone project uses its own. Losing one local database leaves other installations operational and exposes no messages across scopes.

| Proposed owner | Data it owns |
| --- | --- |
| VAW, under `mcp/` | The mapping from a stable installation ID to its local store, schema versions and administrative events such as pairing closure or deletion. |
| Workspace root, under `.governance/mcp/` | One `bridge.sqlite` for workspace pairings, selected repositories, participants, invitations, queue, replies, listener leases and retention settings. |
| Standalone project, under `.governance/mcp/` | The same local schema. A workspace member never creates another store for that workspace. |

For example, a chat started in the editor and another started in the engine
share one workspace queue. The global database records the pairing's lifecycle.
It can report when the pair closed without storing the conversation.

Resolve the installation through VAW's registration before opening a store.
The starting checkout and the sidebar name cannot grant access. Verify the
store's identity and recheck current policy and the pairing's repository set
before delivery. Global views may summarize local activity without copying
conversation bodies or invitation secrets.

Ordinary uninstall should close access and retain local data subject to its
retention policy. Permanent uninstall should also remove the local database
with the rest of `.governance`. Keep the administrative event in VAW.
Neither path should revive a deleted chat or restore a pairing on reinstall.

**Child report:** none

## VAW data

**Work ID:** VAW-R02

**Parent:** none

**Status:** planned

**Acceptance:** An operator can trace an operation to its installation and source revision, rebuild catalog views, export a selected scope and verify a recovery copy in isolation.

Model a global VAW database with shared tables keyed by installation ID for structured events and catalog
entries. Record the source, revision and observation time of each catalog entry.
Keep policy files, registrations and package manifests authoritative until an
explicit migration changes their ownership. A stale catalog cannot authorize a
write. Logs must omit secrets and message text.

Offer a filtered export for inspection and a separate recovery backup.
Document what each contains, which stores were unavailable and how to verify
the result. Keep live databases, journals and recovery material outside
`.local/` and Git.

**Child report:** none

## Documentation search

**Work ID:** VAW-R03

**Parent:** none

**Status:** planned

**Acceptance:** A project search returns the correct document, heading and revision. Workspace search combines authorized members, identifies the source of each hit and flags missing or stale sources.

Build a disposable index over [declared documentation scopes](../contracts/documentation/scoped-documentation.md).
Keep the type, repository, revision, path and section or schema pointer for
each result. Preserve exact identifiers and punctuation. A search for
`deployment/1` should lead to the contract. A question about why the contract
changed should lead to the decision and the sections it affects.

Use that search for on-demand RAG. Select the smallest passages that answer
the task, include their source locations and respect a caller-supplied context
budget. Recheck scope and freshness before returning any text. Report missing
or conflicting evidence so an agent can ask for clarification.

**Vector search is out of scope.** Revisit it only if a recorded set of real
queries misses relevant documents because of wording and a comparison shows
that semantic retrieval improves those results within the same access rules.

**Child report:** none

## Database access

**Work ID:** VAW-R04

**Parent:** none

**Status:** planned

**Acceptance:** From the main VAW application, an operator can choose the global store or one installation, inspect its health and contents, search documentation and export only the displayed scope.

Start with read-only views for logs, catalogs, Bridge diagnostics and search.
Show the owner, database path, schema version, last refresh and retention
policy. Distinguish an empty result from an unavailable store. Switching
installations must clear the previous results immediately, even when the old
query finishes late. Preview the export's scope, sensitive fields and destination
before writing.

**Child report:** none

## Documentation policy

**Work ID:** VAW-R05

**Parent:** none

**Status:** planned

**Acceptance:** A person can follow the public instructions without an agent. A fresh agent can resume the same task from the designated directory with less context and no loss of scope, constraints or next steps.

| Audience | Design goal | Proposed convention |
| --- | --- | --- |
| AI → human | Explain purpose, prerequisites, decisions, effects, risks and verification in plain language. | Use a worked example and put irreversible consequences before the action. |
| AI → AI | Restore the minimum reliable context to begin or resume work quickly. | VAW resolves a dedicated directory declared by the project or workspace. The internal layout is flexible. |

For agent material, support text, structured records, binary data and files
without extensions when an available reader can decode them efficiently.
Measure the cost of retrieving and decoding the context as well as the tokens
passed to the model. The folder identifies the intended audience. Its contents
cannot grant permissions or override current policies.

Keep one authoritative source for each decision. Link both representations to
the same revision and reject stale handoffs. Do not require two hand-written
copies of every document.

**Child report:** none

## Changelog

**Work ID:** VAW-R06

**Parent:** none

**Status:** planned

**Acceptance:** A reviewer can reconcile each public change with its private evidence while the GitHub version remains readable and free of internal identifiers, private paths and source references.

Lead with a short summary of the most important effects. Group related changes
across repositories by feature, fix or compatibility impact. Keep the full
user-facing list below the summary. Keep repository revisions, commit hashes
and qualification evidence in a separate, private record. Distinguish a local
candidate from a published release even when the version number is identical.
RC1 contains only this proposal for the changelog capability.

**Child report:** none
