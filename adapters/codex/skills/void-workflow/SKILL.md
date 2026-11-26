---
name: void-workflow
description: Execute versioned Void workflow transitions and create interoperable checkpoints for a deliberate pause or later resumption.
---

# Maintain workflow state

Read the shared multi-agent, state-machine, and planned-pause contracts before
writing state. Use the installed scripts under `../project-binding/scripts/`;
do not reproduce transition logic in prose.

Inspect the current repository identity, branch, HEAD, changes, scope, and
pre-existing work before starting or resuming. Apply only a transition declared
by the selected state-machine definition and preserve append-only history.

Before a deliberate pause, write and validate a continuity checkpoint. On
resumption, validate it, recheck repository and profile context, and stop on
drift or conflict. Do not claim recovery when termination occurred before a
checkpoint was written.

Use semantic record validation against the trusted machine definition, not just
schema acceptance. Carry the revision read from persistence into the save; on a
stale rejection, stop and reassess rather than retrying automatically. The check
and atomic write do not serialize simultaneous writers.

Checkpoint `ownedPaths` must explicitly cover the files/directories whose
content supports continuation. Pre-existing paths outside that scope remain
context, not exclusive ownership. Require stored scoped snapshots at resumption;
never fabricate missing legacy evidence from current files. Compare endpoint
content, not whole-repository dirty status or author identity. Unsupported links
and scope syntax stop the check; unrelated path changes alone do not.

For scoped transition, save and checkpoint commands, pass `-ProfileId` and
`-ProfileRevision` from the trusted current binding. Do not copy expected pins
from an old record. The runtime rejects a different platform version and a
missing or different profile context. Old readers remain usable; do not rewrite
provenance to bypass rejection. Existing checkpoints cannot be overwritten.
