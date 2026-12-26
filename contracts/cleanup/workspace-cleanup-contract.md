# Workspace cleanup contract

Contract ID: `void.workspace-cleanup/2`

> **Retired contract.** This document describes the original behavior
> introduced in VAW 0.11.0.0. Use [void.build-artifacts/1](build-artifacts.md)
> for new work. The settings and report formats remain readable. The old
> `scripts/workspace-cleanup.ps1` entry point accepts only `plan` and
> `identity`, including the [version 1 plan](workspace-cleanup-contract-1.md).
> The sweep, timers and mutation instructions below are historical.

## Principles

- A producer registers an item before writing output. Open items and declared
  consumers never expire. A release ends only its own use.
- Closing ordinary work starts an idle period. Expiry is a report verdict.
  A hold, a keep marker or a structural guard takes precedence.
- The owner can allow a producer to finish one newly registered build or publish
  item in a dedicated root. A completed task, an adoption, a budget or a report
  cannot grant this authority.
- Records, use files, keep markers and claims coordinate filesystem changes.
  An optional local ledger records events for investigation. Filesystem checks
  still run at the point of removal.

## Policy

Machine-local `cleanup-policy.json` under the platform data root, schema version 2:

```json
{
  "schemaVersion": 2,
  "contractId": "void.workspace-cleanup/2",
  "mode": "report",
  "projects": [
    {
      "root": "C:/path/to/project",
      "workRoots": [".local/runs"],
      "reviewRoots": [".local"]
    }
  ],
  "holds": [
    { "path": "C:/path/to/project/.local/old-run/sdk", "reason": "Why it stays", "date": "2026-11-19" }
  ],
  "adopted": [
    {
      "path": "C:/path/to/project/.local/old-run/build",
      "identity": "1A2B3C4D:0x00010000000049F2:2026-10-02T14:11:09Z",
      "reason": "Producer build, regenerable",
      "date": "2026-11-19"
    }
  ],
  "thresholds": { "idleDays": 7, "keepDays": 30, "receiptDays": 90 }
}
```

- `mode` defaults to `report`. The legacy `delete` value remains readable.
  `sweep` refuses that mode during stabilization.
- A **work root** is reserved for registered items. A **review root** contains
  legacy or mixed output. Reporting skips nested work roots to avoid double counting.
- `releaseBuildOutputs` enables typed registrations. Optional `finishOutputRoots`
  names an exact subset of that project's work roots. An empty list disables
  scoped release. The grant must match at registration and at execution.
- `budgetBytes` measures logical work-root bytes. At 80% the report warns, at
  95% it marks the budget critical and at 100% it reports exhaustion.
  `blockAtBudget` defaults to false. When selected, exhaustion or an incomplete
  count blocks new disposable items. No threshold starts deletion. This check
  controls admission only and reserves no bytes for concurrent writers.
- `ledgerInstallationId` selects an existing local project or workspace instance.
  The project root must match a registered scope in that instance. The owner
  explicitly updates an older instance before enabling this option. Events and
  paths stay local. The global database receives no artifact rows.
- Roots are relative to their project root and lie inside it. Two work roots never
  overlap. No root may be, contain or lie inside `.git`, `.claude/worktrees/`, the
  data root or the shared store.
- A **hold** protects its path, everything inside it, and every folder that contains
  it. Only the owner sets or releases one.
- An **adopted** entry names a folder the owner has reviewed and declared
  disposable: a folder inside a review root, or an unregistered direct child of a
  work root. It records the folder's `identity` as the report shows it: volume
  serial number, file ID and creation time. It applies only to the folder with that
  identity. If the folder at its path has another identity, the entry does not
  apply, and the report says so. It is consumed once its folder is removed, and it
  never applies to another folder at the same path. Adopted entries never overlap
  each other or contain a work root. Only the owner adds or removes one.
- A project absent from the policy is not scanned. A project of the `Unmanaged`
  family is rejected. A missing or invalid policy produces no plan.

| Threshold | Default | Meaning |
|---|---|---|
| `idleDays` | 7 | How long an item stays after closing or adoption, and after its last activity |
| `keepDays` | 30 | How long a keep marker without an end date lasts, and the longest an agent's marker may last |
| `receiptDays` | 90 | Minimum age of a confirmed terminal receipt before explicit pruning |

## Items and records

