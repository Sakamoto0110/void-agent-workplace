# Build artifacts and workspace reports

Use [build-artifacts/1](../contracts/cleanup/build-artifacts.md) to register
output, protect readers and inspect disk usage. **Save the build recipe
before starting a build or publish.** After successful validation the producer
can explicitly release one approved intermediate as soon as its last reader
finishes. No sweep runs. Registration, age and a successful report grant no
permission to remove files.

Start with PowerShell 7 in a checkout. For Codex or Claude, use
`../project-binding/scripts/build-artifacts.ps1` from the
`void-build-artifacts` skill in a package that selects the new capability.

```powershell
$entry = '.\scripts\build-artifacts.ps1'
$selection = @{ PolicyPath = $policyFile }
& $entry plan @selection
```

Set `$policyFile` to the owner's machine-local policy. To use the default
`cleanup-policy.json` under the platform data root, set `$selection = @{}`.
Keep the same selection, including any `StoreRoot` and `DataRoot` overrides,
for the entire task. Commands print JSON. Inspect both the exit code and the
returned status. A held item can produce exit code zero.

## Policy

Use the owner's existing [version 2 settings](../schemas/platform/cleanup-policy-2.schema.json)
in `report` mode. The JSON keeps its original contract ID for compatibility.
The example enables typed build records and previews. An empty
`finishOutputRoots` list leaves every root protected.

```json
{
  "schemaVersion": 2,
  "contractId": "void.workspace-cleanup/2",
  "mode": "report",
  "projects": [
    {
      "root": "C:/path/to/project",
      "workRoots": [".local/runs"],
      "reviewRoots": [".local"],
      "releaseBuildOutputs": true,
      "finishOutputRoots": []
    }
  ],
  "holds": [],
  "adopted": []
}
```

- Reserve each `workRoots` directory for registered output. Inventory older or
  mixed content under `reviewRoots`. A review root can contain a work root.
  The report counts the nested work root separately.
- Specify roots relative to the project. Project roots must be disjoint, as
  must work roots from one another and review roots from one another. Keep them
  clear of Git metadata, worktrees, VAW data and the shared store. Cleanup
  rejects the `Unmanaged` family and fails on an invalid policy.
- An owner hold protects the absolute path, its descendants and any item
  containing it. Only the owner changes policy, holds or adoptions.
- Keep `mode` at `report`. `releaseBuildOutputs` defaults to false.
  Setting it to true enables `-OutputKind`. For an explicitly authorized pilot,
  the owner can set `"finishOutputRoots": [".local/runs"]` **before** creating
  new items. Every entry must exactly match a dedicated work root in the same
  project. Never grant the entire `.local` directory, a repository, an SDK,
  a toolchain, a compiler, a worktree or a governance directory.
- The grant must match at registration and completion. An empty list revokes
  scoped permission. Adding a root later cannot enroll existing ungranted
  items. Use a new registration for the next run.
- Existing `thresholds` still inform idle diagnostics, individual keep
  markers and receipt maintenance. None schedules a release or sets a
  deadline for reviewing a failed build.

**Historical access.** The retired `workspace-cleanup/2` capability and
both `void-workspace-cleanup` adapters have no role in new registrations.
The legacy `scripts/workspace-cleanup.ps1` route is limited to `plan` and
`identity` for inspection. An old `delete` setting cannot authorize a finish.
Selecting a different adapter does not create a project or root grant.

### Optional local ledger

