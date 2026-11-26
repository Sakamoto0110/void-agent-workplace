---
name: void-worktree-closure
description: Create and close a temporary Git worktree owned by this task, preserve its evidence and follow its delivered pull request.
---

# Close the task's worktree

Read `void.worktree-closure/1` for the creation trigger, evidence decision,
coordination and recovery procedure. Use the same task ID through retries.
The entrypoint is `scripts/worktree-closure.ps1` in source and
`../project-binding/scripts/worktree-closure.ps1` from this installed skill.
Pass the primary repository and the binding used for discovery. An existing
checkout used by this task needs no closure action. For a verified PR marked
`follow`, run the bounded CI wait from the primary checkout. On a local hold,
resolve the reported use or evidence before retrying ordinary Git removal.
