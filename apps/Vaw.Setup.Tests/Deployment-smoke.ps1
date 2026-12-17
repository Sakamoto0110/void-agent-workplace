[CmdletBinding()]
param([Parameter(Mandatory)][string]$AssemblyPath,[switch]$SaveImages,
    [string]$ScratchDirectory=[IO.Path]::GetTempPath(),[string]$RuntimePath)

$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'DeploymentPanel.ps1')
. (Join-Path (Split-Path -Parent $AssemblyPath) 'Support/setup-deployment.ps1')
Initialize-DeploymentPanelTest $AssemblyPath
$store = Join-Path $ScratchDirectory ("deployment-ui-" + [guid]::NewGuid().ToString('N'))
$target = @{id='pixie'; root="$store\workspace"; type='workspace'; status='resolved'; skillsEnabled=$true}
$read = @{id=$target.id; path=$target.root; operation='deployment-view'}
$backend = {param($r) Invoke-SetupDeployment -Request $r -Target $target -InspectionOnly $false -StoreRoot $store}
$panel = New-DeploymentPanelTest $target $false $backend
Assert-DeploymentTest ($panel.FindName('EmptyTitle').Text -eq 'No deployment attempts') 'Empty journal was not identified.' $panel
Assert-DeploymentTest (![IO.Directory]::Exists($store)) 'Inspection created deployment state.'
if ($RuntimePath) {
    Import-Module (Join-Path $RuntimePath 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -DisableNameChecking
    . (Join-Path (Split-Path -Parent $AssemblyPath) 'Support/setup-catalog.ps1')
    $runtime = $target.root
    foreach ($name in 'deployment','workspace-deployment') {
        $entry = @{id=$name;version='1';available=$true}
        $state = Get-SetupCapabilityState $entry @{capabilities=@($entry)} @{policy=@()} $false
        Assert-DeploymentTest ($state.state -ceq 'frozen' -and $state.reason -match 'owner hold') "Catalog bypass for $name."
    }
    Assert-DeploymentTest (![IO.Directory]::Exists($store)) 'Catalog inspection created marker files.'
}
$events = "$store\workspace\.governance\state\deployments\test-1\events"
[void][IO.Directory]::CreateDirectory($events)
$members = @()
$plans = @{}
$checks = @{}
foreach ($id in 'engine','lib','inspector','editor') {
    $members += @{id=$id; dependsOn=@(); checks=@(@{name='compile'; publisher='local'; workflow='build'})}
    $plans[$id] = @{sourceSha='1'*40; baseSha='2'*40}
    $checks["pre/$id/0"] = @(@{
        name='compile'; publisher='local'; workflow='build'; attempt=1; run='1'; evidence='proof'
        head=$plans[$id].sourceSha; base=$plans[$id].baseSha; state=if ($id -eq 'inspector') { 'failure' } else { 'success' }
    })
}
$record = [ordered]@{
    sequence=1; previous=''; event='created'; at='2026-01-01T10:00:00+00:00'
    data=@{status='CREATED'; phase='PREFLIGHT'; retries=0; prior=@{generation=41}
        policy=@{scope='pixie'; members=$members; maxRetries=2; mode='workspace'; revision=1}
        request=@{id='test'; attempt=1; key='test-1'; previousSnapshot='e'*64; policyHash='d'*64}
        plans=$plans; checks=$checks}
}
function Write-Fixture([string]$Path,$Record) {
    [IO.File]::WriteAllText($Path,($Record | ConvertTo-Json -Depth 32 -Compress))
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
$previous = Write-Fixture "$events\00000001.json" $record
$record.sequence=2
$record.previous=$previous
$record.event='CI_FAILED'
$record.data.status='CI_FAILED'
$record.data.phase='CI_PENDING'
$digest = Write-Fixture "$events\00000002.json" $record
Assert-DeploymentBlocked { & $backend $read } 'Missing deployment journal watermark'
$watermarks = "$store\Recovery\deployment\watermarks"
[void][IO.Directory]::CreateDirectory($watermarks)
$address = '"workspace/.governance/state/deployments/test-1"'
$tag = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($address))).ToLowerInvariant()
$watermark = "$watermarks\$tag.json"
[void](Write-Fixture $watermark @{sequence=1;hash=$previous})
Assert-DeploymentTest (!(& $backend $read).verified) 'An unanchored tail was marked verified.'
[void](Write-Fixture $watermark @{sequence=2;hash=$digest})
$report = & $backend $read
Assert-DeploymentTest ($report.verified -and $report.held -and $report.digest -ceq $digest -and $report.events.Count -eq 2) 'Journal verification failed.'
Invoke-DeploymentButton $panel Refresh
Assert-DeploymentOverview $panel
foreach ($name in 'Retry','Resume','Rollback','Abort') {
    Assert-DeploymentTest (!$panel.FindName($name).IsEnabled -and !!$panel.FindName($name).ToolTip) "Unexplained or enabled action $name."
    Invoke-DeploymentButton $panel $name
}
Assert-DeploymentTest ($script:requests.Count -eq 2) 'A held command dispatched a mutation.'
if ($SaveImages) { Save-DeploymentSurface $panel "$store\held.png" }
$mutation = @{id=$target.id;path=$target.root;operation='deployment-action';key='test-1';digest=$digest;verb='rollback'}
Assert-DeploymentBlocked { & $backend $mutation } 'owner hold'
Assert-DeploymentBlocked { & $backend ($read + @{key='..\forbidden'}) } 'Invalid attempt key'
$record.previous='0'*64
[void](Write-Fixture "$events\00000002.json" $record)
Assert-DeploymentBlocked { & $backend $read } 'sequence, digest or identity mismatch'
Invoke-DeploymentButton $panel Refresh
Assert-DeploymentTest ($panel.FindName('Status').Text -eq 'Unavailable' -and !$panel.FindName('Rollback').IsEnabled) 'Failed refresh kept stale state.'
$record.previous=$previous
$record.data.status='COMPLETED'
[void](Write-Fixture "$events\00000002.json" $record)
Assert-DeploymentBlocked { & $backend $read } 'differs from its durable watermark'
$script:waitView = $report
$report.state.status = 'CI_PENDING'
$report.state.error = 'Inspector is still running.'
$report.state.nextCiPollAt = '2026-01-01T11:00:00+00:00'
$report.state.checks['pre/engine/0'][0].state = 'queued'
$report.state.checks['pre/inspector/0'][0].state = 'in_progress'
$waiting = New-DeploymentPanelTest $target $true { $script:waitView }
$cards = $waiting.FindName('Overview').Children
$details = $cards[0].Child.Children
$rows = $cards[1].Child.Children
Assert-DeploymentTest ($details[1].Text -eq $report.state.error -and $details[2].Children[1].Text -eq $report.state.nextCiPollAt -and
    $rows[1].Children[2].Text -eq 'CI   Queued' -and $rows[3].Children[2].Text -eq 'CI   Running' -and
    !$waiting.FindName('Retry').IsEnabled) 'The panel lost the pending CI status or allowed a retry.' $waiting
$report.state.status = 'CI_FAILED'
$report.state.checks['pre/inspector/0'][0].state = 'timed_out'
Invoke-DeploymentButton $waiting Refresh
Assert-DeploymentTest ($cards[1].Child.Children[3].Children[2].Text -eq 'CI   Timed out' -and
    $cards[0].Child.Children[2].Children[0].Text -eq 'Current phase') 'The panel kept stale CI wait details.' $waiting
[pscustomobject]@{status='passed'; fixture=$store; catalog=[bool]$RuntimePath
    checks='Empty, held, digest chain, interruption, CI waits, timeout, tampering, invalid key, stale display'} | ConvertTo-Json -Compress