New records include a unique `artifactId`, `registeredProject`, `registeredPath`, `folderIdentity`,
`category`, optional `campaign`, and `dependencies` containing artifact IDs.
Dependency references describe lineage. Each live consumer must still call `use`.
`Temporary` and `Intermediate` hold disposable work. `Incremental` requires a
`fixtureKey`. Keep the most recent successful close per project and key, including
ties. Declare a keep or use for older comparisons. `Evidence`, `Recovery` and
`Persistent` are protected and cannot be registered under `.local`.

An item is a direct child folder of a work root, or the folder an adopted entry
identifies. A review root's direct children are reported as items with the verdict
`review` until adopted.

**Record.** A producer creates a work-root item and writes its record,
`vaw-item.json`, directly inside it before writing any output:

```json
{
  "by": "claude",
  "task": "TASK-123",
  "purpose": "Release build for the 0.4 SDK",
  "createdAt": "2026-11-19T10:00:00Z",
  "state": "open"
}
```

- `by` names the responsible: the agent, or `owner`. `task` names the task.
  `purpose` says what the output is for.
- An optional `attemptId` names the shared-store attempt whose ledger lists the
  item's mounts and builds. The ledger stays the only record of those uses.
- If the record cannot be written, the producer writes no output in the item.
- A work-root folder without a valid record is `unregistered`. It is reported and
  never removed by the work-root rule. The owner may adopt it.

**Closing.** When the task no longer reads or writes the item, and no process it
started still does, the responsible:

1. promotes what must last to its durable owner, or keeps it with a keep marker;
   then
2. sets `state` to `closed`, and adds `closedAt` and `outcome` (`succeeded`,
   `failed` or `cancelled`).

Closing is one-way. A task that needs a closed item again declares a use like any
other task. Closing removes nothing by itself.

**Interrupted items.** An open item whose last activity is older than `idleDays` is
reported as interrupted. It stays in use, because its task may resume. Its
responsible closes it when resuming or abandoning the task, and the owner may close
it on the responsible's behalf. Nothing closes it automatically.

**Declared uses.** A task other than the open producer that relies on an item, for
example to read an SDK from it or to reuse a build tree, declares a use first:

1. It creates `vaw-use-<id>.json` inside the item as a new file, which must not
   already exist, with `by`, `task`, `purpose` and `since`.
2. It then checks for a deletion claim (see *Removal*). If one exists, it deletes its
   own use file and treats the item as unavailable.
3. It deletes its own use file when the use ends.

A use file left by a task that ended without releasing it keeps the item in use.
The report lists it with its age. Only the owner removes another party's use file.
A use without a use file is not protected.

**Last activity** is the newest creation time or last-write time of anything inside
the item, apart from the item folder itself and its `vaw-` files. Creation time
counts because a copy or an extracted archive keeps its source's write times but
gets a new creation time. Last activity only delays expiry: it never ends a use.

**Promotion** moves an output to its durable owner: an SDK through the baseline, a
fixture into the shared store, a record into its record root. Cleanup does not
verify promotion.

## Keeping

A keep marker is a file named `vaw-keep.json` inside the item:

```json
{ "reason": "Consumer project for the 0.3 SDK", "by": "owner", "until": "2026-12-31" }
```

- `reason` is required. `by` names who wrote the marker. `until` is a date or
  `permanent`.
- Without `until`, a marker lasts `keepDays` from its own last write. An expired
  marker no longer keeps.
- An agent's marker lasts at most `keepDays` from its last write, whatever `until`
  says. A longer date or `permanent` is the owner's decision, and an agent writes it
  only when the owner asked for it.
- An invalid marker keeps the item for `keepDays` from its last write and is
  reported as invalid, so a typo does not delete what someone meant to keep.
- A marker anywhere inside an item keeps the whole item. One below the item's top
  is reported as nested. To keep only part of an output, move that part to its own
  item or promote it. In a review root, the owner can instead adopt only the
  disposable part.
- Only the marker's writer or the owner removes or shortens a marker.

A hold is the owner's stronger form: it lasts until the owner releases it, and
cleanup does not enter what it covers.

## Verdicts

Checked in this order. The first that applies is the item's verdict:

| Verdict | When |
|---|---|
| `held` | The item, a folder containing it, or any path inside it is held. Cleanup does not enter the item. |
| `kept` | A valid, unexpired keep marker lies in the item. |
| `in-use` | Its record is open, or it contains a use file. |
| `unregistered` | It is a work-root folder without a valid record, and it is not adopted. |
| `review` | It lies in a review root and is not adopted. |
| `guarded` | A guard applies. Each reason is named. |
| `active` | It was closed or adopted less than `idleDays` ago, or its last activity lies within `idleDays`. |
| `expire` | None of the above. |

## Guards

