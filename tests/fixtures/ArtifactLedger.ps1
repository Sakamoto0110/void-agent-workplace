# Run inside InstanceScripts.Tests.ps1 against the disposable, registered owner only.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RuntimeRoot,
    [Parameter(Mandatory)][string]$Workspace,
    [Parameter(Mandatory)][string]$Member
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$source = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
$fixture = [IO.DirectoryInfo]::new($RuntimeRoot).Parent
if ($fixture.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
    $fixture.Name -notlike 'vaw-db-test-*' -or $fixture.LinkTarget -or
    $RuntimeRoot -ne (Join-Path $fixture.FullName 'runtime') -or
    $Workspace -ne (Join-Path $fixture.FullName 'team') -or $Member -ne (Join-Path $Workspace 'member')) {
    throw 'Expected the registered workspace test fixture.'
}

# Execute the actual source entry point with an isolated source root. Never
# redirect a live registry or let a policy supply an executable location.
foreach ($path in 'version.json','scripts/build-artifacts.ps1','scripts/bridge-maintenance.ps1',
    'schemas/platform/cleanup-policy-2.schema.json','schemas/platform/build-seed.schema.json','schemas/platform/version.schema.json',
    'src/VoidAgent.Cleanup','src/VoidAgent.Contracts','src/VoidAgent.Filesystem','src/VoidAgent.Versioning',
    'tools/databases/Write-ArtifactEvent.ps1','tools/databases/Resolve-Instance.ps1',
    'tools/databases/Invoke-Instance.ps1','tools/databases/PrivateStorage.ps1','apps/Vaw.Instances/bin/cli') {
    $destination = Join-Path $RuntimeRoot $path
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
    Copy-Item -LiteralPath (Join-Path $source $path) -Destination $destination -Recurse -Force
}
git -C $Member init -q -b main
if ($LASTEXITCODE) { throw 'Cannot prepare the synthetic member.' }
$runs = [IO.Directory]::CreateDirectory((Join-Path $Member '.local/runs')).FullName
$options = @{
    PolicyPath=(Join-Path $fixture.FullName 'cleanup.json')
    DataRoot=(Join-Path $fixture.FullName 'data')
    StoreRoot=(Join-Path $fixture.FullName 'store')
}
$policy = @{schemaVersion=2; contractId='void.workspace-cleanup/2'; mode='report'; holds=@()
    projects=@(@{root=$Member; ledgerInstallationId='team'; workRoots=@('.local/runs')
        releaseBuildOutputs=$true; finishOutputRoots=@('.local/runs')})}
[IO.File]::WriteAllText($options.PolicyPath, ($policy | ConvertTo-Json -Depth 8))
$entry = Join-Path $RuntimeRoot 'scripts/build-artifacts.ps1'
function Invoke-ArtifactFixture([string]$Action, [hashtable]$Arguments) {
    $json = & $entry -Action $Action @options @Arguments
    if ($LASTEXITCODE) { throw "Build artifact action $Action failed in the isolated ledger test. $json" }
    $json | ConvertFrom-Json
}
$ordinary = Invoke-ArtifactFixture new-item @{By='test'; Task='ordinary'; Purpose='record closure'; WorkRoot=$runs; ItemName='ordinary'}
$writer = Join-Path $RuntimeRoot 'tools/databases/Write-ArtifactEvent.ps1'
$backupWriter = "$writer.disabled"
[IO.File]::Move($writer,$backupWriter)
try {
    $null = & $entry new-item @options -WorkRoot $runs -ItemName unavailable -By test -Task offline -Purpose test
    if (!$LASTEXITCODE -or (Test-Path (Join-Path $runs 'unavailable'))) { throw 'Registration was left behind without a writer.' }
    $null = & $entry close-item @options -Path $ordinary.path -Outcome succeeded
    if (!$LASTEXITCODE) { throw 'The missing ledger acknowledgement was ignored.' }
    $pendingClose = (Invoke-ArtifactFixture plan @{}).items | Where-Object path -EQ $ordinary.path
    if ('ledger_acknowledgement_pending' -notin $pendingClose.reasons) { throw 'Pending local closure was not protected.' }
} finally { [IO.File]::Move($backupWriter,$writer) }
$closed = Invoke-ArtifactFixture close-item @{Path=$ordinary.path; Outcome='succeeded'}
if ($closed.record.closedAt -ne $pendingClose.closedAt -or $closed.record.PSObject.Properties['closurePending']) {
    throw 'Ledger retry changed the original close or left it pending.'
}
$seed = Join-Path $Member 'seed.json'
[IO.File]::WriteAllText($seed, (@{contractId='void.build-seed/1'; revision='fixture-v1'; workingDirectory=$Member
    command='create scratch.txt'; toolchain='PowerShell 7'; validation='Verify the ledger sequence'} | ConvertTo-Json))
