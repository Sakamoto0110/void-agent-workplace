---
name: void-validation-workspace
description: Before creating a separate folder, clone, worktree, or build tree to validate or test anything, reuse sealed immutable inputs from the shared store instead of copying them per attempt.
---

# Reuse immutable inputs across attempts

Read the validation workspace contract before creating anything separate for an
attempt. Bytes the attempt does not change belong in the shared store once, not
in the attempt folder. Runtime commands are in
`../project-binding/scripts/shared-store.ps1` and print JSON.

Apply the decision order. Look up the input first:

```powershell
shared-store.ps1 lookup -Key git-tree:<tree-id>
shared-store.ps1 snapshot -RepositoryPath <repository-root> -Revision <commit>
shared-store.ps1 import -SourcePath <folder> -Kind tool -Key tool:<name-version> -Description <text>
shared-store.ps1 mount -Key <key> -Destination <attempt-folder>/source -AttemptId <id>
```

`snapshot` is itself a lookup: a commit whose tree is already sealed returns
`reused: true` with no work. Keep results, logs, and build outputs in the attempt
folder, beside the mounted view rather than copied from it.

A retry on an unchanged input mounts the same entry and reuses unchanged build
outputs. Create a full clone, worktree, copied tree, or new build tree only for a
reason the contract accepts, and state that reason in the attempt's evidence. A
build tree outside the attempt folder is registered before its first output with
`register-build -Path <tree> -AttemptId <id>`, using the attempt folder's name as
the ID; a retry that reuses the tree registers it under its own ID. Do
not bypass a read-only failure by copying the tree. To change one file on purpose,
run `unlock -Path <file>` and report it, because the view then differs from its
entry.

Before reporting a result that depends on a view, run `verify -Key <key> -ViewPath
<view>`. Cite `evidenceReference` in the validation record's `evidenceReferences`.
A verified view establishes which input was present, not that the attempt passed.

When a project harness made its own copies, reclaim them only after the attempt
has finished. Run `adopt -Path <attempt-folder> -AttemptId <id> -WhatIf` first and
report the reclaimable bytes; `-WhatIf` writes nothing. Adopt only with authority
over that folder, and never in a tree that will be rebuilt in place or that the
owner has marked off limits. Report every skipped category as returned.

This capability deletes nothing. It does not authorize cleanup, and it grants no
authority over the project, its Git state, or any remote.
