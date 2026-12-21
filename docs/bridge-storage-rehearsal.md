# Block 2 review · Bridge storage

[Roadmap](ROADMAP.md#bridge-storage) · [Tasks](TODO.md#collect-bridge-activity-locally) · [Table ownership](bridge-storage-boundary.md)

**Historical rehearsal.** The isolated rehearsal passed on Windows x64 on
2026-12-20. It left RC1 in place. The subsequent
[managed instance transition](../tools/databases/README.md) uses a different
catalog version and integrates the Bridge into each owner's main database.

Report `VAW-CR-R01-01` consolidates the three children of `VAW-R01`.

| Task | Revision | Evidence |
| --- | --- | --- |
| VAW-T01 | `ffe6215` | [Selection and retention model](research-pilot.md#storage), including move and path reuse cases |
| VAW-T02 | `79d8810` | [Local collection](#local-collection) with SQLite and two MCP roles |
| VAW-T03 | `79d8810` | [Offline transition and removal](#offline-transition-and-removal) with fault injection |

## Local collection

Two test clients started the Bridge executable over stdio as Codex and
Claude. They joined from different Git repositories in a four-member
workspace and exchanged questions and replies in both directions.
The workspace had one database, its members had none, and an independent
project with the same repository name saw none of those messages. This
test used a disposable activation registry and a test policy guard. It
did not start desktop conversations.

| Condition | Observed result |
| --- | --- |
| A listener lease expired | The participant lost its listening state. |
| A selected member lost permission | The pairing was blocked. |
| The workspace store disappeared, was swapped or lost its ownership proof | The workspace failed closed. A standalone chat on the same transport still worked. |
| A local transaction rolled back | No administrative event escaped the transaction. |
| The audit writer was busy or stopped after global commit but before acknowledgement | The local outbox retried. Stable event IDs prevented a second global row. |
| The runtime had no scoped transition | The RC1 workspace suite passed reconnect, policy changes, bidirectional delivery and filtered export. |

The [collector](../apps/Vaw.Bridge/BridgeStore.Audit.cs) sends only the event
ID, installation ID, affected pairing ID, action and time to
`mcp/bridge-audit.sqlite`. The installation keeps its own messages and
outbox. A failed delivery can wait until the next local operation. Uninstall
must deliver pending events before removing the store.

## Offline transition and removal

The [controller](../tools/bridge-storage/Invoke-Transition.ps1) requires a
marked temporary runtime and its isolated owners. It takes the maintenance
lease and exclusive lock. The [partitioner](../tools/bridge-storage/migrate.py)
builds fresh local files from each owner's records. The original cold file
stays intact in the sandbox. Copying the entire database to each project
would risk leaving other projects' content in unused pages.

* **Closed RC1 copy.** The test copied one checkpointed file as bytes.
  It redirected locations inside the copy to disposable roots. The fixture
  covered multiple owners, closed pairings, messages and removal
  records. After interruption and resume, the combined owner rows matched
  the relocated input, including row IDs. No closed pair reopened.
  Interrupting rollback and resuming it removed the new stores and left
  the initial fixture byte-identical. The supplied original also matched
  its starting bytes.
* **Synthetic activity.** Six migration tests included pending requests,
  collected replies, retained and transient text, duplicate errors, a
  disabled member, an empty owner and launch records. The three-owner case
  interrupted each of ten steps in each direction. Comparison preserved
  durable rows and discarded old listener leases. The suite also covered
  partial staging, missing optional tables and unsafe or unresolved inputs.
* **Uninstall.** The Setup test exercised the activation backend in a
  disposable runtime. Ordinary removal retired the store. Permanent removal
  deleted owned governance, both directly and after ordinary removal.
  Interrupted removal required a new parent review. The global audit survived.
  Pre-existing governance and unrelated installations stayed intact.

**Rollback ends at the first new write.** The offline reversal checks the
original and staged state. Changed stores or audit activity block rollback.
Restoring an older copy after that point could silently discard new work.
Keep writers stopped until the decision to accept or reverse the switch.

## Reproduce

Use Windows x64, PowerShell 7.2+, Git, the .NET 10 SDK and CPython 3.11+
from the repository root. The uninstall test also requires a built
[tools runtime](../tools/README.md). The tests create disposable owners.

```powershell
$out = Join-Path $PWD '.local/b02'
foreach ($project in 'apps/Vaw.Bridge','apps/Vaw.Setup','apps/Vaw.Setup.Tests/BridgeFixture.csproj') {
    dotnet build $project --artifacts-path $out -p:TreatWarningsAsErrors=true
    if ($LASTEXITCODE) { throw "Build failed for $project" }
}
$bridge = Join-Path $out 'bin/Vaw.Bridge/debug/Vaw.Bridge.exe'
$fixture = Join-Path $out 'bin/BridgeFixture/debug/BridgeFixture.exe'
./tests/BridgeStorageBoundary.Tests.ps1
dotnet run --project tests/BridgeAudit --artifacts-path $out
python -B tests/bridge-migration.py
python -B apps/Vaw.Setup.Tests/scoped-storage-smoke.py --bridge $bridge --fixture $fixture
python -B apps/Vaw.Setup.Tests/workspace-bridge-smoke.py $bridge $fixture
python -B apps/Vaw.Setup.Tests/workspace-uninstall-smoke.py tools --source . --scoped-bridge $bridge
```

For the private history case, supply an authorized cold RC1 file with
all pairings closed and no SQLite sidecars to
`python -B apps/Vaw.Setup.Tests/scoped-storage-smoke.py --closed-rc1 <file>`.
Keep that file outside Git. The public synthetic cases run independently.

## Measurements and next decision

Open the private `research/runs/telemetry.html` and select `VAW-02`.
The [writer](../tools/README.md#research-telemetry) at `0219967` keeps one
HTML page for both blocks. Chrome loaded only the index on an unchanged
refresh. A new measurement added one row while preserving previous rows,
counter elements, scroll position and expanded details. The HTML remained
byte-identical. Turn usage covers the observed parent turn. Test durations
do not imply individual token counts. Missing measurements stay unavailable.

Review the results before [Block 3](TODO.md#model-logs-and-catalogs).
Production adoption requires a separate installer path, including provisioning
new owners, updating mappings after moves, draining old servers and verifying
the installed clients before reopening writes. Decide how long to retain
retired stores and global audit events. The rehearsal controller deliberately
refuses a live runtime. No production reset, package release or publication
was performed.
