---
name: void-workspace-cleanup
description: Plan the cleanup of residual validation attempts, registered build trees, and shared store leftovers; reports what could go and why, and removes nothing.
---

# Plan workspace cleanup

Read the workspace cleanup contract before planning. Only Plan exists: it reads and
reports, and it removes, moves, and writes nothing. Quarantine, restore, and purge are
not implemented, and nothing here is a way to remove a path by other means.

Run `../project-binding/scripts/workspace-cleanup.ps1 plan`, which prints JSON. It
scans only the projects in the owner's `cleanup-policy.json` under the platform data
root; `-PolicyPath`, `-StoreRoot`, and `-DataRoot` select others. Pass `-Name` with the
exact paths or entry keys the owner named, because cited attempts, sealed entries,
build trees, and orphan worktree folders are reachable only by name. Persist the plan
with `-OutFile` only when asked; it never overwrites a file.

Report `planHash`, `totals`, and `coverage` as returned. For each item, give its
verdict and reasons rather than a summary of them: `blocked` and `held` items stay,
and `report-only` items are information. `reclaimableBytes` is what removing the
eligible and named items would free now; `reclaimableAfterBlobCycle` follows only in
a later cycle. Roots not scanned and unresolved references limit what the plan
protects, so state them.

Never edit the policy, a hold, a record, a ledger, or a file to change a verdict.
Holds and the policy belong to the owner. A plan is not authorization: removing
anything needs a later stage, which does not exist yet, and the owner's request citing
the plan's hash. This capability grants no authority over a project, its Git state,
or any remote.
