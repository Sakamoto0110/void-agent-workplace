# VAW implementation tasks

[Product roadmap](ROADMAP.md) · [Planning contract](../contracts/documentation/planning-and-closure.md)

Follow the [blocks and review pauses](ROADMAP.md#review-pauses).
Task IDs are stable references. The [context review](context-reinjection.md#evidence-and-limits)
records the Block 5 checks on retained context. Keep the inspection build opt-in.
Use disposable copies for qualification. The owner authorized the separate
[managed instance migration](../tools/databases/README.md) after rehearsal.

At each pause, record the revision, scope, completed tasks, observed results,
usage report, unresolved questions and next permitted action. Preserve the
original evidence and the review decision outside `.local/`. Keep only
rebuildable outputs and throwaway tests there.

Run the structural check from the repository root with PowerShell 7.

```powershell
./scripts/checkdocs.ps1 -RepositoryPath . -ConfigPath docs/checkdocs.json -TrackingOnly
```

<!-- vaw-tracking:1 -->

## Measure research usage

**Work ID:** VAW-T13

**Parent:** [VAW data](ROADMAP.md#vaw-data)

**Status:** completed

The [HTML report writer](../tools/telemetry/Write-Report.ps1) accepts supplied
measurements. Keep one private dashboard with separate data per run. Append each observed operation
with its stable ID, short label, timestamp, count, source and optional duration.
The browser checks the local index once a minute. It can pause or refresh manually.
Refreshing must never create a measurement, call a model or count a retry.
The [Codex reader](../tools/telemetry/Read-CodexUsage.ps1) handles one
specified turn. Other clients can supply counts explicitly.

Make a readable report available from the first VAW research pilot, independent
of the later database and UI. Show it at each pause and on completion or
interruption. Identify the run, turn, request and step. Include the client,
model when known, source revision and observation time. Link retries to the
original attempt and count each actual request once. Preserve partial runs
when resuming after a handoff.

| Measure | Record when observable | Boundary |
| --- | --- | --- |
| Original input | Tokens in the user's submitted text before VAW adds context. Track attachments separately. | If only a transformed message is visible, mark the original unavailable. |
| Prepared input | Count the explicit task brief or rewritten query, retrieved material, tool results and the assembled request where visible. | Label each stage and identify any partial view. The client may supply a separate total input count. |
| Output | Count the visible answer separately from intermediate tool traffic. Keep reported output usage alongside it. | A client total can cover more than the visible answer. |
| Steps | Record observable operations such as lookup, expansion, tool call and response with parent ID, elapsed time, outcome and retry number. | Attribute tokens only to observed payloads or individually metered calls. Leave unobservable steps unallocated. |

Label each value as provider-reported, locally counted, estimated or
unavailable. Record the tokenizer and version for local counts, the method
for estimates and the reason for gaps. Never infer hidden processing from a
difference between totals. Keep overlapping stages and cached input subsets
out of additive totals. Distinguish cumulative counters from per-call usage.
When the client exposes only an aggregate, display it at that level.

Retain only measurement metadata. Exclude prompts, replies, retrieved text,
private reasoning, credentials and raw tool payloads. Keep the report scoped
to its authorized run. A missing counter must not prevent a research result.

**Acceptance:** Show a VAW example with an original question, a rewritten lookup, one evidence expansion and a visible answer. Test a retry, a replayed usage event and an interrupted run. Verify totals against supplied counters without double counting. With counters withheld, the report still shows local measurements, missing fields and step timings where available. Inspect the saved report for content leakage.

**Evidence:** [VAW 01 measurements and limits](research-pilot.md#measurements) at `ffe6215`. The client counter is scoped to the implementation turn. The replay measures selected text independently.

**Child report:** none

## Pilot the documentation policy in VAW

**Work ID:** VAW-T14

**Parent:** [Documentation policy](ROADMAP.md#documentation-policy)

**Status:** completed

**Evidence:** [Independent reader and stale handoff checks](research-pilot.md#documentation)
and a [shared decision rehearsal](research-pilot.md#shared-decision-rehearsal).
The [owner review](research-pilot.md#owner-review) confirmed the guide
identity, revision and source boundary. The agent supplied the observation rule.

Use T13 on VAW's own documentation before T06. Start with a read-only
question about how to distinguish a paired Bridge participant from one that
is listening. Use the ordinary project configuration to locate a human guide
and an AI → AI handoff for that same question. Keep one authoritative
decision and identify separate evidence for actual runtime state.
Give the receiving agent the goal, scope, constraints, completed work, open
questions, source locations and next permitted action.

For each source declare its stable identity, scope, audience, authority,
revision, update trigger and supersession rules. Choose whether to include
text, retain a pointer only or exclude the source. Define a scoped fallback
for useful legacy guides without structured IDs. Keep raw exports, build
caches and dependency copies out of the default search.

**Acceptance:** A person and a fresh agent locate the same VAW decision and revision. The agent can identify the next permitted check and the evidence still missing. Change the source in a disposable copy and show the stale handoff falling back to the current source. Review the two views and their T13 report before implementing the index.

**Child report:** none

## Define the installation boundary

**Work ID:** VAW-T01

**Parent:** [Bridge storage](ROADMAP.md#bridge-storage)

**Status:** completed

**Evidence:** [Ownership and retention map](bridge-storage-boundary.md) and [29 synthetic checks](research-pilot.md#storage) at `ffe6215`. T02 and T03 own the physical isolation and migration tests.

Document how registration, workspace membership and current policy select the local database. List the owner, retention rule and deletion behavior of every Bridge table before moving any rows.

**Acceptance:** Specify a durable scope ID and prove that two identically named repositories, a moved workspace and a new installation at an old path resolve unambiguously. A mismatch must block access to that store.

**Child report:** none

## Collect Bridge activity locally

**Work ID:** VAW-T02

**Parent:** [Bridge storage](ROADMAP.md#bridge-storage)

**Status:** completed

**Evidence:** [Local collection](bridge-storage-rehearsal.md#local-collection) at `79d8810` covers both directions, scope isolation, lease expiry and interrupted audit delivery.

Record queue and listener state locally. Deliver only administrative events to the global store using stable event IDs. Interrupt delivery and retry. The audit log must receive one event, and an expired listener must never reappear as active.

**Acceptance:** Connect two chats from different repositories in the same four-member workspace. Send a request and a reply in each direction. Verify one workspace database, no member databases and no rows visible in a separate standalone project.

**Child report:** none

## Rehearse migration and removal

**Work ID:** VAW-T03

**Parent:** [Bridge storage](ROADMAP.md#bridge-storage)

**Status:** completed

**Evidence:** [Offline transition and removal](bridge-storage-rehearsal.md#offline-transition-and-removal) at `79d8810` covers synthetic cases and a disposable copy of the closed RC1 history.

Pause writers for the rehearsal. Check pending requests, collected replies, closed pairs and deletion records. Interrupt the switch, resume it and compare each scope against its original records. Exercise both uninstall modes and verify the global audit record survives.

**Acceptance:** An isolated copy of the RC1 database migrates and rolls back with no lost requests, duplicate replies, revived pairings or new retention of text. An unavailable store affects only its own scope.

**Child report:** none

## Model logs and catalogs

**Work ID:** VAW-T04

**Parent:** [VAW data](ROADMAP.md#vaw-data)

**Status:** completed

**Evidence:** [Physical stores, routing, fault tests and measured I/O](data-lab.md)
at `6dd0798` and [NekoLib.Data integration and comparison](data-lab.md#nekolibdata-as-the-default-writer)
at `3b0b8b6`. The [third review](data-recovery-review.md) covers schema
transitions, retention, source-driven catalogs and cross-store tracing
at `c1ed104`. Only the isolated prototype uses these stores.

Define schema versions, upgrade steps, retention limits and indexes for scope, time, operation and severity. Test concurrent reads and writes. Keep catalog state separate from the owner policies used to authorize actions.

Ingest [T13 reports](#measure-research-usage) using stable event identities.
Separate a validation plan from attempts, observations and release decisions.
Preserve what to run, the procedure, expected result and expected failure.
For fault injection, distinguish the schedule from the observed fault,
recovery check, cleanup and final verdict. Track source, working state,
environment, build identity, exclusions and evidence locations per attempt.
Classify retained records separately from generated views and disposable
outputs. Rebuilding a catalog must preserve the original validation history.

**Acceptance:** Trace an operation by ID across VAW and a local store. Import the same research report twice and reconcile it to one set of counts. Preserve distinct attempts sharing a seed and revision with different outcomes. Rebuild the installation, capability, skill and package catalogs from their authoritative sources and flag a changed or missing source.

**Child report:** none

## Export and verify databases

**Work ID:** VAW-T05

**Parent:** [VAW data](ROADMAP.md#vaw-data)

**Status:** completed

**Evidence:** [Filtered history and cold recovery](data-recovery-review.md#inspection-and-recovery)
passed at `c1ed104`. The [integrated test](../tests/DataLab/BlockThree.cs)
compares scoped measurements and restores all selected databases before
replaying the two pending segments.

Include the schema version, capture time, source revision and omissions in a manifest. Verify that usage exports retain measurement sources and gaps without exposing conversation content. Test a busy writer, unavailable scope, damaged copy and interrupted export. Never present a partial export as complete or a history export as a recovery backup.

**Acceptance:** A filtered export opens independently and includes only the selected scopes and fields. A separate backup restores all selected databases to an isolated runtime with matching identities and committed data.

**Child report:** none

## Index authorized project documents

**Work ID:** VAW-T06

**Parent:** [Documentation search](ROADMAP.md#documentation-search)

**Status:** completed

**Evidence:** [Inventory and access](search-review.md#inventory-and-access) at
`cc85530`. Rebuilds and updates agreed across all five classes.

Apply [T14](#pilot-the-documentation-policy-in-vaw) to VAW first. Index
documentation, contracts, architecture decision records (ADRs), schemas and
policies under declared roots. Pin each inventory generation to its scope,
revision and observed working state. Keep file inventory separate from
searchable passages. Preserve stable identity, digest, authority, lifecycle,
heading or schema pointer, source range and relationships to other records.

Test a present file with no passages, duplicate headings across members,
revoked access, a missing optional scope and an uncommitted edit. Include
a current document containing both passing and partial evidence. Retain
each verdict with its own gaps and supersession boundary.

**Acceptance:** A full rebuild and an incremental update return the same source locations after additions, moves, edits and deletions in all five categories. Removed and unauthorized content disappears from results.

**Child report:** none

## Browse and export from the main application

**Work ID:** VAW-T07

**Parent:** [Database access](ROADMAP.md#database-access)

**Status:** completed

**Evidence:** [Isolated application](search-review.md#isolated-application)
at `cc85530`. The views are confined to a separate build and synthetic stores.

Keep queries asynchronous and cancellable. Check a locked database, an unreadable store and an empty result separately. Display the scope and destination on export, and verify that cancelling creates no file.

Expose the T13 report by run, turn and available step. Show the selected
scope, measured and estimated counts, missing data, retries and elapsed time.
Compare the displayed values with the original report and the T05 export.

**Acceptance:** Choose an installation, filter its logs, inspect catalog provenance, open a documentation result and export the selected view without leaving VAW. Switching scopes during a query never shows results from the previous selection.

**Child report:** none

## Find technical terms and decisions

**Work ID:** VAW-T08

**Parent:** [Documentation search](ROADMAP.md#documentation-search)

**Status:** completed

**Evidence:** [Search results](search-review.md#search-results) at
`cc85530`. All declared identifiers ranked first. Four independent queries
missed their targets in the first five results.

Build full-text search on T06. Resolve the authorized generation before
ranking. Use exact identity for known symbols, overloads, contract versions
and decision IDs within the requested package and target. Preserve punctuation
and distinguish a phrase from terms far apart in a long section. Group repeated
passages without losing their sources. Prefer current decisions unless the
caller requests a specific historical one.

Prepare independent English and Portuguese questions before tuning. Compare
literal terms, identifiers and paraphrases against the same evidence. Record
the first correct rank, coverage in five results, duplicates, wrong scopes
and misses. Keep later query rewrites separate from the initial scores.

**Acceptance:** A fixed query set finds the correct declaration for `bridge_connect`, distinguishes `deployment/1` from other versions and opens the decision behind a policy change. Record misses and irrelevant hits.

**Child report:** none

## Retrieve context on demand

**Work ID:** VAW-T09

**Parent:** [Documentation search](ROADMAP.md#documentation-search)

**Status:** completed

**Evidence:** [First contract replay and search limits](search-review.md#follow-up-on-search-quality)
at `76e91b6`. An [independent source check](context-reinjection.md#evidence-and-limits)
at `0ce850a` verified the extractive answer in both query languages.

Use T08 to select a compact record with its source location. Expand to the
smallest authoritative passage needed for a missing or challenged field.
Check scope, freshness and remaining budget at each expansion. Preserve
exclusions and report when the evidence cannot settle the question.

With T13, measure extraction inputs, delivered record, source pointers and
each extra read separately. Score whether the right records existed, whether
search found them and whether the final answer was supported. Test a unique
hit whose number and unit appear in unrelated paragraphs and a scheduled
fault with no observed recovery.

**Acceptance:** For a decision question, the agent receives the applicable contract and its rationale within budget. Conflicting, unavailable or outdated sources produce an explicit limitation. Revoking access removes the source from the next retrieval, including cached results.

**Child report:** none

## Review the documentation policy

**Work ID:** VAW-T10

**Parent:** [Documentation policy](ROADMAP.md#documentation-policy)

**Status:** completed

**Evidence:** [Both existing clients](context-reinjection.md#existing-conversation-review)
resolved the same decision and revision at `de5cfee`. The owner confirmed
the guide ID and revision. Two agent readers completed the revised
[offline exercise](context-reinjection.md#try-the-human-route) at `4dc816e`
without seeing the answer. The owner [closed T10](context-reinjection.md#t10-decision)
on 2026-12-20 with the limits of the human review recorded.

Apply the [T10 discovery check](policies/context-reinjection.md#qualification-in-existing-conversations)
to the same decision in both existing conversations and the human guide.

Extend the [T14 pilot](#pilot-the-documentation-policy-in-vaw) across VAW's documentation contracts, project profiles, schemas, templates, validators and adapter instructions. Review audience, source of truth, update trigger and conflict handling for each document family. Verify discovery of the AI → AI directory without imposing a fixed layout on its contents.

Test the [shared schema design](ROADMAP.md#documentation-policy) by changing
one decision in a disposable copy. Check that both templates reflect the
change without a second manual edit and that the old handoff is rejected.

**Acceptance:** A human can use an AI → human guide to complete and verify a sample task without prior chat context. Both clients can locate its agent material from the project or workspace configuration, and both routes agree on scope and revision.

**Child report:** none

## Measure agent handoffs

**Work ID:** VAW-T11

**Parent:** [Documentation policy](ROADMAP.md#documentation-policy)

**Status:** completed

**Evidence:** [The two live directions](context-reinjection.md#existing-conversation-review)
at `de5cfee` passed the [in-place procedure](policies/context-reinjection.md#qualification-in-existing-conversations)
with smaller packets and equivalent task answers. The [disposable fixture](context-reinjection.md#evidence-and-limits)
covered revocation and reader failures. Model decoding time and account quota
savings remain inconclusive.

Model alternating five-hour sessions. A returning agent may be weeks behind.
Separate retrieval from reinjection. A recipient may already have part of the
context as project files. Check what remains current before sending a delta.
Test that each recipient gets its own pending work and shared constraints.
A Bridge pairing or delivery receipt cannot prove what an agent retained.

Use existing Codex and Claude sessions on VAW. Compare a complete context
packet with a partial update in both directions using the current documents
and the T10 directory. Include the goal, constraints, completed work,
unresolved decisions, supporting sources and next permitted action. Try
compact text and a binary or extensionless fixture with a declared reader.
Replay a revoked permission and verify that the handoff cannot restore it.

**Acceptance:** Compare T13 reports for the same VAW task, including tokens, tool calls, decoding time and time to the first correct action for both clients. Require lower context cost on comparable measurements and equivalent task accuracy. Flag inconclusive comparisons. Reject stale data, missing readers and unknown formats with an actionable fallback to the current source. Review the VAW results before adoption elsewhere.

**Child report:** none

## Qualify release notes

**Work ID:** VAW-T12

**Parent:** [Changelog](ROADMAP.md#changelog)

**Status:** completed

**Evidence:** The [release rehearsal](release-notes-review.md#qualification-and-limits)
maps eight public effects to three repositories. The private view separates
the reversal, the local candidate and the qualified CI artifact. A second
test reconciles exact Git ranges with a two-repository draft.

Use a synthetic multi-repository release with related changes, a fix, a reverted change and a second build of the same version. Produce a short public summary, a complete grouped GitHub changelog and a compact private mapping to commits, build identity and qualification results.

**Acceptance:** Every shipped change is covered once, a reverted change is absent and a local rebuild cannot appear as published. A reviewer can trace each entry privately. No hashes, internal references or private data appear in the public Markdown.

**Child report:** none

## Reconcile the VAW inventory

**Work ID:** VAW-T15

**Parent:** [Documentation migration](ROADMAP.md#documentation-migration)

**Status:** completed

**Evidence:** The [inventory check](../tests/DocumentationInventory.Tests.ps1)
found four undeclared paths at `7885e88`. The published manifest covers
110 texts. Three control files remain outside FTS. Three additional entries
are references only. A disposable Git fixture detected an added path while
the document was locked against reads.

Compare tracked names under the three VAW document roots with the search
manifest. Preserve paths and IDs. Distinguish decisions, guides, evidence,
historical records, schemas, references and control files.

**Acceptance:** Each tracked candidate has an explicit disposition. Adding
a file raises a review item without admitting its contents to search.

**Child report:** none

## Initialize the VAW index

**Work ID:** VAW-T16

**Parent:** [Documentation migration](ROADMAP.md#documentation-migration)

**Status:** completed

**Evidence:** The [first migration index](search-review.md#first-migration-index)
at `ea18d4f` reproduced all 114 entries, 2,071 passages and the rankings
of 40 queries in a second clean build. T13 run `VAW-07A` records timings.
Four paraphrases missed the first five, including one regression.

Create a fresh private snapshot from the current tracked VAW selection.
Check the database, source identities, digests and reference boundaries.
Repeat the bilingual query sets and compare the results with Block 5.

**Acceptance:** Record the source revision, inventory, passage counts,
unchanged refresh cost, retrieval results and misses. A fresh build of the
same revision must return the same locations without stale source claims.

**Child report:** none

## Verify the document workflow

**Work ID:** VAW-T17

**Parent:** [Documentation migration](ROADMAP.md#documentation-migration)

**Status:** completed

**Evidence:** The [workflow rehearsal](search-review.md#document-workflow-rehearsal)
at `c8a1c4d` matched fresh builds across 11 states. Both recipient profiles
received the reviewed passage in their offline packets. Each rejected stale
and revoked inputs. T13 run `VAW-07C` records the measurements.

On a copy, carry one decision through creation, edits, moves, replacement,
removal, access loss and restoration. Compare a full rebuild with incremental
updates. Measure the effect of an unrelated commit on reads and reparsing.
Include the Portuguese delayed-status question. A correct guide with the
wrong section does not count as evidence for a time limit.

**Acceptance:** Trace one question from FTS through retrieval into each
recipient's update. An old answer or revoked handoff cannot reappear.
Record the selected section and revision, checks, timings and T13 costs.

**Child report:** none

## Rehearse workspace migration

**Work ID:** VAW-T18

**Parent:** [Documentation migration](ROADMAP.md#documentation-migration)

**Status:** completed

**Evidence:** The [workspace rehearsal](search-review.md#workspace-rehearsal)
compared incremental edits, permission changes and rollback with independent
index builds. The local review also reconciled the registered roots,
catalog and document links. Installation-specific evidence stays with
the owner.

Resolve member roots from the workspace registration. Inventory the local
checkers and shared registry before selecting content. Check the mapping
against each member's scope ID. Compare aliases and projections with
their canonical sources and keep history opt-in.

**Acceptance:** On an authorized copy, reconcile scope paths, revisions,
document counts, exclusions, duplicate projections and missing references.
Prove a member edit only updates authorized results. Verify a rollback
without writing to a live project.

**Child report:** none

## Explain retention decisions

**Work ID:** VAW-T19

**Parent:** [Artifact retention](ROADMAP.md#artifact-retention)

**Status:** completed

T19 through T22 describe the original Block 8 qualification. For current
behavior, see [T23](#register-build-recipes-before-generation) and
[T24](#qualify-seeded-output-release).

**Evidence:** The [retention review](workspace-cleanup.md#isolated-retention-review)
confirmed that plans, report sweeps and explicit finish previews left the
fixture intact. Only the old terminal receipt qualified for pruning.

Make plan, report sweep and completion preview read-only. Show protection,
time retention, eligibility, consumers, review dates, logical bytes and
reclaimable bytes. Separate receipt maintenance from inspection.

**Acceptance:** A before/after comparison shows no writes. Pending and
ambiguous receipts survive explicit pruning even after the default 90 days.

**Child report:** none

## Release verified intermediates

**Work ID:** VAW-T20

**Parent:** [Artifact retention](ROADMAP.md#artifact-retention)

**Status:** completed

**Evidence:** The [typed output rehearsal](workspace-cleanup.md#isolated-retention-review)
kept the delivery and separate evidence. Consumers, mismatched project
or directory identities and changed proofs blocked release. Failure and
cancellation remained protected before and after closure.

Classify new outputs before generation. Require an explicit project and
dedicated-root grant, producer confirmation, success, saved evidence and
temporary-only intent or a verified delivery digest. Recheck ownership,
identity, Git, links, consumers, keeps, holds and proofs under the claim.

**Acceptance:** A new eligible item can be released and safely resumed.
Changing policy cannot enroll existing outputs. Failed and cancelled work
is reviewed after seven days. Open work never expires. Preserve the seven-day
idle and 30-day agent keep defaults. Keep the global sweep suspended.

**Child report:** none

## Account for project storage

**Work ID:** VAW-T21

**Parent:** [Artifact retention](ROADMAP.md#artifact-retention)

**Status:** completed

**Evidence:** The [storage rehearsal](workspace-cleanup.md#isolated-retention-review)
covered budget thresholds, blocked admission, local history and acknowledgement
replay. The offscreen WPF report grouped output without a write operation.

Show project budgets and usage by campaign, task and agent. Record identity,
classification, dependencies, consumer activity and release history in the
owning local database. Keep existing policies usable without a database.

**Acceptance:** Progressive warnings and an optional admission limit never
remove data. Workspace members remain distinguishable and no artifact details
enter global storage. Review the report through Control Center.

**Child report:** none

## Rehearse retention and recovery

**Work ID:** VAW-T22

**Parent:** [Artifact retention](ROADMAP.md#artifact-retention)

**Status:** completed

**Evidence:** The [isolated retention review](workspace-cleanup.md#isolated-retention-review)
passed 157 retention, 74 build output and 162 cleanup assertions plus the
local database and offscreen UI checks. The [single-root pilot](ROADMAP.md#artifact-retention)
subsequently passed under separate authorization. Wider adoption remains
a separate owner decision.

Use synthetic roots and local instances. Exercise success, cancellation,
failure, a concurrent reader, a junction, replacement, changed policy, Git
protection, digest mismatch and interruption with an old receipt.

**Acceptance:** Verify recovery against the original identity and evidence.
Report limits before a separately authorized pilot on one dedicated root.
Leave active policies, adapters, user data and the global hold unchanged.

**Child report:** none

## Register build recipes before generation

**Work ID:** VAW-T23

**Parent:** [Build artifact lifecycle](ROADMAP.md#build-artifact-lifecycle)

**Status:** completed

**Evidence:** Revision `4ad4b26` introduced the seed schema, the two new skills,
the retired catalog record and historical report access. Platform checks
passed with 24 capabilities. Discovery passed 139 assertions. The activation
suite passed 63 assertions, including preserved restrictions.

Disable the legacy policy. Implement the separate
[build-artifacts/1 contract](../contracts/cleanup/build-artifacts.md) and
its Codex and Claude adapters. Remove the old adapters and retire the old
catalog entry. Keep only historical plan and identity inspection on the old
route. Reuse the owner's report-mode settings and existing dedicated root
grants without converting any prior registrations.

**Acceptance:** Capture a durable `void.build-seed/1` before accepting each
build or publish. Keep ordinary registration, readers, holds, budgets and
local history working. Require explicit application, successful validation,
separate evidence and any delivery digest before releasing a single item.
Preserve failed and cancelled attempts for explicit review. Provide no sweep.

**Child report:** none

## Qualify seeded output release

**Work ID:** VAW-T24

**Parent:** [Build artifact lifecycle](ROADMAP.md#build-artifact-lifecycle)

**Status:** completed

**Evidence:** The isolated tests for this change passed 168 retention,
121 build and publish, and 185 historical report assertions. The workspace
transition suite passed 1,522 checks with a prior cleanup selection and
1,501 without it. Each run covered eight adapters and four interruptions
across application and rollback. The standalone preview also retained an
explicit opt-out. The local history test used a synthetic instance.

The Control Center build at `4ad4b26` used a registered temporary directory.
The offscreen report test passed before the producer released the directory.
The original recipe, snapshot, validation result and receipt survived release.
The test verified the sequence. Replaying arbitrary commands was out of scope.
No live output release was required.

Use isolated roots to check both agents' discovery, seed capture, rejected
inputs, temporary-only builds, verified delivery and held outcomes. Exercise
active readers, changed identity, proofs and grants, unsafe links, Git
protection, interruption and receipt recovery. Verify read-only historical
inspection and the existing Control Center report format.

**Acceptance:** No registration succeeds with a missing or invalid required
seed. An eligible producer can finish immediately without deleting any
sibling item. No preview, old registration, age threshold or budget causes
deletion. Record the tested revision, evidence and limitations before
claiming integration or adoption.

**Child report:** none

<!-- vaw:block id="VAW-T25" -->
## Establish the document set

**Work ID:** VAW-T25

**Parent:** [Documentation foundation](ROADMAP.md#documentation-foundation)

**Status:** completed

**Evidence:** [VAW-RUN-001](VALIDATIONS.md#placement-and-idempotence) covers both layouts and repeat application.

Preview an explicit adoption of the eight English documents. Preserve existing files and their paths. Exercise both workspace and standalone layouts.

**Acceptance:** The preview writes nothing. Applying it twice preserves every existing byte, rejects ambiguous destinations and leaves a usable tracking selection.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T33" -->
## Transfer the integration history

**Work ID:** VAW-T33

**Parent:** [Portable workspace root](ROADMAP.md#portable-workspace-root)

**Status:** completed

**Evidence:** [Root transition rehearsal](VALIDATIONS.md#root-transition-rehearsal) and [root history and routing](VALIDATIONS.md#root-history-and-routing) cover the transfer, live authority checks and recovery.

Classify root Git explicitly. Produce standalone preparation files from the
shared reader. Verify the exact committed tree, archive, membership, activation
and recovery boundary before adopting a root. Keep member integration separate.

**Acceptance:** Prove historical continuity, exact source reuse, private
exclusions, safe recovery and independent worktree operation in the selected
runtime. Check live routing separately from the isolated rehearsal.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T26" -->
## Trace investigations and validation

**Work ID:** VAW-T26

**Parent:** [Documentation foundation](ROADMAP.md#documentation-foundation)

**Status:** completed

**Evidence:** [VAW-RUN-002](VALIDATIONS.md#investigation-lifecycle) checks reciprocal reports, acceptance and retries.

Extend tracking with separate validation requirements and execution evidence. Preserve individual investigations, outcomes and linked defect reports.

**Acceptance:** Dismissals, limitations and confirmed problems remain distinct. Each attempt has a revision, replay information, a pre-existing requirement and a result with any gaps. Invalid references and duplicate identities fail.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T27" -->
## Retrieve records by identity

**Work ID:** VAW-T27

**Parent:** [Documentation foundation](ROADMAP.md#documentation-foundation)

**Status:** completed

**Evidence:** [VAW-RUN-003](VALIDATIONS.md#byte-range-qualification) checks original bytes, stale data and scoped access.

Locate a scoped record using its raw byte range and verify its provenance. Keep the ordinary Markdown reader for existing content.

**Acceptance:** The same ID works across newline conventions and Unicode. Reject stale and malformed ranges. Aggregate only authorized pointers, with omissions visible.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T28" -->
## Rehearse the documentation lifecycle

**Work ID:** VAW-T28

**Parent:** [Documentation foundation](ROADMAP.md#documentation-foundation)

**Status:** completed

**Evidence:** [VAW-RUN-004](VALIDATIONS.md#initial-workspace-rehearsal) preserved the snapshot failure. [VAW-RUN-005](VALIDATIONS.md#workspace-and-vaw-replay) verified the correction and the independent handoff.

Adopt the document set in VAW. Exercise a full investigation and a cross-project view using disposable fixtures, then review the handoff to Block 11.

**Acceptance:** A single authoritative record survives review, closure and retrieval. Show results for a missing and a revoked member, legacy content and stale data. Keep all generated instances private.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T29" -->
## Separate authority from consumption

**Work ID:** VAW-T29

**Parent:** [Workspace composition](ROADMAP.md#workspace-composition)

**Status:** completed

**Evidence:** [VAW-RUN-006](VALIDATIONS.md#authority-checks) checked installed and independent ownership and access boundaries.

Review which relationships govern a member, which express a dependency and which authorize a release. Reconcile discrepant records before extraction.

**Acceptance:** Each fact has one owner. A consumer can select another product without gaining rights over its repository or release.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T30" -->
## Describe portable integration inputs

**Work ID:** VAW-T30

**Parent:** [Workspace composition](ROADMAP.md#workspace-composition)

**Status:** completed

**Evidence:** [VAW-RUN-007](VALIDATIONS.md#portable-input-checks) compared the Git tree, archive and input selectors.

Plan an independent definition repository. Derive membership from the existing workplace authority and classify every proposed input before any export.

**Acceptance:** A preview rejects competing authorities, ambiguous paths and local data. It preserves independent repositories and explains how to verify generated definitions.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T31" -->
## Reconstruct an independent workspace

**Work ID:** VAW-T31

**Parent:** [Workspace composition](ROADMAP.md#workspace-composition)

**Status:** completed

**Evidence:** [VAW-RUN-008](VALIDATIONS.md#initial-integration-checks) records the first problems. [VAW-RUN-009](VALIDATIONS.md#direct-integration-replay) verified the corrections and repeat preparation.

Verify development and qualified preparation directly on approved checkouts with a shared dependency at two revisions.

**Acceptance:** Two runs resolve the intended identities and all solution references. The second run preserves modified members and leaves shared inputs unchanged.

**Child report:** none
<!-- vaw:end -->

<!-- vaw:block id="VAW-T32" -->
## Rehearse composition recovery

**Work ID:** VAW-T32

**Parent:** [Workspace composition](ROADMAP.md#workspace-composition)

**Status:** completed

**Evidence:** [VAW-RUN-010](VALIDATIONS.md#composition-recovery) verified interruption, conflict handling and shared consumers.

Exercise concurrent changes and interrupted writes, including unavailable inputs, conflicting revisions, low disk space and a missing generator.

**Acceptance:** Recovery verifies the original state or reports the precise outstanding work. It leaves unrelated members, grants, worktrees and shared dependencies intact. Review evidence before any consumer pilot.

**Child report:** none
<!-- vaw:end -->
