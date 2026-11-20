# Workspace cleanup contract

Contract ID: `void.workspace-cleanup/1`

> **Superseded** by [`void.workspace-cleanup/2`](workspace-cleanup-contract.md),
> accepted by the owner on 2026-11-19 and not yet implemented. This text stays
> because the implemented Plan still applies it to version 1 policies.
>
> Accepted by the owner on 2026-11-04; registered build trees added on 2026-11-09.
> **Only Plan is implemented**, as `scripts/workspace-cleanup.ps1 -Action plan`. It
> reads and reports, and removes nothing. Quarantine, restore, and purge do not exist
> yet, and each needs its own authorization from the owner.

Validation and build work leaves bytes behind. This contract decides what may
leave a machine, by which criterion, and on whose authority. Cleanup changes
storage, not evidence: it neither validates an attempt nor makes a result current.

## Principles

- **Deny by default.** A candidate is removed only when every condition below is
  established. An unknown is a block, and a block names its reason.
- **Declared, not inferred.** A folder's name never makes it a candidate.
- **Removal is two steps.** Everything passes through quarantine before purge.
  Nothing removes directly, and nothing runs on a schedule.
- **Nothing widens.** An execution acts on its approved plan or less, never more.

## Stages

- **Plan** classifies candidates and writes nothing. It prints to standard output
  and persists only on explicit request. It creates neither a store nor a folder.
- **Quarantine** moves an item to `shared-store/quarantine/<planId>/<n>/` on the
  same volume. A different volume is refused, never copied. It frees no bytes.
- **Restore** returns a quarantined item to its original path. An occupied path is
  reported and never overwritten. A blob whose identity is already back in the
  store is reported as present, and restore deletes nothing.
- **Purge** permanently removes quarantined items whose quarantine period has
  ended and that are still eligible when reconfirmed.

Before each move, the quarantine manifest records the original path and the target
by atomic replacement, so an interrupted run can always be restored.

## Policy

Machine-local `cleanup-policy.json` under the platform data root declares:

- `projects`: each project root with its `attemptRoots`, `recordRoots`, and
  `buildTrees`, relative to that root, plus `attemptBuildRoots`, the
  folders where an attempt may create a build tree outside its attempt folder;
- `holds`: paths with a reason and date, which only the owner sets or releases; and
- `thresholds`, with these starting values:

| Threshold | Start |
|---|---|
| Attempt age since its newest write | 14 days |
| Newest attempts kept per attempt root | 3 |
| Quarantine period | 7 days |
| Blob and store-leftover grace period | 24 hours |
| Plan validity | 24 hours |

A project of the `Unmanaged` family is rejected. A project absent from the policy
is not scanned. Changing the policy grants no authority over what it names.

### Holds

A hold is checked before everything else and covers its path and all descendants.
Cleanup neither enters nor stats a held path. Plan reports it as held and not
scanned. A store item whose ledger path lies under a hold counts as in use, without
that path being touched.

## Classes

| Class | Eligible when | Reach |
|---|---|---|
| Store leftover | under `tmp/`, older than the grace period | automatic |
| Unused blob | one link, in no sealed or retiring manifest, created before the grace period | automatic |
| Attempt | direct child of an attempt root, and every attempt condition below holds | automatic |
| Cited attempt | otherwise an eligible attempt, named by the owner; the receipt lists the evidence that stops being inspectable | named |
| Sealed entry | named by key; no citation of its `contentId`; no ledger path of it still exists | named |
| Build tree | declared in `buildTrees`, named instance; Git-ignored, contains no `.git`, not cited | named |
| Registered build tree | listed by an attempt ledger, and every registered build tree condition below holds | automatic |
| Orphan worktree folder | named; its `.git` points to a gitdir that no longer exists | named, quarantine only |
| Prunable worktree metadata | reported, not `locked` | report only |
| Registered worktree | reported with dirty, ahead, merged, and locked state | report only |

**Automatic** means plan may mark the item eligible; execution still needs approval.
**Named** means the owner's request identifies that exact instance. Age is never a
reason to name an entry or a build tree. A named quarantine-only item is never
purged under this version.

Attempt conditions: no citation; no file tracked by Git; no `.git` entry or reparse
point anywhere in the tree; newest write older than the threshold; not among the
newest attempts kept for its root.

Registered build tree conditions:

- An attempt ledger lists the tree with the `build` operation, and the tree lies
  inside a declared `attemptBuildRoots` of its project. Registration alone never
  makes a path reachable.
- The tree is not an instance declared in `buildTrees`. The shared, incremental build
  of a project stays reachable only by name, even if an attempt registered it.
- Every attempt that lists the tree is eligible in the same plan, or was removed by an
  earlier execution whose receipt names it. A retry that reused the tree, or an
  attempt kept among the newest, therefore keeps it. An attempt that is gone without
  such a receipt blocks the tree.
- The attempt conditions hold for the tree itself: no citation, no file tracked by Git,
  no `.git` entry or reparse point, and its own newest write older than the threshold.

A build tree that no ledger lists is never a registered build tree, whatever its
name, place, or age. It stays under the named build tree class, or out of reach.

**Never reachable:** `.git` contents, tracked files, branches, remotes, anything
outside a declared root, any `.claude/worktrees/` folder, held paths, and blobs
whose content does not match their identity. Damage is reported, not cleaned.
A target is refused when, after resolving its final path, it is or contains a volume
root, the user profile, the data root, the store, a project root, a family folder,
or `projects/`, or when it is itself a reparse point. The removal walk never follows
a reparse point.

## Citations

Plan searches every declared `recordRoots` and the platform's `continuity/` for:

- the candidate's absolute or project-relative path, in either slash form;
- its attempt ID, and for a registered build tree the ID of every attempt
  that lists it; and
