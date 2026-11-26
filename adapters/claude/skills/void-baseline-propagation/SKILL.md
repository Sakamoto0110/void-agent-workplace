---
name: void-baseline-propagation
description: Apply an explicitly approved baseline notice and reconcile every enrolled current workspace through the trusted propagation plan, with observable adoption and bounded retry.
---

# Reconcile a baseline notice across workspaces

Start from both shared contracts: `void.baseline/1` and
`void.baseline-propagation/1`. Resolve the policy, locations and propagation plan
from the selected project authority. Invoke this installation's
`../project-binding/scripts/baseline.ps1 -Action propagate` with the exact
`PlanSha256` and explicit `ExpectedGeneration`; both capabilities are required.

An explicit notice can name an already approved `SnapshotId` for activation and
propagation in one call. Omitting it reconciles the expected current generation.
The call does not capture or approve a candidate. A file change, build success or
notification is not approval authority. An exact activation retry must retain its
original result; it cannot create another generation or replace a newer selection.

Apply each consumer recipe to all its enrolled current workspaces. Honor declared
dependencies and retain candidate, historical and isolation contexts separately.
Only operations already present in the pinned policy and their validated
arguments may run. Do not inject handlers, publish implicitly or leave out a
blocked worktree to obtain an aggregate success.

Read the per-workspace and step receipt before reporting completion. A preparation
step can record adoption while a later build or test still fails. `completed`
requires the full declared recipes and fresh evidence of actual inputs/results.
Keep active selection distinct from pending, blocked, failed, deferred or
superseded propagation, and report the concrete remaining reason.

A failed or interrupted step can be retried only when its recipe declares
idempotence and the new attempt is inspected and verified. Unknown effects under
a manual retry policy stay blocked even if a plan changes. Completed results
are reusable only while their source, artifact, output and evidence identities
still validate. Retain receipts and previous output slots rather than resetting
the history to obtain another attempt.

Snapshot output mode creates a separate effective slot within the registered
owned parents. The selected runtime honors this layout in later direct sync and
invoke calls too. Do not fall back to an older package or the original flat cache
after an incomplete propagation. Native applications still need supported
restart/reload and observed provider identity before claiming in-use adoption.

The same explicit API may serve a future watcher, but this scope starts no
watcher, heartbeat, daemon or polling. It does not authorize automatic approval,
cleanup, source migration or control of unrestricted shell commands.