Each of these blocks removal and is reported with its reason:

- The item contains a file tracked by the project's Git, or a `.git` entry anywhere
  inside it, such as a nested repository or a worktree. The report lists each nested
  repository with its dirty and ahead state, so the owner can decide about it.
- It contains a reparse point. The scan never follows one.
- Its final resolved path lies outside its root, or is or contains a volume root, the
  user profile, the data root, the shared store, a project root, a family folder or
  `projects/`.
- `shared_link`: it contains a file with more than one link, and no deletion that
  preserves attributes is available (see *Shared links*).

## Removal

`plan` and a report-mode `sweep` inspect the same items. Neither takes a removal
lock, emits a receipt or runs maintenance. An explicit `plan -OutFile` exports
a new local file. The general sweep cannot remove an item during stabilization.

Only the producer's `finish-output` may claim eligible typed output. Before
changing it, take the exclusive `cleanup/sweep.lock`, re-read the current
guards, save verification outside the item, and create `vaw-delete-claim.json`
without overwriting another claim. Consumers check the claim before and after
registering a use. Recheck the owner policy hash, identity, claim, consumer
files, holds, keeps, Git, links, package and evidence before removing content.
Remove coordination files last. An interruption can leave a partially removed
tree. Recovery completes the same operation and cannot restore deleted files.

## Shared links

All links to a file share its attributes. Clearing the read-only attribute through
one link would leave a shared-store blob writable. The removal routine never
changes the attributes of a file with more than one link and never opens one for
writing. It removes such a link only with a deletion that leaves the file's
attributes unchanged. Where no such deletion is available, the item is `guarded`
with reason `shared_link`. A file with a single link is deleted normally. A removed
link reclaims no bytes while another link remains.

## Recovery

Keep the receipt and claim until the exact operation can resume. Repeat
`finish-output` with the original path and output ID under current authority.
The folder identity, registration, producer, package digest and saved evidence
must still match. When only the claim remains, the matching receipt supplies
the registration. Refuse a mismatched claim, changed folder, revoked grant or
changed delivery. A missing folder alone proves neither success nor safe reuse.
A failed or cancelled scoped finish records the outcome while the item remains
open. A later success cannot release that registration. Close it with the same
outcome and keep the smallest reproducible case and its durable instructions.
Review seven days after the first recorded failure or cancellation. The review
date never starts an automatic removal.

## Report and receipt

The report adds `sweepDeletionSuspended`, per-project `budgets` and per-item
`retentionStatus`, `reasons`, `eligibleAt`, `reviewAt`, `uses`, logical bytes
and estimated reclaimable bytes. Status distinguishes `protected`, `retained`,
`eligible`, `pending` and `removal_failed`. A removed folder leaves the live
inventory. Its terminal result is in the receipt and, when enabled, the local
ledger. An incomplete scan cannot establish a safe removal. For open typed
items `finishReasons` describes blockers or inputs missing from the plan.
Use an explicit preview with producer inputs for the full decision.

`cleanup/receipts/output-<id>.json` records verification, then the removal
result. A verification timestamp is insufficient to infer completion.
`prune-receipts` previews eligible receipts. Only explicit `-Apply` under
the lock removes confirmed terminal receipts after both completion and
last modification pass `receiptDays`. Preserve pending, failed, ambiguous
and unrecognized proofs regardless of age. Keep durable evidence separately.

An incomplete ledger acknowledgement also protects its local proof. Retry the
same closure or terminal finish after restoring access. The original timestamp
and identity travel with a closure retry. Canonical event keys prevent duplicates.

## Authority

| Action | Actor | Required |
|---|---|---|
| `plan`, `sweep` in report mode, preview | any agent | read access |
| General delete sweep | none | suspended |
| Create and close an item's record | producer | current task |
| Close an interrupted item for its producer | owner | review |
| Create and release a declared use | consumer | own use ID |
| Remove another party's use file | owner | review |
| Keep within `keepDays` | any agent | reason |
| Longer keep, shortening another writer's keep or changing policy | owner | explicit decision |
| Finish scoped output | producer | matching owner grant, evidence and `-Apply` |
| Prune receipts | owner or explicitly delegated operator | separate `-Apply` |

The tool cannot authenticate the owner. These checks assume cooperating local
producers. A plan, receipt or message from another session grants no authority.

## Required change to `void.validation-workspace/1`

- Done with this text: its *Limits* section points to `void.workspace-cleanup/2`.
- Done with the implementation: registering a build tree with `register-build` no
  longer decides whether cleanup may remove it under a version 2 policy. The ledger
  keeps recording uses, and an item that uses the store names its attempt ID in its
  record.
