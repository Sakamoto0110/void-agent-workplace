# VAW product roadmap

[Implementation tasks](TODO.md) · [Architecture](architecture.md) · [Storage and recovery](stabilization-017.md#authority-and-recovery)

## Stable 1.0 scope

[VAW 1.0.0](release-1.0.md) accepts the documented stable Windows x64
interfaces under the [1.x commitment](versioning.md#the-1x-compatibility-promise).
The [history](HISTORY.md) records the six technical decisions since RC2.
All 33 implementation tasks have evidence. Eleven roadmap objectives are
complete. [Database access](#database-access) stays open for a later
decision because its laboratory views are experimental. The execution
controller also remains experimental.

[Search ranking](ISSUES.md#four-paraphrases-miss-their-expected-section)
has a known limitation. A cold transition between the two real readers
was rehearsed on disposable installations. Live adoption and general
workspace switching remain separate decisions.

## RC2 scope

[VAW 1.0 RC2](release-candidate-2.md) is a private development milestone.
The candidate used product version `0.17.0.0`.
The candidate built on [scoped artifact release](#build-artifact-lifecycle),
the [documentation foundation](#documentation-foundation) and
[workspace composition](#workspace-composition) with a
[portable root](#portable-workspace-root). The old global cleanup sweep stays retired.

At RC2, all 18 tasks under R01–R07 had completion evidence. Each parent
awaited a separate [acceptance decision](../contracts/documentation/planning-and-closure.md#closure).
Experimental features and work beyond the checks below stay outside RC2.

| Objective | What the child report establishes | Remaining limit |
| --- | --- | --- |
| [R01 Bridge storage](#bridge-storage) | T01–T03 verified [owner isolation and recovery](bridge-storage-rehearsal.md) on copies. | The rehearsal predates the [current catalog and managed stores](../tools/databases/README.md#ownership-and-privacy). |
| [R02 VAW data](#vaw-data) | T13, T04 and T05 traced usage, rebuilt catalogs and [restored selected stores](data-recovery-review.md) in isolation. | The laboratory results await owner review. Production adoption is separate. |
| [R03 Documentation search](#documentation-search) | T06, T08 and T09 verified [exact lookup and bounded retrieval](search-review.md#follow-up-on-search-quality). | Some paraphrases missed the first five results. Broader search quality remains open. |
| [R04 Database access](#database-access) | T07 exercised the [isolated application](search-review.md#isolated-application). | The data laboratory remains experimental and excluded from standard Setup and RC2. |
| [R05 Documentation policy](#documentation-policy) | T14, T10 and T11 covered both handoff directions. The owner [closed T10 for the VAW pilot](context-reinjection.md#t10-decision). | Independent use by a first-time reader and account quota savings remain unverified. |
| [R06 Changelog](#changelog) | T12 reconciled [synthetic releases and local Git ranges](release-notes-review.md#qualification-and-limits). | The public format awaits owner review. Publication requires separate evidence. |
| [R07 Documentation migration](#documentation-migration) | T15–T18 reproduced the index and exercised changes, access loss and rollback in a [workspace rehearsal](search-review.md#workspace-rehearsal). | Coverage applies to the reviewed snapshots. Each live migration needs an approved inventory and scope mapping. |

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

## Original review sequence

**VAW is the first consumer of its documentation policy.** The first five
blocks qualified the individual workflows. [Block 7](#documentation-migration)
brings the current documentation into the index and tests the whole path
before extending it to a workspace with an existing documentation system.

### Review pauses

The [fourth review](search-review.md) follows the [data rehearsal](data-recovery-review.md)
and the approved [VAW source boundary](research-pilot.md#owner-review).
Block 4 used isolated data. The [managed instance transition](../tools/databases/README.md)
subsequently moved Bridge queues to their owners.
The [Block 5 review](context-reinjection.md#existing-conversation-review)
covers retrieval and a live exchange in existing conversations. T11 passed
in both directions. The owner [closed T10](context-reinjection.md#t10-decision)
with the human review limitation recorded. The [seventh review](search-review.md#workspace-rehearsal)
covers documentation migration on isolated copies of VAW and a workspace.
The revision IDs in these research reports identify local development
checkpoints. Use the published source and synthetic tests for a new run.
At each pause, show the owner the listed evidence, the tested revision,
remaining gaps and the proposed next step. Resume the next block after
review. An incomplete result stays open with its evidence.

| Block | Work in order | What the owner reviews before continuing |
| --- | --- | --- |
| 1 · Measurement and scope | [T13 research usage](TODO.md#measure-research-usage), [T14 VAW policy pilot](TODO.md#pilot-the-documentation-policy-in-vaw), [T01 installation identity](TODO.md#define-the-installation-boundary) | One usage report with missing counters visible, two views of the same VAW decision and the scope map. Agree on what may be indexed. |
| 2 · Bridge isolation | [T02 local collection](TODO.md#collect-bridge-activity-locally) and [T03 migration rehearsal](TODO.md#rehearse-migration-and-removal) | Cross-repository delivery, cross-installation isolation, interruption, rollback and both uninstall modes on copies. |
| 3 · Data and recovery | [T04 logs and catalogs](TODO.md#model-logs-and-catalogs) and [T05 export and restore](TODO.md#export-and-verify-databases) | Trace one operation, reconcile its usage report, inspect a filtered export and verify an isolated restore. |
| 4 · Search and inspection | [T06 indexing](TODO.md#index-authorized-project-documents), [T08 exact and full-text search](TODO.md#find-technical-terms-and-decisions), [T07 application views](TODO.md#browse-and-export-from-the-main-application) | Inspect a VAW result in the application. Review wrong revisions, missed identifiers, bilingual queries and access changes before adding RAG. |
| 5 · Context and handoffs | [T09 retrieval](TODO.md#retrieve-context-on-demand), [T10 policy review](TODO.md#review-the-documentation-policy) and [T11 handoffs](TODO.md#measure-agent-handoffs) | A person completes a VAW task and both agents resume it in existing conversations. Compare correctness, tokens, time and unresolved claims. Decide whether the policy is ready for other projects. |
| 6 · Changelog | [T12 release notes](TODO.md#qualify-release-notes) | Compare the public draft and private evidence. Check related changes across repositories, reversals and distinct builds of the same version. |
| 7 · Documentation migration | [T15 inventory](TODO.md#reconcile-the-vaw-inventory), [T16 first index](TODO.md#initialize-the-vaw-index), [T17 document changes](TODO.md#verify-the-document-workflow), [T18 workspace rehearsal](TODO.md#rehearse-workspace-migration) | Verify coverage, stale results, retrieval and handoffs against the current VAW sources. Review one existing workspace on a copy before adoption. |
| 8 · Artifact retention | [T19 reporting](TODO.md#explain-retention-decisions), [T20 completion](TODO.md#release-verified-intermediates), [T21 accounting](TODO.md#account-for-project-storage), [T22 qualification](TODO.md#rehearse-retention-and-recovery) | Review the synthetic interruption, recovery, isolation and storage results before authorizing a single dedicated root. The global deletion hold stays in force. |
| 9 · Build artifacts | [T23 lifecycle](TODO.md#register-build-recipes-before-generation), [T24 qualification](TODO.md#qualify-seeded-output-release) | Review the new catalog, the seed captured before each build, explicit release of one validated item, and protection of incomplete work. |
| 10 · Documentation foundation | [T25–T28](documentation-foundation-plan.md) | Review record ownership, evidence, scoped retrieval and one synthetic cross-project investigation. |
| 11 · Workspace composition | [T29–T32](workspace-composition-plan.md) | Review the authority model before implementation. Verify reconstruction and recovery directly on approved workspaces. |

Use an isolated VAW copy first. For installation tests, create a disposable
four-repository workspace and a standalone project with a repository of the
same display name in each scope. The plan leaves live installations unchanged.
Adoption by another project, production migration and publication each need
their own scope and decision.

### Findings behind the plan

The four NekoLib sweeps informed these tests. Their local measurements supply
reference cases. VAW still needs its own qualification using examples that
can be reproduced from a fresh checkout without the private research archive.

| Sweep | Observation | Consequence for VAW |
| --- | --- | --- |
| 01 · Inventory | The latest index described an older checkout. The tree also contained generated sites, package caches and local handoffs. | Classify each source, identify the indexed generation and keep original evidence separate from rebuildable views. |
| 02 · Authority | Ten of thirteen validation files contained both pass and partial outcomes. A current document could carry historical claims. | Resolve authority per question and status per record. Keep requirements, evidence, exclusions and supersession together. |
| 03 · Replay | Three SQL attempts shared a seed and schedule but returned three different exit codes. Different builds also shared one package version. | Preserve distinct attempt and build identities, expected failures, observed recovery and release decisions. |
| 04 · Retrieval | Compact records sufficed for 10 of 16 selected questions. Search returned enough records in the first five for 8. Four required expansion and two remained unknown. | Measure record sufficiency, retrieval success and answer accuracy separately. Test exact identifiers, Portuguese questions over English sources and explicit uncertainty. |

The three SQL records illustrate why T13 measures stages separately. Encoding
the extraction inputs would cost 1,737 tokens. The compact records measured
401 tokens, or 497 including their source pointers, using `o200k_base`.
An extractor running locally can deliver just the last representation.
Adding all three numbers would overstate the model input.

<!-- vaw-tracking:1 -->

## Bridge storage

**Work ID:** VAW-R01

**Parent:** none

**Status:** completed

**Evidence:** [VAW-CR-R01-01](HISTORY.md#local-bridge-conversations) records the stable scope and its limits.

The [installation boundary](bridge-storage-boundary.md) defines table ownership
and store selection. The [isolated rehearsal](bridge-storage-rehearsal.md)
passed at `79d8810`. Block 7 integrated the Bridge into the managed local stores.

**Acceptance:** A workspace uses one local Bridge database for all members. A standalone project uses its own. Losing one local database leaves other installations operational and exposes no messages across scopes.

| Owner in the integrated layout | Data it owns |
| --- | --- |
| VAW | Private routing catalog under `mcp/` and administrative events in `databases/main.sqlite`. |
| Workspace root | One `.governance/databases/main.sqlite` for local documents, pairings, selected repositories, participants, invitations, queue, replies, listener leases and retention settings. |
| Standalone project | The same local schema. A workspace member never creates another store for that workspace. |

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

**Child report:** VAW-CR-R01-01

## VAW data

**Work ID:** VAW-R02

**Parent:** none

**Status:** completed

**Evidence:** [VAW-CR-R02-01](HISTORY.md#data-and-recovery) records the stable scope and its limits.

**Acceptance:** An operator can trace an operation to its installation and source revision, inspect research usage with its measurement limits, rebuild catalog views, export a selected scope and verify a recovery copy in isolation.

Start with the shared usage dashboard in [T13](TODO.md#measure-research-usage)
before the database or UI is available. Show the original user input, the
observable input prepared for the model, visible output and any attributable
steps as **counts**. Keep client-reported usage separate from local counts.
Carry the same run and step identities into logs, inspection and export.
The [local HTML pilot](../tools/README.md#research-telemetry) records labeled
operations and can read counters for one explicit Codex turn. The
[data laboratory](data-lab.md) imports selected local runs into SQLite.
Native Claude collection, continuous collection and production adoption remain open.

Use one main database per owner. Repositories within a workspace share
its database and three persistent buffers. The machine router has five.
Keep registration IDs, membership, critical incident codes and Bridge
administrative events in the router. Store each project's catalog entries,
source revisions, text and detailed evidence locally.
Keep policy files, registrations and package manifests authoritative until an
explicit migration changes their ownership. A stale catalog cannot authorize a
write. Logs must omit secrets and message text.

Offer a filtered export for inspection and a separate recovery backup.
Document what each contains, which stores were unavailable and how to verify
the result. Keep live databases, journals and recovery material outside
`.local/` and Git.

The [third review](data-recovery-review.md) records the T13, T04 and T05
results. The group passed at `c1ed104` in isolation. Owner review remains open.

**Child report:** VAW-CR-R02-01

## Documentation search

**Work ID:** VAW-R03

**Parent:** none

**Status:** completed

**Evidence:** [VAW-CR-R03-01](HISTORY.md#scoped-documentation-search) records the stable scope and its limits.

The [search pilot](search-review.md#search-results) qualified exact declarations.
The [follow-up](search-review.md#follow-up-on-search-quality) improved top-five
coverage. First-place accuracy stayed flat on the new questions. The
[contract answer](context-reinjection.md#evidence-and-limits) passed T09.
Broader acceptance remains open.

**Acceptance:** A project search returns the correct document, heading and revision. Workspace search combines authorized members, identifies the source of each hit and flags missing or stale sources.

Apply the [VAW pilot](TODO.md#pilot-the-documentation-policy-in-vaw) first.
Build a disposable index over [declared documentation scopes](../contracts/documentation/scoped-documentation.md).
Keep the type, repository, revision, path and section or schema pointer for
each result. Preserve exact identifiers and punctuation. A search for
`deployment/1` should lead to the contract. A question about why the contract
changed should lead to the decision and the sections it affects.

Use exact lookup for known identifiers within their project, revision and
target. Use full-text search (FTS) to discover passages from terms or partial
names. Compare new Portuguese and English questions against the same targets.

For retrieval-augmented generation (RAG), first return a compact record with
its scope and evidence location. Expand only the fields that need proof or
clarification, preserving exceptions and limits within the context budget.
Recheck scope and freshness before every read. Report missing or conflicting
evidence, even when the search returned a single plausible result.

**Vector search is out of scope.** Revisit it only if a recorded set of real
queries misses relevant documents because of wording and a comparison shows
that semantic retrieval improves those results within the same access rules.

**Child report:** VAW-CR-R03-01

## Database access

**Work ID:** VAW-R04

**Parent:** none

**Status:** active

The [isolated application](search-review.md#isolated-application) passed T07.
The owner chose to retain the experimental usage view. The standard Setup
build excludes the laboratory. Product integration and acceptance remain open.
The 1.0 release defers this objective. To close it, qualify selection, search
and a scope-limited export from the standard application.

**Acceptance:** From the main VAW application, an operator can choose the global store or one installation, inspect its health and contents, search documentation and export only the displayed scope.

Start with read-only views for logs, catalogs, Bridge diagnostics, search and
research usage. Let an operator open one run, compare input and output counts
and inspect available steps, their durations and the source of each measurement.
Show the owner, database path, schema version, last refresh and retention
policy. Distinguish an empty result from an unavailable store. Switching
installations must clear the previous results immediately, even when the old
query finishes late. Preview the export's scope, sensitive fields and destination
before writing.

**Child report:** VAW-CR-R04-01

## Documentation policy

**Work ID:** VAW-R05

**Parent:** none

**Status:** completed

**Evidence:** [VAW-CR-R05-02](HISTORY.md#documentation-handoff) records the stable scope and its limits.

The [Bridge guide](bridge-listening.md) and its [agent handoff](agent/bridge-listening.json)
led the owner and an independent reader to the same decision and revision.
The [pilot review](research-pilot.md#owner-review) records the clarification
needed for live evidence.

**Acceptance:** On VAW itself, a person can follow the public instructions without an agent. Existing Codex and Claude conversations can resume the same task from the designated directory with less context and no loss of scope, constraints or next steps.

The [reinjection policy](policies/context-reinjection.md) makes resuming in
place the default. Use a complete local packet as the comparison for a partial
update. Neither direction requires restarting an agent. The
[client review](context-reinjection.md#existing-conversation-review) found
smaller packets and equivalent answers in both directions. The
[review correction](HISTORY.md#vaw-h01) explains why the unregistered VAW
root could not establish independent human verification. The subsequent
[owner decision](context-reinjection.md#t10-decision) completes the group
of T14, T10 and T11. Account quota savings are unverified.

Before indexing, define authority, audience, discovery, update rules and the
minimum context needed for one VAW task. Use the same policy and discovery
mechanism intended for consumers. After retrieval works, qualify the wider
policy on VAW and measure both handoff directions before proposing adoption.

| Audience | Design goal | Proposed convention |
| --- | --- | --- |
| AI → human | Explain purpose, prerequisites, decisions, effects, risks and verification in plain language. | Use a worked example and put irreversible consequences before the action. |
| AI → AI | Restore the minimum reliable context to begin or resume work quickly. | VAW resolves a dedicated directory declared by the project or workspace. The internal layout is flexible. |

For agent material, support text, structured records, binary data and files
without extensions when an available reader can decode them efficiently.
Measure the cost of retrieving and decoding the context as well as the tokens
passed to the model. The folder identifies the intended audience. Its contents
cannot grant permissions or override current policies.

**Approved design.** Keep one authoritative source for each decision.
A schema defines the required information and how to validate it. A template
selects and presents that information for its audience. When both audiences
need the same facts, use a shared schema and separate AI → AI and AI → human
templates. Link both representations to the same source revision and reject
stale handoffs. Authors should only have to update the decision once.

**Child report:** VAW-CR-R05-02

## Changelog

**Work ID:** VAW-R06

**Parent:** none

**Status:** completed

**Evidence:** [VAW-CR-R06-01](HISTORY.md#release-notes) records the stable scope and its limits.

The [release rehearsal](release-notes-review.md) covers the synthetic release,
local Git ranges and agent packages. The [changelog contract](../contracts/changelog/changelog-contract.md)
keeps drafting, receipt review and publication separate. The public format
is ready for owner review. Existing installations keep their selections.

**Acceptance:** A reviewer can reconcile each public change with its private evidence while the GitHub version remains readable and free of internal identifiers, private paths and source references.

Lead with a short summary of the most important effects. Group related changes
across repositories by feature, fix or compatibility impact. Keep the full
user-facing list below the summary. Keep repository revisions, commit hashes
and qualification evidence in a separate, private record. Distinguish a local
candidate from a published release even when the version number is identical.
RC1 contained only the proposal. The command and optional skills follow RC1.

**Child report:** VAW-CR-R06-01

## Documentation migration

**Work ID:** VAW-R07

**Parent:** none

**Status:** completed

**Evidence:** [VAW-CR-R07-01](HISTORY.md#documentation-inventory) records the stable scope and its limits.

Preserve the existing canonical files, document IDs, links, revisions and
history. Give people and agents the appropriate view of the same decision.
Start from the [declared VAW inventory](search-scope.json). An existing
workspace may already have a catalog, local policies, archived documents
and projections. Resolve the original source before indexing a second view.

The [first migration index](search-review.md#first-migration-index)
covered the VAW roots twice. The [document workflow rehearsal](search-review.md#document-workflow-rehearsal)
verified both recipient updates after edits and access changes. The
[workspace rehearsal](search-review.md#workspace-rehearsal) verified T18.
The managed store keeps the workspace index and Bridge data together.
The resolver checks registered member roots before importing documents.

**Acceptance:** Starting from a clean revision, account for every candidate
in the declared roots and reproduce the index. Follow a real question from
full-text search to bounded retrieval and a verified handoff. Exercise a
document change, access loss and restoration. Rehearse the same workflow
on an isolated workspace with existing documentation. Report stale routes,
duplicates, missing coverage and measured cost. Keep live installations intact.

**Child report:** VAW-CR-R07-01

## Artifact retention

**Work ID:** VAW-R08

**Parent:** none

**Status:** completed

This record preserves the historical Block 8 decision. Follow
[Build artifact lifecycle](#build-artifact-lifecycle) for new work.

An intensive qualification can produce several generations of large temporary
builds within one idle period. Record intent when a task creates output.
Let the producer release verified scratch after the last consumer finishes,
under explicit owner authority for that project and dedicated root. Keep the
general deletion sweep suspended. Review [retention decisions](workspace-cleanup.md)
without writing to the inspected roots, database or receipt store.

Keep evidence, recovery material, SDKs, pinned tools, unknown content, user
data and Git worktrees outside automatic removal. Retain a reproducible
failure and its instructions for review. Keep the latest useful incremental
fixture and any comparisons still needed. A budget can stop a new allocation.
It can never authorize deletion.

The [isolated rehearsal](workspace-cleanup.md#isolated-retention-review)
precedes live use. Each pilot requires the owner's approval for
a single project and dedicated root. Start with fresh registrations
and report before applying. Revoke the root grant to stop further releases.
Revocation cannot restore discarded files.

**Acceptance:** The owner can explain what consumes space by project, campaign,
task and agent, what could be reclaimed and when. Local history identifies
consumers, dependencies and interrupted releases. A verified temporary output
can leave immediately without enabling a general sweep. A real pilot requires
separate approval after the isolated review.

**Child report:** VAW-CR-R08-01

**Evidence:** VAW-T19 through VAW-T22 passed the
[isolated retention review](workspace-cleanup.md#isolated-retention-review)
on the working tree based on `722b1bc`. Read-only reports, scoped completion,
local storage accounting and interrupted release were exercised on synthetic
roots. A separately authorized single-root pilot then used the source
runtime with a temporary policy. A declared reader blocked the preview.
After release, the producer removed only its verified compile output.
The failed attempt retained its record and review date. The temporary
grant was withdrawn and the installed policy digest remained unchanged.
Pilot evidence stays with the local owner. The pilot covered neither a
database upgrade nor general rollout.

## Build artifact lifecycle

**Work ID:** VAW-R09

**Parent:** none

**Status:** completed

**Evidence:** VAW-T23 and VAW-T24 qualified `build-artifacts/1` for both agents.
A project keeps its previous selection and restrictions. Availability grants no
release authority. See [qualification results](TODO.md#qualify-seeded-output-release).
Keep installation decisions and adoption evidence local to their owners.

Keep the recipe and the validation result even when a build's intermediate
files can leave immediately. Capture the producer's declared command,
revision, tools, working directory and validation plan before generating
output. A second build to check the recipe would repeat the cost this
workflow is intended to avoid.

Retire the Block 8 cleanup capability and its Codex and Claude skills.
Use the separate [build-artifacts/1 contract](../contracts/cleanup/build-artifacts.md)
with the owner's existing version 2 root settings in report mode. Preserve
reader protections, budgets, project-local history and Control Center reports.
Keep historical inspection available. No sweep or new root grant accompanies
the catalog change.

**Acceptance:** Each typed registration saves a durable seed before work
starts. Only an explicit producer request after successful validation and
the last reader's release can remove a single authorized intermediate.
Failed and cancelled work waits for explicit review without a seven-day
deadline. Verify both adapters, historical access and interrupted release
on isolated copies. Track live adoption separately.

**Child report:** VAW-CR-R09-01

<!-- vaw:block id="VAW-R10" -->
## Documentation foundation

**Work ID:** VAW-R10

**Parent:** none

**Status:** completed

**Evidence:** [Report VAW-CR-R10-01](HISTORY.md#documentation-foundation-outcome) consolidates VAW-T25 through VAW-T28. See the [adoption and lookup contract](../contracts/documentation/documentation-foundation.md).

Use [eight standard documents](documentation-foundation-plan.md) in VAW
first. Make project records useful without a database, and make approved
records discoverable across a workspace without copying editable state.

**Acceptance:** A fresh project can adopt the documents without overwriting
existing work. An investigation links one observation to its outcome, evidence
and criteria. One scoped view can locate the original and reject stale data.
The process preserves the current tracking and public release contracts.

**Child report:** VAW-CR-R10-01
<!-- vaw:end -->

<!-- vaw:block id="VAW-R11" -->
## Workspace composition

**Work ID:** VAW-R11

**Parent:** none

**Status:** completed

**Evidence:** [Report VAW-CR-R11-01](HISTORY.md#workspace-composition-outcome) covers direct preparation and recovery for VAW-T29 through VAW-T32. See the [operator contract](../contracts/binding/workspace-composition.md) for provisioning requirements.

Preserve [the integration between repositories](workspace-composition-plan.md)
as a portable definition. Keep ownership, consumption and publishing authority
separate. Reuse Block 10 record identities when resolving documentation.

**Acceptance:** A clean machine can reconstruct and verify an approved
composition without copying the originating installation. Independent
members retain their histories. Interrupted preparation preserves unrelated
work, access boundaries and shared consumers.

**Child report:** VAW-CR-R11-01
<!-- vaw:end -->

<!-- vaw:block id="VAW-R12" -->
## Portable workspace root

**Work ID:** VAW-R12

**Parent:** none

**Status:** completed

**Evidence:** [Report VAW-CR-R12-01](HISTORY.md#portable-workspace-root-outcome) covers the transfer, recovery and optional shared documents. See [root migration](../contracts/binding/workspace-composition.md#root-migration) for the procedure.

Give the workspace its own integration history in the directory the user
clones. Preserve each product's independent history and the private
installation boundary. Keep legacy histories readable.

**Acceptance:** A fresh clone can reconstruct its reviewed composition.
A populated installation can adopt the new layout and reverse an interrupted
transfer without losing local authority, product changes or prior commits.

**Child report:** VAW-CR-R12-01
<!-- vaw:end -->
