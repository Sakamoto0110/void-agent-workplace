# Block 3 review · Data and recovery

[Roadmap](ROADMAP.md#vaw-data) · [Data laboratory](data-lab.md) · [Previous review](bridge-storage-rehearsal.md)

**Ready for owner review.** On 2026-12-20 the Windows laboratory passed
at `c1ed104c95d00365b63a1f03aecc56296e4db0c9` with NekoLib.Data 2.0.0.
The rehearsal read the selected runtime's registrations and catalog sources.
It wrote to isolated databases. Installed software, Bridge history,
registration files, product policies and NekoLib stayed unchanged.

## Evidence for the pause

| Check | Observed result |
| --- | --- |
| Trace | The synthetic workspace `team` had 18 committed entries for operation `VAW-01` across the global and local stores. The standalone installation used the same operation ID and contributed zero entries to that trace. |
| Reconcile | Two imports of the same T13 report produced 15 current measurements. The report identifies measured source `ffe6215a5ec3a70b944325bba39ebcea3a474801`. The capture manifest identifies the later code that performed this rehearsal. |
| Rebuild | The catalog matched the local registrations, capabilities, adapter skills and package manifests. An unchanged second scan added zero rows. |
| Inspect | Each export contained 40 history rows for one installation across two owners. Both preserved the 15 readings, including four unavailable step measurements. |
| Recover | All 14 source files matched the backup by SHA-256. Three store identities, 121 global events and one event per local store survived restore. Replay acknowledged an existing global event and delivered one new workspace event. The trace grew from 18 to 19 entries. Both queues drained. |

The private run is under `research/runs/VAW-03C/`. It includes `suite.txt`,
`checks.txt`, `lab/review.json`, the original lab stores, the two exports,
one cold backup and the restored stores. A separate read-only SQLite check
compared hashes, owners, committed counts, queues, usage rows, integrity and
foreign keys. The [shared dashboard](../tools/README.md#research-telemetry)
records this review as VAW-03C. The input report VAW-01 measures earlier work.
The workspace, standalone project and events wrapping that report are fixtures.

## Read one operation

Open `lab/filtered/inspect.sqlite` independently. The following query selects
the source records from both owners and the current readings for the run.

```sql
SELECT owner, kind, revision, level, sample, source, status, elapsed_ms
FROM history
WHERE installation = 'team' AND operation = 'VAW-01'
  AND (kind = 'operation' OR level IS NOT NULL)
ORDER BY owner, level, sample;
```

The three run counts describe the submitted text, prepared excerpt and
visible answer. Seven steps were counted locally and four lacked counters.
The single reported turn covers a different boundary. Never add the turn to
the local counts or add cached input to total input. NULL means unavailable
when the source says so. A history row with NULL `level` has no current
measurement. Request, parent, retry and attempt fields retain their links
when selected. The [replay tests](../tests/DataLab/TelemetryCases.cs) also
cover stale snapshots, interrupted work and retries.

[OperationTrace.Read](../apps/Vaw.Data/OperationTrace.cs) requires the
installation ID, operation ID and matching global and local stores. It reads
one snapshot per store and reports each source revision independently.
A shared operation ID alone cannot select another installation.

## Upgrade and retention

The [main schema](../apps/Vaw.Data/StorageSchema.cs) advances from 1 to 2
inside a transaction after the owner check. Existing records and event
digests keep their identities. An injected DDL failure rolled back the
added column and version. A copy of the earlier VAW-03B global store kept
all 55 events. The earlier binary also exited before and after applying a
two-event batch. After upgrade, the respective committed counts went from
zero to two and two to two. Buffer schemas stay at 1. Unknown database
versions stop the open.

The payload version is independent. V1 logs read as `legacy`, and V2 logs
require a component. New writes reject unsupported versions. On delivery,
a queued version above 2 with a valid scope and size goes to private
`quarantined_envelopes` by content digest. The receiving transaction also
commits the recognized messages. A retry after interruption leaves one
quarantine copy. An owner mismatch, malformed known event or ID conflict
blocks acknowledgment. Review quarantined messages before any reprocessing.
The lab offers no automatic downgrade. Restore the unmodified v1 backup
to a fresh directory to return to the earlier generation.

| Record | Laboratory rule |
| --- | --- |
| Expired payload | Remove from `buffer_timeouts` after seven days from cancellation. |
| Structured log detail | Remove from `logs` after 30 days from processing. A late arrival retains the full interval. |
| Durable history | Keep event identities, digests, outcomes, validation evidence, decisions, telemetry, definitions, catalog observations and quarantine records. Review storage limits before adoption. |
| Derived views | Recompute summaries, current catalogs and timelines from retained observations. |
| Disposable output | Rebuild compiler output and synthetic test directories as needed. Keep private review evidence and recovery copies outside `.local/` and Git. |

These are experimental defaults. A writer checks on its first batch and
then on a write at least 24 hours after its last check. An idle store waits
until the next write. Row removal allows SQLite page reuse. It does not
promise a smaller file or secure erasure. The [transition tests](../tests/DataLab/EvolutionCases.cs)
exercise the exact boundaries and replay after expiry.

## Catalogs and evidence

[Catalogs.Rebuild](../apps/Vaw.Data/Catalogs.cs) reads the following
[authoritative inputs](../apps/Vaw.Data/CatalogSources.cs) for one runtime.

| Catalog | Source |
| --- | --- |
| Installation | Non-deleted entries in `registry/activations.json`, their activation records and declared governance identities. A workspace member can have a registration without an independent package. |
| Capability | Registry entries and their declared contracts and schemas. |
| Skill | Codex and Claude adapter manifests and each declared `SKILL.md`. |
| Package | Workspace activation or standalone setup receipt and the selected `void-package.json`. The hash covers the manifest only. |

Use `catalog_current WHERE event_id GLOB 'catalog-source-*'` to separate
the runtime scan from fixture observations. The scan checks ordinary paths
and standard package locations. Custom locations and inconsistent identities
stop the batch. Missing entries remain visible. A missing root index is
reported separately. This is a sequence of file reads, so keep sources
stable during review. Only policies and registration owners authorize actions.

The [catalog tests](../tests/DataLab/CatalogCases.cs) change a registration,
contract and package, remove a skill and interrupt the batch. A retry shows
three changed sources and one missing source. Two validation attempts keep
the same seed and revision with distinct outcomes. The plan records procedure,
expected success, expected failure and fault schedule. Each attempt retains
the environment, build, working state, exclusions, actual fault, recovery,
cleanup and evidence reference. A later decision may defer a successful
attempt. Cross-installation and mismatched-revision references stay unresolved.

## Inspection and recovery

| | [Inspection](../apps/Vaw.Data/Inspection.cs) | [Recovery](../apps/Vaw.Data/Recovery.cs) |
| --- | --- | --- |
| Input | Global store and one matching local store per selected installation. One committed snapshot per source. | Explicit list of closed stores under trusted local Windows directories. All files are locked together. |
| Output | `inspect.sqlite` with selected history columns, a manifest digest and `manifest.json`. | One complete directory per owner, including every provisioned buffer, plus `manifest.json`. |
| Verify | `Inspection.Verify` checks the manifest binding, digest, schema, integrity and row counts. | `Recovery.Restore` copies to a new directory and checks identities, schema versions, hashes, queue counters, FIFO order and integrity before publication. |
| Limits | Omits raw payloads, message text, free-text methods, detailed gap explanations and unselected fields. | Includes private data and queued payloads. Covers the selected databases only. Registrations, products, credentials and runtime files are outside the backup. |

Both formats record capture time, source revision, schema and omissions.
Usage counters require `level` and `source`. The second inspection substitutes
fresh aliases, preserving joins within the export. Selected timestamps become
relative. Counts, intervals and the capture revision can still identify a
run. Treat both exports as private. Digests detect damage without proving
authorship.

An unavailable selected source stops export. A concurrent writer can coexist
with snapshot inspection. For recovery, stop readers and writers first.
If SQLite sidecars remain, let the owning version recover and close cleanly.
Never delete sidecars to make the check pass. A cold inspection followed
immediately by backup passed. The [export tests](../tests/DataLab/InspectionCases.cs)
and [recovery tests](../tests/DataLab/RecoveryCases.cs) rejected damaged
copies, inconsistent metadata, missing or mixed segments and unsafe destinations.
Injected interruptions left no published partial result. Restore itself
does not register stores, drain queues or activate installations.

## Reproduce

Use PowerShell 7 on Windows and a .NET 10 SDK. The ordinary suite generates
a complete synthetic example and cleans it up. It needs no private runs or
active registrations.

```powershell
$out = Join-Path $PWD '.local/b03-review'
dotnet build tests/DataLab -c Release --artifacts-path $out
$lab = Join-Path $out 'bin/DataLab/release/DataLab.exe'
& $lab test
```

For the optional [source rehearsal](../tests/DataLab/BlockThree.cs), use an
unused destination, a configured VAW runtime at the recorded revision and a
trusted single-revision report with a full commit ID. The report directory
name supplies the operation ID. The command creates a lab using synthetic
owners and reads the runtime sources. It never replaces an existing directory.

```powershell
& $lab qualify research/runs/example-review/lab $PWD research/runs/VAW-01 (git rev-parse HEAD)
```

**Next decision.** Review the human route and allowed indexing scope in
[T14](TODO.md#pilot-the-documentation-policy-in-vaw) before Block 4.
Production adoption, Bridge migration and publication remain separate.
