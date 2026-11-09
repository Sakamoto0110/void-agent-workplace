---
name: void-validation-workspace
description: Before creating a separate folder, clone, worktree, or build tree to validate or test anything, reuse sealed immutable inputs from the shared store instead of copying them per attempt.
---

# Share immutable validation inputs

Read the validation workspace contract, then use
`../project-binding/scripts/shared-store.ps1`; every action prints JSON. An attempt
owns what it produces. Inputs it does not change live once in the shared store.

Resolve each input in this order:

1. `lookup -Key <key>`, then `mount -Key <key> -Destination <path> -AttemptId <id>`.
2. If it is absent, `snapshot -RepositoryPath <root> -Revision <commit>` for a
   commit, or `import -SourcePath <folder> -Kind <kind> -Key <key> -Description
   <text>` for a tool, package, fixture, or build output. Then mount it.
3. Only for a reason the contract accepts, an independent copy with that reason
   stated in the evidence. Prefer a detached worktree or `git clone --shared` to a
   full clone.

Retries on an unchanged input reuse the same entry and any unchanged build output.
A new attempt name does not justify a new build tree. Register a build tree outside
the attempt folder before its first output with `register-build -Path <tree>
-AttemptId <id>`, using the attempt folder's name as the ID, and register a reused
tree again under the retry's ID. Treat a read-only failure as
a finding; never copy the tree to get past it. For a deliberate change to one file,
use `unlock -Path <file>` and report it.

Run `verify -Key <key> -ViewPath <view>` before reporting a dependent result, and
put the returned `evidenceReference` in `evidenceReferences`. Verification
identifies the input; it does not establish that the attempt passed.

For copies made by a project harness, wait until the attempt has finished, run
`adopt -Path <folder> -AttemptId <id> -WhatIf`, and report the reclaimable bytes.
`-WhatIf` writes nothing. Adopt only with authority over that folder, and never in
a tree that will be rebuilt in place or that the owner has marked off limits.
Report skipped categories as returned.

This capability deletes nothing and authorizes no cleanup. It grants no authority
over the project, its Git state, or any remote.
