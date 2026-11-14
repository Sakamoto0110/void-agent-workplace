# Planned pause and resumption contract

Contract ID: `void.continuity-checkpoint/1`

## Current continuation context

Runtime 0.8 enforces the existing incompatible-version stop rule at the API and
CLI boundary. A checkpoint must match the running platform's exact four-part
version. A scoped checkpoint also requires explicit current `ProfileId` and
`ProfileRevision` parameters; partial, missing or mismatching context fails.
Obtain these pins from the trusted current binding/profile, never from the
checkpoint being evaluated. Unscoped checkpoints permit an unscoped context.

Workflow transitions, workflow saves and checkpoint creation/saves apply the
same rule. Existing workflow provenance is checked before an update, preventing
a rewritten incoming version from laundering old persisted state. A saved
checkpoint is immutable; use a new record identity/path for a later pause.
Readers remain available for old records without rewriting bytes or pins.
These guards do not authorize continuation, infer current acceptance, migrate a
record, or provide concurrent-writer exclusion. No cross-version override ships.

This capability preserves work across an ordinary, deliberate pause. Before
yielding, the active adapter writes a validated checkpoint that identifies the
workflow state, repository identity, profile revision, baseline, owned and
pre-existing paths, completed work, pending work, next action, evidence, and
known blockers.

## Scoped content evidence

Creation first validates the paused workflow's semantic trajectory. New
checkpoints contain `pathSnapshotVersion: 1` and `pathSnapshots`, captured from
the actual filesystem at pause, including already-dirty and untracked content.
Each snapshot has exactly `path`, `kind` (`file`, `directory`, or `missing`), and
`sha256` (file bytes only; null for directories and missing paths).

`ownedPaths` defines the protected continuation scope, not an exclusive lock or
permission to edit. Entries are literal project-relative files or directories;
directories include their descendants and missing selected paths are recorded.
`preExistingPaths` preserves context about pre-existing work. Entries overlapping
the protected scope are covered by its snapshots; independent entries outside
that scope are not fingerprinted and their changes alone do not block resumption.
Declare a dependency in `ownedPaths` when its content must remain stable even if
it was pre-existing or authored by someone else. Empty `ownedPaths` explicitly
protects no file content; it does not claim whole-repository stability.

The supported scope excludes wildcards, whole-root `.`, traversal, Git internals,
and symlink/junction/reparse-point traversal. Unsupported or unreadable scoped
paths stop capture or compatibility checking; they are not silently skipped.
Every existing ancestor of a selected path must be a directory. A file blocking
that traversal is not a missing selected path; genuinely missing ancestors are
allowed, and the selected leaf itself may be a regular file.
Normal files and directory membership are compared by existence, kind, and
SHA-256 content. Additions, deletions, renames, and type changes inside the
protected scope invalidate compatibility. Unchanged dirty bytes, staging-only
changes, and independent commits do not by themselves invalidate content
compatibility. Repository identity, branch, profile, and ancestry checks remain
separate requirements.

This is a comparison of observed endpoint content, not an atomic repository
snapshot or an audit of intervening edits. It cannot detect a change completely
reverted before checking, promise concurrent-writer safety, or validate metadata
such as permissions and timestamps. It does not attribute changes to agents.
Callers still need a cooperative pause and valid authority to continue.

Legacy checkpoints without scoped snapshots remain structurally readable for
inspection, but compatibility checking rejects them as insufficient evidence.
New persistence rejects missing snapshots rather than hashing current files and
pretending they were the old baseline. No automatic migration is performed.

A later adapter reads its own native skill, validates the checkpoint and its
contract version, rechecks the current repository and profile context, and
resumes only when the recorded assumptions remain valid. It preserves work
authored by another agent without translating field meaning.

A checkpoint does not authorize its next action and does not convert a prior
claim into current evidence. Resumption stops on incompatible versions,
identity mismatch, baseline replacement, overlapping unrelated work, or an
authority conflict.

This contract provides no recovery guarantee when a process is terminated
before the checkpoint is written. Forced-interruption recovery is explicitly
outside the current capability.
