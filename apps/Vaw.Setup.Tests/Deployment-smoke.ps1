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
$testRuntime = $null
$backend = {param($r) Invoke-SetupDeployment -Request $r -Target $target -InspectionOnly $false -StoreRoot $store -RuntimeRoot $testRuntime}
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
if ($RuntimePath) {
    # Only the selected host's private record can release the global hold.
    # All fixture files live under this run's disposable directory.
    $testRuntime = [IO.Path]::GetFullPath("$store\host")
    $frozen = [IO.Directory]::CreateDirectory("$testRuntime\policies\frozen-capabilities").FullName
    $decisions = [IO.Directory]::CreateDirectory("$testRuntime\policies\deployment").FullName
    [IO.File]::WriteAllText("$frozen\workspace-deployment",'Legacy route held')
    $header = "VAW deployment/1`nreleased`n54dd185229fc3960d0c48ff65e359c1e662421c5`n"
    [IO.File]::WriteAllText("$decisions\owner-release",$header + $target.root + "`n")
    Assert-DeploymentTest ((& $backend ($read + @{held=$false; canMutate=$true; runtimeRoot=$target.root})).held) 'A project overrode the runtime hold.'
    [IO.File]::WriteAllText("$decisions\owner-release",$header + $testRuntime + "`n")
    $released = & $backend $read
    Assert-DeploymentTest ($released.held -is [bool] -and !$released.held -and $released.canMutate -is [bool] -and
        !$released.canMutate -and $released.hostedExecution -ceq 'not_configured' -and $released.verified -and
        $released.digest -ceq $digest) 'Owner release changed the journal or granted installation authority.'
    Assert-DeploymentBlocked { & $backend ($mutation + @{canMutate=$true; TestGateway='simulated'}) } 'requires installation authority'
    $runtime = $testRuntime
    foreach ($name in 'deployment','workspace-deployment') {
        $entry = @{id=$name;version='1';available=$true}
        $state = Get-SetupCapabilityState $entry @{capabilities=@($entry)} @{policy=@()} $false
        if ($name -ceq 'deployment') {
            Assert-DeploymentTest ($state.state -ceq 'blocked' -and $state.reason -match 'installation authority') 'The catalog granted deployment authority.'
        } else {
            Assert-DeploymentTest ($state.state -ceq 'frozen' -and $state.reason -match 'owner hold') 'The legacy hold was lifted.'
        }
    }
    Invoke-DeploymentButton $panel Refresh
    $generation = $panel.FindName('Overview').Children[0].Child.Children[2].Children[1].Text
    Assert-DeploymentTest ($panel.FindName('Status').Text -ceq 'Owner hold released' -and
        $panel.FindName('Notice').Text -match 'requires installation authority' -and $generation -match 'No activation receipt') 'Released view misreported authority or activation.' $panel
    $observations = $script:requests.Count
    foreach ($name in 'Retry','Resume','Rollback','Abort') {
        Assert-DeploymentTest (!$panel.FindName($name).IsEnabled -and $panel.FindName($name).ToolTip -match 'installation authority') "Unexpected control $name after owner release."
        Invoke-DeploymentButton $panel $name
    }
    Assert-DeploymentTest ($script:requests.Count -eq $observations) 'An unauthorized action reached the backend after release.'
    $target.deploymentBinding=@{state='bound';ownerId=$target.id;mode='workspace';members=@('engine','editor')}
    Invoke-DeploymentButton $panel Refresh
    Assert-DeploymentTest ($panel.FindName('Status').Text -ceq 'Locally bound' -and
        $panel.FindName('Notice').Text -match 'GitHub App' -and !$panel.FindName('Retry').IsEnabled) 'Local binding granted or obscured execution authority.' $panel
    Assert-DeploymentBlocked { & $backend $mutation } 'GitHub App'
    $target.deploymentBinding=@{state='stale'}
    Invoke-DeploymentButton $panel Refresh
    Assert-DeploymentTest ($panel.FindName('Status').Text -ceq 'Review binding' -and !$panel.FindName('Retry').IsEnabled) 'Binding drift was hidden.' $panel
    [IO.File]::WriteAllText("$frozen\deployment",'Restore hold')
    Invoke-DeploymentButton $panel Refresh
    Assert-DeploymentTest ($panel.FindName('Status').Text -ceq 'Owner hold') 'The new hold did not take precedence over the recorded release.'
    $target.Remove('deploymentBinding')
}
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

# Exercise timer ticks deterministically without a visible window or a real wait.
$poll = $script:panelType.GetMethod('PollJournalAsync',[Reflection.BindingFlags]'NonPublic,Instance')
function Invoke-JournalTick { [void]$poll.Invoke($waiting,$null).GetAwaiter().GetResult() }
$waiting.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.FrameworkElement]::LoadedEvent,$waiting))
$before = $script:requests.Count
$unchanged = $cards[0]
Invoke-JournalTick
Assert-DeploymentTest ($script:requests.Count -eq $before+1 -and [object]::ReferenceEquals($cards[0],$unchanged)) 'Background read replaced an unchanged page.'
$report.state.status = 'PR_PENDING'
$report.state.error = 'Review pending.'
$report.state.checks['pre/engine/0'][0].hosted = @{
    repositoryId=5; workflowId=7; jobId=91; checkId=92; event='pull_request'
    workflowHead='1'*40; previewSha='a'*40; checkedSha='b'*40; tree='c'*40
}
Invoke-JournalTick
$ci = $waiting.FindName('Builds').Children[0].Child.Children
$fields = @{}
foreach ($line in $ci) {
    if ($line -is [Windows.Controls.Grid]) { $fields[$line.Children[0].Text]=$line.Children[1].Text }
}
Assert-DeploymentTest ($fields['PR preview SHA'] -ceq ('a'*40) -and $fields['Tested commit SHA'] -ceq ('b'*40) -and
    $fields['Tested tree SHA'] -ceq ('c'*40) -and $fields['Workflow head SHA'] -ceq ('1'*40) -and
    $fields['Job / check ID'] -ceq '91  /  92') 'Hosted CI identities were conflated.'
$report.state.status='RUNNING'
$report.state.error=$null
$report.state.phase='VERIFY_RELEASES'
$report.state.drafts=@{engine=@{id='17'; tag='v2'; version='2'; target='3'*40; digest='4'*64; assets=@{'sdk.zip'='5'*64}}}
Invoke-JournalTick
$release = $waiting.FindName('Releases').Children[0].Child.Children
Assert-DeploymentTest ($cards[1].Child.Children[1].Children[3].Text -eq 'Draft' -and
    $release[4].Children[0].Text -eq 'Draft receipt' -and $release[5].Children[1].Text -ceq ('3'*40) -and
    $release[7].Children[1].Text -ceq ('5'*64) -and !$waiting.FindName('Resume').IsEnabled) 'Draft receipt was unclear or enabled a held action.'
$waiting.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.FrameworkElement]::UnloadedEvent,$waiting))
Invoke-JournalTick
Assert-DeploymentTest ($script:requests.Count -eq $before+3 -and
    !@($script:requests | Where-Object operation -ne 'deployment-view').Count) 'Polling outlived the view or dispatched an operation.'
[pscustomobject]@{status='passed'; fixture=$store; catalog=[bool]$RuntimePath; ownerRelease=[bool]$RuntimePath
    checks='Empty, held, digest chain, interruption, CI waits, timeout, tampering, invalid key, stale display, automatic refresh, hosted CI, drafts'} | ConvertTo-Json -Compress
