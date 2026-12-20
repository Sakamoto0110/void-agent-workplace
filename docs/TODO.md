# VAW implementation tasks

[Product roadmap](ROADMAP.md) · [Planning contract](../contracts/documentation/planning-and-closure.md)

Start the storage work with **VAW-T01** and the documentation work with
**VAW-T06**. Use disposable copies and leave live installations unchanged.
Record the tested revision and evidence when completing a task.

Run the structural check from the repository root with PowerShell 7.

```powershell
./scripts/checkdocs.ps1 -RepositoryPath . -ConfigPath docs/checkdocs.json -TrackingOnly
```

<!-- vaw-tracking:1 -->

## Define the installation boundary

**Work ID:** VAW-T01

**Parent:** [Bridge storage](ROADMAP.md#bridge-storage)

**Status:** planned

Document how registration, workspace membership and current policy select the local database. List the owner, retention rule and deletion behavior of every Bridge table before moving any rows.

**Acceptance:** Specify a durable scope ID and prove that two identically named repositories, a moved workspace and a new installation at an old path resolve unambiguously. A mismatch must block access to that store.

**Child report:** none

## Collect Bridge activity locally

**Work ID:** VAW-T02

**Parent:** [Bridge storage](ROADMAP.md#bridge-storage)

**Status:** planned

Record queue and listener state locally. Deliver only administrative events to the global store using stable event IDs. Interrupt delivery and retry. The audit log must receive one event, and an expired listener must never reappear as active.

**Acceptance:** Connect two chats from different repositories in the same four-member workspace. Send a request and a reply in each direction. Verify one workspace database, no member databases and no rows visible in a separate standalone project.

**Child report:** none

## Rehearse migration and removal

**Work ID:** VAW-T03

**Parent:** [Bridge storage](ROADMAP.md#bridge-storage)

**Status:** planned

Pause writers for the rehearsal. Check pending requests, collected replies, closed pairs and deletion records. Interrupt the switch, resume it and compare each scope against its original records. Exercise both uninstall modes and verify the global audit record survives.

**Acceptance:** An isolated copy of the RC1 database migrates and rolls back with no lost requests, duplicate replies, revived pairings or new retention of text. An unavailable store affects only its own scope.

**Child report:** none

## Model logs and catalogs

**Work ID:** VAW-T04

**Parent:** [VAW data](ROADMAP.md#vaw-data)

**Status:** planned

Define schema versions, upgrade steps, retention limits and indexes for scope, time, operation and severity. Test concurrent reads and writes. Keep catalog state separate from the owner policies used to authorize actions.

**Acceptance:** Trace an operation by ID across VAW and a local store. Rebuild the installation, capability, skill and package catalogs from their authoritative sources and flag a changed or missing source.

**Child report:** none

## Export and verify databases

**Work ID:** VAW-T05

**Parent:** [VAW data](ROADMAP.md#vaw-data)

**Status:** planned

Include the schema version, capture time, source revision and omissions in a manifest. Test a busy writer, unavailable scope, damaged copy and interrupted export. Never present a partial export as complete or a history export as a recovery backup.

**Acceptance:** A filtered export opens independently and includes only the selected scopes and fields. A separate backup restores all selected databases to an isolated runtime with matching identities and committed data.

**Child report:** none

## Index authorized project documents

**Work ID:** VAW-T06

**Parent:** [Documentation search](ROADMAP.md#documentation-search)

**Status:** planned

Index documentation, contracts, ADRs, schemas and policies under declared roots. Extract source identity, revision, digest and an addressable heading, rule or schema pointer. Test duplicate headings across members, revoked access, a missing optional scope and an uncommitted edit.

**Acceptance:** A full rebuild and an incremental update return the same source locations after additions, moves, edits and deletions in all five categories. Removed and unauthorized content disappears from results.

**Child report:** none

## Browse and export from the main application

**Work ID:** VAW-T07

**Parent:** [Database access](ROADMAP.md#database-access)

**Status:** planned

Keep queries asynchronous and cancellable. Check a locked database, an unreadable store and an empty result separately. Display the scope and destination on export, and verify that cancelling creates no file.

**Acceptance:** Choose an installation, filter its logs, inspect catalog provenance, open a documentation result and export the selected view without leaving VAW. Switching scopes during a query never shows results from the previous selection.

**Child report:** none

## Find technical terms and decisions

**Work ID:** VAW-T08

**Parent:** [Documentation search](ROADMAP.md#documentation-search)

**Status:** planned

Build full-text search on the index from T06. Keep a separate exact-match path for code symbols, punctuation, quoted phrases, contract versions and decision IDs. Rank current decisions ahead of superseded ones and label both.

**Acceptance:** A fixed query set finds the correct declaration for `bridge_connect`, distinguishes `deployment/1` from other versions and opens the decision behind a policy change. Record misses and irrelevant hits.

**Child report:** none

## Retrieve context on demand

**Work ID:** VAW-T09

**Parent:** [Documentation search](ROADMAP.md#documentation-search)

**Status:** planned

Use T08 to retrieve task-specific passages for retrieval-augmented generation. Follow relevant links to their authoritative sources, remove duplicates and return source locations with the selected text. Keep retrieval within the requested scope and token budget.

**Acceptance:** For a decision question, the agent receives the applicable contract and its rationale within budget. Conflicting, unavailable or outdated sources produce an explicit limitation. Revoking access removes the source from the next retrieval, including cached results.

**Child report:** none

## Review the documentation policy

**Work ID:** VAW-T10

**Parent:** [Documentation policy](ROADMAP.md#documentation-policy)

**Status:** planned

Review the documentation contracts, project profiles, templates, validators and adapter instructions. Define audience, source of truth, update trigger and conflict handling for each document family. Specify how VAW discovers the AI → AI directory without imposing a fixed layout on its contents.

**Acceptance:** A human can use an AI → human guide to complete and verify a sample task without prior chat context. Both clients can locate its agent material from the project or workspace configuration, and both routes agree on scope and revision.

**Child report:** none

## Measure agent handoffs

**Work ID:** VAW-T11

**Parent:** [Documentation policy](ROADMAP.md#documentation-policy)

**Status:** planned

Compare starting a task and resuming one after context loss using the current documents and the T10 directory. Include the goal, constraints, completed work, unresolved decisions, supporting sources and next action. Try compact text and a binary or extensionless fixture with a declared reader.

**Acceptance:** Record tokens, tool calls, decoding time and time to the first correct action for both clients. Require lower context cost and equivalent task accuracy. Reject stale data, missing readers and unknown formats with an actionable fallback to the current source.

**Child report:** none

## Qualify release notes

**Work ID:** VAW-T12

**Parent:** [Changelog](ROADMAP.md#changelog)

**Status:** planned

Use a synthetic multi-repository release with related changes, a fix, a reverted change and a second build of the same version. Produce a short public summary, a complete grouped GitHub changelog and a compact private mapping to commits, build identity and qualification results.

**Acceptance:** Every shipped change is covered once, a reverted change is absent and a local rebuild cannot appear as published. A reviewer can trace each entry privately. No hashes, internal references or private data appear in the public Markdown.

**Child report:** none
