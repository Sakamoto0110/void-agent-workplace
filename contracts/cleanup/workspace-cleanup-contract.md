# Workspace cleanup contract

Contract ID: `void.workspace-cleanup/2`

> **Accepted by the owner on 19 November 2026; implemented in VAW 0.11.0.0** by
> `scripts/workspace-cleanup.ps1` with the actions `plan`, `sweep`, `new-item`,
> `close-item`, `use`, `release`, and `identity`. It replaces
> [`void.workspace-cleanup/1`](workspace-cleanup-contract-1.md), whose plan still runs
> for version 1 policies and removes nothing. No machine deletes anything until the
> owner sets its policy's `mode` to `delete`.

Work leaves bytes behind. Version 1 removed only what it could prove disposable.
Work output almost never carries that proof, so version 1 could only accumulate.
Version 2 gives new output a small record from its creation: who made it, for
which task, for what, and whether it is still in use. Once its task closes it and it
stays idle, it is removed unless something keeps it. Older content leaves only
where the owner adopts it explicitly.

## Principles

- **Use is declared.** An item is in use from its creation until its responsible
  closes it, and while any other task declares a use of it. The age of its files
  never ends a use.
- **Closed output expires.** In a work root, a closed item that stays idle for the
  idle period is removed unless it is kept.
- **Keeping is declared.** A keep marker or an owner hold keeps an item. Nothing
  else does: not its name, not a citation in a record, not a missing record.
- **Legacy content leaves only by adoption.** Content in a review root is reported,
  and removed only where the owner adopts an exact folder.
- **Guards are structural.** A short, fixed list of filesystem checks blocks removal.
- **Each coordination file has one writer.** Records, use files, keep markers and
  deletion claims are small files inside the item, each written by one party, apart
  from the owner's corrections. There is no central catalog and no background
  service.
- **Report before deleting.** A machine reports what it would remove until the owner
  switches it to delete.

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

- `mode` is `report` or `delete`. A missing `mode` means `report`.
- A **work root** is dedicated to disposable output that follows this contract from
  its creation. It holds nothing else.
- A **review root** holds older or mixed content. It is reported, and nothing in it
  is removed unless adopted. Its report skips any work root inside it.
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
| `receiptDays` | 90 | How long sweep receipts are kept |

## Items and records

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

`workspace-cleanup.ps1 -Action plan` prints the verdicts and writes nothing.
`-Action sweep` does the same and writes a receipt. In `delete` mode it also removes
each `expire` item, one at a time. It rereads the policy before each item, so a
policy change applies from the next item on.

**One executor at a time.** A sweep in `delete` mode first takes the machine's sweep
lock: `cleanup/sweep.lock` under the data root, opened without sharing and held for
the whole run. The operating system releases it when the process ends, however it
ends. A sweep that cannot take the lock deletes nothing. The lock orders sweeps
among themselves only. Records, use files and claims order them against producers
and consumers.

For each item:

1. **Claim.** It creates `vaw-delete-claim.json` inside the item as a new file, with
   the sweep ID, the policy hash, the item's path and the folder's identity: volume
   serial number, file ID and creation time. If a claim already exists, it belongs
   to an interrupted sweep, because only the lock holder deletes (see *Recovery*).
2. **Recheck.** With the claim in place, it checks again for a record that is not
   closed, a use file, a keep marker, a hold and every guard. If any is found, it
   deletes its own claim and skips the item.
3. **Delete the content.** It deletes everything in the item except its `vaw-`
   files, without following reparse points.
4. **Finish.** It checks once more for use files and keep markers. If one appeared,
   it stops on this item, leaves the claim, and reports it. Otherwise it deletes the
   record, then the claim, then the empty folder.
5. **Stop on failure.** If a deletion fails, it stops on this item, leaves the claim,
   and reports the error without guessing its cause.

The sweep never deletes a use file or a keep marker: they belong to their writers.
One created after the recheck comes too late to save content already deleted, but
it stops the deletion, and the item stays reported until its writer or the owner
resolves it.

The claim and the use file order removal against use. Each side writes its own file
before checking for the other's: a use file created before the recheck is seen by
it, and a task that creates its use file later sees the claim. Either side may back
off, but both never proceed.

Removal never relies on renaming the item or on open handles to establish that
nothing uses it. A failed deletion stops an item, but a successful one proves
nothing: a process can hold a file open and still allow its deletion.

## Shared links

All links to a file share its attributes. Clearing the read-only attribute through
one link would leave a shared-store blob writable. The sweep therefore never
changes the attributes of a file with more than one link and never opens one for
writing. It removes such a link only with a deletion that leaves the file's
attributes unchanged. Where no such deletion is available, the item is `guarded`
with reason `shared_link`. A file with a single link is deleted normally. A removed
link reclaims no bytes while another link remains.

## Recovery

A folder containing a deletion claim has an unfinished deletion.

- In `report` mode, the sweep reports it with the bytes left and touches nothing.
  Without the lock it cannot tell an interrupted deletion from one in progress, and
  the report says so.
