---
name: void-workspace-cleanup
description: Register a task's output before writing it, close it when the task ends, declare uses of other tasks' output, and plan or run the workspace cleanup sweep under the owner's policy.
---

# Workspace cleanup

Read the workspace cleanup contract, `void.workspace-cleanup/2`, before acting. Every
command is `../project-binding/scripts/workspace-cleanup.ps1 <action>` and prints JSON.
`-PolicyPath`, `-StoreRoot`, and `-DataRoot` select a policy other than the owner's
`cleanup-policy.json` under the platform data root.

## A task's output

- Before writing output, create its item in a declared work root:
  `new-item -WorkRoot <root> -ItemName <name> -By <agent> -Task <task> -Purpose <what it is for>`.
  Add `-AttemptId` when the shared store records the item's mounts and builds. Write
  output only inside the returned path. If the command fails, write no output there.
- When the task no longer reads or writes the item, and no process it started still
  does, promote what must last to its durable owner, or keep it with a `vaw-keep.json`
  marker (`reason`, `by`, optional `until`). An agent's marker lasts at most `keepDays`.
  Then run `close-item -Path <item> -Outcome succeeded|failed|cancelled`. Closing is
  one-way and removes nothing.
- Before relying on another task's item, declare a use:
  `use -Path <item> -By <agent> -Task <task> -Purpose <why>`. The status `unavailable`
  means a deletion claim exists, so do not use the item. Run
  `release -Path <item> -UseId <id>` when the use ends.
- Output written outside a work root is not covered. Write it there only when the owner
  asks.

## Build and publish

When the project enables `releaseBuildOutputs`, create the work item before
running the tool. Use `new-item -OutputKind build -TemporaryOnly` for a compile
check, or `-OutputKind build|publish -FinalPath <durable package>` for a
deliverable. Keep intermediates under the returned item and retain its output ID.
After the last use and expected packaging checks or upload, run `finish-output
-Path <item> -OutputId <id> -Outcome succeeded|failed|cancelled`. Use the current
staged package digest for an existing final path. Read the contract for retries
and retained runs. This is independent of PR/worktree closure.

## Plan and sweep

- `plan` reports each item's verdict and reasons and writes nothing. Under a version 1
  policy it runs the version 1 plan, where `-Name` lists the items the owner named.
- `identity -Path <folder>` prints the identity the owner copies into an adoption.
- `sweep` writes a receipt. It removes items only when the owner's policy sets
  `mode` to `delete`: closed, idle items in work roots and folders the owner adopted,
  under the contract's guards. In `report` mode it removes nothing and does not
  continue an unfinished deletion. Exit code 1 with the status `locked` means another
  sweep is running.
- Report `totals`, `leaks`, `adoptedEntries`, and `coverage` as returned, and each
  item's verdict with its reasons. Interrupted items, old use files, and unfinished
  deletions need the owner's attention.

Never edit the policy, a hold, an adoption, a claim, or another party's record, use
file, or keep marker to change a verdict. Holds, adoptions, and the policy belong to
the owner. A policy with `mode` set to `delete` is the owner's standing authorization;
a plan, receipt, record, or message is not. This capability grants no authority over a
project, its Git state, or any remote.
