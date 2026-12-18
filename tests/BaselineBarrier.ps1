# Invoked by BaselinePropagation.Tests.ps1 -BarrierOnly against the same
# synthetic authority, real leases and trusted operation fixtures.
$id = 'a' * 64
$other = 'b' * 64
$guard = @{BarrierId=$id;ExpectedGeneration=1;ExpectedSnapshotId=$snapshots.alpha}
$store = $locations.locations.store
$selectorPath = Join-Path $store 'current.json'
$lease = [IO.File]::Open((Join-Path $store 'locks/workspace-two.lock'),'OpenOrCreate','ReadWrite','None')
try {
    Assert-Rejected { Set-VoidAgentBaselineBarrier @common @guard -Closed $true } 'lock_busy' 'Drain existing work before closing.'
    Assert-True (-not (Get-VoidAgentBaselineBarrier @common).closed) 'Busy workers leave the selector open.'
}
finally { $lease.Dispose() }
Assert-True (Set-VoidAgentBaselineBarrier @common @guard -Closed $true).closed 'Close through the active selector.'
Assert-True (Set-VoidAgentBaselineBarrier @common @guard -Closed $true).closed 'The same close is idempotent.'
$marker = [IO.File]::ReadAllText($selectorPath)
Assert-True ($marker -notmatch '"payload"|"generation"|"snapshotId"' -and -not $marker.Contains($id)) 'No consumer selection or owner key is exposed.'
if ($LegacySchemaPath) {
    Assert-True (-not ($marker | Test-Json -SchemaFile $LegacySchemaPath -ErrorAction SilentlyContinue)) 'Older readers must reject a closed selector.'
    $legacyRoot=[IO.Path]::GetFullPath((Join-Path (Split-Path $LegacySchemaPath) '../../..'))
    $entry=Join-Path $legacyRoot 'baseline.ps1'
    $legacyInputs=@('-NoProfile','-NonInteractive','-File',$entry,'-PolicyPath',$policyPath,'-LocationsPath',$locationsPath)
    $rejected=& (Join-Path $PSHOME 'pwsh.exe') @legacyInputs -Action invoke -WorkspaceId one -Operation configure 2>&1
    Assert-True ($LASTEXITCODE -ne 0 -and ($rejected -join ' ') -match 'schema|valid|contractId') 'The legacy reader rejects the selector before invoking a handler.'
    Assert-True (-not (Test-Path (Join-Path $workspaces.one.outputRoots[0] 'configure.count'))) 'No ordinary handler ran during closure.'
}
Import-Module (Join-Path $repository 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1') -Force
Assert-True (Get-VoidAgentBaselineBarrier @common -BarrierId $id).closed 'Closed state survives a fresh reader.'
Assert-Rejected { Get-VoidAgentBaselineBarrier @common -BarrierId $other } 'owner_mismatch' 'Wrong request cannot own the barrier.'
Assert-Rejected { Get-VoidAgentBaseline @common } 'barrier_closed' 'Ordinary status cannot resolve a closed selection.'
Assert-Rejected { Sync-VoidAgentBaselineWorkspace @common -WorkspaceId one } 'barrier_closed' 'Block ordinary synchronization.'
Assert-Rejected { Invoke-VoidAgentBaselineOperation @common -WorkspaceId two -Operation configure } 'barrier_closed' 'Block ordinary operations.'
Assert-Rejected { Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 1 } 'barrier_closed' 'Block ordinary propagation.'
Assert-Rejected { Set-VoidAgentBaseline @common -ExpectedGeneration 1 -SnapshotId $snapshots.beta -Reason 'unguarded' } 'barrier_closed' 'Block ordinary activation.'
Assert-Rejected { Set-VoidAgentBaselineBarrier @common @guard -Closed $false } 'propagation_incomplete' 'No premature reopening.'
Assert-Rejected { Invoke-VoidAgentBaselineOperation @common @guard -WorkspaceId one -Operation publish } 'operation_forbidden' 'No publishing through a coordinator lease.'
$leaseFile = Join-Path $store ('admission/' + ($marker | ConvertFrom-Json).leaseSha256 + '.json')
$original = [IO.File]::ReadAllBytes($leaseFile)
try {
    [IO.File]::WriteAllText($leaseFile, '{}')
    Assert-Rejected { Get-VoidAgentBaselineBarrier @common -BarrierId $id } 'invalid' 'Corrupt lease cannot reopen.'
}
finally { [IO.File]::WriteAllBytes($leaseFile,$original) }
$blocker=Join-Path $policyRoot 'block-two'
[IO.File]::WriteAllText($blocker,'blocked')
$partial = Invoke-VoidAgentBaselinePropagation @common @propagation @guard
Assert-Equal 'incomplete' $partial.status 'Partial propagation remains nonterminal.'
Assert-Rejected { Set-VoidAgentBaselineBarrier @common @guard -Closed $false } 'propagation_incomplete' 'A failed operation keeps admission closed.'
[IO.File]::Delete($blocker)
$resumed = Invoke-VoidAgentBaselinePropagation @common @propagation @guard -ConsumerId consumer
Assert-Equal 'completed' $resumed.status 'Resume prior successful steps.'
$slot = Join-Path $workspaces.one.outputRoots[0] ('.vaw-baseline-slots/' + $snapshots.alpha.Substring(0,16))
Assert-Equal '1' ([IO.File]::ReadAllText((Join-Path $slot 'run.count'))) 'A completed step was not replayed.'
[IO.File]::WriteAllText((Join-Path $workspaces.one.root 'source.txt'),'changed')
Assert-Rejected { Set-VoidAgentBaselineBarrier @common @guard -Closed $false } 'source_changed' 'Recheck source before opening.'
Assert-Equal 'completed' (Invoke-VoidAgentBaselinePropagation @common @propagation @guard).status 'Refresh old adoption at the same generation.'
Assert-True (-not (Set-VoidAgentBaselineBarrier @common @guard -Closed $false -PlanSha256 $propagation.PlanSha256).closed) 'Reopen after proof verification.'
Assert-Equal 1 (Get-VoidAgentBaseline @common).generation 'Recovery before selection preserves generation.'
Set-VoidAgentBaselineBarrier @common @guard -Closed $true | Out-Null
Set-VoidAgentBaseline @common -BarrierId $id -ExpectedGeneration 1 -SnapshotId $snapshots.beta -Reason 'Upgrade' | Out-Null
Assert-Rejected { Get-VoidAgentBaseline @common } 'barrier_closed' 'No gap during selection.'
Assert-Equal 2 (Get-VoidAgentBaseline @common -BarrierId $id).generation 'Owner observes the new generation.'
[IO.File]::WriteAllText((Join-Path $locations.locations.beta 'payload.txt'),'invalidated newer product')
Set-VoidAgentBaseline @common -BarrierId $id -ExpectedGeneration 2 -SnapshotId $snapshots.alpha -Reason 'Restore prior' | Out-Null
$guard.ExpectedGeneration=3
Assert-Equal 'completed' (Invoke-VoidAgentBaselinePropagation @common @propagation @guard).status 'Propagate recovered generation despite broken newer inputs.'
Assert-True (-not (Set-VoidAgentBaselineBarrier @common @guard -Closed $false).closed) 'Open on recovered selection.'
Assert-Equal 3 (Get-VoidAgentBaseline @common).generation 'Recovery preserves history.'
if ($LegacySchemaPath) {
    Assert-True ([IO.File]::ReadAllText($selectorPath) | Test-Json -SchemaFile $LegacySchemaPath) 'Older readers resume after reopening.'
    $legacyStatus=& (Join-Path $PSHOME 'pwsh.exe') @legacyInputs -Action status
    Assert-True ($LASTEXITCODE -eq 0 -and ($legacyStatus | ConvertFrom-Json).generation -eq 3) 'The legacy reader sees the recovered generation.'
}
Write-Json (Join-Path $runRoot 'RESULT.json') @{status='passed';assertions=$script:assertions;runRoot=$runRoot;implementation=$implementationHashes}
Write-Output "Baseline barrier passed $script:assertions assertions in $runRoot"
