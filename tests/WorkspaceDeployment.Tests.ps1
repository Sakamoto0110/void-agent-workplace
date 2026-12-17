$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
foreach ($module in 'Workplace','Adapters','Baseline') {
    Import-Module (Join-Path $root "src/VoidAgent.$module/VoidAgent.$module.psm1")
}
# Qualification creates Git worktrees under the deployment state directory.
# Keep the fixture prefix short enough for Git for Windows.
$fixture = Join-Path $root ('.local/tests/deploy-' + [Guid]::NewGuid().ToString('N').Substring(0, 12))
$workplace = Join-Path $fixture 'workplace'
$policyRoot = Join-Path $workplace '.governance'
$profiles = Join-Path $fixture 'profiles'
$definitions = Join-Path $fixture 'definitions'
$bindings = Join-Path $fixture 'registry/bindings.json'
$activationPath = Join-Path $policyRoot '.local/activation.json'
$tools = Join-Path $PSScriptRoot 'fixtures/workspace-deployment'
$sample = Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample'
$version = (Get-Content -LiteralPath (Join-Path $root 'version.json') -Raw | ConvertFrom-Json).version
$count = 0
function Assert([bool]$Condition,[string]$Message) {
    if (!$Condition) { throw $Message }
    $script:count++
}
function WriteJson([string]$Path,$Value) {
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    $Value | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath $Path
}
function ReadJson([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Pin([string]$Path) { @{path=[IO.Path]::GetFileName($Path);sha256=(Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant()} }
function Invoke-FixtureGit([string]$Path,[string[]]$Arguments) {
    $result = & $env:VAW_DEPLOYMENT_GIT -C $Path @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git failed: $Arguments." }
    $result
}
function Run([string]$Caller,[string]$Entry,[string[]]$Arguments) {
    Push-Location -LiteralPath $Caller
    try {
        $result = & pwsh -NoProfile -NonInteractive -File $Entry @Arguments
        return @{exit=$LASTEXITCODE;data=(($result -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable)}
    } finally { Pop-Location }
}
function Provider([string]$Name,[hashtable]$Changes) {
    $path = Join-Path $fixture "$Name.provider.json"
    $record = ReadJson $path
    foreach ($key in $Changes.Keys) { $record[$key] = $Changes[$key] }
    WriteJson $path $record
}

$old = @{}
foreach ($name in 'PATH','GIT_ALLOW_PROTOCOL','VAW_DEPLOYMENT_FIXTURE','VAW_DEPLOYMENT_GIT') {
    $old[$name] = [Environment]::GetEnvironmentVariable($name)
}
try {
    [IO.Directory]::CreateDirectory($policyRoot) | Out-Null
    [IO.Directory]::CreateDirectory($profiles) | Out-Null
    $env:VAW_DEPLOYMENT_GIT = (Get-Command git -CommandType Application | Select-Object -First 1).Source
    $env:VAW_DEPLOYMENT_FIXTURE = $fixture
    $env:GIT_ALLOW_PROTOCOL = 'file'
    $env:PATH = $tools + [IO.Path]::PathSeparator + $env:PATH
    Assert ((Get-Command gh).Source -eq (Join-Path $tools 'gh.ps1')) 'Provider fixture is missing.'
    $members = [ordered]@{}
    foreach ($name in 'engine','consumer') {
        $repo = Join-Path $workplace $name
        [IO.Directory]::CreateDirectory($repo) | Out-Null
        Invoke-FixtureGit $repo @('init','-b','main') | Out-Null
        Invoke-FixtureGit $fixture @('init','--bare',"$name.git") | Out-Null
        Invoke-FixtureGit $repo @('config','user.name','Fixture')
        Invoke-FixtureGit $repo @('config','user.email','fixture@example.invalid')
        Invoke-FixtureGit $repo @('config','commit.gpgsign','false')
        Invoke-FixtureGit $repo @('remote','add','origin',"https://github.com/fixture/$name.git")
        [IO.File]::WriteAllText((Join-Path $repo 'PROJECT.md'),"$name original")
        [IO.File]::WriteAllText((Join-Path $repo '.gitignore'),".vaw/" + [Environment]::NewLine)
        Invoke-FixtureGit $repo @('add','--','PROJECT.md','.gitignore')
        Invoke-FixtureGit $repo @('commit','-m','Initial source') | Out-Null
        Invoke-FixtureGit $repo @('push',(Join-Path $fixture "$name.git"),'refs/heads/main') | Out-Null
        $memberProfile = Join-Path $profiles $name
        Copy-Item -LiteralPath $sample -Destination $memberProfile -Recurse
        $profile = Join-Path $memberProfile 'profile.json'
        $data = ReadJson $profile
        $data.id = $name
        $data.acceptedRemoteIdentities = @("remote:github.com/fixture/$name")
        WriteJson $profile $data
        foreach ($doc in 'composition.json','adapter-registry.json') {
            $path = Join-Path $memberProfile $doc
            $data = ReadJson $path
            $data.profileId = $name
            if ($doc -eq 'composition.json') {
                foreach ($cap in 'workspace-deployment','baseline-management','baseline-propagation') {
                    $data.capabilities += @{id=$cap;version='1'}
                }
            }
            WriteJson $path $data
        }
        WriteJson (Join-Path $fixture "$name.provider.json") @{pulls=@();check='failure';denyMerge=$false;loseCreate=$false;loseMerge=$false}
        $members[$name] = @{root=$repo;profile=$profile;base=(Invoke-FixtureGit $repo @('rev-parse','HEAD'));tree=(Join-Path $fixture "$name-topic")}
    }
    foreach ($script in 'qualify.ps1','cutover.ps1','inspect.ps1') {
        Copy-Item -LiteralPath (Join-Path $tools $script) -Destination $policyRoot
    }
    WriteJson (Join-Path $policyRoot 'deployment.json') @{
        contractId='void.workspace-deployment/1';primaryProfileId='engine'
        members=@(foreach ($name in $members.Keys) {
            $definition = @{profileId=$name;consumerId=$name;dependsOn=@(if ($name -eq 'consumer') { 'engine' })
                delivery=@{provider='github';remote='origin';repository="fixture/$name";base='main'
                    expectedChecks=@(@{name='build';appId=123});mergeMethod='merge'}}
            if ($name -ceq 'engine') { $definition.postDeployment = @{localBranch='report';worktrees='retain'} }
            $definition
        })
        qualification=(Pin (Join-Path $policyRoot 'qualify.ps1'));cutover=(Pin (Join-Path $policyRoot 'cutover.ps1'))
    }
    WriteJson (Join-Path $definitions 'fixture/workplace.json') @{
        schemaVersion=1;id='fixture';revision='1';displayName='Workspace deployment fixture';platformVersion=$version;profileRevision='1'
        members=@($members.Keys | ForEach-Object { @{profileId=$_;remoteName='origin'} })
        governance=@{authority=@{workspaceDeployment='.governance/deployment.json'};blockedOperations=@()}
    }
    $bindingArgs = @{WorkplacePath=$workplace;WorkplaceId='fixture';WorkplaceRevision='1';BindingsPath=$bindings;ProfilesPath=$profiles;WorkplacesPath=$definitions}
    $binding = Register-VoidAgentWorkplaceBinding @bindingArgs
    Assert ($binding.status -eq 'registered') ("Could not register the fixture workplace: " + ($binding | ConvertTo-Json -Depth 10))
    $baselinePolicy = Join-Path $policyRoot 'baseline.json'
    $locationsPath = Join-Path $policyRoot 'locations.json'
    $planPath = Join-Path $policyRoot 'propagation.json'
    $baseline = @{PolicyPath=$baselinePolicy;LocationsPath=$locationsPath}
    $locations = @{alpha=(Join-Path $fixture 'old-sdk');beta=(Join-Path $fixture 'new-sdk');store=(Join-Path $fixture 'baseline-store')}
    foreach ($key in 'alpha','beta') { [IO.Directory]::CreateDirectory($locations[$key]) | Out-Null }
    [IO.File]::WriteAllText((Join-Path $locations.alpha 'payload.txt'),'Original SDK')
    WriteJson $locationsPath @{schemaVersion=1;locations=$locations}
    WriteJson $baselinePolicy @{
        schemaVersion=1;contractId='void.baseline/1';scopeId='deployment-fixture';storeKey='store';requiredEvidence=@()
        consumers=@($members.Keys | ForEach-Object {
            @{id=$_;required=$true;artifactIds=@('sdk');sourceAnchor=$null;inspector=(Pin (Join-Path $policyRoot 'inspect.ps1'));operations=@()}
        })
    }
    WriteJson $planPath @{
        schemaVersion=1;contractId='void.baseline-propagation/1';scopeId='deployment-fixture';policySha256=(Pin $baselinePolicy).sha256
        consumers=@($members.Keys | ForEach-Object {
            @{id=$_;dependsOn=@();outputMode='registered';steps=@(@{id='sync';kind='sync';operation=$null;arguments=@{};retry='idempotent'})}
        })
    }
    WriteJson (Join-Path $fixture 'initial.json') @{
        schemaVersion=1;scopeId='deployment-fixture';description='Initial snapshot';evidence=@()
        artifacts=@(@{id='sdk';locationKey='alpha';files=@();dimensions=@{configuration='Release'};source=@{commit=$null;contentId=$null}})
    }
    $initial = (New-VoidAgentBaselineSnapshot @baseline -CandidatePath (Join-Path $fixture 'initial.json')).snapshotId
    $approval = Join-Path $fixture 'approval.txt'
    [IO.File]::WriteAllText($approval,'Owner approval for the disposable deployment fixture.')
    Approve-VoidAgentBaseline @baseline -SnapshotId $initial -ApprovalReference $approval | Out-Null
    Set-VoidAgentBaseline @baseline -SnapshotId $initial -ExpectedGeneration 0 -Reason 'Fixture preimage' | Out-Null
    foreach ($name in $members.Keys) {
        $member = $members[$name]
        [IO.Directory]::CreateDirectory((Join-Path $member.root '.vaw/output')) | Out-Null
        $registration = Join-Path $fixture "$name.registration.json"
        WriteJson $registration @{
            schemaVersion=1;id=$name;consumerId=$name;root=$member.root;purpose='current';snapshotId=$null
            dimensions=@{configuration='Release'};outputRoots=@((Join-Path $member.root '.vaw/output'));projectionPath='.vaw/baseline.json'
        }
        Register-VoidAgentBaselineWorkspace @baseline -WorkspacePath $registration | Out-Null
        Invoke-FixtureGit $member.root @('worktree','add','-b',"feat/deliver-$name",$member.tree) | Out-Null
        [IO.File]::WriteAllText((Join-Path $member.tree 'PROJECT.md'),"$name candidate")
        Invoke-FixtureGit $member.tree @('add','--','PROJECT.md')
        Invoke-FixtureGit $member.tree @('commit','-m',"Reconcile $name") | Out-Null
        $member.head = Invoke-FixtureGit $member.tree @('rev-parse','HEAD')
        if ($name -eq 'consumer') {
            Invoke-FixtureGit $member.root @('worktree','remove','--',$member.tree)
            Assert (!(Test-Path -LiteralPath $member.tree)) 'Fixture checkout must close before deployment.'
        }
    }
    $packages = [ordered]@{}
    foreach ($name in $members.Keys) {
        foreach ($agent in 'codex','claude') {
            $destination = Join-Path $fixture "packages/$name/$agent"
            $install = @{
                InfrastructureRoot=$root; ProfilePath=$members[$name].profile; Adapter=$agent; DestinationRoot=$destination
                WorkplaceId='fixture'; WorkplacesPath=$definitions; BindingsPath=$bindings
            }
            Install-VoidAgentProfileAdapter @install | Out-Null
            # Use a fixture-owned freeze marker, independent of the live installation.
            $locator = Join-Path $destination 'project-binding/runtime.json'
            $fixtureRuntime = ReadJson $locator
            $fixtureRuntime.sourceRoot = Join-Path $fixture 'installation'
            WriteJson $locator $fixtureRuntime
            $packages["$name/$agent"] = $destination
        }
    }
    $inventoryPath = Join-Path $fixture 'package-inventory.json'
    $files = [ordered]@{}
    foreach ($package in $packages.Values) {
        foreach ($file in Get-ChildItem -LiteralPath $package -Recurse -Force -File) {
            $files[$file.FullName] = (Pin $file.FullName).sha256
        }
    }
    WriteJson $inventoryPath @{roots=@($packages.Values);files=$files}
    WriteJson $activationPath @{
        platformVersion=$version;profileRevision='1';workplaceRevision='1';workplacePath=$workplace;bindingsPath=$bindings
        packages=@($packages.Values);packageInventoryPath=$inventoryPath;packageInventorySha256=(Pin $inventoryPath).sha256
        baseline=@{PolicyPath=$baselinePolicy;PolicySha256=(Pin $baselinePolicy).sha256;LocationsPath=$locationsPath
            propagation=@{PlanPath=$planPath;PlanSha256=(Pin $planPath).sha256}}
    }
    $requestPath = Join-Path $fixture 'request.json'
    WriteJson $requestPath @{contractId='void.workspace-deployment/1';id='combined-release';sourceMode='reconciled-branch';projects=@(
        foreach ($name in $members.Keys) { @{profileId=$name;branch="feat/deliver-$name";commit=$members[$name].head} }
    )}
    $argsRun = @('deploy','run','-ActivationPath',$activationPath,'-RequestPath',$requestPath)
    $deployRoot = Join-Path $workplace '.local/vaw/workspace-deployments'
    foreach ($agent in 'claude','codex') {
        $entry = Join-Path $packages["engine/$agent"] 'project-binding/vaw.ps1'
        $noOp = Run $members.consumer.root $entry ($argsRun + @('-RepositoryPath',$members.engine.root))
        Assert ($noOp.exit -eq 0 -and $noOp.data.status -eq 'no_op' -and $noOp.data.expectedProject -eq 'engine') (
            "Wrong-member request was not a no-op: " + ($noOp.data | ConvertTo-Json))
        Assert (!(Test-Path -LiteralPath $deployRoot)) 'No-op created deployment state.'
    }
    $entry = Join-Path $packages['engine/codex'] 'project-binding/vaw.ps1'
    $entryClaude = Join-Path $packages['engine/claude'] 'project-binding/vaw.ps1'
    $caller = $members.engine.root
    $argsPlan = @('deploy','cleanup-plan','-ActivationPath',$activationPath,'-DeploymentId','combined-release')
    $legacyFreeze = Join-Path $fixture 'installation/policies/frozen-capabilities/worktree-closure'
    [IO.Directory]::CreateDirectory((Split-Path -Parent $legacyFreeze)) | Out-Null
    [IO.File]::WriteAllText($legacyFreeze,'Fixture freeze for the retired capability')
    $argsStatus = @('deploy','status','-ActivationPath',$activationPath)
    $initialStatus = Run $caller $entry $argsStatus
    Assert ($initialStatus.exit -eq 0 -and !$initialStatus.data.deploymentHeld -and $initialStatus.data.worktreeClosureFrozen) 'The legacy marker incorrectly held deployment.'
    $empty = Run $caller $entry $argsPlan
    Assert ($empty.exit -eq 0 -and $empty.data.status -ceq 'not_started' -and !(Test-Path -LiteralPath $deployRoot)) 'An empty plan created deployment state.'
    $legacyPath = Join-Path $fixture 'legacy.json'
    $legacy = ReadJson $requestPath
    $legacy.Remove('sourceMode')
    $legacy.projects[0]['task'] = 'legacy-task'
    WriteJson $legacyPath $legacy
    $refused = Run $caller $entry @('deploy','run','-ActivationPath',$activationPath,'-RequestPath',$legacyPath)
    Assert ($refused.exit -ne 0 -and !(Test-Path -LiteralPath $deployRoot)) 'Legacy worktree request opened a deployment.'
    $blocker = Join-Path $fixture 'qualification-fails'
    [IO.File]::WriteAllText($blocker,'fail')
    $failed = Run $caller $entry $argsRun
    Assert ($failed.data.phase -eq 'qualification' -and $failed.data.failure -match 'handler failed') (
        "Expected pre-PR qualification failure: " + ($failed.data | ConvertTo-Json -Depth 12))
    Assert ((ReadJson (Join-Path $fixture 'engine.provider.json')).pulls.Count -eq 0) 'Failed qualification opened a PR.'
    [IO.File]::Delete($blocker)
    Provider consumer @{deleteBranchOnMerge=$true}
    $unsafe = Run $caller $entry $argsRun
    Assert ($unsafe.data.phase -eq 'delivery' -and $unsafe.data.failure -match 'Automatic branch deletion' -and
        @(Invoke-FixtureGit (Join-Path $fixture 'engine.git') @('branch','--list','feat/deliver-engine')).Count -eq 0) (
        'Automatic provider branch deletion must block the entire batch before push.')
    Provider consumer @{deleteBranchOnMerge=$false}
    Provider engine @{check='success';loseCreate=$true}
    $lost = Run $caller $entryClaude $argsRun
    Assert ($lost.data.phase -eq 'delivery' -and $lost.data.failure -match 'lost create response') (
        "Expected lost creation response: " + ($lost.data | ConvertTo-Json -Depth 12))
    Provider engine @{loseCreate=$false}
    $red = Run $caller $entry $argsRun
    Assert ($red.data.phase -eq 'integration' -and $red.data.pending.consumer -eq 'checks_not_passed') (
        "Expected batch CI gate: " + ($red.data | ConvertTo-Json -Depth 12))
    Assert ((Invoke-FixtureGit (Join-Path $fixture 'engine.git') @('rev-parse','main')) -eq $members.engine.base) 'First merge occurred before all checks passed.'
    $staleProof = $red.data.candidate.evidence[0].path
    [IO.File]::AppendAllText($staleProof,'stale artifact')
    $stale = Run $caller $entry $argsRun
    Assert ($stale.data.phase -eq 'integration' -and $stale.data.failure -match 'evidence changed') 'Changed package evidence did not invalidate delivery.'
    $refreshed = Run $caller $entry (@('deploy','requalify') + $argsRun[2..($argsRun.Count-1)])
    Assert ($refreshed.data.phase -eq 'integration' -and $refreshed.data.pending.consumer -eq 'checks_not_passed' -and
        $refreshed.data.candidate.receipt -cne $red.data.candidate.receipt) 'Explicit requalification did not replace stale evidence.'
    Provider engine @{loseMerge=$true}
    Provider consumer @{check='success';denyMerge=$true}
    $partial = Run $caller $entry $argsRun
    Assert ($partial.data.phase -eq 'integration' -and $partial.data.failure -match 'lost merge response') 'Expected a lost merge response.'
    $denied = Run $caller $entry $argsRun
    Assert ($denied.data.projects.engine.mergeCommit -and !$denied.data.projects.consumer.mergeCommit) 'Partial merge was not reconciled.'
    Assert ((Get-VoidAgentBaseline @baseline).generation -eq 1) 'Partial merge changed the baseline.'
    $partialPlan = Run $caller $entry $argsPlan
    Assert ($partialPlan.exit -eq 0 -and $partialPlan.data.status -ceq 'held' -and
        $partialPlan.data.reason -ceq 'deployment_not_completed' -and !$partialPlan.data.projects.Count) 'A partial deployment opened closing review.'
    Provider consumer @{denyMerge=$false}
    $dirtyPath = Join-Path $members.consumer.root 'PROJECT.md'
    $original = [IO.File]::ReadAllBytes($dirtyPath)
    [IO.File]::AppendAllText($dirtyPath,'concurrent local edit')
    $held = Run $caller $entry $argsRun
    Assert ($held.data.phase -eq 'synchronization' -and $held.data.failure -match 'dirty' -and
        (Get-VoidAgentBaseline @baseline).generation -eq 1) 'A dirty primary checkout failed to hold cutover.'
    Assert ([IO.File]::ReadAllText($dirtyPath).EndsWith('concurrent local edit')) 'Synchronization rewrote a local edit.'
    [IO.File]::WriteAllBytes($dirtyPath,$original)
    $pendingApproval = Run $caller $entry $argsRun
    Assert ($pendingApproval.data.phase -eq 'approval' -and $pendingApproval.data.integrated.snapshotId) (
        "Expected an integrated snapshot awaiting exact approval: " + ($pendingApproval.data | ConvertTo-Json -Depth 12))
    $target = $pendingApproval.data.integrated.snapshotId
    Approve-VoidAgentBaseline @baseline -SnapshotId $target -ApprovalReference $approval | Out-Null
    $lostCutover = Join-Path $fixture 'lose-cutover'
    [IO.File]::WriteAllText($lostCutover,'lose response')
    $cutover = Run $caller $entry $argsRun
    Assert ($cutover.data.phase -eq 'cutover_pending' -and (Get-VoidAgentBaseline @baseline).generation -eq 1) 'Unconfirmed cutover changed the baseline.'
    $adoptionBlock = Join-Path $fixture 'adoption-blocked'
    [IO.File]::WriteAllText($adoptionBlock,'block')
    $propagating = Run $caller $entryClaude $argsRun
    Assert ($propagating.data.phase -eq 'propagation' -and $propagating.data.status -eq 'incomplete' -and (Get-VoidAgentBaseline @baseline).generation -eq 2) (
        "Expected promotion with incomplete adoption: " + ($propagating.data | ConvertTo-Json -Depth 12))
    [IO.File]::Delete($adoptionBlock)
    $completed = Run $caller $entry $argsRun
    Assert ($completed.exit -eq 0 -and $completed.data.status -eq 'completed') (
        "Expected completed deployment: " + ($completed.data | ConvertTo-Json -Depth 12))
    $current = Get-VoidAgentBaseline @baseline
    Assert ($current.snapshotId -eq $target -and $current.generation -eq 2 -and $current.propagation -eq 'fully-adopted') 'Unexpected final baseline.'
    foreach ($name in $members.Keys) {
        $member = $members[$name]
        $observed = Invoke-FixtureGit $member.root @('rev-parse','HEAD')
        Assert ($observed -eq (Invoke-FixtureGit (Join-Path $fixture "$name.git") @('rev-parse','main'))) "Local and remote base differ for '$name'."
        Assert ((Test-Path -LiteralPath $member.tree) -eq ($name -eq 'engine')) "Deployment changed the task checkout for '$name'."
        $ref = "refs/heads/feat/deliver-$name"
        Assert ((Invoke-FixtureGit $member.root @('rev-parse','--verify',$ref)) -eq $member.head) "Deployment changed the local topic for '$name'."
        Assert ((Invoke-FixtureGit (Join-Path $fixture "$name.git") @('rev-parse','--verify',$ref)) -eq $member.head) "Deployment changed the remote topic for '$name'."
        Assert ((ReadJson (Join-Path $fixture "$name.provider.json")).pulls.Count -eq 1) 'Retry duplicated PR creation.'
    }
    $again = Run $caller $entryClaude $argsRun
    Assert ($again.data.status -eq 'completed' -and (Get-VoidAgentBaseline @baseline).generation -eq 2) 'Replay advanced baseline a second time.'
    $hold = Join-Path $fixture 'installation/policies/frozen-capabilities/workspace-deployment'
    [IO.File]::WriteAllText($hold,'Fixture owner hold on deployment')
    $stateFile = Join-Path $deployRoot 'combined-release/state.json'
    $beforePlan = (Pin $stateFile).sha256
    foreach ($action in 'run','requalify','cancel') {
        $blocked = Run $caller $entry (@('deploy',$action) + $argsRun[2..($argsRun.Count-1)])
        Assert ($blocked.exit -ne 0 -and $blocked.data.message -match 'held by the owner') "Deployment action '$action' ran during the hold."
    }
    $heldStatus = Run $caller $entry $argsStatus
    Assert ($heldStatus.exit -eq 0 -and $heldStatus.data.status -ceq 'held' -and $heldStatus.data.deploymentHeld) 'The status route did not report the deployment hold.'
    $plan = Run $caller $entryClaude $argsPlan
    Assert ($plan.exit -eq 0 -and $plan.data.status -ceq 'report' -and $plan.data.deploymentHeld -and $plan.data.worktreeClosureFrozen) (
        'The installed cleanup plan could not report under the hold: ' + ($plan.data | ConvertTo-Json -Depth 12))
    $engine = $plan.data.projects.engine
    $consumer = $plan.data.projects.consumer
    Assert ($engine.integration -ceq 'verified' -and $engine.localBranch.reason -ceq 'checked_out' -and
        $engine.worktrees.Count -eq 1 -and $engine.worktrees[0].status -ceq 'retained') 'A checked-out branch or retained worktree was misclassified.'
    Assert ($consumer.integration -ceq 'verified' -and $consumer.localBranch.status -ceq 'review' -and
        $consumer.localBranch.reason -ceq 'active_use_unverified' -and $consumer.remoteBranch.status -ceq 'retained' -and
        !$consumer.worktrees.Count) 'The closed member did not report the exact merged branch for review.'
    Assert ((Pin $stateFile).sha256 -ceq $beforePlan -and (Test-Path -LiteralPath $members.engine.tree) -and
        (Invoke-FixtureGit $members.consumer.root @('rev-parse','refs/heads/feat/deliver-consumer')) -ceq $members.consumer.head -and
        (Invoke-FixtureGit (Join-Path $fixture 'consumer.git') @('rev-parse','refs/heads/feat/deliver-consumer')) -ceq $members.consumer.head) (
        'Closing review modified a deployment record, checkout, or topic.')
    Invoke-FixtureGit $members.consumer.root @('branch','--force','feat/deliver-consumer',$members.consumer.base) | Out-Null
    $moved = Run $caller $entry $argsPlan
    Assert ($moved.exit -eq 0 -and $moved.data.projects.consumer.localBranch.reason -ceq 'local_topic_moved') 'The plan missed a changed local branch tip.'
    $resumedWorktree = Join-Path $fixture 'consumer follow-up'
    Invoke-FixtureGit $members.consumer.root @('worktree','add',$resumedWorktree,'feat/deliver-consumer') | Out-Null
    [IO.File]::WriteAllText((Join-Path $resumedWorktree 'uncommitted.txt'),'Work resumed after deployment')
    $resumedWork = Run $caller $entry $argsPlan
    $observedConsumer = $resumedWork.data.projects.consumer
    Assert ($resumedWork.exit -eq 0 -and $observedConsumer.localBranch.reason -ceq 'checked_out' -and
        $observedConsumer.worktrees[0].gitState -ceq 'blocked' -and $observedConsumer.worktrees[0].reason -match 'dirty') (
        'The plan missed a dirty worktree registered after deployment.')
    Write-Output "Workspace deployment passed $count assertions. Evidence: $fixture"
} finally {
    foreach ($name in $old.Keys) { [Environment]::SetEnvironmentVariable($name,$old[$name]) }
}