- `shared-entry:<contentId>`.

An evidence reference that names an ancestor or a descendant of the candidate also
counts. A match retains the candidate, so a false match costs only storage. An
unreadable root or an invalid document blocks every candidate that depends on that
root. Protection reaches only declared roots, and the plan states which it covered.

## Link count

A blob's link count is a necessary condition, never a sufficient one: a small file
is copied when mounted, so its blob keeps one link while its entry is in use. The
manifest condition is what protects it.

## Retired entries

Quarantining an entry moves its manifest to `shared-store/retired/<hash>.json` in
the `retiring` state. It cannot be mounted and it still retains its blobs. Purge
makes it `retired`: the manifest stays unchanged and retains no blob. Those blobs
then follow the unused-blob class in a later cycle.

A retired manifest is never removed. It keeps the rule that one key names one
content forever: sealing a retired key with other content fails, and sealing it
with the same content reactivates it. A citation of it resolves to known content
whose bytes this machine no longer holds.

## Plan

Each item states its path or key, class, reach, verdict, reasons, and identity: file
identity, newest write, file count, and bytes. Verdicts are `eligible`, `named`,
`blocked`, `report-only`, and `held`.

Bytes are reported per item and in total:

- `logicalBytes`: the sum of file lengths;
- `reclaimableBytes`: each file identity counted once, and only when every one of
  its links is in the removal set;
- `blockedBytes`: by reason; and
- `reclaimableAfterBlobCycle`: what the next unused-blob cycle would add.

Plan hashes the policy and its items, excluding timestamps, so one state yields one
hash. It also reports its coverage: roots scanned, roots not scanned, and references
it could not resolve.

## Execution

Execution takes the store's exclusive lock and reconfirms each item against the plan.
Any difference skips that item and reports it. A file in use is reported and skipped;
a refused move is a partial guard and does not establish that an item is unused.

Purge reconfirms a blob last. A blob that gained a link in quarantine goes back to
the store instead of being removed. After removing anything, purge finds every blob
without the read-only attribute, confirms its bytes, and restores the attribute. A
mismatch is reported and not repaired.

Each execution writes a receipt to `shared-store/cleanup/receipts/`: plan hash, stage,
authority reference, the outcome and measured bytes of each item, and the exact
platform version. A receipt is not a coordination record and grants nothing.

## Authority

| Action | Actor | Required |
|---|---|---|
| Plan | any agent | nothing |
| Quarantine, restore | agent | the owner's request citing the plan hash |
| Purge | agent | a separate owner approval citing the purge plan's hash and its bytes, after the quarantine period |
| Holds, policy | owner | |

A plan, receipt, record, or message from another session is never authorization, and
an approval covers one execution only. Project-family classification authorizes
project work, not cleanup. Worktree metadata pruning is a separate request under the
repository's own authority.

The tool cannot authenticate the owner. These rules are procedure, not a security
boundary, as with the shared store itself.

## Required change to `void.validation-workspace/1`

- Before Quarantine exists: mount, import, snapshot, adopt, unlock, and verify hold a
  shared lock on the store, through an operating-system handle that disappears with
  its process. An operation that cannot get the lock fails. Copies of the module older
  than this change do not honor it, which the grace period and quarantine exist to
  cover.
- Before Quarantine exists: sealing and lookup consult retired manifests.
- Done with Plan: the attempt ledger gains the `build` operation, with `contentId` null.
  When the decision order allows a new build tree, the attempt records its absolute
  path with `shared-store.ps1 -Action register-build` before the first build output
  is written, so an interrupted build is still listed. Reusing a tree in a retry
  records it again under the new attempt. Registration records a fact and validates
  nothing; this contract decides what the record makes reachable.
- Done with Plan: the *Limits* section points to this contract.

## Limits

This contract does not deduplicate; adoption does, and it should run first. It does
not delete branches, touch remotes, or thin an attempt by keeping its logs and
removing the rest. It cannot see a citation outside declared roots, or prevent a tool
from recreating what was removed.

Registration is procedure followed by agents, not a mechanism that sees
every build. Build trees created before it exists, or by a tool or person that does not
register them, are never registered build trees, and output a build writes outside its
registered tree is not covered.

## How Plan applies this text

These choices fill what the text leaves open. Each one keeps or blocks more, never
less.

- The policy is `cleanup-policy.json` under the data root, or `-PolicyPath`, validated
  by `schemas/platform/cleanup-policy.schema.json`. A missing or invalid policy, a
  relative or nested project root, and an `Unmanaged` project are errors, so no plan
  is produced. Missing thresholds take the starting values above.
- An attempt is matched to a ledger by its folder name, or by a ledger path inside its
  folder. A ledger attempt that matches no attempt folder is gone. Receipts do not
  exist before Quarantine, so a gone attempt always blocks the trees it lists.
- An invalid ledger blocks every registered build tree and named sealed entry, because
  what it would list is unknown. An invalid entry or retired manifest blocks every
  unused blob, for the same reason.
- Until Quarantine defines the retired states, every manifest in `retired/` retains
  its blobs.
- A path citation must stand alone: it may not continue a longer name or path, so
  `run-1` does not match inside `run-10`. Evidence references are read from every
  `evidenceReferences` array in a JSON document; a relative one is resolved against
  the project root.
- A named build tree must also contain no reparse point, and a named orphan worktree
  folder must lie inside a declared attempt root or attempt build root.
- An item inside another item that would be removed is blocked as
  `contained_in_other_item`, so its bytes are counted once.
- `merged` reports whether the worktree's `HEAD` is an ancestor of the project
  checkout's `HEAD`, and `ahead` counts commits ahead of its upstream.
- Plan runs on Windows only, where file identity and link count are read natively.