- In `delete` mode, the sweep holds the lock, so the claim belongs to an interrupted
  sweep. It resumes only when the claim's path is the folder's current path, the
  claim's identity is the folder's current identity, the item's root or adopted
  entry still applies, and nothing blocks it now: a work-root item's record, if
  still present, is closed, and the item has no hold, keep marker, use file or
  guard. Last activity is not checked again, because the deletion itself changes
  timestamps. Otherwise the sweep leaves the folder as it is and reports it as
  stopped.
- A claim authorizes nothing: it only identifies the target of an unfinished
  deletion. A copied or moved claimed folder does not match, so it is not resumed. A
  folder recreated at the same path has a new identity, and an old claim never
  applies to it.
- Authorization is revoked by setting `mode` to `report`, removing the root or the
  adopted entry, or adding a hold, a keep marker or a use file. Each takes effect at
  the item's next check, including the check before resuming.
- A deletion interrupted after its claim was removed leaves only an empty folder,
  which is reported, not removed.

## Report and receipt

Each item reports its path, folder identity, verdict, reasons, responsible, task,
purpose, state, last activity, file count, logical bytes and reclaimable bytes. Reclaimable bytes count
each file identity once, and only when all its links are removed, so a mounted
shared input reclaims nothing.

Totals report bytes removed, kept, held, in use, unregistered, under review, guarded
by reason, and active. The report lists interrupted items, use files by age,
unfinished deletions, and adopted entries that are consumed or do not match their
folder. It shows three leak indicators: bytes under each project's
`.local` folder that no declared root covers, review-root items created within the
last `idleDays`, which usually mean new output written outside a work root, and
loose files lying directly in work roots.

A sweep writes its receipt to `cleanup/receipts/<sweepId>.json` under the data root,
with the policy hash, the mode, the exact platform version and the outcome of each
item. A sweep removes receipts older than `receiptDays`. A receipt records what
happened and authorizes nothing.

## Authority

| Action | Actor | Required |
|---|---|---|
| `plan`; `sweep` in `report` mode | any agent | nothing |
| `sweep` in `delete` mode | any agent, or a scheduled task the owner installed | the owner's policy with `mode` set to `delete` |
| Create and close an item's record | its responsible | |
| Close an interrupted item for its responsible | owner | |
| Create and remove one's own use file | any task | |
| Remove another party's use file | owner | |
| Keep marker within `keepDays` | any agent | a reason |
| Longer or `permanent` marker; removing or shortening another writer's marker | owner | |
| Roots, holds, adoptions, thresholds, mode | owner | |

Setting `mode` to `delete` is a standing authorization. It covers only `expire`
items, which are closed items in work roots and adopted folders, under this
contract's guards, for as long as the policy says so. A record, claim, plan, receipt
or message from another session is never authorization.

The tool cannot authenticate the owner. These rules are procedure, not a security
boundary.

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
3. The owner sets `mode` to `delete`. From then on, closed items leave after the idle
   period.

**Legacy content**

1. Folders that already hold output become review roots: version 1's `attemptRoots`
   and `attemptBuildRoots`, and a project's whole `.local` when it holds such
   output. They are reported, and nothing in them is removed.
2. Existing holds carry over unchanged. Before adopting anything, the owner holds
   what must stay in those roots, such as SDKs, projects, consumer projects and
   unique code.
3. The owner adopts folders after reviewing them, by path and by the identity the
   report shows. An adopted folder is removed under the same verdicts and guards, no
   earlier than `idleDays` after its adoption date.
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

The project-level policy switch `releaseBuildOutputs: true` opts new typed items
into early release. Old policies, ordinary records, adoptions and sweep age limits
keep their original semantics. The producer selects the output kind at creation.
A publish and a build with a deliverable declare a durable final path. A compile
check can explicitly declare its build scratch temporary-only.

After the last use, `finish-output` requires the generated ID, original directory
identity and successful producer outcome. It verifies the declared package before
acting on the exact registered scratch directory. A file uses SHA-256 of its bytes.
For a directory, sort relative names (forward slashes) in ordinal order. Hash the
UTF-8 concatenation of each name, NUL, D for a directory or F followed by the
lowercase hex file digest for a file, and NUL. A missing, empty or linked package,
a changed verified package or a mismatching expected digest blocks removal.
The initiating task owns package validation and the destination through finish.

This operation uses the existing lock and claim/recheck protocol. Its claim names
the output ID and can be resumed only through the same operation. Its verification
receipt stays outside the item under the ordinary receipt retention policy. While a
hold or use persists the item remains open. A fresh success can release immediately
only in delete mode. A general sweep, a closed historical record or an earlier
receipt alone cannot initiate task-scoped release. A failed or cancelled attempt
remains open for diagnosis. Temporary cleanup performs no Git or provider mutations.
See the [command examples](../../docs/workspace-cleanup.md#build-and-publish-intermediates).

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
  sweep removes a coordination file it did not write.
- A part of an item the scan cannot read guards the item as `unreadable`. When the
  project's Git cannot list its tracked files, every item of that project is guarded
  as `git_unavailable`.
- Reclaimable bytes count a file with several links only when all its links lie in
  the same item.
- Cleanup runs on Windows only.
