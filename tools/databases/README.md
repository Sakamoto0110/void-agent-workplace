# Local database administration

Run the commands from the VAW repository root in PowerShell 7.3 or later
on Windows x64. Use the .NET 10 SDK. The offline Bridge transition needs
Python with SQLite, FTS5 and connection serialization. Building the host
does not create, upgrade or repair any databases.

```powershell
./tools/databases/Build.ps1
```

## Ownership and privacy

The [resolver](Resolve-Instance.ps1) takes an installation ID from the private
activation registry. It checks the registration, origin record, profile,
parent and member roots. A member cannot create a parallel workspace store.
The private registry and Bridge mapping retain paths on this machine.

| Owner | Main store | Permitted records |
| --- | --- | --- |
| Machine | `databases/main.sqlite` | Registration and governance IDs, membership, high-severity infrastructure codes, Bridge lifecycle event IDs, times and actions |
| Workspace or standalone project | `.governance/databases/main.sqlite` | Message queue and history, local settings, catalogs, validation records, documents, retrieval index, artifact history and local diagnostics |

Instance schema 3 binds one owner to zero or more documentation namespaces.
Each namespace has an ID, repository and absolute checkout root. Five
namespaces can share one local file. A namespace does not grant access to
all files in its directory. Neither the router nor its buffers accept
document indexing, arbitrary log text, conversation content or stack traces.

Five machine buffers and three local buffers live beside their primary in
`buffers/b1.sqlite` through `b5.sqlite` or `b3.sqlite`. A slot holds up
to 128 envelopes or 1 MiB. A producer using the timed writer can seal
a partial batch after five seconds. The Bridge uses local transactions and
a durable outbox for administrative events. It does not enqueue chat
text in a machine buffer. No background service starts during provisioning.

## Provision and verify

Use an actual owner ID in place of `team`. Prepare exclusions before the
first write. Protection adds missing rules to local Git excludes only.
Outside Git, keep these private paths out of any future repository.
Never distribute databases, recovery folders, review manifests, exports,
machine mappings, profiles or logs.

```powershell
./tools/databases/Protect-Instance.ps1 -InstallationId global
./tools/databases/Protect-Instance.ps1 -InstallationId team
./tools/databases/New-Instance.ps1 -InstallationId global
./tools/databases/New-Instance.ps1 -InstallationId team
./tools/databases/Test-Instance.ps1 -InstallationId team
```

Repeat local provisioning once per top-level owner. Creation checks an
existing instance and returns its status. Missing slots, unexpected files,
linked paths, mismatched identities and unsupported versions stop the
operation. A Bridge installation must keep all readers closed throughout
initial provisioning and the switch below. Existing RC1 data requires
the transition before reopening the new host.

## Maintenance and recovery

Close database users first, including MCP servers. Cold operations require
the exclusive Bridge lock. A busy reader blocks a standalone operation
without suspending its session. Preserve WAL files and close their owning
connections cleanly. Never remove sidecars to pass a check.

| Script | Operation |
| --- | --- |
| `Test-Instance.ps1` | Check schema, bindings, integrity, foreign keys, ordered slots and projection consistency. |
| `Update-Instance.ps1` | Upgrade a verified local v1 or v2 instance, add the artifact ledger to an older local v3 instance on a copy, or refresh the global registry projection. Refuse an ownerless laboratory image. |
| `Repair-Instance.ps1` | Rebuild indexes and the FTS projection from intact passages in a v3 candidate. Corrupt primary data requires a backup or a separate destructive decision. |
| `Backup-Instance.ps1` | Capture the cold primary and all slots into a new private directory with a digest manifest. |
| `Restore-Instance.ps1` | Verify the backup, current binding and target. Require explicit confirmation to replace an existing instance. |
| `Recover-Instance.ps1` | Reconcile a pending swap against recorded digests. Preserve displaced generations and never resume erasure. |
| `Remove-Instance.ps1` | Permanently delete the confirmed database set. Registrations and external backups remain. |
| `Reset-Instance.ps1` | Permanently replace the confirmed set with an empty one. An integrated owner retains its Bridge identity and starts with no permissions. |

A backup parent must exist. Use a private destination outside the store.
Keep the review selection separately when backing up documentation.
Here the first command creates a backup and the second previews a restore.

```powershell
$backup = Join-Path $HOME 'private-team-backup'
./tools/databases/Backup-Instance.ps1 -InstallationId team -Backup $backup
./tools/databases/Restore-Instance.ps1 -InstallationId team -Backup $backup -Preview
```

For a replacement restore, removal or reset, first inspect the requested
action, owner and current data. Obtain the corresponding `-Preview` result
and supply its exact `result.confirmation` to the same command with
`-Confirmation` only after approval. The digest includes the source bytes,
destination, definition and applicable backup. A change requires a new
decision. Deletion and recreation never run as fallback operations.

A successful update, repair or replacement restore retains the previous
generation beside the store under `.vaw-data-previous-*`. Interrupted
swaps use `.vaw-data-pending-*`. If the instance controller itself died
while holding a pause, pass the matching pause UUID with
`Recover-Instance.ps1 -InterruptedOperation`. A Bridge migration has a
separate journal and must use the switch procedure.

## Bridge transition

Use compatible Control Center and Bridge binaries throughout. Keep all
clients closed. The controller verifies the private registry and every
prepared instance, partitions a cold RC1 database by owner, checks the
result and archives the original in `recovery/bridge-<operation>/`.
Local recovery images stay with each owner. The machine catalog under
`mcp/` uses schema 2. Only the owner store receives its messages.

```powershell
$operation = [guid]::NewGuid()
./tools/databases/Switch-BridgeStorage.ps1 -Action apply -Operation $operation
```