$build = @{By='test'; Task='t1'; Purpose='verification'; WorkRoot=$runs
    ItemName='build1'; OutputKind='build'; TemporaryOnly=$true}
$expected = Join-Path $runs 'build1'
$main = Join-Path $Workspace '.governance/databases/main.sqlite'
$previous = (Get-FileHash -LiteralPath $main).Hash
$null = & $entry new-item @options @build
if (!$LASTEXITCODE -or (Test-Path -LiteralPath $expected) -or (Get-FileHash -LiteralPath $main).Hash -cne $previous) {
    throw 'Missing seed created a registration or changed the ledger.'
}
$item = Invoke-ArtifactFixture new-item ($build + @{SeedPath=$seed})
if ($item.path -ne $expected) { throw 'Unexpected artifact location.' }
[IO.File]::WriteAllText((Join-Path $expected 'scratch.txt'), 'intermediate')
$usage = Invoke-ArtifactFixture use @{Path=$expected; By='consumer'; Task='inspect'; Purpose='review output'}
$proof = Join-Path $Member 'verification.txt'
[IO.File]::WriteAllText($proof,'passed')
$finish = @{By='test'; Task='t1'; Path=$expected; OutputId=$item.record.outputId; Outcome='succeeded'; EvidencePath=$proof}
$previous = (Get-FileHash -LiteralPath $main).Hash
$null = Invoke-ArtifactFixture plan @{}
$preview = Invoke-ArtifactFixture finish-output $finish
if ($preview.status -ne 'report_only' -or $preview.eligible -or 'declared_use' -notin $preview.reasons) {
    throw 'The reader was absent from the preview.'
}
if ((Get-FileHash -LiteralPath $main).Hash -cne $previous) { throw 'A report updated the artifact ledger.' }
$null = Invoke-ArtifactFixture release @{Path=$expected; UseId=$usage.useId}
$finish.Apply = $true
$result = Invoke-ArtifactFixture finish-output $finish
if ($result.status -ne 'released' -or (Test-Path -LiteralPath $expected) -or
    !(Test-Path -LiteralPath $proof) -or !(Test-Path -LiteralPath $seed)) {
    throw "Unexpected finish result. $result"
}
# Simulate interruption after the insert and before the acknowledgement.
$saved = Get-Content -LiteralPath $result.receipt -Raw | ConvertFrom-Json
if ($saved.ledgerPending) { throw 'The original ledger write was not acknowledged.' }
$saved.ledgerPending = $true
[IO.File]::WriteAllText($result.receipt, ($saved | ConvertTo-Json -Depth 10))
$retry = Invoke-ArtifactFixture finish-output $finish
if ($retry.status -ne 'already_absent' -or (Get-Content -Raw -LiteralPath $result.receipt | ConvertFrom-Json).ledgerPending) {
    throw 'Ledger replay failed.'
}
$verify = @'
from pathlib import Path
import sqlite3, sys
with sqlite3.connect(Path(sys.argv[1]).as_uri() + "?mode=ro&immutable=1", uri=True) as db:
    rows = db.execute("SELECT event FROM artifact_events WHERE installation='team' AND project='member' AND artifact_id=? ORDER BY sequence", (sys.argv[2],))
    events = [row[0] for row in rows]
    if events != ['registered','used','released','removing','removed']:
        raise RuntimeError(f"Unexpected event history: {events}")
'@
$verify | python - $main $item.record.artifactId
if ($LASTEXITCODE) { throw 'Incorrect lifecycle in the local ledger.' }
'PASS build artifact registration, read-only preview, release, removal and persistent member history'
