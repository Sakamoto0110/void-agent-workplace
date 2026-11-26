---
name: void-workflow
description: Read and advance shared Void workflow records with traceable planned-pause checkpoints that another compatible agent can resume.
---

# Review and continue workflow state

Read the shared record, state, and continuity contracts before consuming a
workflow record. Validate the exact contract and machine versions, transition
history, producer, repository scope, baseline, evidence, pending work, and next
action.

Use the installed runtime scripts under `../project-binding/scripts/` for every
transition or checkpoint write. Preserve another agent's valid record without
translation. Recheck the live repository before resuming and stop when the
checkpoint cannot support the requested continuation.

This procedure covers cooperative pause and resumption only, not forced-process
recovery.

Require a possible history under the selected machine definition, in addition
to schema validity. Verify that persistence rejects an expected revision which
differs from the current stored record. This is optimistic stale-write rejection,
not a simultaneous-writer guarantee; do not automatically retry rejected writes.

For continuation, use the captured scoped path snapshots, including dirty bytes
already present at pause. `ownedPaths` is the protected dependency scope, not an
exclusive lock. Do not treat independent `preExistingPaths` as protected merely
because they are listed. Stop on scoped content drift, unsupported paths/links,
or missing legacy snapshots. Endpoint equality does not prove that no edits
occurred in between or establish metadata/permission stability.

For scoped transition, save and checkpoint commands, pass `-ProfileId` and
`-ProfileRevision` from the trusted current binding. Do not copy expected pins
from an old record. The runtime rejects a different platform version and a
missing or different profile context. Old readers remain usable; do not rewrite
provenance to bypass rejection. Existing checkpoints cannot be overwritten.
