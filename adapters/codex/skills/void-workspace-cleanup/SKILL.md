---
name: void-workspace-cleanup
description: Register task output, protect readers, inspect artifact retention and preview or finish an authorized build or publish item under the owner's policy.
---

# Workspace cleanup

Read the `void.workspace-cleanup/2` contract first. Use
`../project-binding/scripts/workspace-cleanup.ps1 <action>`. Inspect the JSON
status and exit code. Reuse the same `-PolicyPath`, `-StoreRoot` and `-DataRoot`
overrides throughout the task. The default policy is `cleanup-policy.json` under
the platform data root. Keep all instance data, paths and reports local.

## A task's output

- Register before writing with `new-item -WorkRoot <root> -ItemName <unique>
  -By <agent> -Task <task> -Purpose <why>`. Write only after `created`, under
  the returned path. Include `-AttemptId` for a shared-store attempt,
  `-Campaign` to group runs and `-Dependencies` for upstream artifact IDs.
- Default scratch is `Temporary`. For repeated fixtures use `-Category
  Incremental -FixtureKey <key>`. The latest successful close per project and
  key stays protected. Preserve comparisons with explicit uses or keeps.
  Keep `Evidence`, `Recovery` and `Persistent` material outside `.local`.
- Before reading another task's item or a closed item, run `use -Path <item>
  -By <agent> -Task <task> -Purpose <why>`. Wait for `declared`. Stop on
  `unavailable` or error. Dependency metadata alone cannot protect a reader.
  Run `release -Path <item> -UseId <id>` only for your own completed use.
- Promote durable results. For a temporary keep, record `reason`, `by` and an
  optional `until` in `vaw-keep.json`. Agent keeps are capped at `keepDays`.
  Once the producer and its processes stop, use `close-item -Path <item>
  -Outcome succeeded|failed|cancelled` for ordinary output. Closing is final
  and removes nothing. Use the typed finish path below **before** closure.

## Build and publish

1. `releaseBuildOutputs` enables typed records. For scoped removal the owner
   must also select this dedicated work root in the project's `finishOutputRoots`
   at registration and completion. Keep general `mode` at `report`. Do not
   change policy or enroll old output. An empty list disables scoped removal.
2. Add `-OutputKind build -TemporaryOnly` to `new-item` for a disposable check,
   or `-OutputKind build|publish -FinalPath <durable package>` for a delivery.
   Keep intermediates in the returned item and retain `record.outputId`.
3. After success, complete validation, required uploads and handoff. Wait for
   every consumer. Save separate nonempty evidence outside `.local`, work
   roots, adopted trees, VAW storage and the package. For delivery, supply
   `-ExpectedSha256` from the trusted manifest or `package-info -Path
   <verified staging copy>` even when the destination is new.
4. Simulate with `finish-output -Preview -Path <item> -OutputId <id> -Outcome
   succeeded -By <original agent> -Task <original task> -EvidencePath <file>`
   plus the delivery digest when applicable. Inspect `report_only`,
   `authorized`, `eligible` and `reasons`. A preview never reserves the item.
   **Always specify `-Preview` for inspection.** Legacy `delete` policies
   without `finishOutputRoots` can remove typed output without `-Apply`.
5. Only the authorized producer may replace `-Preview` with `-Apply` for an
   eligible scoped item. `released` confirms removal. On `held`, `locked`,
   `already_absent` or error, inspect the live state and receipt. Preserve
   claims and proofs. Preview any retry with the original identity and inputs.
6. On failure or cancellation preserve the smallest reproducible case and
   instructions. `retained` leaves the item open. Close with the real outcome
   after use ends. The seven-day review date never triggers removal.

## Plan and sweep

- `plan` reads the inventory. Only explicit `plan -OutFile <new path>` saves a
  copy. For version 1 use `plan -Name` with owner-selected entries only.
- General deletion by `sweep` is suspended. In `report` mode it reads only.
  It creates no receipt, prunes nothing and resumes no deletion. In `delete`
  mode it refuses to run. `identity -Path <folder>` supports owner review.
  Adoption affects reporting only.
- Summarize `coverage`, `totals`, `leaks`, `budgets` and `adoptedEntries`.
  Include relevant retention states, reasons, uses, dates and logical versus
  estimated reclaimable bytes. An eligible report item has no deletion grant
  from the report. Respect `blockNew` and raise incomplete scans, interrupted
  work, old uses and unresolved claims for review.
- With `ledgerInstallationId`, events stay in the existing local owner database.
  A member uses the workspace installation ID and its own root. Inspect live
  files and receipts after a ledger error. Never assume a rollback.
- `prune-receipts` previews terminal receipts. Separate `-Apply` requires the
  owner or explicit delegation. Preserve pending, failed and unknown receipts
  regardless of age.

Never edit a hold, adoption, claim, receipt or another party's marker or use
to change a verdict. This skill grants no authority over source, SDKs,
compilers, worktrees, branches, the shared store or any remote.
