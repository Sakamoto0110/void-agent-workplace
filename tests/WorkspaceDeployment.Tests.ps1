$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
foreach ($module in 'Workplace','Adapters','Baseline') {
    Import-Module (Join-Path $root "src/VoidAgent.$module/VoidAgent.$module.psm1")
}
. (Join-Path $PSScriptRoot 'fixtures/HeldOperations.ps1')
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$fixture = Join-Path $tempRoot ('vaw-deploy-' + [Guid]::NewGuid().ToString('N').Substring(0, 12))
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
function Assert-Held([string]$Caller,[string]$Entry,[string[]]$Arguments) {
    $blocked = Run $Caller $Entry $Arguments
    Assert ($blocked.exit -eq 1 -and $blocked.data.status -ceq 'error' -and
        $blocked.data.message -ceq 'Workspace deployment mutations are held by the owner.') (
        "Expected the owner hold for '$($Arguments[1])'. Got: " + ($blocked.data | ConvertTo-Json))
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
                foreach ($cap in 'baseline-management','baseline-propagation') {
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
            $manifest = ReadJson (Join-Path $destination 'void-package.json')
            Assert ('workspace-deployment' -notin $manifest.capabilities.id -and
                'void-workspace-deployment' -notin $manifest.skills -and
                'void.workspace-deployment/1' -notin $manifest.contracts -and
                !(Test-Path -LiteralPath (Join-Path $destination 'void-workspace-deployment'))) (
                "Unexpected legacy selection in $name/$agent.")
            # Keep the runtime locator independent of the user's installation.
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
    $entry = Join-Path $packages['engine/codex'] 'project-binding/vaw.ps1'
    $entryClaude = Join-Path $packages['engine/claude'] 'project-binding/vaw.ps1'
    $caller = $members.engine.root
    $argsPlan = @('deploy','cleanup-plan','-ActivationPath',$activationPath,'-DeploymentId','combined-release')
    $argsStatus = @('deploy','status','-ActivationPath',$activationPath)
    $heldStatus = Run $caller $entry $argsStatus
    Assert ($heldStatus.exit -eq 0 -and $heldStatus.data.status -ceq 'held' -and $heldStatus.data.deploymentHeld -and
        $heldStatus.data.worktreeClosureFrozen -and !$heldStatus.data.missing.Count) 'The status route did not report both protections.'
    $empty = Run $caller $entry $argsPlan
    Assert ($empty.exit -eq 0 -and $empty.data.status -ceq 'not_started' -and !(Test-Path -LiteralPath $deployRoot)) 'An empty plan created deployment state.'

    # Inspection still needs the active workplace package and its pinned inventory.
    $invalidPath = Join-Path $fixture 'invalid-activation.json'
    $invalid = ReadJson $activationPath
    $invalid.packages = @($invalid.packages | Where-Object { $_ -ne $packages['engine/codex'] })
    WriteJson $invalidPath $invalid
    $unselected = Run $caller $entry @('deploy','status','-ActivationPath',$invalidPath)
    Assert ($unselected.exit -eq 1 -and $unselected.data.message -match 'active installation') 'An unselected package could inspect the installation.'
    $invalid = ReadJson $activationPath
    $invalid.packageInventorySha256 = '0' * 64
    WriteJson $invalidPath $invalid
    $unverified = Run $caller $entryClaude @('deploy','cleanup-plan','-ActivationPath',$invalidPath,'-DeploymentId','combined-release')
    Assert ($unverified.exit -eq 1 -and $unverified.data.message -match 'Deployment evidence changed') 'Inspection ignored the inventory pin.'

    # The legacy hold precedes caller, repository override and request validation.
    $legacyPath = Join-Path $fixture 'legacy.json'
    $legacy = ReadJson $requestPath
    $legacy.Remove('sourceMode')
    $legacy.projects[0]['task'] = 'legacy-task'
    WriteJson $legacyPath $legacy
    $before = Get-HeldFixtureSnapshot $fixture
    foreach ($route in $entry,$entryClaude) {
        Assert-Held $members.consumer.root $route ($argsRun + @('-RepositoryPath',$caller))
        Assert-Held $caller $route @('deploy','run','-ActivationPath',$activationPath,'-RequestPath',$legacyPath)
        Assert-Held $caller $route $argsRun
    }
    Assert (!(Test-Path -LiteralPath $deployRoot) -and (Get-HeldFixtureSnapshot $fixture) -ceq $before) 'A rejected request changed the fixture.'

    # Seed historical records directly. Mutating delivery scenarios belong to deployment/1.
    $stateFile = Join-Path $deployRoot 'combined-release/state.json'
    $record = @{
        contractId='void.workspace-deployment/1'; id='combined-release'; workspaceId='fixture'
        policySha256=(Pin (Join-Path $policyRoot 'deployment.json')).sha256
        status='incomplete'; phase='integration'; projects=@{}
    }
    WriteJson $stateFile $record
    $oldPlan = Run $caller $entry $argsPlan
    Assert ($oldPlan.exit -eq 0 -and $oldPlan.data.reason -ceq 'legacy_record' -and !$oldPlan.data.projects.Count) 'A legacy record opened closing review.'
    $record.sourceMode = 'reconciled-branch'
    WriteJson $stateFile $record
    $partialPlan = Run $caller $entry $argsPlan
    Assert ($partialPlan.exit -eq 0 -and $partialPlan.data.status -ceq 'held' -and
        $partialPlan.data.reason -ceq 'deployment_not_completed' -and !$partialPlan.data.projects.Count) 'A partial deployment opened closing review.'

    foreach ($name in $members.Keys) {
        $member = $members[$name]
        $topic = "feat/deliver-$name"
        $bare = Join-Path $fixture "$name.git"
        # The synthetic remote main and topic both point at a fast-forward merge.
        Invoke-FixtureGit $member.root @('push',$bare,"refs/heads/$topic","$($member.head):refs/heads/main") | Out-Null
        WriteJson (Join-Path $fixture "$name.provider.json") @{pulls=@(@{
            number=1; state='MERGED'; isCrossRepository=$false; headRefName=$topic
            baseRefName='main'; headRefOid=$member.head; mergeCommit=@{oid=$member.head}
        })}
        $record.projects[$name] = @{topic=$true; branch=$topic; head=$member.head; pr=1; mergeCommit=$member.head}
    }
    $record.status = $record.phase = 'completed'
    $record.workspaceId = 'other'
    WriteJson $stateFile $record
    $unrelated = Run $caller $entry $argsPlan
    Assert ($unrelated.exit -eq 0 -and $unrelated.data.reason -ceq 'policy_or_workspace_changed' -and
        !$unrelated.data.projects.Count) 'A record from a different workspace opened closing review.'
    $record.workspaceId = 'fixture'
    WriteJson $stateFile $record
    $beforePlan = (Pin $stateFile).sha256
    $before = Get-HeldFixtureSnapshot $fixture
    foreach ($action in 'run','requalify','cancel') {
        Assert-Held $caller $entry (@('deploy',$action,'-ActivationPath',$activationPath,'-RequestPath',$requestPath))
    }
    Assert ((Get-HeldFixtureSnapshot $fixture) -ceq $before) 'The held route rewrote a historical record, repository or baseline.'
    $current = Get-VoidAgentBaseline @baseline
    Assert ($current.generation -eq 1 -and $current.snapshotId -ceq $initial) 'Held deployment changed the active fixture baseline.'
    $history = Run $caller $entry ($argsStatus + @('-DeploymentId','combined-release'))
    Assert ($history.exit -eq 0 -and $history.data.status -ceq 'completed' -and
        $history.data.projects.engine.head -ceq $members.engine.head) 'The historical deployment is no longer readable.'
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
    Assert ((Pin $stateFile).sha256 -ceq $beforePlan -and
        [IO.File]::ReadAllText((Join-Path $resumedWorktree 'uncommitted.txt')) -ceq 'Work resumed after deployment') 'Review changed history or uncommitted work.'
    Write-Output "PASS: $count frozen legacy deployment and read-only inspection assertions"
} finally {
    foreach ($name in $old.Keys) { [Environment]::SetEnvironmentVariable($name,$old[$name]) }
    if (Test-Path -LiteralPath $fixture) {
        $target = (Get-Item -LiteralPath $fixture -Force).FullName
        if ([IO.Path]::GetDirectoryName($target) -ne $tempRoot -or
            [IO.Path]::GetFileName($target) -cnotmatch '^vaw-deploy-[a-f0-9]{12}$' -or
            (Get-Item -LiteralPath $target -Force).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or
            (Get-ChildItem -LiteralPath $target -Force -Recurse -Attributes ReparsePoint)) {
            throw "Unsafe test directory '$target'."
        }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
