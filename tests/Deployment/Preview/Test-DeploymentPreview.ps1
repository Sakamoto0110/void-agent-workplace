# Offline contract checks. All files belong to this run's disposable fixture.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ScratchDirectory, [switch]$ReadCampaign,
    [ValidatePattern('(?-i)\Alab-admin-[a-z0-9][a-z0-9-]{0,53}\z')][string]$Session)
$ErrorActionPreference='Stop'
if ($ReadCampaign.IsPresent -ne [bool]$Session) {
    throw 'Use -ReadCampaign with the same -Session as the isolated B06 panel test.'
}
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$fixture=[IO.Path]::GetFullPath((Join-Path $ScratchDirectory ('preview-'+[guid]::NewGuid().ToString('N'))))
$runtime=Join-Path $fixture 'source'
$run=Join-Path $fixture 'project'
[void][IO.Directory]::CreateDirectory($run)
# Exercise both states independently of the machine owner's decision.
foreach ($path in 'vaw.ps1','scripts/deployment.ps1','src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1',
    'src/VoidAgent.Activation/Activity.ps1','schemas/platform/deployment-policy.schema.json',
    'schemas/platform/deployment-request.schema.json') {
    $destination=Join-Path $runtime $path
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
    [IO.File]::Copy((Join-Path $source $path),$destination)
}
$tests=[Collections.Generic.List[string]]::new()

