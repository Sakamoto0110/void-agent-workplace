# Validation workspace and shared input contract

Contract ID: `void.validation-workspace/1`

Validating or testing in a separate folder must not multiply bytes that the
attempt does not change. A frozen source tree, an external tool, restored
packages, and reference fixtures are immutable inputs: every attempt reads the
same sealed content from one machine-local store and owns only what it produces.

## Zones

- The **shared store** is machine-local mutable state outside every project
  tree and outside version control. It holds content-addressed blobs and sealed
  entries. It is never published, and credentials are never imported into it.
- An **attempt folder** belongs to one validation or test attempt. Its logs,
  results, captures, build outputs, and deliberately changed files are its own.

A shared input is reached through an attempt folder, never written through it.

## Identity

Every stored file is identified by its SHA-256. An entry binds a stable lookup
`key` to a `contentId`: the SHA-256 of its ordered file and empty-directory
listing. A commit's snapshot uses the key `git-tree:<tree-id>`, so two commits
with one tree share one entry. Other inputs use a descriptive key that names an
exact version, such as `tool:example-25.0.1`, or `content:<contentId>` when no
better identity exists. An uncommitted tree can be frozen only under its content
identity, never under a Git key.

One key names one content forever. Importing different content under an existing
key fails; do not resolve it by overwriting the entry. A later snapshot of a sealed
tree returns the sealed entry as it is, whatever the local checkout settings are.

## Decision order

Before creating a clone, worktree, copied tree, or fresh build tree for an
attempt, apply these in order:

1. **Reuse.** Look up the input's key and mount the entry when it exists.
2. **Seal, then reuse.** Otherwise snapshot or import it once, then mount it.
3. **Independent copy, by exception.** Create one only when the attempt's purpose
   requires it, and state the reason in the attempt's evidence. The accepted
   reasons are: the attempt changes that content; the evidence specifically
   concerns cloning, Git metadata, or a checkout path; or the store cannot reach
   the attempt folder's volume. Prefer a mechanism that reuses Git objects, such
   as a detached worktree or `git clone --shared`, over a full clone.

A retry on an unchanged input reuses its inputs and any build output that the
retry does not change. A new build tree needs its own reason: a different
configuration, a changed input, or evidence about the build itself. Convenience
is not a reason, and neither is the name of a new attempt.

A build tree created outside the attempt folder is registered before its first
output is written: `shared-store.ps1 -Action register-build -Path <tree>
-AttemptId <id>` adds it to the attempt's ledger with the `build` operation, and a
retry that reuses a tree registers it again under its own attempt ID. Use the
attempt folder's name as its attempt ID, so cleanup can match the ledger to the
folder. Registration records a fact and validates nothing. Under a version 1 cleanup
policy, `void.workspace-cleanup/1` decides what it makes reachable; under version 2,
the item's own record does, and registration only records the use.

## Materialization

Mounting creates real directories at a destination that must not yet exist and
links files of at least the link threshold to their blobs; smaller files are
copied, which saves nothing to link. The attempt may add new files beside them.

Mounted and adopted files are read-only. A tool that tries to overwrite one must
fail rather than alter the store. To change one on purpose, unlock that file: the
unlock replaces its link with a private copy and leaves the store untouched. An
unlocked file makes the view differ from its entry, so evidence must report it.

The read-only attribute is a guard and not a security boundary. Force-deleting a
link also clears it on the shared file, so mount, verification, and adoption
restore it after confirming the bytes. Bytes are protected by verification: a
mount verifies the entry first, and a mismatch stops the mount. A damaged entry is
reported, not repaired, and evidence produced from it is not valid.

A store and a linked destination must share a volume. Do not fall back silently to
copying across volumes: select a store on the destination's volume, or record the
exception above.

## Adoption

Some copies are made by a project's own build or test harness, outside the
agent's control. Adoption reclaims them after the fact: each file of at least the
threshold is moved into the store by identity and replaced by a link to the same
bytes, at the same path. Nothing is deleted, and identical content remains
readable at every original path.

Adopt only a finished attempt. Adoption changes the modification time and
read-only state of adopted files, so an adopted build tree must not be rebuilt in
place. Adoption skips Git checkouts, reparse points, files in use, and files that
change while being read, and reports each. A dry run reports the reclaimable bytes
without writing anything. Adoption changes storage, not evidence: it neither
validates an attempt nor makes its results current.

## Evidence

Cite a shared input in `evidenceReferences` of a validation record as
`shared-entry:<contentId>`. Before reporting a result that depends on a mounted
view, verify the view. A passing verification establishes only that the listed
input files matched the entry at that instant; it does not establish that a test
was meaningful, or that a pass in one outcome scope extends to another.

## Limits

This contract establishes neither retention nor removal. Nothing here deletes an
attempt, an entry, or a blob. Removal belongs to `void.workspace-cleanup/2`; version 1
cleanup policies still get only the read-only plan of `void.workspace-cleanup/1`.
Using the store is a procedure: it cannot prevent
a tool or an agent from creating a copy without it. Mounting or adopting grants no
authority over a project, its Git state, or any remote.
