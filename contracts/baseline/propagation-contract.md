# Baseline propagation coordinator

Contract: `void.baseline-propagation/1`. Capability: `baseline-propagation/1`, used together with `baseline-management/1`.

One explicit call reconciles all enrolled current execution workspaces against an exact approved baseline. It does not install a watcher, heartbeat or background service, approve candidates, add project handlers, or publish artifacts. Existing `void.baseline/1` policy, snapshot, registration and receipt bytes remain valid.

## Entry point and authority

```powershell
Invoke-VoidAgentBaselinePropagation -PolicyPath <policy.json> `
    -LocationsPath <locations.json> -PlanPath <plan.json> `
    -PlanSha256 <exact-sha256> -ExpectedGeneration <generation> `
    [-SnapshotId <already-approved-snapshot>] [-Reason <explanation>]
```

The installed CLI exposes the same parameters with `-Action propagate`. Both capabilities must be selected. The coordinator takes a separate nonblocking lock; it does not hold the activation lock throughout builds. Busy workspace/output leases defer that workspace rather than stopping or resetting another operation.

Without SnapshotId, the command reconciles the expected active generation. With SnapshotId, it activates only that already-approved snapshot when needed. Selecting an already-current snapshot does not create a redundant generation. An activation intent is journaled before compare-and-swap. Repeating the exact interrupted request recovers only an activation whose immutable history matches that intent; unrelated generation advances supersede it.

Sync and Invoke also accept optional `ExpectedGeneration`, `ExpectedSnapshotId` and `LockTimeoutMilliseconds` (0 through 10000, default 10000). The coordinator supplies exact target guards and a zero lock wait. Guards run inside existing workspace leases against the selected inputs before inspection or dispatch. An earlier operation may complete against its pinned inputs after activation advances, but it cannot qualify the new baseline.

## Project-declared plan

The separate closed `propagation-plan.schema.json` binds the exact existing policy SHA-256 and scope. Each consumer recipe specifies dependencies by consumer ID, `registered` or `snapshot` output mode, and ordered steps. Recipes apply to every enrolled current clone/worktree of that consumer. Candidate, historical and isolation workspaces are explicitly skipped.

A step is either `sync` with operation null and empty arguments, or an operation already declared by the policy. Operation arguments must pass its existing pinned schema; publish operations are forbidden. The plan cannot introduce a script or bypass an inspector. Step retry is explicitly `idempotent` or `manual`; sync requires idempotent retry.

Missing required consumers, missing recipes for enrolled current workspaces, unresolved dependencies, failed steps and deferred work prevent a completed aggregate. Dependencies require every current workspace for that consumer to complete. A new registration during propagation leaves the result incomplete and is included on the next call. Source/artifact/output/evidence are rechecked before completed work can be reused or finally accepted.

## Snapshot output layout

Opt-in creates a separate closed output-layout record under the workspace authority directory. It binds the immutable registration, existing policy and initiating plan. It does not rewrite the registration or automatically claim adoption. Once opted in, subsequent direct Sync/Invoke calls use the same layout, including later baseline changes.

Each effective output root is `<registered root>/.vaw-baseline-slots/<first 16 snapshot hex characters>`. The ownership marker and receipts retain the full snapshot ID. A prefix collision is rejected, never treated as shared identity. The compact segment avoids unnecessary Windows toolchain path growth. A closed ownership marker prevents reuse of an unowned populated slot. Original flat output and other snapshot slots remain preserved. The registered parent roots remain the lease, containment and source-fingerprint exclusion boundaries; adapter requests receive the effective slot roots. Switching a snapshot does not silently reuse the old CMake cache. A fresh slot requires successful trusted preparation and effective-input inspection before ordinary execution.

Snapshot mode cannot silently revert to registered flat output. Existing registrations without an output-layout record retain their previous behavior.

## Receipts, retries and limits

The closed propagation receipt records the exact plan, target, registration set, per-workspace results and ordered step attempts. Return values include those fields and an absolute `receipt` path. Workspace statuses are adopted, blocked, failed, deferred, superseded or skipped (pending exists while coordinating). Aggregate status is completed, incomplete, deferred or superseded. Noncompleted CLI results have a nonzero exit status.

The coordinator keeps immutable copies of completed step receipts and referenced evidence, including small logs whose original paths a later handler may overwrite. Original output hashes must still match unless a later passed step in the declared order owns the same canonical output path. Such a later writer must have a complete freshly valid receipt, source, target, evidence and output proof; the last writer's bytes remain mandatory. A failed or running later step cannot supersede an earlier output. Original receipt facts and evidence are never rewritten to describe the newer bytes. The same later-only proof rule governs repeat reuse and final acceptance. Copied evidence is verified independently. Final effective-input inspection and comparison with every completed step's source/output/evidence are required. A prior prepare adoption cannot hide a failed later recipe: recorded baseline status remains pending while matching coordination is incomplete.

Repeating the same command resumes known completed steps after fresh verification, retries failed or interrupted steps only when the project explicitly declares idempotence, and retries lease contention after the competing operation finishes. An interrupted idempotent step is executed again and fully reverified; its old running receipt is never accepted as proof. Manual-retry steps with unresolved effects remain blocked, including attempts to bypass them by changing the plan hash for the same workspace/operation. This initial coordinator does not provide an unknown-manual-effect disposition operation; operator inspection and an explicit recovery decision remain necessary for that exceptional case. The current project's declared idempotent recipes use the same ordinary propagate command for normal retry/resume.

Coordination status is retained by target generation and snapshot. A stale notice or failed activation attempt cannot replace the current target's incomplete recipe record and make earlier context adoption appear fully propagated.

Sync-only recipes establish inspected context adoption. They do not claim a source build, test suite, GUI acceptance or publication. Those claims require the corresponding project-declared operations and evidence. This remains cooperative local authority with trusted pinned adapters, not containment of unrestricted shells or hostile filesystem writers.