function Write-PreviewDocument([string]$Name,$Data) {
    $path=Join-Path $run $Name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    if ($Data -isnot [string]) { $Data=$Data|ConvertTo-Json -Depth 32 -Compress }
    [IO.File]::WriteAllText($path,$Data)
    (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Assert-Preview([bool]$Condition,[string]$Label) {
    if (!$Condition) {throw "Failed $Label"}
    $tests.Add($Label)
}
function Assert-PreviewDenied([string]$Name,[scriptblock]$Probe,[string]$Pattern='.') {
    try {& $Probe|Out-Null}
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        $tests.Add($Name)
        return
    }
    throw "Unexpectedly accepted $Name"
}
function Get-Preview([string]$Action='plan',[hashtable]$Options=@{PolicyPath='policy.json';RequestPath='request.json'}) {
    & "$runtime/scripts/deployment.ps1" -RepositoryPath $run -Action $Action @Options |ConvertFrom-Json -AsHashtable
}
function New-PreviewPolicy([string]$Mode) {
    $ids=if ($Mode -eq 'workspace') {'lib','engine','inspector','editor'} else {'engine'}
    $members=@(foreach ($id in $ids) {
        $dependencies=@(switch ($id) {'inspector' {'lib'} 'editor' {'engine','inspector'}})
        [ordered]@{
            id=$id; repository="projects/$id"; sourceBranch='candidate'; remote="remotes/$id"
            baseBranch='main'; mergeMethod='merge'; package=$id; dependsOn=$dependencies
            checks=@([ordered]@{name='compile';publisher='local';workflow='test'})
            platforms=@('x64');configurations=@('Release');tests=@('smoke');ciExemption=''
        }
    })
    [ordered]@{
        contractId='deployment/1'; scope=if($Mode -eq 'project'){'engine'}else{'pixie'}
        mode=$Mode;revision=1;members=$members;consumers=@([ordered]@{id='sdk';products=@($ids)})
        recipes=@([ordered]@{path='recipe';sha256=$recipeHash}); maxRetries=3;timeoutSeconds=120
        allowedEffects=@('build','push','integrate','publish','activate','recover')
        membership=@($ids);parentWorkspace=$null
    }
}
function New-PreviewRequest($Policy) {
    $sha=Write-PreviewDocument policy.json $Policy
    [ordered]@{
        id='release';attempt=1;policyHash=$sha;expectedGeneration=41;previousSnapshot=$snapshot
        sources=@(foreach($m in $Policy.members) {
            [ordered]@{id=$m.id;head='a'*40;base='b'*40;version='1.2.3';topic='topic/change'}
        })
        supersedes=$null;key='release-1'
    }
}
function New-PreviewCiWait {
    [ordered]@{
        progressSeconds=60;warningSeconds=120;missingSeconds=30
        queueSeconds=86400;runSeconds=120;unavailableSeconds=1
    }
}
function Get-PreviewTree {
    @(Get-ChildItem -LiteralPath $run -File -Force -Recurse|Sort-Object FullName|ForEach-Object {
        "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)"
    }) -join [Environment]::NewLine
}
$recipeHash=Write-PreviewDocument recipe 'This text must never be executed.'
$prior=[ordered]@{scope='pixie';policy='c'*64;packages=@{}}
$snapshot=Write-PreviewDocument snapshot.json $prior
foreach($mode in 'project','workspace') {
    $p=New-PreviewPolicy $mode
    $q=New-PreviewRequest $p
    [void](Write-PreviewDocument request.json $q)
    $before=Get-PreviewTree
    $plan=& "$runtime/vaw.ps1" deployment plan -RepositoryPath $run -PolicyPath policy.json -RequestPath request.json |ConvertFrom-Json -AsHashtable
    $order=if ($mode -eq 'workspace') {'engine lib inspector editor'} else {'engine'}
    Assert-Preview ($plan.status -ceq 'preview-only' -and $plan.mode -ceq $mode -and ($plan.order -join ' ') -ceq $order -and
        $plan.held -and !$plan.canMutate -and !$plan.verified -and $plan.policyFileSha256 -ceq $q.policyHash) "$mode topology and candidate"
    Assert-Preview ($before -ceq (Get-PreviewTree)) "$mode read only"
    $wait=$plan.ciWaitByMember.engine
    Assert-Preview ($wait.progressSeconds -eq 1800 -and $wait.warningSeconds -eq 3600 -and
        $wait.missingSeconds -eq 900 -and $wait.queueSeconds -eq 21600 -and
        $wait.runSeconds -eq 21600 -and $wait.unavailableSeconds -eq 900 -and
        !$plan.members[0].Contains('ciWait')) "$mode legacy CI defaults without changing policy"
    $p.members[0].ciWait=New-PreviewCiWait
    $changed=New-PreviewRequest $p
    Assert-PreviewDenied "$mode stale CI budget pin" { Get-Preview } 'canonical policy bytes'
    [void](Write-PreviewDocument request.json $changed)
    $custom=Get-Preview
    Assert-Preview ($custom.ciWaitByMember[$p.members[0].id].runSeconds -eq 120 -and
        ($mode -eq 'project' -or $custom.ciWaitByMember.engine.runSeconds -eq 21600) -and
        $custom.policyFileSha256 -ceq $changed.policyHash) "$mode member-specific CI budget"
}
$policyOptions=@{PolicyPath='policy.json'}
$p=New-PreviewPolicy workspace
foreach ($index in 0,2) {
    $p.members[$index].sourceBranch='main'
    $p.members[$index].retainRelease=[ordered]@{id="stable-$index";tag='v1.2.3';version='1.2.3';commit='c'*40}
}
$q=New-PreviewRequest $p
foreach ($index in 0,2) { $q.sources[$index].head=$q.sources[$index].base }
[void](Write-PreviewDocument request.json $q)
$preview=Get-Preview
Assert-Preview ($preview.members[0].retainRelease.commit -ceq ('c'*40) -and
    $preview.request.sources[0].head -ceq ('b'*40)) 'retain tagged bytes with newer CI base'
$q.sources[0].head='a'*40
[void](Write-PreviewDocument request.json $q)
Assert-PreviewDenied 'changed retained source' {Get-Preview} 'unchanged source'
$q.sources[0].head=$q.sources[0].base
$q.sources[2].version='1.2.4'
[void](Write-PreviewDocument request.json $q)
Assert-PreviewDenied 'retained version drift' {Get-Preview} 'selected version'
$p.members[0].Remove('retainRelease')
[void](Write-PreviewDocument policy.json $p)
Assert-PreviewDenied 'retaining a dependent across a rebuilt input' {Get-Preview plan $policyOptions} 'unchanged dependencies'
$badWaits=[ordered]@{
    'null'={$p.members[0].ciWait=$null}
    'missing field'={$wait.Remove('queueSeconds')}
    'unrecognized field'={$wait.timeout=120}
    'zero duration'={$wait.unavailableSeconds=0}
    'excessive duration'={$wait.queueSeconds=86401}
    'numeric string'={$wait.missingSeconds='40'}
    'fraction'={$wait.progressSeconds=1.5}
    'noncanonical order'={$wait.Remove('missingSeconds');$wait.missingSeconds=30}
    'progress at warning'={$wait.progressSeconds=120}
    'warning after run'={$wait.runSeconds=119}
}
foreach ($change in $badWaits.GetEnumerator()) {
    $p=New-PreviewPolicy workspace
    $wait=New-PreviewCiWait
    $p.members[0].ciWait=$wait
    & $change.Value
    [void](Write-PreviewDocument policy.json $p)
    Assert-PreviewDenied "CI wait $($change.Key)" { Get-Preview plan $policyOptions }
}
$changes=[ordered]@{
    'missing member'={$p.membership=@('lib')}
    'undeclared dependency'={$p.members[1].dependsOn=@('missing')}
    'cycle'={$p.members[0].dependsOn=@('editor')}
    'duplicate remote'={$p.members[0].remote=$p.members[1].remote.ToUpperInvariant()}
    'invalid branch'={$p.members[0].sourceBranch='test/.hidden'}
    'uncovered product'={$p.consumers[0].products=@('lib')}
    'linked workspace'={$p.parentWorkspace='other'}
    'project claiming team'={$p.mode='project'}
    'recipe mismatch'={$p.recipes[0].sha256='0'*64}
    'recipe traversal'={$p.recipes[0].path='../recipe'}
    'disposable recipe'={$p.recipes[0].path='.local/recipe'}
    'reserved device'={$p.members[0].repository='tmp/NUL.txt'}
    'missing CI'={$p.members[0].checks=@()}
    'contradictory CI'={$p.members[0].ciExemption='should not apply'}
    'duplicate check name'={$p.members[0].checks+=@{name='compile';publisher='other';workflow='review'}}
    'unknown effect'={$p.allowedEffects[0]='remove'}
    'numeric coercion'={$p.timeoutSeconds='300'}
}
foreach ($change in $changes.GetEnumerator()) {
    $p=New-PreviewPolicy workspace
    & $change.Value
    [void](Write-PreviewDocument policy.json $p)
    Assert-PreviewDenied $change.Key { Get-Preview plan $policyOptions }
}
$p=New-PreviewPolicy workspace
$p.members[0].checks=@()
$p.members[0].ciExemption='No hosted checks for this fixture'
$q=New-PreviewRequest $p
[void](Write-PreviewDocument request.json $q)
Assert-Preview ((Get-Preview).status -ceq 'preview-only') 'reviewed CI exemption'
$changes=[ordered]@{
    'stale policy hash'={$q.policyHash='1'*64}
    'source mismatch'={$q.sources[0].id='editor'}
    'topic targets main'={$q.sources[0].topic='MAIN'}
    'mixed object formats'={$q.sources[0].head='7'*64}
    'bad semantic version'={$q.sources[0].version='next'}
    'stale key'={$q.key='release-2'}
    'unknown predecessor'={$q.attempt=2;$q.key='release-2';$q.supersedes='foreign-1'}
}
foreach ($change in $changes.GetEnumerator()) {
    $q=New-PreviewRequest $p
    & $change.Value
    [void](Write-PreviewDocument request.json $q)
    Assert-PreviewDenied $change.Key { Get-Preview }
}
$q=New-PreviewRequest $p
$raw=[IO.File]::ReadAllText("$run/policy.json")
[void](Write-PreviewDocument policy.json ($raw.Replace('"revision":1','"revision":1,"revision":1')))
Assert-PreviewDenied 'duplicate JSON key' { Get-Preview plan $policyOptions }
$q.policyHash=Write-PreviewDocument policy.json ("  "+$raw)
[void](Write-PreviewDocument request.json $q)
Assert-PreviewDenied 'noncanonical policy bytes' { Get-Preview } 'canonical'
$q=New-PreviewRequest $p
[void](Write-PreviewDocument request.json $q)
$state=[ordered]@{
    policy=$p;request=$q;prior=@{generation=41;snapshot=$prior}
    status='CREATED';phase='PREFLIGHT';error=$null;intent=$null
}
$history='.governance/state/deployments/release-1/events'
$event=[ordered]@{sequence=1;previous='';at='2026-01-01T00:00:00Z';event='preflight';data=$state}
$previous=Write-PreviewDocument "$history/00000001.json" $event
$event.sequence=2
$event.previous=$previous
$state.status='CI_FAILED'
$state.error='test failure'
$event.event='CI_FAILED'
$digest=Write-PreviewDocument "$history/00000002.json" $event
$old='.local/vaw/workspace-deployments'
foreach($status in 'incomplete','completed') {
    [void](Write-PreviewDocument "$old/$status/state.json" @{contractId='void.workspace-deployment/1';id=$status;status=$status})
}
[void](Write-PreviewDocument "$old/invalid/state.json" '{')
$before=Get-PreviewTree
$report=& "$runtime/vaw.ps1" deployment status -RepositoryPath $run -DeploymentId release-1|ConvertFrom-Json -AsHashtable
Assert-Preview ($report.held -and !$report.verified -and $report.attempts[0].chainContinuous -and $report.attempts[0].digest -ceq $digest) 'unverified local status'
Assert-Preview ($report.hostedExecution -ceq 'held' -and !$report.canMutate) 'hosted execution disabled'
Assert-Preview ($report.legacyRecordsPresent -and $report.reconciliationRequired -and $report.legacyRecords.Count -eq 3 -and
    @($report.legacyRecords|Where-Object needsReview).Count -eq 2) 'historical reports'
foreach ($verb in 'start','run','retry','abort','resume','rollback','publish','cancel','approve','recover') {
    Assert-PreviewDenied "direct $verb" {Get-Preview $verb @{}} 'owner hold'
}
$refused=& "$runtime/vaw.ps1" deployment run -RepositoryPath $run|ConvertFrom-Json -AsHashtable
Assert-Preview ($LASTEXITCODE -ne 0 -and $refused.status -eq 'error' -and $refused.message -match 'owner hold') 'CLI refusal'
Assert-Preview ($before -ceq (Get-PreviewTree)) 'historical reports preserved'
Assert-Preview (!$report.attempts[0].Contains('ciWaits') -and !$report.attempts[0].Contains('nextCiPollAt')) 'legacy attempt without CI wait records'
$state.status='CI_PENDING'
$state.error=$null
$state.ciWaits=@{'pre/engine/0'=@{member='engine';check='build';kind='running';level='progress'}}
$state.nextCiPollAt='2026-01-01T00:01:00Z'
$event.event='CI_PENDING'
[void](Write-PreviewDocument "$history/00000002.json" $event)
$report=Get-Preview status @{}
Assert-Preview ($report.attempts[0].ciWaits['pre/engine/0'].kind -ceq 'running' -and
    $report.attempts[0].nextCiPollAt.ToUniversalTime().ToString('u') -eq '2026-01-01 00:01:00Z') 'CI wait and next observation from latest event'
Assert-PreviewDenied 'unknown attempt' {Get-Preview status @{DeploymentId='other-1'}} 'Unknown attempt'
$validEvent=[IO.File]::ReadAllBytes((Join-Path $run "$history/00000002.json"))
$event.previous='0'*64
[void](Write-PreviewDocument "$history/00000002.json" $event)
Assert-PreviewDenied 'broken digest chain' {Get-Preview status @{}} 'Invalid journal'
$event.previous=$previous
$event.data.prior.generation=40
[void](Write-PreviewDocument "$history/00000002.json" $event)
Assert-PreviewDenied 'stale generation' {Get-Preview status @{}} 'stale receipt'
$event.data.prior.generation=41
$event.data.prior.snapshot.scope='other'
[void](Write-PreviewDocument "$history/00000002.json" $event)
Assert-PreviewDenied 'stale snapshot' {Get-Preview status @{}} 'stale receipt'
$event.data.prior.snapshot.scope='pixie'
$event.data.request.sources[0].topic='topic/replaced'
[void](Write-PreviewDocument "$history/00000002.json" $event)
Assert-PreviewDenied 'replaced candidate' {Get-Preview status @{}} 'stale receipt'
[IO.File]::WriteAllBytes((Join-Path $run "$history/00000002.json"),$validEvent)
if ($ReadCampaign) {
    $case="V:\Recovery\campaigns\$Session\B06"
    $plan=& "$runtime/vaw.ps1" deployment plan -RepositoryPath $case -PolicyPath policy.json -RequestPath request.json |ConvertFrom-Json -AsHashtable
    $journal=& "$runtime/vaw.ps1" deployment status -RepositoryPath "$case\workspace" -DeploymentId test-1|ConvertFrom-Json -AsHashtable
    Assert-Preview ($plan.policyFileSha256 -ceq $journal.attempts[0].policyHash -and
        $journal.attempts[0].chainContinuous -and $journal.attempts[0].events -gt 1) 'native coordinator history'
}
$decision=Join-Path $runtime 'policies/deployment/owner-release'
$frozen=Join-Path $runtime 'policies/frozen-capabilities'
$freeze=Join-Path $frozen 'deployment'
$header="VAW deployment/1`nreleased`n54dd185229fc3960d0c48ff65e359c1e662421c5`n"
$record=$header+$runtime+"`n"
[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($decision))
[void][IO.Directory]::CreateDirectory($frozen)
[IO.File]::WriteAllText((Join-Path $frozen 'workspace-deployment'),'legacy')
[void](Write-PreviewDocument 'policies/deployment/owner-release' $record)
Assert-Preview (Get-Preview status @{}).held 'project cannot release the source runtime'
foreach ($invalid in '', ($record.TrimEnd()), ($record + ' '), ($header+$run+"`n"),
    ($record.Replace('released','RELEASED')), ($record.Replace("`n","`r`n")),('x'*4097)) {
    [IO.File]::WriteAllText($decision,$invalid)
    Assert-Preview (Get-Preview status @{}).held 'invalid decision remains held'
}
[IO.File]::WriteAllText($decision,$record)
$released=Get-Preview status @{}
Assert-Preview (!$released.held -and !$released.canMutate -and $released.hostedExecution -ceq 'not_configured' -and
    $released.reconciliationRequired) 'owner release preserves installation and reconciliation gates'
Assert-PreviewDenied 'owner release alone cannot launch a deployment' {Get-Preview run @{}} 'authorized installation host'
Import-Module "$runtime/src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1" -DisableNameChecking
foreach ($id in 'workspace-deployment','worktree-closure') {
    Assert-Preview (Test-VoidAgentCapabilityFreeze $id $runtime) "preserve $id"
}
$installed=Join-Path $fixture 'adapter/scripts/runtime'
[void][IO.Directory]::CreateDirectory($installed)
[IO.File]::WriteAllText((Join-Path $fixture 'adapter/runtime.json'),(@{sourceRoot=$runtime}|ConvertTo-Json))
Assert-Preview (!(Test-VoidAgentCapabilityFreeze deployment $installed)) 'source decision reaches installed reader'
[IO.File]::WriteAllText($freeze,'stop')
Assert-Preview ((Get-Preview status @{}).held -and (Test-VoidAgentCapabilityFreeze deployment $installed)) 'revocation wins on both readers'
[IO.File]::Move($freeze,$freeze+'.saved')
Assert-Preview (!(Get-Preview status @{}).held) 're-evaluate after explicit reactivation'
[IO.File]::Move($decision,$decision+'.saved')
Assert-Preview (Get-Preview status @{}).held 'missing decision reverts to held'
[ordered]@{status='passed';count=$tests.Count;checks=$tests;fixture=$run}|ConvertTo-Json -Depth 4 -Compress
exit 0