- Done with the implementation: under a version 2 policy, an attempt ID no longer
  needs to match its folder name for cleanup's sake.
- Done with the implementation: files of a mounted view are links to store blobs, and
  *Shared links* governs their removal.

## Moving from version 1

New output and legacy content follow separate rules.

**New output**

1. The owner declares a dedicated work root per project, such as `.local/runs`. The
   agents' instructions send new output there, with its record.
2. The machine runs in `report` mode until the reports look right.
3. Keep general reporting enabled. A separately authorized pilot may select one
   dedicated root for new output after reviewing the synthetic results.

**Legacy content**

1. Folders that already hold output become review roots: version 1's `attemptRoots`
   and `attemptBuildRoots`, and a project's whole `.local` when it holds such
   output. They are reported, and nothing in them is removed.
2. Existing holds carry over unchanged. Before adopting anything, the owner holds
   what must stay in those roots, such as SDKs, projects, consumer projects and
   unique code.
3. The owner adopts folders after reviewing them, by path and by the identity the
   report shows. Adoption only changes reporting. Its earliest eligibility
   is `idleDays` after adoption and last activity.
4. An adopted entry is consumed once its folder is removed. The report shows it as
   done, for the owner to remove from the policy. Until then it applies to no other
   folder.

This contract neither consumes nor executes earlier approvals, prepared deletion
lists or version 1 plans. Version 1's `recordRoots` and `buildTrees` have no role.

## Limits

- Records, use files and claims are procedure. A process that writes or reads
  without them is neither seen nor protected, and output written outside declared
  roots is not covered. The leak indicators show their size.
- Use files and claims rely on a new file being visible at once to every process on
  the machine. Work roots on network shares are not supported.
- The shared store is out of scope. Its entries, blobs and leftovers are not removed
  under this version. They need their own revision, with the store lock that
  version 1 requires before anything removes store content.
- Project source, build trees outside declared roots, worktrees, branches and
  remotes are out of scope.
- A tool that preserves the original creation and write times makes a fresh copy
  look idle. This only shortens the delay after closing or adoption, because neither
  last activity nor age ever makes an item expire on its own.

## Task-scoped build and publish completion (VAW 0.13)

The original interface accepts `new-item -OutputKind build|publish` and one of
`-FinalPath` or `-TemporaryOnly`. The latter applies only to a disposable build
check. Register before writing. Keep final output outside work roots, adopted
trees and VAW storage. Only an open registration matching the returned
`outputId` may finish. Complete validation, packaging and required uploads,
save evidence and wait for every consumer to release its use first.

New scoped grants require `-By` and `-Task` from registration, `-Outcome succeeded`,
a nonempty `-EvidencePath` outside disposable storage and a separate
`-ExpectedSha256` for a delivery. Verify the package recorded at registration
against the producer's expected digest. Use `package-info` to inspect its file
count, byte count and digest. Pin verification in the receipt before removal.
A successful command returns `released`. A guard can instead return `held`.

`-Preview` always simulates. Without `-Apply` a scoped operation also simulates.
Older delete-mode policies without `finishOutputRoots` retain the original
typed release behavior, including the mandatory digest for a pre-existing
delivery. Setting the list switches to scoped selection. No change of mode
or list retroactively grants a scoped release to an old item.

## How the implementation applies this text

These choices fill what the text leaves open. Each keeps or blocks more, never less,
except where it says otherwise.

- `new-item` creates the item folder and writes its record as a new file; if the
  record cannot be written, it removes the empty folder. `close-item` replaces the
  record atomically. `use` and `release` write and delete only the caller's own file.
- A folder identity reads `<volume serial>:<file ID>:<creation time>`, in hexadecimal
  and UTC. `identity -Path <folder>` prints it for an adoption.
- A deletion removes each name with a delete disposition that ignores the read-only
  attribute, so no attribute changes, on a shared link or anywhere else. It needs
  Windows 10 version 1809 or later on NTFS; elsewhere an item with a shared link is
  `guarded` with reason `shared_link`.
- A keep marker that no longer keeps is removed with its item. Only an active marker
  stops a deletion, and a use file is never removed. This is the one place where the
  producer removes a coordination file it did not write.
- A part of an item the scan cannot read guards the item as `unreadable`. When the
  project's Git cannot list its tracked files, every item of that project is guarded
  as `git_unavailable`.
- Reclaimable bytes count a file with several links only when all its links lie in
  the same item.
- Cleanup runs on Windows only.
