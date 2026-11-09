---
name: void-workspace-cleanup
description: Plan the cleanup of residual validation attempts, registered build trees, and shared store leftovers; reports what could go and why, and removes nothing.
---

# Plan workspace cleanup

Read the workspace cleanup contract first. Only Plan is implemented: it reads and
reports, and it never removes, moves, or writes anything. Quarantine, restore, and
purge do not exist yet; do not remove a planned path by any other means.

Run `../project-binding/scripts/workspace-cleanup.ps1 plan`; it prints JSON and scans
only the projects in the owner's `cleanup-policy.json` under the platform data root.
`-PolicyPath`, `-StoreRoot`, and `-DataRoot` select others. Cited attempts, sealed
entries, build trees, and orphan worktree folders are reachable only through `-Name`
with the exact paths or keys the owner named. Use `-OutFile` only when asked; it never
overwrites a file.

Report `planHash`, `totals`, and `coverage` as returned, and each item's verdict with
its reasons. `blocked` and `held` items stay; `report-only` items are information.
`reclaimableBytes` is what removing the eligible and named items frees now, and
`reclaimableAfterBlobCycle` comes only in a later cycle. Name the roots not scanned and
the unresolved references, because the plan protects nothing beyond what it read.

Do not edit the policy, holds, records, ledgers, or files to change a verdict; holds
and policy are the owner's. A plan authorizes nothing: removal needs a later stage,
which does not exist yet, and the owner's request citing the plan hash. This
capability grants no authority over a project, its Git state, or any remote.
