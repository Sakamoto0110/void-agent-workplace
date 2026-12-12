# Workspace cleanup

`workspace-cleanup/2` implements
[`void.workspace-cleanup/2`](../contracts/cleanup/workspace-cleanup-contract.md). Work
output is temporary by default. A task registers its output when it creates it and
closes it when it ends. Once it has stayed idle, the output leaves unless something
keeps it. Older content leaves only where the owner adopts it explicitly.

VAW owns the lifecycle, the guards, and the sweep. The owner's machine-local policy
names the projects, their roots, the holds, and the adoptions. The core contains no
project name, SDK location, or backup disk.

Every command is `scripts/workspace-cleanup.ps1 <action>` in a checkout, or
`../project-binding/scripts/workspace-cleanup.ps1 <action>` from an installed skill.
It prints JSON. `-PolicyPath`, `-StoreRoot`, and `-DataRoot` select a policy other
than `cleanup-policy.json` under the platform data root.

## Policy

```json
{
  "schemaVersion": 2,
  "contractId": "void.workspace-cleanup/2",
  "mode": "report",
  "projects": [
    { "root": "C:/path/to/project", "workRoots": [".local/runs"], "reviewRoots": [".local"] }
  ],
  "holds": [
    { "path": "C:/path/to/project/.local/consumer", "reason": "Consumer project", "date": "2026-11-20" }
  ],
  "adopted": [],
  "thresholds": { "idleDays": 7, "keepDays": 30, "receiptDays": 90 }
}
```

The schema is
[`cleanup-policy-2.schema.json`](../schemas/platform/cleanup-policy-2.schema.json).

- **`mode`**: `report` or `delete`. It defaults to `report`, so a new policy removes
  nothing.
- **`workRoots`**: folders dedicated to new output that follows the protocol below.
  Use a new, dedicated folder rather than an existing mixed one.
- **`reviewRoots`**: folders that already hold older or mixed content. They are only
  reported. A work root may lie inside a review root, and its report skips it.
- **`holds`**: absolute paths the owner protects. A hold covers its path, everything
  inside it, and every folder that contains it.
- **`adopted`**: older folders the owner has reviewed and declared disposable.

No plan is produced when the policy is invalid. A policy is invalid when:
- two work roots overlap, two review roots overlap, or a review root lies inside a
  work root;
- a root is its project root, or is, contains, or lies inside `.git`,
  `.claude/worktrees`, the data root, or the shared store;
- an adoption lies neither inside a review root nor directly in a work root;
- two adoptions overlap, or an adoption contains a work root;
- a project belongs to the `Unmanaged` family.

A version 1 policy (`schemaVersion` 1) still gets the read-only version 1 plan, and
`sweep` refuses it.

## A task's output

Before writing output, create the item:

```powershell
.\scripts\workspace-cleanup.ps1 new-item -WorkRoot C:\path\to\project\.local\runs `
  -ItemName release-0.4 -By claude -Task TASK-123 -Purpose 'Release build for the 0.4 SDK'
```

This creates the folder and its `vaw-item.json` record (`by`, `task`, `purpose`,
`createdAt`, `state: open`). Add `-AttemptId` when the shared store records the
item's mounts and builds. Write output only inside the returned path. If the command
fails, write no output there.

When the task no longer reads or writes the item, and no process it started still
does, do two things:
1. Promote what must last to its durable owner, or keep it with a marker.
2. Close the item:

```powershell
.\scripts\workspace-cleanup.ps1 close-item -Path <item> -Outcome succeeded
```

Closing is one-way and removes nothing. A task that needs a closed item again
declares a use.

A keep marker is a file `vaw-keep.json` inside the item:

```json
{ "reason": "Keep for the consumer test", "by": "claude", "until": "2026-12-15" }
```

- **Duration:** without `until`, a marker lasts `keepDays` from its last write. An
  agent's marker never lasts longer than that.
- **Longer than `keepDays`:** a later date or `permanent` is the owner's decision.
- **Invalid marker:** it keeps for `keepDays` and is reported.
- **Nested marker:** a marker below the item's top keeps the whole item.

A task that relies on another task's item declares a use first and releases it at
the end:

```powershell
.\scripts\workspace-cleanup.ps1 use -Path <item> -By codex -Task TASK-124 -Purpose 'Reads the SDK'
.\scripts\workspace-cleanup.ps1 release -Path <item> -UseId <useId>
```

`use` writes its own `vaw-use-<id>.json`, then looks for a deletion claim. The status
`unavailable` (exit code 1) means a sweep is removing the item: do not use it.

An open item whose last activity is older than `idleDays` is reported as
interrupted. It stays in use until its responsible closes it, or the owner closes it
on the responsible's behalf with `close-item -ClosedBy owner`.

## Build and publish intermediates

Starting with VAW 0.13, a project can select `workspace-cleanup/2` and set `releaseBuildOutputs: true`
on its project entry in a version 2 cleanup policy. The default is false.
Use a dedicated work root for new, reproducible intermediates. Choose a durable
location outside disposable roots for each package. The commands operate from
the primary checkout, a CI checkout or another process that knows the task
record. No surviving implementation worktree is required.

In this PowerShell 7 example the parent project owns the solution, the run
directory and the versioned package destination. The example uses a policy
already approved by its owner. Use a separate policy for a dedicated build root
when other roots should stay in report mode.

```powershell
$entry = 'path/to/project-binding/scripts/workspace-cleanup.ps1'
$policy = @{PolicyPath=$policyFile}
$owner = @{WorkRoot=$runs; By='codex'; Task=$taskId; Purpose='Package the Windows application'}
$run = & $entry new-item @policy @owner -ItemName $uniqueName -OutputKind publish -FinalPath $deliverable | ConvertFrom-Json
if ($LASTEXITCODE) { throw $run.message }

