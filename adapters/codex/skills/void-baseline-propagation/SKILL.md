---
name: void-baseline-propagation
description: Apply an explicitly approved baseline notice and reconcile every enrolled current workspace through the trusted propagation plan, with observable adoption and bounded retry.
---

# Propagate an approved baseline

Read the discovered `void.baseline/1` and `void.baseline-propagation/1` contracts.
Use the selected installation's `../project-binding/scripts/baseline.ps1` with
`-Action propagate`. Both baseline capabilities must be selected. Resolve the
trusted policy, locations and propagation plan through the project route; verify
the exact `PlanSha256` and provide `ExpectedGeneration` explicitly.

A manual notice naming an already approved `SnapshotId` activates that exact
target when needed, then runs the declared recipes. Without a snapshot, the call
reconciles the expected current generation. Capture and owner approval remain
separate actions. Changed files, a completed build or a watcher notification do
not grant approval. Repeating the same accepted activation must not manufacture
another generation or displace a newer unrelated selection.

Recipes apply to every enrolled current workspace for their consumer, including
clones and worktrees. Keep candidate, historical and isolation contexts separate.
Honor declared consumer dependencies. The plan may select existing operations
and validated arguments; it cannot add a handler or implicitly authorize publish.
Do not omit a blocked clone or required consumer to make the result complete.

Use the receipt's exact per-workspace and step outcomes. `completed` requires the
declared recipes to finish with fresh effective-input and result evidence. An
earlier prepare/adoption record alone does not prove the subsequent build or test
passed. Report blocked, failed, deferred and superseded results with their reasons;
an active new baseline can still have consumers pending propagation.

Retry failed or interrupted work only where the plan declares idempotence, with
fresh inspection and verification of the new attempt. Unknown effects under a
manual retry policy remain blocked, including after a plan change; a new plan
does not erase that review requirement. Reuse completed work only after its
source, artifacts, outputs and evidence remain valid. Preserve prior receipts
and output slots on every retry.

Snapshot output mode keeps the registered parent ownership but directs operations
to a separate slot for the exact snapshot. Continue through the selected runtime
so direct sync/invoke also honor that recorded layout. Do not switch to an older
package or flat output directory after partial propagation. Running native
providers require their supported reload/restart and actual observation.

This is an explicit coordinator call. A future watcher may invoke the same API;
this capability starts no watcher, daemon, heartbeat or polling loop. It grants no
cleanup, automatic approval, source migration or arbitrary-shell containment.
