# Installed VAW tools

Manage local SQLite stores with the [database scripts](databases/README.md).
Building the desktop tools leaves every instance untouched.

Double-click **`Build.bat`** in this folder to run `Build.ps1` with Windows
PowerShell 5.1. The window waits for a keypress after success or failure.
Use a clean Windows x64 Git clone in a permanent directory outside `.local`
without links or junctions. From a terminal at the clone root, run the following
command for the same build.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Build.ps1
```

The execution policy applies to this process only. If your shell already
allows local scripts, `.\tools\Build.ps1` also works. Git must be on `PATH`.
The build checks the Git revision, publishes three self-contained executables,
verifies the package and selects the local deployment host. Open Control Center with `Vaw.Setup.exe`
here to manage installations, deployments and the MCP Bridge.

| Path under `tools/` | Purpose |
| --- | --- |
| `Vaw.Setup.exe` | Control Center. Run `.\Vaw.Setup.exe --verify-package` to check the local copy without opening the UI. |
| `Support/`, `runtime/`, `powershell/` | Backend scripts, portable runtime and shell shipped with this build. |
| `bridge/Vaw.Bridge.exe` | MCP server started by a client with its role and VAW root. Manage it from **MCP** in Control Center. |
| `vaw/deployment/win-x64/Vaw.Deployment.Agent.exe` | The single deployment host. The runtime checks its source revision and SHA-256 against the active selector. |
| `vaw/dotnet/` | Local SDK cache, used when an appropriate SDK is missing. |
| `vaw/desktop-files.json` | Checksums of the installed Setup, Bridge, support scripts and bundled runtime. |

## Research telemetry

Use [Write-Report.ps1](telemetry/Write-Report.ps1) with PowerShell 7 to
record supplied counts. Open `research/runs/telemetry.html` locally in the
browser and choose a run. Each run has its own key and private measurements.
The writer does not read client sessions or require a Setup build.

```powershell
$directory = New-Item -ItemType Directory -Force research/runs
$report = Join-Path $directory.FullName 'telemetry.html'
$run = @{ Path = $report; Dashboard = $true; RunKey = 'demo-01'; RunId = 'Pilot 01'; Tokenizer = 'o200k_base' }
./tools/telemetry/Write-Report.ps1 @run -ObservedAt ([DateTimeOffset]::Now) -Counts @{ Original = 28 } -Steps @(
    @{ Id = 'lookup-1'; Name = 'Contract lookup'; Tokens = 144; Milliseconds = 42 }
)
./tools/telemetry/Write-Report.ps1 @run -ObservedAt ([DateTimeOffset]::Now) -Counts @{ Prepared = 172 } -Steps @(
    @{ Id = 'check-1'; Name = 'Revision check'; Tokens = 24 }
)
```

These are example values. Use a single writer and short labels without private
content. A new step ID adds a row. Replaying an identical step leaves one row.
Give each retry a distinct ID. Run counts replace the supplied fields and
preserve omitted fields. They can overlap with individual measurements.
Use `@{ Tokens = 51; Source = 'Reported' }` for a reported count or
`'Estimated'` with a short `Method` for an estimate. Omit unavailable counts.

The writer creates the HTML once. Each minute the page reads
`telemetry-index.js` and loads `<RunKey>/metrics.js` only for a changed
selection or revision. Existing operations retain their rows. New operations
appear first. Use **Pause** or **Refresh** for manual inspection. These local
files execute as scripts. Keep the directory private, trusted and outside Git.
Use one writer per directory. No server or browser permissions are required.

Omit both `-Dashboard` and `-RunKey` to create a standalone report at a
separate path. To import one, run
`./tools/telemetry/Import-ResearchReport.ps1 -Path $report -RunKey old-01 -SourcePath $archive`.
The importer preserves the original.

### Replay the VAW documentation question

Use PowerShell 7.2 or later from a clean checkout. Give each run a new key.
The [pilot](telemetry/Measure-DocumentationPilot.ps1) takes an original
text question and a supplied visible answer in memory. It uses the project's
English lookup, a compressed handoff if current, the decision section and
one evidence section. It counts the assembled text once, with blank lines
between sections. It makes no model request. Timings measure local work.

```powershell
$directory = New-Item -ItemType Directory -Force research/runs
$report = Join-Path $directory.FullName 'telemetry.html'
$turn = @{ Id = 'demo-01'; Client = 'Offline'; Revision = (git rev-parse HEAD) }
$replay = @{
    Path = $report; Dashboard = $true; RunKey = 'pilot-01'
    RunId = 'VAW documentation pilot'; Turn = $turn
    Question = 'Meu chat está pareado. Está escutando?'
    Answer = 'Pairing saves a chat. A current Listening label requires a reported wait.'
}
./tools/telemetry/Measure-DocumentationPilot.ps1 @replay -Python python
```

Python needs an installed `tiktoken` with cached `o200k_base` ranks. A missing
tokenizer leaves local counts unavailable. Omit `-Python` to run with just
timings. Keep real input and answers out of saved commands, logs and labels.
The private `research/runs/` directory is ignored by Git.

### Optional client counters

For a real turn, supply its actual ID, client, source revision and optional
model in `$turn` **before** creating the report. The [Codex reader](telemetry/Read-CodexUsage.ps1)
requires a specific local JSONL file and turn UUID. It filters for the turn
boundaries and cumulative counters. It subtracts the preceding observation
and counts cached input within input. Missing baselines, resets and ambiguous
boundaries make the measurement unavailable. An observation is a change in
counters. It cannot identify individual requests.

```powershell
$turn = @{ Id = [string]$turnId; Client = 'Codex'; Revision = (git rev-parse HEAD) }
$turn.Usage = ./tools/telemetry/Read-CodexUsage.ps1 -Path $sessionPath -TurnId $turnId
$replay.Turn = $turn
$replay.RunKey = 'pilot-live-01'
./tools/telemetry/Measure-DocumentationPilot.ps1 @replay -Python python
./tools/telemetry/Update-CodexReport.ps1 -Dashboard -RunKey $replay.RunKey -Path $report -SessionPath $sessionPath -TurnId $turnId -WatchMinutes 10
```

The [updater](telemetry/Update-CodexReport.ps1) checks once by default.
With a time limit it checks each minute until completion or timeout. It
preserves the last valid snapshot during a partial write. Use one writer at
a time. Repeating the command resumes the same turn. The timer in the browser
works independently and never reads the session.

For individually metered calls, pass `Turn.Requests` to the writer as an array
of records with `Id`, optional `RetryOf`, `InputTokens`, `CachedInputTokens`
and `OutputTokens`. A retry gets its own ID and points to the preceding attempt.
Use `RequestId`, `ParentId`, `Outcome` and `Milliseconds` on steps where known.
IDs are stable within the run. Display turn totals in preference to per-call
sums. Keep missing values, attachments and unobserved processing unallocated.
Only the selected metadata fields enter the report. Use non-sensitive IDs,
operation labels, methods and short reasons for missing measurements.

## Dependencies

Setup requires its own portable [PowerShell 7.6.9](https://github.com/PowerShell/PowerShell/releases/tag/v7.6.9)
even if a different PowerShell is on `PATH`. The bootstrap verifies the
download with SHA-256 and checks the installed files before reuse.
It uses the local .NET 10 SDK or an installed stable .NET 10 SDK on `PATH`.
If neither is available it downloads the Windows x64 SDK 10.0.405 from
Microsoft and checks its SHA-512 against the value pinned from the
[.NET 10 release metadata](https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/10.0/releases.json).
SDK selection is confined to the build process.

To supply the archives yourself, pass `-PowerShellArchive` and `-DotNetArchive`
with paths to the corresponding ZIPs. The same checks apply. A verified local
PowerShell or the cached SDK 10.0.405 takes precedence over its archive.
NuGet restore still needs a package source or a populated cache.

## Updating a clone

Close Setup and any clients running the installed Bridge, then rerun the
build after pulling changes. Keep private data outside the packaged directories.
The build checks the installed files against the inventory and stops on
unexpected changes. A legacy installation without an inventory may still
contain source-only plans excluded from RC2. When the build reports an
extra file, stop and review it locally. Keep the previous installation for
recovery and qualify a fresh clone separately. The first compatible update
of a legacy installation preserves the previous desktop files in
`recovery/tooling-legacy.zip`. If an update is interrupted, inspect
`recovery/tooling-update/` and `registry/deployment-host/current.json`
before retrying.

Use `powershell/pwsh.exe` in **Runtime settings** and `bridge/Vaw.Bridge.exe`
in MCP client registrations. The [host installer](../operations/Install-DeploymentHost.ps1)
preserves the previous binary and its selector in
`recovery/deployment-host/previous/` under the VAW root. No client runs that copy.
Review installations that pin the previous host digest before deploying.
Building leaves deployment approvals, MCP registrations and project settings
unchanged. The build owns `.local/build-tools/` only for its duration. If that
directory already exists, the build stops and preserves its contents.
Avoid deleting ignored files under `tools/`. A normal rebuild under `apps/`
leaves installed files unchanged.