dotnet publish $project -c Release --artifacts-path (Join-Path $run.path 'artifacts') -o $deliverable
$outcome = if ($LASTEXITCODE -eq 0) { 'succeeded' } else { 'failed' }
# Finish after all packaging, validation, local consumers and required uploads have returned.
& $entry finish-output @policy -Path $run.path -OutputId $run.record.outputId -Outcome $outcome
```

For a compile check, use `-OutputKind build -TemporaryOnly` and direct
`dotnet build --artifacts-path` to a subdirectory of the returned item. For a
build with a deliverable, use `-OutputKind build -FinalPath <file-or-directory>`.
Put the archive, or the entire runnable publish directory including its runtime
files, at that destination. Use the project's normal packager or uploader.
If the destination already existed before this run, obtain the expected SHA-256
from this run's staged package or trusted manifest and pass it to
`finish-output -ExpectedSha256`. `package-info -Path <staged-package>` returns
the comparable digest for a file or a complete directory.

A successful finish in delete mode verifies the package, records its digest,
file count and size under `cleanup/receipts/output-<id>.json`, and releases this
one registered item under the usual holds, use files and filesystem guards.
The receipt records package verification. A `released` result confirms removal.
After `held`, resolve the reported use or guard and retry with the same ID.
`already_absent` identifies a previous verification and an absent directory.
A failed or cancelled producer returns `retained` with its diagnostics available.
Report mode returns `report_only` for a successful finish. Old output and ordinary
`new-item` records keep their existing lifecycle.

## Artifact retention plan for test fixtures

Use a dedicated work root for disposable fixture outputs. Register each run's
disposable output as a cleanup item before writing files. The task owner
confirms that evidence is saved and validation and handoff are complete before
closing the item.
Store the evidence report and the logs or captures needed to support its
conclusions in a durable location outside the disposable work root. Record
the tested commit or source snapshot, build configuration, reproduction steps,
and result.

| Fixture | Purpose | Retention |
|---|---|---|
| Unnamed (atomic) | A quick check with a single objective. Use the run ID to identify its evidence and outputs. | After validation, save the evidence. The registered output, including the executable and DLLs, becomes eligible for cleanup under the project policy when its last consumer finishes. |
| Named (incremental) | A fixture developed or validated across several rounds, such as Lumen Lab. Use a stable fixture name and a separate run ID for each round. | Keep the fixture project, build recipe, and evidence history for the next round. Keep only the latest useful build by default. Earlier builds become eligible for cleanup once comparison and reproduction no longer depend on them. |

Promote an atomic fixture to a named fixture when the work needs multiple
rounds. Link the existing run and evidence to the new fixture name. Record what
the next round needs and what will close the fixture. At closure, save the final
evidence. The remaining disposable executable and DLLs are eligible for cleanup
after their last use under the project policy.

Keep the smallest runnable package when the exact binary is required to
reproduce a failure, compare builds, or complete an active handoff. Record the
reason, package hashes, and the condition or date for reviewing that retention.
Use the existing keep and use records for holds and active consumers.

Start rollout in report mode. Confirm that a finished atomic run becomes
eligible only after its evidence is saved and all consumers have finished.
For a named fixture, confirm that a superseded build becomes eligible while
the evidence and the build needed by the next round stay available. Enable
deletion only in approved dedicated work roots after those checks. Inventory
older mixed directories under review roots and adopt individual disposable
outputs under the existing owner policy. Report the reason an item is eligible,
held, or in use, along with the bytes that removal can reclaim.

## Reports

`plan` prints a report and writes nothing. `-OutFile` persists it on request. Each
item has a path, a folder identity, a verdict, its reasons, its record fields, its
last activity, and its file and byte counts.

| Verdict | Meaning |
|---|---|
| `held` | A hold covers the item, a folder above it, or a path inside it. The item is not entered. |
| `kept` | A keep marker keeps it. |
| `in-use` | Its record is open, or a task declared a use. `interrupted` flags an idle open item. |
| `unregistered` | A work-root folder without a valid record. |
| `review` | Content of a review root that is not adopted. |
| `guarded` | A guard applies; see the reasons. |
| `active` | It closed, was adopted, or changed less than `idleDays` ago. |
| `expire` | A `delete`-mode sweep would remove it. |

These guard reasons can appear:
- `git_repository`: a `.git` entry inside the item, listed with its dirty and ahead
  state;
- `git_tracked`: a file tracked by the project's Git;
- `git_unavailable`: Git could not list the project's files;
- `reparse_point`;
- `unreadable`;
- `path_unresolved` and `outside_root`;
- `refused_target`;
- `shared_link`: a file with more than one link, on a volume that cannot delete a
  link without changing its attributes.

`unfinished_deletion` marks an item that still carries a deletion claim.

`totals` gives counts and bytes per verdict, guard reasons, and
`reclaimableExpireBytes`. `leaks` lists three things: bytes under each project's
`.local` that no root covers, review items created within `idleDays`, and loose
files in work roots. Each of them usually means output written outside a work root.
`adoptedEntries` gives each adoption's status:

| Status | Meaning |
|---|---|
| `applies` | The folder has the recorded identity. |
| `mismatch` | Another folder occupies the path, such as one recreated after removal. |
| `has_record` | The folder now carries an item record. |
| `done` | The folder no longer exists. |

## Sweep

`sweep` builds the same report and writes a receipt to `cleanup/receipts/<sweepId>.json`
under the data root. Each run removes receipts older than `receiptDays`.

**In `report` mode** it removes nothing, and it does not continue an unfinished
deletion.

**In `delete` mode** it first takes `cleanup/sweep.lock`. A second sweep that cannot
take the lock prints `locked`, exits with 1, and deletes nothing. Before each item it
rereads the policy, so a change to `mode`, the roots, the holds, or the adoptions
applies from the next item on. For each `expire` item, it:
1. Creates `vaw-delete-claim.json` with the sweep, policy hash, path, and folder
   identity.
2. Rechecks the item, and drops the claim if anything changed.
3. Deletes the content except the item's `vaw-` files.
4. Checks for a new use file or an active marker.
5. Removes an expired marker, the record, the claim, and the folder.

Deletion never follows a reparse point and never changes an attribute. A link to a
shared-store blob therefore disappears while the blob stays read-only.

**Each item gets an outcome**, `sweepOutcome`, in the report and the receipt:

| Outcome | Meaning |
|---|---|
| `removed` | The sweep removed the item. |
| `resumed` | The sweep finished an interrupted deletion. |
| `skipped` | The item no longer qualified when the sweep reached it. |
| `stopped` | Something blocked the deletion, with the reason. |

A claim is resumed only when its path and identity still match the folder and
nothing blocks the item. A use file is never deleted.

The owner can run the sweep by hand or install a daily scheduled task that runs
`pwsh -NoProfile -File <installation>\scripts\workspace-cleanup.ps1 sweep`. Keep the
policy in `report` mode until the reports match expectations.

## Adopting legacy content

1. **Declare review roots.** Declare the existing folders as review roots, for
   example a project's whole `.local`, and run `plan`.
2. **Hold what stays.** Add holds for what must stay: SDKs not yet promoted,
   consumer projects, and unique code.
3. **Note the identity.** For each folder to remove, take its identity from the
   report, or from `identity -Path <folder>` for a folder below a review item.
4. **Add the adoption.** Add an `adopted` entry with that path, identity, a reason,
   and the date.
5. **Let the sweep remove it.** No sooner than `idleDays` after that date, a
   `delete`-mode sweep removes the folder under the same guards. The entry is then
   consumed: the report shows `done` and later `mismatch` for any folder recreated
   there. Remove it from the policy at any time.

To keep part of an older folder, adopt only its disposable subfolders and leave the
rest under review.

## Cost

A scheduled sweep spends no agent tokens. Its time grows with the files it reads:
- **Review roots:** a review root of a few hundred thousand files takes minutes,
  because the scan opens each file once to read its identity and link count.
- **Work roots:** a week of output takes seconds.
- **When the backlog is gone:** once the owner has adopted and removed the legacy
  content, drop the review roots from the policy to keep each run short.

On the agent side, a task pays for two small commands, `new-item` and `close-item`,
plus `use` and `release` when it relies on another task's output.

## Limits

- **Windows only.** Deletion that preserves attributes needs Windows 10 version 1809
  or later on NTFS.
- **Local volumes only.** Use files and claims rely on a new file being visible at
  once to every process on the machine, so work roots on network shares are not
  supported.
- **Procedure, not enforcement.** A process that writes or reads without a record or
  a use file is neither seen nor protected.
- **The shared store is out of scope.** Its entries, blobs, and leftovers are not
  removed.
- **Pending decisions stay pending.** Interrupted items, old use files, and stopped
  deletions wait for their writer or the owner. Nothing resolves them automatically.
