# VAW implementation tasks

[Product roadmap](ROADMAP.md) · [Planning contract](../contracts/documentation/planning-and-closure.md)

Start with **VAW-T01**. The first implementation should use disposable copies
and leave live installations unchanged. Record the tested revision and evidence
when completing a task.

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

Start with the project's declared documentation roots. Store repository identity, relative path, heading, revision and content digest. Test duplicate headings across members, revoked access, a missing optional scope and an uncommitted edit. Record representative queries and misses.

**Acceptance:** A full rebuild and an incremental update give the same results after adding, moving, editing and deleting Markdown files. A query can find a work ID, heading or phrase and open the exact source.

**Child report:** none

## Browse and export from the main application

**Work ID:** VAW-T07

**Parent:** [Database access](ROADMAP.md#database-access)

**Status:** planned

Keep queries asynchronous and cancellable. Check a locked database, an unreadable store and an empty result separately. Display the scope and destination on export, and verify that cancelling creates no file.

**Acceptance:** Choose an installation, filter its logs, inspect catalog provenance, open a documentation result and export the selected view without leaving VAW. Switching scopes during a query never shows results from the previous selection.

**Child report:** none