To retain artifact history, the owner sets `ledgerInstallationId` on the
project entry. Use the standalone installation ID or, for a workspace member,
the workspace installation ID and the member's own project root. Follow
[local artifact history](../tools/databases/README.md#local-artifact-history)
to prepare the existing instance. An older instance may need an explicit
offline `Update-Instance.ps1` before opting in. Recording events never creates
or migrates a database.

The writer checks membership and governance identity. The owner's local
`.governance/databases/main.sqlite` stores `artifact_events`, with the latest
event per artifact in `artifact_latest`. Registration, use, closure and removal
events can include paths, task details and evidence references. Keep the
policy, database, reports and receipts local. The global database receives no
artifact rows.

Keep the ledger selection stable until the operation ends. If an event write
fails, inspect the directory, live record and receipt before retrying. A
filesystem change may already have completed. The ledger records observations.
Live checks decide whether an item can be removed.
If a closed record has `closurePending`, restore access and repeat the same
`close-item` with its original outcome. The retry preserves the first closure
time and acknowledges the event without duplicating it.

## A task's output

Before writing, choose an unused name directly under a declared work root.
The following examples use `$runs` for its absolute path and `$taskId` for
the current task.

```powershell
$producer = @{ By = 'codex'; Task = $taskId }
$run = & $entry new-item @selection @producer -WorkRoot $runs `
  -ItemName $uniqueName -Purpose 'Run a disposable validation' | ConvertFrom-Json
if ($LASTEXITCODE -or $run.status -ne 'created') { throw 'Registration failed' }
```

Write scratch files only under `$run.path` after registration succeeds.
Keep `vaw-item.json` intact. Its `artifactId` identifies the run independently
of the folder name. Use `-Campaign` to group related runs, `-AttemptId` for a
shared-store attempt and `-Dependencies` for an array of upstream artifact IDs.

**Protect each reader.** Dependency IDs record lineage. Before reading another
task's output, or returning to a closed item, declare a live use. Keep it until
every process using the item has stopped.

```powershell
$use = & $entry use @selection -Path $item -By claude -Task $consumerTask `
  -Purpose 'Compare with the previous build' | ConvertFrom-Json
if ($LASTEXITCODE -or $use.status -ne 'declared') { throw 'Item unavailable' }
# After the consumer and its child processes have finished
& $entry release @selection -Path $item -UseId $use.useId
```

`unavailable` means a deletion claim exists. Do not read or write the item.
`release` ends only that use. Never remove another party's use file. An idle
open record can be marked `interrupted`. It stays protected until its producer
or the owner closes it. The owner can use `-ClosedBy owner` after review.

**Close ordinary work.** Save enduring results with their durable owner first.
When the producer and its processes have stopped, run
`close-item -Path <item> -Outcome succeeded|failed|cancelled` with the same
selection. Closing is one-way and removes nothing. For immediate release of a
typed item, follow the next section while the record is still open.

For a temporary exception, put `vaw-keep.json` inside the item with `reason`,
`by` and an optional `until` date. Even a nested marker keeps the entire item.
Without a date, or with an invalid marker, protection lasts `keepDays` from
the marker's last write. This also caps an agent's keep. Only the owner may
grant a longer date or `permanent`. Only the writer or the owner may shorten it.

## Build and publish intermediates

Create one durable [seed file](../schemas/platform/build-seed.schema.json)
per attempt outside `.local`, work roots, adopted trees, VAW storage and the
final package. Use UTF-8 JSON up to 1 MiB and keep the file with the project's
private validation records. All fields below are nonempty strings.

```json
{
  "contractId": "void.build-seed/1",
  "revision": "<exact source revision>",
  "command": "<build or publish command with arguments>",
  "workingDirectory": "<absolute working directory>",
  "toolchain": "<toolchain and version>",
  "validation": "<checks and expected result>"
}
```

Replace every placeholder with the actual recipe, omitting secrets. Pass
the file as `-SeedPath` to `new-item`. Registration saves a snapshot in
`build-seeds/<artifactId>.json` beside the source file before returning
success. Keep both files unchanged through completion and any recovery.
Run the recorded command only after registration succeeds. VAW does not
execute the recipe or run a second build to test reproducibility.

Choose one delivery intent in addition to `-SeedPath`.

| Intent | Additional `new-item` arguments | Category |
|---|---|---|
| Compile check with no deliverable | `-OutputKind build -TemporaryOnly` | `Temporary` |
| Build with a durable result | `-OutputKind build -FinalPath <destination>` | `Intermediate` |
| Publish a file or complete directory | `-OutputKind publish -FinalPath <destination>` | `Intermediate` |

For example, set `$seedFile` to the durable recipe path and register a
publish run using the selection and producer above.

```powershell
$run = & $entry new-item @selection @producer -WorkRoot $runs `
  -ItemName $publishRunName -Purpose 'Validate a publish package' `
  -OutputKind publish -SeedPath $seedFile -FinalPath $deliverable | ConvertFrom-Json
if ($LASTEXITCODE -or $run.status -ne 'created') { throw 'Registration failed' }
```

Direct temporary build and staging paths into `$run.path`. Put the final
package at `$deliverable` outside disposable roots, adopted trees and VAW
storage. Finish validation, handoff and required uploads. Wait for all
consumers to release their uses. Keep the item open until `finish-output`.

Save a separate, nonempty evidence file outside `.local`, work roots, adopted
trees, VAW storage and the final package. Reference the seed and output ID
and record what actually ran and the observed outcome. Keep this evidence
separate from the pre-build seed. The producer is responsible for its
accuracy. VAW verifies the file's identity by digest.

**Preview a successful run.** Supply the original producer, task, path and
output ID. For a delivery, use the expected SHA-256 from this run's trusted
manifest or its verified staging copy, even for a new destination. For a
directory, `package-info` hashes the complete tree, including empty folders.
For a `-TemporaryOnly` build omit the staging check and `ExpectedSha256`.

```powershell
$proof = & $entry package-info @selection -Path $stagedPackage | ConvertFrom-Json
if ($LASTEXITCODE -or !$proof.sha256) { throw 'No verified staging digest' }
$finish = @{
  Path = $run.path
  OutputId = $run.record.outputId
  Outcome = 'succeeded'
  EvidencePath = $evidenceFile
  ExpectedSha256 = $proof.sha256
}
$preview = & $entry finish-output @selection @producer @finish -Preview | ConvertFrom-Json
if ($LASTEXITCODE -or $preview.status -ne 'report_only') { throw 'Inspect output state' }
$preview | Select-Object authorized, eligible, reasons
```

Preview checks live guards without claiming the item or writing proof.
Omitting `-Apply` also previews. Inspect `reasons` even when `authorized` is
true. A preview reserves nothing. When the producer has a matching owner grant
and the preview confirms eligibility, apply only to this item.

```powershell
if ($preview.authorized -and $preview.eligible) {
    & $entry finish-output @selection @producer @finish -Apply
}
```

Never combine `-Preview` and `-Apply`. The operation checks policy, producer,
directory identity, live readers, holds, keeps, Git, links, seed, snapshot,
delivery and evidence again. A qualifying run can finish immediately,
without waiting for `idleDays`.

| Result | Next action |
|---|---|
| `released` | The item was removed. Retain the durable package and evidence. |
| `held` | Review reasons, uses and any receipt. A removal failure may leave a partial tree. |
| `locked` | Another operation owns the lock. Wait and preview again. |
| `already_absent` | A receipt exists and the path is absent. Check the receipt for completed removal. |
| `error` | Stop. Investigate authority, identity or verification failures before retrying. |

**Failure or cancellation.** Keep the seed, evidence, smallest reproducible
case and any required exact binaries. For an authorized item, record the
actual outcome with `finish-output -Apply` and `-Outcome failed` or
`-Outcome cancelled`. The `retained` result leaves the item for explicit
review with no deadline. Never relabel the attempt as successful. Register
a new seed and item for the next attempt.

## Artifact retention plan for test fixtures

| Category | How to use it |
|---|---|
| `Temporary` | Default for disposable scratch. A typed compile check can use scoped finish. |
| `Intermediate` | Regenerable output leading to a durable deliverable. Only typed output can finish immediately. |
| `Incremental` | Supply `-Category Incremental -FixtureKey <stable-key>` with a fresh item name per round. Keep the fixture source, recipe and evidence history elsewhere. |
| `Evidence`, `Recovery`, `Persistent` | Protected categories. Registration under `.local` is rejected. Use a durable root and preserve its ownership. |

For a one-off validation, identify the evidence by run ID. When work spans
rounds, use a stable fixture key and link the earlier evidence. The latest
successful closed build per project and key stays protected, including ties.
A failed rebuild cannot displace it. Older successful copies await manual
review. Declare a use for an active comparison or a keep for a future
comparison. Only incremental items accept `-FixtureKey`.

## Reports

In the Control Center, open **Installations** → **Artifact report**. The
[report viewer](../apps/Vaw.Setup/README.md#inspect-artifact-retention)
shows all projects in the selected policy. Filter by project, task, campaign
or agent, then select an item to inspect its readers and retention reasons.

`plan` returns JSON without changing state. Explicit `plan -OutFile <path>`
exports a new local file in an existing directory. Check `coverage` for missing
roots before interpreting totals. `leaks` reports uncovered `.local` bytes,
recent review items and loose files in work roots.

| Verdict | Meaning |
|---|---|
| `held` | An owner hold intersects the item. |
| `kept` | An active keep marker protects the item. |
| `in-use` | A producer is open or a consumer has declared a use. |
| `unregistered` | A work-root folder lacks a valid record. |
| `review` | Mixed content, closed output and adopted folders await manual review. |
| `guarded` | A protection applies. Inspect `reasons`. |

Read `retentionStatus` alongside the verdict. It distinguishes `protected`
items from `pending` claims and `removal_failed` attempts. Control Center
can still read historical reports with `active` or `expire` verdicts.
Current reports leave `eligibleAt` empty. A `reviewAt` date may describe a
time-limited keep. Age never authorizes a release. Inspect `uses` and
`reasons` for the current blockers.

Open typed items can show `finishEligible` and `finishReasons`. Eligibility
can be null when the plan lacks producer inputs such as the evidence path.
Run a targeted `-Preview` with the full inputs before deciding. Guards
include Git repositories and tracked files,
unavailable Git state, unresolved paths, directory replacement, unreadable
content, junctions and other reparse points, and unsafe hard links. Preserve
these protections.

`totals` groups counts and logical bytes by verdict and includes guard counts.
The historical `reclaimableExpireBytes` field remains zero. `logicalBytes`
counts file lengths.
`reclaimableBytes` counts a multiply linked file once only when the item
contains all its links. Actual free space can differ.

### Project budgets

Set optional `budgetBytes` on a project to measure logical bytes across its
work roots. Inspect `budgets` for `limitBytes`, `logicalBytes`, `level`,
`partial` and `blockNew`. Levels reach `warning` at 80%, `critical` at 95% and
`exceeded` at 100%. A partial scan can give `unknown`. Without a limit the
level is `unlimited`.

`blockAtBudget` defaults to false and requires a limit when enabled. It blocks
new disposable registrations if the budget is exhausted or the scan is
incomplete. Writers already running can continue. Admission reserves no space
for future writes and never removes an item.

## Sweep

There is no sweep operation. Use `plan` for a read-only inventory. Use
`finish-output -Preview` for one registered, open build or publish item.
Neither operation claims a directory, prunes receipts or retries a removal.

### Interrupted release and receipt maintenance

`finish-output` saves verification at `cleanup/receipts/output-<id>.json`
under the selected data root before removal. It records `pending` first,
then `removed` with `completedAt` on success or `removal_failed` if removal
stops. A verification timestamp alone cannot prove completion.

Preserve any claim and receipt. For an interrupted typed operation, preview
and retry the same finish with its original inputs under current authority.
The directory, delivery, evidence and receipt must still match. Never recreate
a folder, edit a claim or remove a reader to force a retry. Recovery completes
the operation and cannot restore files already removed.

If a confirmed `removed` receipt still has `ledgerPending` and the original
path remains absent, the producer can repeat the same `finish-output -Apply`
after restoring ledger access. This retries the pending event for that
installation. Check the receipt again after `already_absent`.

Run `prune-receipts` to preview candidate IDs. Only the owner or an explicitly
delegated operator may run `prune-receipts -Apply` separately. Completion and
last modification must both be older than `receiptDays`. Eligible receipts
include recognized completed historical report sweeps and verified `removed`
outputs whose original path is still absent. Preserve pending, failed,
ambiguous and unknown receipts, including unsynchronized ledger events,
regardless of age.

## Adopting legacy content

1. Inventory mixed directories under `reviewRoots`. Hold what must stay.
2. The owner can review an exact disposable subfolder under a review root
   or an unregistered direct child of a work root. Obtain its identity from
   `plan` or `identity -Path <folder>`.
3. Record its absolute path, identity, reason and date in `adopted`. Keep
   adoptions disjoint and exclude anything containing a work root.
4. Inspect `adoptedEntries`. `applies` means the identity matches, `mismatch`
   means another folder occupies that path, `has_record` indicates an item
   record and `done` means the folder is absent. Retire obsolete entries.

Adoption changes reporting only. It cannot grant scoped finish, trigger
deletion or transfer to a replacement at the same path.

## Cost

Inventory time depends on file count, storage speed, link checks and Git
queries. Reported budgets reuse the inventory. A hard budget also scans work
roots when admitting a new disposable item. Package verification reads file contents
and can repeat during guarded completion. Use a targeted preview for one
producer. Reserve broad review roots for inventories that still need them.
A local script runs without an agent. Sending its full output to an agent
adds context cost, so summarize totals and relevant blockers.

## Limits

- Use local Windows volumes. Attribute-preserving removal of hard links
  requires Windows 10 version 1809 or newer on NTFS.
- Coordination depends on participating writers and readers. Undeclared
  readers have no use-file protection. Producer fields do not authenticate
  the caller.
- Project source, owner data, worktrees, branches, remotes, the shared store,
  SDKs and compilers remain outside automatic cleanup. No action here
  authorizes changes to those assets.

## Isolated retention review

The following results describe the retired Block 8 workflow. The
[new qualification](TODO.md#qualify-seeded-output-release) has a separate
acceptance boundary.

The Block 8 rehearsal used the working tree based on `722b1bc` on Windows
with PowerShell 7.6.9, NTFS, Git and the Release desktop build. Use synthetic
directories and registrations. Keep the generated instances and their
reports off the remote.

| Check | Result and boundary |
|---|---|
| [Read-only plans](../tests/WorkspaceCleanupV2.Tests.ps1) and [legacy policies](../tests/WorkspaceCleanup.Tests.ps1) | Before and after snapshots matched. A delete sweep was refused even with a competing lock. |
| [Typed output](../tests/BuildOutput.Tests.ps1) | Built and published a disposable .NET program and exercised both installed adapter fixtures. The final package survived. |
| [Retention and recovery](../tests/ArtifactRetention.Tests.ps1) | The fixture held a file open to interrupt removal. The claim and an aged receipt survived reporting and explicit pruning. Changed proof, a replacement directory, a junction, tracked files, revoked authority and an active reader prevented release. Recovery succeeded with the matching inputs. |
| [Local history](../tests/InstanceScripts.Tests.ps1) and [event replay](../tests/fixtures/ArtifactLedger.ps1) | A member wrote to its workspace database. A missing writer left closure pending. Restoring it preserved the close time. Repeating the terminal acknowledgement produced one removal event. Global and sibling writes were rejected. |
| [Artifact report](../apps/Vaw.Setup.Tests/artifact-report-smoke.ps1) | The offscreen WPF test exercised grouping, compact layout, review dates, budget alerts and JSON fallback. Manual visual acceptance remains separate. |

The rehearsal measured behavior on disposable data. It provided no production
space estimate or token measurement. The [subsequent pilot](ROADMAP.md#artifact-retention)
used a temporary grant on one root. Neither result grants a live project
permission to release outputs, change a policy or prune receipts.
