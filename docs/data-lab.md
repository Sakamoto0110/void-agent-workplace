# VAW data laboratory

[R02](ROADMAP.md#vaw-data) · [T04](TODO.md#model-logs-and-catalogs) · [Previous Bridge rehearsal](bridge-storage-rehearsal.md)

**Isolated prototype at `c1ed104`, 2026-12-20.** A single SQLite database
owns the records for each scope. A writer can submit directly, group events
in memory, or persist them in a rotating queue. The test uses five global
slots and three per workspace or standalone project. These are experimental
settings. Production Setup, MCP, policies and registrations are unchanged.
See the [third review](data-recovery-review.md) for the v2 migration,
source catalogs, inspection and recovery results. The earlier cost
measurements below refer to their stated revisions.

## Inspect the example

The original checkout holds the gateway example under
`research/runs/VAW-03B/lab/` and the earlier direct example under
`research/runs/VAW-03/lab/`. A fresh checkout can generate its own below.

| Path below the example root | Contents |
| --- | --- |
| `databases/main.sqlite` | Global events, projections and timeout records |
| `databases/buffers/b1.sqlite` through `b5.sqlite` | Five persistent queue segments |
| `team/.governance/databases/` | One workspace database and three segments shared by its members |
| `standalone/.governance/databases/` | An independent database and three segments |

All 14 databases passed integrity and foreign key checks. The private
example has 55 global events. Two previous research reports supplied 34
measurements. Importing each report twice produced one set of rows. All
other example data is synthetic. The demonstration drains the queues.

Open the databases read-only. Run the first query against both the global
and workspace stores to follow the same operation. The independent project
has no matching team events.

```sql
SELECT id, installation, operation, kind, outcome, sent_at, processed_at
FROM events WHERE installation='team' AND operation='op-domain' ORDER BY rowid;

SELECT json_extract(payload,'$.id') AS event_id,
       json_extract(payload,'$.sentAt') AS sent_at,
       json_extract(payload,'$.expiresAt') AS deadline, cancelled_at
FROM buffer_timeouts;
```

## From payload to table

Each segment contains a single row of control data in `segment` and
one column in `queue`. Each `payload` is a UTF-8 JSON envelope of up to
64 KiB. Timestamps use Unix milliseconds. The following example is the
expired event in the global store.

```json
{
  "id": "late",
  "installationId": "team",
  "operationId": "op-1",
  "kind": "log",
  "sentAt": 1700000000000,
  "body": { "severity": "info", "code": "work.completed", "durationMs": 123 },
  "expiresAt": 1700000005000,
  "version": 1
}
```

The host selects a store. A local store rejects a different installation.
The [writer](../apps/Vaw.Data/DataStore.cs) validates the envelope before
acceptance and again on delivery. The [domain handlers](../apps/Vaw.Data/Domain.cs)
choose parameterized statements using a closed list of kinds. A producer
cannot supply a destination table or SQL. The same event ID must keep the
same serialized content. Use globally unique IDs for events and a shared
operation ID to correlate multiple events.

| Kind | Destination and interpretation |
| --- | --- |
| `project` | `projects` records root, workspace, project, source revision and hash. |
| `bridge` | `bridge_events` and `bridge_summary` group activity by installation, workspace, project, pair, platform and scoped chat reference. The fixture supplies a digest. No chat text or native ID is required. |
| `definition` | `definitions` tracks schema or template scope, author, version, generation, artifact reference and hash. |
| `log` | `logs` stores severity, code and duration. V2 logs supply a component. V1 logs use `legacy`. |
| `operation` | `operation_sources` identifies the source and revision. [OperationTrace](../apps/Vaw.Data/OperationTrace.cs) reads a global and local history for one installation and operation. |
| `catalog` | [Catalogs.Rebuild](../apps/Vaw.Data/Catalogs.cs) adds observations to `catalog_observations`. The `catalog_current` view compares consecutive versions of the same source. |
| `plan`, `attempt` | `validation_history` joins plans and attempts by installation and plan ID. Two attempts can share a seed and revision and reach different outcomes. |
| `observation`, `decision` | `validation_timeline` links individual observations and release decisions to their attempts within one installation. A decision must also match the revision to resolve its attempt. |
| `telemetry` | The [T13 importer](../apps/Vaw.Data/Telemetry.cs) reads the data portion of `metrics.js` without executing it. Run, turn, request and step values remain separate. Request observations use the available turn timestamp. |

The caller must supply trusted metadata free of secrets. Project paths and
catalog entries are observations. They grant no permissions. The example
Bridge events exercise routing without collecting live chat identities.

## Rotation and deadlines

1. [WriteRing](../apps/Vaw.Data/WriteRing.cs) appends to the open segment.
   A batch enters a single transaction or the call accepts nothing. Reaching
   the payload byte limit, item count or maximum age seals the segment.
   A batch too large for the remaining space starts in the next segment.
2. The next generation goes to the next slot modulo pool size. The generation
   survives a flush. If that slot is occupied, submission returns false.
   The producer retains its batch and must retry later. Oversize batches fail
   validation. Byte limits cover payloads, excluding SQLite pages and sidecars.
3. A single consumer takes the oldest sealed generation. The producer can
   append to another segment while the consumer commits to the main database.
   The host runs `RunAsync` for timed draining or calls `FlushOne` explicitly.
   Age starts at the first enqueue. An idle partial batch drains on a poll.
4. If an optional event deadline has already passed when the destination
   transaction starts, it records an expired outcome and stores the payload
   and cancellation time in `buffer_timeouts`. One such table serves the
   entire pool. Reusing a slot leaves the cancellation history intact.
   Batch age alone never cancels an event.
5. The main transaction commits event identities and projections together.
   Only then can the consumer clear the segment. Replay skips matching IDs
   and rejects conflicting content, retaining the batch for inspection.

The [tests](../tests/DataLab/Cases.cs) exited child processes before enqueue
commit, before apply, after apply and during slot release. Restart discarded
uncommitted admission and applied accepted events once. Another test ran two
producer processes, a reader and a timed consumer. The suite also checked a
stalled flush, wraparound, no overwrite, missing slots and inconsistent owners.

## NekoLib.Data as the default writer

The [write session](../apps/Vaw.Data/WriteSession.cs) wraps each configured
SQLite connection in a NekoLib.Data 2.0.0 `DbSession`. The gateway handles
queue operations, event writes, timeout records and projections. SQLite
still supplies the engine, the schema setup, reads, connection settings
and checkpoints. Both paths use Microsoft.Data.Sqlite 10.0.16. The local
.NET 10 restore selected the net9.0 NekoLib.Data assembly and added only
that package. The [direct session](../tests/DataLab/DirectSession.cs)
lives in the test assembly.

The ring's `InsertPayloads` function groups up to 128 parameters per
multi-row statement. Larger submissions share one transaction across
statements, including the update of the segment counters. This is the
replacement point for a future native batch API. Destination writes retain
per-event conflict detection. All inserts name their columns. An additive
column with a default can accept an existing payload. Changes to required
fields or the wire version still require compatibility work.

The [fault test](../tests/DataLab/Cases.cs) rejected row 129 during admission
and observed an empty segment. After a successful retry it added a defaulted
column to the destination and rejected the last projection. All 129 rows
remained in the queue, with zero committed events or logs. After removing
the injected failure and reopening the store, all rows arrived once and
received the default. The two private examples also matched on event IDs,
digests, outcomes, domain projections and imported measurements. Each example
has its own store IDs, processing times and segment history.

### Gateway cost on this workstation

Tests used Windows x64, Release, .NET 10 and `DOTNET_TieredCompilation=0`.
Time columns show the median of three independent process medians. Allocation
deltas measure managed allocation volume per event. Native memory, retained
heap size and physical disk writes were outside the measurement.

The [in-memory test](../tests/DataLab/GatewayMicro.cs) used 8,192 log rows,
256 commits, eight warmups and ten alternating rounds per process. Timings
include binding, building the gateway dictionary, execution and transactions.
Both paths reused identical SQL text. Each round checked every row.

| Rows per statement | Direct ms | Gateway ms | Extra time | Extra managed bytes per event |
| --- | ---: | ---: | ---: | ---: |
| 1 | 33.274 | 37.677 | 13.23% | 696 |
| 32 | 20.171 | 21.377 | 5.98% | 208 |

The [file-backed comparison](../tests/DataLab/Benchmark.cs) held SQL,
parameter dictionaries, validation, transactions and checkpoints constant.
Each process warmed both writers, rotated cases and alternated the first
writer in seven pairs. The paired column is the median of the 21 individual
relative time differences. It can differ from the ratio of the time columns.

| Path | Events | Direct ms | Gateway ms | Paired difference | Extra managed bytes per event |
| --- | ---: | ---: | ---: | ---: | ---: |
| In-memory batch to main | 513 | 55.942 | 56.851 | +0.23% | 1,296 |
| Batch through three segments | 513 | 159.971 | 159.895 | +0.94% | 1,403 |
| Batch through five segments | 513 | 166.885 | 167.843 | +0.69% | 1,403 |
| Commit per event | 129 | 297.008 | 299.002 | +1.08% | 1,296 |

Median process write operations and bytes matched for both writers in every
file-backed case. Individual timings varied in both directions. Keep the
gateway for the lab. Measure allocations again when native batches arrive,
especially for event and projection commands in the destination transaction.
The private `VAW-03B` run stores the three pairs of JSON reports and
`summary.json`.

## Original write cost at 6dd0798

The [benchmark](../tests/DataLab/Benchmark.cs) submitted 513 synthetic log
events in Release mode on Windows x64. Each variant ran a warmup followed
by three runs in rotating order. Values below are medians. SQLite used WAL,
FULL synchronization, batches of at most 32 events and a 256 KiB payload cap
per slot. The timing includes all drains and a final FULL checkpoint per
database. It excludes initialization and validation of the resulting ID set.
Windows process counters measure bytes requested by the process. Physical
disk traffic and SSD wear were not measured.

| Admission | Slots | MiB written | Write operations | Total ms |
| --- | ---: | ---: | ---: | ---: |
| Direct commit per event | 0 | 15.23 | 7,631 | 1,321 |
| In-memory batch to main | 0 | 1.22 | 550 | 57 |
| Persistent per event | 1 | 5.74 | 2,843 | 1,222 |
| Persistent per event | 3 | 5.76 | 2,847 | 1,259 |
| Persistent per event | 5 | 5.80 | 2,857 | 1,208 |
| Persistent batch | 1 | 1.83 | 853 | 157 |
| Persistent batch | 3 | 1.86 | 863 | 167 |
| Persistent batch | 5 | 1.90 | 873 | 190 |

Batching reduced writes substantially for this payload. The cheapest option
holds events in memory until the destination transaction commits. A caller
requiring durable acceptance must wait for a successful commit to the queue
or the destination. Batching at admission requires an already available batch
or a wait before acknowledging each producer. The benchmark deliberately
drains each batch serially. It cannot establish an optimal slot count for
bursts or concurrent throughput. Extra slots provide room during slow drains.

## Reproduce

Use PowerShell 7 on Windows with a .NET SDK targeting .NET 10. Choose an
unused private directory for each new example. The tests and benchmark
clean up their temporary stores.

```powershell
$out = Join-Path $PWD '.local/b03'
dotnet build tests/DataLab -c Release --artifacts-path $out
$lab = Join-Path $out 'bin/DataLab/release/DataLab.exe'
& $lab test
& $lab bench
& $lab demo research/runs/example/lab
```

For the paired gateway study, run these commands in a new PowerShell session
after building. Adjust the output folder for a fresh run. The `bench` command
above uses the current default writer. The historical write cost table used
the direct writer at the earlier revision.

```powershell
$env:DOTNET_TieredCompilation = '0'
$lab = Join-Path $PWD '.local/b03/bin/DataLab/release/DataLab.exe'
$results = New-Item -ItemType Directory -Path 'research/runs/gateway-study'
foreach ($round in 1..3) {
    foreach ($mode in 'micro','compare') {
        & $lab $mode | Set-Content (Join-Path $results.FullName "$mode-$round.json") -Encoding utf8NoBOM
        if ($LASTEXITCODE) { throw "DataLab failed during $mode" }
    }
}
```

To replay measurements, append one or more trusted directories such as
`research/runs/VAW-01` to the demo command. The private run keeps the
benchmark output in `research/runs/VAW-03/benchmark.json` and step counts in
the [shared dashboard](../tools/README.md#research-telemetry).

## Before adoption

This prototype uses one Windows session and a trusted laboratory directory.
It assumes cooperating writers and a single owner for each main file.
Same-session mutexes coordinate the producer and consumer. A failed or
inconsistent store needs operator review. Opening a v1 lab store for writing
upgrades it. Preserve a [verified cold copy](data-recovery-review.md#inspection-and-recovery)
first. The lab expires selected details on writes. It never repairs damaged
stores or resizes a provisioned ring. Production retention, Bridge adoption
and migration of existing history each require a separate decision.