A new machine with no history requires explicit `-InitializeEmpty`.
That option refuses a present RC1 source. An interruption preserves the
pause. Resume the same operation or explicitly choose `-Action rollback`.
After a completed release, verification or rollback needs the original
operation and a fresh `-MaintenanceId`. Any subsequent writes block a
blind rollback. A return to RC1 also requires its compatible binaries.
Do not point an integrated client at a legacy backup.

## Local artifact history

New local instances include the `artifact_events` ledger. An existing v3
instance without this extension still passes normal checks. Before opting in
to artifact history, build the current management tool and run
`Update-Instance.ps1` for the top-level owner during offline maintenance.
Recording an event never creates or migrates an instance.

The [build artifact workflow](../../docs/workspace-cleanup.md) calls
[`Write-ArtifactEvent.ps1`](Write-ArtifactEvent.ps1) with the installation
ID, the registered project root, and an event. A member uses its workspace
installation ID and its own root. The script checks membership and the
governance identity under the normal online reader lease. The machine router
rejects these events.

Each row binds an artifact ID to its project, governance ID, category, path
and folder identity. The local `details` JSON retains producer, task, purpose
and any operation, dependency, usage, retention or recovery metadata supplied
by the producer workflow. The `artifact_latest` view shows the most recently recorded event
per artifact. Replaying the same event preserves the original sequence number.
Use a stable operation ID or timestamp to distinguish separate occurrences.
The ledger records observations and outcomes. Releasing one validated
output requires the current root grant and an explicit producer request.
The durable seed and validation evidence remain separate from this ledger.

## Reviewed documentation

Keep a private reviewed selection in the owner's
`.governance/database-reviews/<revision>/`. It contains `review.json` and
one `<folder>/docs/search-scope.json` per namespace. The
[review reader](../../apps/Vaw.Data/ReviewedManifest.cs) checks the selection,
Git revision, working state, catalog pins and source digests against the
registered checkouts. Only manifests and hashes are needed from a rehearsal.
The commands use the approved originals. Re-review changes
before refreshing. Search and indexing can share the normal Bridge lease.

```powershell
$review = 'C:\Work\Team\.governance\database-reviews\initial'
./tools/databases/Update-DocumentIndex.ps1 -InstallationId team -Review $review
./tools/databases/Find-Document.ps1 -InstallationId team -Review $review -Query 'How are edits applied?'
```

### Enroll a standalone project with active edits

For a registered standalone project with zero original scopes, prepare a
private review of the current Git commit. Select `README.md`, `ROADMAP.md`,
`.governance/tracking/TODO.md` and the six tracking files in `docs/`.
Each must opt into indexing and declare its ID, lifecycle and authority.
Keep the root folder name and registered project namespace in the review.
Use `source: "committed"` in the scope entry. Its `state` is `clean` and its
`statusHash` is the SHA-256 of empty bytes. Both describe the selected
commit only. The working tree and staging area may contain unrelated edits
or newer drafts of the same documents.

Hash the raw Git blobs for the nine documents, the tracker at
`.governance/tracking/checkdocs.json` and the adjacent `GUIDE.md` when the
tracker requires it. Only the nine documents enter search. A read or refresh
uses the selected commit, including its original line endings, and stops
when HEAD changes. Review the new commit before a regular refresh.

Run `./tools/databases/Update-DocumentIndex.ps1 -InstallationId sample -Review $review -EnrollProject`
once with the project's private review directory. The approved scope and
first index share a transaction. The command preserves pending changes and
the existing installation and buffer identities.

### Enroll a workspace that has no document scopes

For an existing workspace with zero original scopes, finish the portable
documentation pack on the workspace Git root and every registered member.
Commit the reviewed sources and update the composition pins. Keep private
review files under governance. Include the root README, all eight records
from each tracking selection and the tracking file's digest. Every document
must declare its ID, lifecycle, authority role and explicit indexing consent.

Run `./tools/databases/Update-DocumentIndex.ps1 -InstallationId team -Review $review -EnrollWorkspace`
once. The command checks the registered roots, installed workplace, Git trees
and review. It records the complete local roster and initial search index in
one transaction. Failure leaves the previous state intact. The owner identity,
Bridge and buffer bindings remain unchanged.

Use a regular refresh on subsequent reviews and on installations that already
have document scopes. Reads cannot enroll roots. Membership or path changes
require a separate review, and a refresh cannot replace the enrolled roster.

Use a reviewed workspace selection to list [marked records](../../contracts/documentation/documentation-foundation.md#exact-reads)
across members. Inspect the notices before relying on the results. Use
the returned scope and ID together to read one record.

```powershell
$selection = @{ InstallationId = 'team'; Review = $review }
$view = (./tools/databases/Find-Document.ps1 @selection -ListBlocks).result
$view.notices
$view.blocks | Format-Table scope, id, heading, path, offset, length
$record = (./tools/databases/Find-Document.ps1 @selection -Scope team -RecordId TEAM-ISSUE-001).result
$record.notices
$record.text
```

Use an actual ID from the list in place of the example. An old index needs
a refresh. If the reviewed files are unchanged and a derived range remains
invalid, run `./tools/databases/Update-DocumentIndex.ps1 @selection -Full`
to rebuild the document projection in the existing local database. This
requires the same complete review. It does not recreate the instance or
repair changed inputs. Recheck the source and its authorization first.

## Isolated checks

Run `tests/DatabaseRouting.Tests.ps1`, `tests/InstanceScripts.Tests.ps1`,
`tests/BridgeIntegration.Tests.ps1` and the DataLab commands `instances`
and `test`. They generate private cases, including process interruption,
conflicting replay, tampered slots, missing owners, forbidden machine
payloads and byte-for-byte rollback. The separate workspace rehearsal
requires a registered source and its approved document inventory.
