param([string]$EvidenceRoot)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force
if (-not $EvidenceRoot) { $EvidenceRoot = Join-Path $root '.local/baseline-propagation-adapter-tests' }
$runRoot = Join-Path ([IO.Path]::GetFullPath($EvidenceRoot)) ('run-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($runRoot) | Out-Null
$script:assertions = 0
$script:commands = [Collections.Generic.List[object]]::new()

function Assert-True([bool]$Value, [string]$Message) {
    $script:assertions++
    if (-not $Value) { throw $Message }
}
function Save-Json([string]$Path, $Value) {
    $Value | ConvertTo-Json -Depth 64 | Set-Content -LiteralPath $Path -Encoding utf8
}
function Invoke-Cli([string]$Script, [string[]]$Arguments, [switch]$ExpectFailure) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $Script @Arguments 2>&1)
    $code = $LASTEXITCODE
    $text = ($output | ForEach-Object { "$_" }) -join [Environment]::NewLine
    $script:commands.Add(@{script=$Script;arguments=$Arguments;exitCode=$code;output=$text})
    if ($ExpectFailure) { Assert-True ($code -ne 0) "Expected command rejection: $text" }
    else { Assert-True ($code -eq 0) "Command failed ($code): $text" }
    return ($text | ConvertFrom-Json -Depth 64)
}
function Read-PropagationReceipt($Result, [string]$Name) {
    $receipt = Get-Content -LiteralPath $Result.receipt -Raw | ConvertFrom-Json -Depth 64
    Assert-True ($receipt.contractId -ceq 'void.baseline-propagation/1') 'Unexpected durable propagation contract.'
    $valid = (Get-Content -LiteralPath $Result.receipt -Raw) | Test-Json -SchemaFile (Join-Path $root 'schemas/baseline/propagation-receipt.schema.json') -ErrorAction Stop
    Assert-True $valid 'Propagation receipt is not closed-schema valid.'
    Save-Json (Join-Path $runRoot "$Name.receipt.json") $receipt
    return $receipt
}

try {
    $profiles = Join-Path $runRoot 'profiles'
    [IO.Directory]::CreateDirectory($profiles) | Out-Null
    $profileRoot = Join-Path $profiles 'sample'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample') -Destination $profileRoot -Recurse
    $compositionPath = Join-Path $profileRoot 'composition.json'
    $composition = Get-Content -LiteralPath $compositionPath -Raw | ConvertFrom-Json -AsHashtable
    $composition.capabilities += @(@{id='baseline-management';version='1'}, @{id='baseline-propagation';version='1'})
    $missingBase = @{} + $composition
    $missingBase.capabilities = @($composition.capabilities | Where-Object id -CNE 'baseline-management')
    Save-Json $compositionPath $missingBase
    $invalidProfile = Test-VoidAgentAdapterRegistry -ProfilePath (Join-Path $profileRoot 'profile.json')
    Assert-True (-not $invalidProfile.Valid -and ($invalidProfile.Errors -join ' ') -like '*baseline-propagation/1 requires baseline-management/1*') 'Structural validation accepted propagation without its baseline prerequisite.'
    $discoveryRejection = $null
    try { Get-VoidAgentSkills -ProfilePath (Join-Path $profileRoot 'profile.json') -Agent codex -InfrastructureRoot $root | Out-Null }
    catch { $discoveryRejection = $_.Exception.Message }
    Assert-True ($discoveryRejection -like '*baseline-propagation/1 requires baseline-management/1*') 'Discovery accepted propagation without its baseline prerequisite.'
    Save-Json $compositionPath $composition
    $packages = @{}
    $sharedPaths = @('contracts/baseline/propagation-contract.md') + @(
        'propagation-plan', 'propagation-receipt', 'output-layout', 'output-slot' |
            ForEach-Object { "schemas/baseline/$_.schema.json" })
    $packageHashes = [Collections.Generic.List[object]]::new()
    foreach ($agent in @('codex','claude')) {
        $destination = Join-Path $runRoot "packages/$agent"
        $installed = Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profileRoot 'profile.json') -Adapter $agent -DestinationRoot $destination
        Assert-True ($installed.status -ceq 'installed') 'Native package installation failed.'
        $packages[$agent] = $destination
        $manifest = Get-Content -LiteralPath (Join-Path $destination 'void-package.json') -Raw | ConvertFrom-Json
        Assert-True ($manifest.skills -contains 'void-baseline-propagation') 'Propagation native skill is missing.'
        Assert-True ($manifest.skills -contains 'void-baseline') 'Propagation lost the underlying baseline skill.'
        Assert-True ($manifest.contracts -contains 'void.baseline-propagation/1') 'Propagation contract is not selected.'
        foreach ($relative in $sharedPaths + @('src/VoidAgent.Baseline/VoidAgent.Baseline.psm1', 'src/VoidAgent.Baseline/Propagation.ps1')) {
            $sourceHash = (Get-FileHash -LiteralPath (Join-Path $root $relative) -Algorithm SHA256).Hash.ToLowerInvariant()
            $installedHash = (Get-FileHash -LiteralPath (Join-Path $destination "project-binding/scripts/runtime/$relative") -Algorithm SHA256).Hash.ToLowerInvariant()
            Assert-True ($sourceHash -ceq $installedHash) "Installed shared input differs: $agent/$relative"
            $packageHashes.Add(@{agent=$agent;path=$relative;sha256=$installedHash})
        }
        foreach ($relative in @('vaw.ps1','scripts/baseline.ps1')) {
            $sourceHash = (Get-FileHash -LiteralPath (Join-Path $root $relative) -Algorithm SHA256).Hash.ToLowerInvariant()
            $installedHash = (Get-FileHash -LiteralPath (Join-Path $destination "project-binding/$relative") -Algorithm SHA256).Hash.ToLowerInvariant()
            Assert-True ($sourceHash -ceq $installedHash) "Installed entrypoint differs: $agent/$relative"
            $packageHashes.Add(@{agent=$agent;path=$relative;sha256=$installedHash})
        }
    }
    Save-Json (Join-Path $runRoot 'TESTED-HASHES.json') $packageHashes.ToArray()

    $bindingRoot = Join-Path $runRoot 'bound-repository'
    [IO.Directory]::CreateDirectory($bindingRoot) | Out-Null
    & git -C $bindingRoot init --initial-branch=main | Out-Null
    if ($LASTEXITCODE) { throw 'Fixture Git initialization failed.' }
    & git -C $bindingRoot remote add origin 'https://example.test/acme/sample.git'
    if ($LASTEXITCODE) { throw 'Fixture remote initialization failed.' }
    Set-Content -LiteralPath (Join-Path $bindingRoot 'PROJECT.md') -Value '# Synthetic propagation consumer'
    $bindings = Join-Path $runRoot 'bindings.json'
    Register-VoidAgentBinding -RepositoryPath $bindingRoot -RemoteName origin -ProfileId sample -ProfileRevision 1 -ProfilesPath $profiles -BindingsPath $bindings | Out-Null
    foreach ($agent in @('codex','claude')) {
        $detail = Invoke-Cli (Join-Path $packages[$agent] 'project-binding/vaw.ps1') @('skills','show','void-baseline-propagation','-RepositoryPath',$bindingRoot,'-BindingsPath',$bindings,'-Json')
        Assert-True ($detail.complete -and $detail.skills[0].name -ceq 'void-baseline-propagation') 'Installed propagation discovery is incomplete.'
        foreach ($contract in $detail.skills[0].contracts) {
            Assert-True ([IO.Path]::GetFullPath($contract.path).StartsWith([IO.Path]::GetFullPath($packages[$agent]) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) 'Installed propagation discovery escaped its package.'
        }
    }

    $policyRoot = Join-Path $runRoot 'policy'
    $controls = Join-Path $policyRoot 'controls'
    [IO.Directory]::CreateDirectory($controls) | Out-Null
    $sdkRoots = @{}
    foreach ($label in @('alpha','beta')) {
        $sdkRoots[$label] = Join-Path $runRoot "sdk-$label"
        [IO.Directory]::CreateDirectory($sdkRoots[$label]) | Out-Null
        Set-Content -LiteralPath (Join-Path $sdkRoots[$label] 'payload.txt') -Value "actual-$label-payload" -Encoding utf8
    }
    Assert-True ((Get-FileHash -LiteralPath (Join-Path $sdkRoots.alpha 'payload.txt')).Hash -cne (Get-FileHash -LiteralPath (Join-Path $sdkRoots.beta 'payload.txt')).Hash) 'The two SDK fixtures must contain different actual bytes.'
    $adapterPath = Join-Path $policyRoot 'consumer.ps1'
    @'
param([string]$RequestPath,[string]$ResponsePath)
$ErrorActionPreference='Stop'
$request=Get-Content -LiteralPath $RequestPath -Raw | ConvertFrom-Json -Depth 64
$outputRoot=$request.workspace.outputRoots[0]
$configurationPath=Join-Path $outputRoot 'effective.json'
$selected=@($request.baseline.artifacts | Where-Object id -eq 'sdk')[0]
if($request.phase -ne 'run') {
    $configuration=if(Test-Path -LiteralPath $configurationPath) { Get-Content -LiteralPath $configurationPath -Raw | ConvertFrom-Json } else { $null }
    $matches=$null -ne $configuration -and $configuration.sdk -ceq $selected.root
    @{schemaVersion=1;status=$(if($matches){'passed'}else{'blocked'});summary='Observed configuration in the effective output slot.';
      artifacts=@(if($configuration){@{id='sdk';root=$configuration.sdk}});
      dimensions=$(if($configuration){$configuration.dimensions}else{@{}});
      evidence=@(if($configuration){$configurationPath});inUseSnapshotId=$null} |
        ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResponsePath -Encoding utf8
    exit 0
}
[IO.Directory]::CreateDirectory($outputRoot) | Out-Null
if($request.operationName -eq 'configure') {
    @{sdk=$selected.root;dimensions=$request.workspace.dimensions} | ConvertTo-Json -Depth 10 |
        Set-Content -LiteralPath $configurationPath -Encoding utf8
    $outputs=@($configurationPath)
}
elseif($request.operationName -eq 'consume') {
    $control=Get-Content -LiteralPath (Join-Path $PSScriptRoot ('controls/'+$request.workspace.id+'.json')) -Raw | ConvertFrom-Json
    if($control.blocked) {
        @{schemaVersion=1;status='blocked';summary='Synthetic consumer condition prevents execution.';outputs=@();evidence=@()} |
            ConvertTo-Json | Set-Content -LiteralPath $ResponsePath -Encoding utf8
        exit 0
    }
    $configuration=Get-Content -LiteralPath $configurationPath -Raw | ConvertFrom-Json
    $payload=Get-Content -LiteralPath (Join-Path $configuration.sdk 'payload.txt') -Raw
    $resultPath=Join-Path $outputRoot 'consumed.json'
    $counterPath=Join-Path $outputRoot 'consume-count.txt'
    $count=if(Test-Path -LiteralPath $counterPath){[int](Get-Content -LiteralPath $counterPath -Raw)}else{0}
    Set-Content -LiteralPath $counterPath -Value ($count+1)
    @{sdk=$configuration.sdk;payload=$payload;workspaceId=$request.workspace.id} | ConvertTo-Json |
        Set-Content -LiteralPath $resultPath -Encoding utf8
    @{sdk=$configuration.sdk;dimensions=$configuration.dimensions;consumedPayload=$payload} |
        ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $configurationPath -Encoding utf8
    $outputs=@($resultPath,$counterPath,$configurationPath)
}
else { throw 'Undeclared fixture operation.' }
@{schemaVersion=1;status='passed';summary='Executed the configured consumer operation.';outputs=$outputs;evidence=$outputs} |
    ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ResponsePath -Encoding utf8
'@ | Set-Content -LiteralPath $adapterPath -Encoding utf8
    $argumentsSchema = Join-Path $policyRoot 'arguments.schema.json'
    Save-Json $argumentsSchema @{type='object';additionalProperties=$false;properties=@{}}
    $pin = @{path='consumer.ps1';sha256=(Get-FileHash -LiteralPath $adapterPath -Algorithm SHA256).Hash.ToLowerInvariant()}
    $argumentsPin = @{path='arguments.schema.json';sha256=(Get-FileHash -LiteralPath $argumentsSchema -Algorithm SHA256).Hash.ToLowerInvariant()}
    $policyPath = Join-Path $policyRoot 'policy.json'
    Save-Json $policyPath @{schemaVersion=1;contractId='void.baseline/1';scopeId='propagation-adapters';storeKey='store';requiredEvidence=@('fixture');consumers=@(
        @{id='consumer';required=$true;artifactIds=@('sdk');sourceAnchor=$null;inspector=$pin;operations=@(
            @{id='configure';kind='prepare';handler=$pin;argumentsSchema=$argumentsPin},
            @{id='consume';kind='execute';handler=$pin;argumentsSchema=$argumentsPin})})}
    $locationsPath = Join-Path $runRoot 'locations.json'
    Save-Json $locationsPath @{schemaVersion=1;locations=@{store=(Join-Path $runRoot 'store');'sdk-alpha'=$sdkRoots.alpha;'sdk-beta'=$sdkRoots.beta}}
    $fixtureEvidence = Join-Path $runRoot 'fixture-evidence.txt'
    Set-Content -LiteralPath $fixtureEvidence -Value 'Synthetic two-payload installed propagation fixture; no product qualification.'
    $approval = Join-Path $runRoot 'approval.txt'
    Set-Content -LiteralPath $approval -Value 'Trusted test host approves these synthetic snapshots only.'
    $dimensions = @{flavor='optimized';machine='synthetic'}
    $codex = Join-Path $packages.codex 'project-binding/vaw.ps1'
    $claude = Join-Path $packages.claude 'project-binding/vaw.ps1'
    $common = @('-PolicyPath',$policyPath,'-LocationsPath',$locationsPath)
    $snapshots = @{}
    foreach ($label in @('alpha','beta')) {
        $candidatePath = Join-Path $runRoot "candidate-$label.json"
        Save-Json $candidatePath @{schemaVersion=1;scopeId='propagation-adapters';description="Synthetic $label payload";artifacts=@(@{id='sdk';locationKey="sdk-$label";files=@();dimensions=$dimensions;source=@{commit=$null;contentId=$null}});evidence=@(@{id='fixture';path=$fixtureEvidence})}
        $captured = Invoke-Cli $codex (@('baseline','capture','-CandidatePath',$candidatePath)+$common)
        $snapshots[$label] = $captured.snapshotId
    }
    $null = Invoke-Cli $claude (@('baseline','approve','-SnapshotId',$snapshots.alpha,'-ApprovalReference',$approval)+$common)
    $null = Invoke-Cli $codex (@('baseline','activate','-SnapshotId',$snapshots.alpha,'-ExpectedGeneration','0','-Reason','Initial synthetic payload.')+$common)
    $outputRoots = @{}
    $flatHashes = @{}
    foreach ($id in @('consumer-a','consumer-b')) {
        $workspaceRoot = Join-Path $runRoot "workspaces/$id"
        [IO.Directory]::CreateDirectory($workspaceRoot) | Out-Null
        Set-Content -LiteralPath (Join-Path $workspaceRoot 'source.txt') -Value "Source for $id."
        $outputRoots[$id] = Join-Path $workspaceRoot 'build'
        Save-Json (Join-Path $controls "$id.json") @{blocked=$false}
        $workspacePath = Join-Path $runRoot "$id.json"
        Save-Json $workspacePath @{schemaVersion=1;id=$id;consumerId='consumer';root=$workspaceRoot;purpose='current';snapshotId=$null;dimensions=$dimensions;outputRoots=@($outputRoots[$id]);projectionPath='.vaw/baseline.json'}
        $null = Invoke-Cli $codex (@('baseline','register','-WorkspacePath',$workspacePath)+$common)
        $null = Invoke-Cli $codex (@('baseline','invoke','-WorkspaceId',$id,'-Operation','configure')+$common)
        $null = Invoke-Cli $claude (@('baseline','invoke','-WorkspaceId',$id,'-Operation','consume')+$common)
        $flat = Join-Path $outputRoots[$id] 'consumed.json'
        Assert-True ((Get-Content -LiteralPath $flat -Raw | ConvertFrom-Json).payload -like '*actual-alpha-payload*') 'Initial workspace did not consume alpha.'
        $flatHashes[$id] = (Get-FileHash -LiteralPath $flat -Algorithm SHA256).Hash
    }

    $planPath = Join-Path $runRoot 'plan.json'
    $plan = @{schemaVersion=1;contractId='void.baseline-propagation/1';scopeId='propagation-adapters';policySha256=(Get-FileHash -LiteralPath $policyPath -Algorithm SHA256).Hash.ToLowerInvariant();consumers=@(
        @{id='consumer';dependsOn=@();outputMode='snapshot';steps=@(
            @{id='configure';kind='operation';operation='configure';arguments=@{};retry='idempotent'},
            @{id='consume';kind='operation';operation='consume';arguments=@{};retry='idempotent'})})}
    Save-Json $planPath $plan
    $planHash = (Get-FileHash -LiteralPath $planPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $notice = @('baseline','propagate','-PlanPath',$planPath,'-PlanSha256',$planHash,'-ExpectedGeneration','1','-SnapshotId',$snapshots.beta,'-Reason','Apply the approved second payload.')+$common
    $null = Invoke-Cli $codex $notice -ExpectFailure
    $status = Invoke-Cli $codex (@('baseline','status')+$common)
    Assert-True ($status.generation -eq 1 -and $status.snapshotId -ceq $snapshots.alpha) 'An unapproved target changed active selection.'
    $null = Invoke-Cli $claude (@('baseline','approve','-SnapshotId',$snapshots.beta,'-ApprovalReference',$approval)+$common)
    $invalidPlan = @{} + $plan
    $invalidPlan.unrecognizedCoordinatorField = $true
    $invalidPath = Join-Path $runRoot 'invalid-plan.json'
    Save-Json $invalidPath $invalidPlan
    $rejected = Invoke-Cli $codex (@('baseline','propagate','-PlanPath',$invalidPath,'-PlanSha256',(Get-FileHash -LiteralPath $invalidPath -Algorithm SHA256).Hash.ToLowerInvariant(),'-ExpectedGeneration','1','-SnapshotId',$snapshots.beta,'-Reason','Invalid plan must not activate.')+$common) -ExpectFailure
    Assert-True ($rejected.message -like '*unrecognizedCoordinatorField*') 'Closed propagation plan did not identify the unknown field.'
    $status = Invoke-Cli $codex (@('baseline','status')+$common)
    Assert-True ($status.generation -eq 1) 'Rejected plan still activated its target.'

    Save-Json (Join-Path $controls 'consumer-b.json') @{blocked=$true}
    $partial = Invoke-Cli $codex $notice -ExpectFailure
    $partialReceipt = Read-PropagationReceipt $partial 'partial'
    Assert-True ($partial.status -ceq 'incomplete') 'One blocked required workspace must prevent completion.'
    Assert-True ($partialReceipt.targetGeneration -eq 2 -and $partialReceipt.targetSnapshotId -ceq $snapshots.beta) 'Notice did not pin the second approved payload.'
    Assert-True (@($partialReceipt.workspaces).Count -eq 2) 'The recipe silently omitted an enrolled current workspace.'
    Assert-True (@($partialReceipt.workspaces | Where-Object { $_.workspaceId -ceq 'consumer-a' -and $_.status -ceq 'adopted' }).Count -eq 1) 'Independent consumer did not complete its recipe.'
    Assert-True (@($partialReceipt.workspaces | Where-Object { $_.workspaceId -ceq 'consumer-b' -and $_.status -in @('blocked','failed') }).Count -eq 1) 'Blocked consumer was incorrectly reported adopted.'
    $slots = @{}
    foreach ($id in @('consumer-a','consumer-b')) {
        $slots[$id] = Join-Path $outputRoots[$id] ('.vaw-baseline-slots/'+$snapshots.beta.Substring(0,16))
        Assert-True ((Get-FileHash -LiteralPath (Join-Path $outputRoots[$id] 'consumed.json') -Algorithm SHA256).Hash -ceq $flatHashes[$id]) 'Propagation overwrote an existing flat output.'
    }
    Assert-True ((Get-Content -LiteralPath (Join-Path $slots['consumer-a'] 'consumed.json') -Raw | ConvertFrom-Json).payload -like '*actual-beta-payload*') 'Completed consumer did not consume the actual beta bytes.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $slots['consumer-b'] 'consumed.json'))) 'Blocked consumer unexpectedly produced accepted output.'
    $status = Invoke-Cli $claude (@('baseline','status')+$common)
    Assert-True ($status.generation -eq 2 -and $status.propagation -cne 'fully-adopted') 'Prepare adoption hid the failed required recipe.'

    $staleDuringFailure = Invoke-Cli $claude (@('baseline','propagate','-PlanPath',$planPath,'-PlanSha256',$planHash,'-ExpectedGeneration','0','-SnapshotId',$snapshots.alpha,'-Reason','Stale notice while the current recipe is incomplete.')+$common) -ExpectFailure
    Assert-True ($staleDuringFailure.status -ceq 'superseded') 'An unrelated stale notice was not rejected.'
    $status = Invoke-Cli $codex (@('baseline','status')+$common)
    Assert-True ($status.generation -eq 2 -and $status.propagation -cne 'fully-adopted') 'A stale notice hid the current generation incomplete recipe.'

    Save-Json (Join-Path $controls 'consumer-b.json') @{blocked=$false}
    $completed = Invoke-Cli $claude $notice
    $completeReceipt = Read-PropagationReceipt $completed 'completed'
    Assert-True ($completed.status -ceq 'completed' -and $completeReceipt.targetGeneration -eq 2) 'Retry failed to complete the original activation.'
    Assert-True (@($completeReceipt.workspaces | Where-Object status -cne 'adopted').Count -eq 0) 'Retry left a required workspace unadopted.'
    foreach ($workspaceResult in $completeReceipt.workspaces) {
        $sharedPath = Join-Path $slots[$workspaceResult.workspaceId] 'effective.json'
        $prepareStep = @($workspaceResult.steps | Where-Object id -CEQ 'configure')[0]
        $consumeStep = @($workspaceResult.steps | Where-Object id -CEQ 'consume')[0]
        $preparedOutput = @($prepareStep.outputs | Where-Object path -CEQ $sharedPath)
        $consumedOutput = @($consumeStep.outputs | Where-Object path -CEQ $sharedPath)
        Assert-True ($preparedOutput.Count -eq 1 -and $consumedOutput.Count -eq 1) 'Both operations must declare the same shared output.'
        Assert-True ($preparedOutput[0].sha256 -cne $consumedOutput[0].sha256) 'The later operation must actually change the shared output bytes.'
        Assert-True ((Get-FileHash -LiteralPath $sharedPath -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $consumedOutput[0].sha256) 'The shared output does not match its last successful writer.'
        $prepareEvidence = @($prepareStep.evidence | Where-Object path -CEQ $sharedPath)[0]
        Assert-True ((Get-FileHash -LiteralPath $prepareEvidence.copyPath -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $preparedOutput[0].sha256) 'Earlier shared-output evidence was lost or rewritten.'
    }
    foreach ($id in @('consumer-a','consumer-b')) {
        Assert-True ((Get-Content -LiteralPath (Join-Path $slots[$id] 'consumed.json') -Raw | ConvertFrom-Json).payload -like '*actual-beta-payload*') 'Retry did not consume beta in both workspaces.'
        Assert-True ([int](Get-Content -LiteralPath (Join-Path $slots[$id] 'consume-count.txt') -Raw) -eq 1) 'Retry replayed completed consumer work.'
    }
    $again = Invoke-Cli $codex $notice
    Assert-True ($again.status -ceq 'completed') 'Completed exact notice is not repeatable.'
    $status = Invoke-Cli $codex (@('baseline','status')+$common)
    Assert-True ($status.generation -eq 2) 'Repeated notice manufactured another activation generation.'
    foreach ($id in @('consumer-a','consumer-b')) {
        Assert-True ([int](Get-Content -LiteralPath (Join-Path $slots[$id] 'consume-count.txt') -Raw) -eq 1) 'Repeated notice replayed accepted work.'
    }
    $null = Invoke-Cli $claude (@('baseline','sync','-WorkspaceId','consumer-a','-ExpectedGeneration','2','-ExpectedSnapshotId',$snapshots.beta,'-LockTimeoutMilliseconds','0')+$common)
    $null = Invoke-Cli $codex (@('baseline','sync','-WorkspaceId','consumer-a','-ExpectedGeneration','2','-ExpectedSnapshotId',$snapshots.alpha)+$common) -ExpectFailure
    $null = Invoke-Cli $claude (@('baseline','activate','-SnapshotId',$snapshots.alpha,'-ExpectedGeneration','2','-Reason','Separate explicit activation after completed propagation.')+$common)
    $stale = Invoke-Cli $codex $notice -ExpectFailure
    Assert-True ($stale.status -ceq 'superseded') 'A stale notice was not classified as superseded.'
    $status = Invoke-Cli $claude (@('baseline','status')+$common)
    Assert-True ($status.generation -eq 3 -and $status.snapshotId -ceq $snapshots.alpha) 'A stale notice overwrote the newer active selection.'

    Save-Json (Join-Path $runRoot 'RESULT.json') @{status='passed';assertions=$script:assertions;scope='Installed two-payload, two-workspace propagation and bounded retry';commands=$script:commands.ToArray();limitations=@('Synthetic trusted integrations; no product SDK, GUI or daemon qualification.')}
    "PASS: $script:assertions baseline propagation adapter assertions; evidence: $runRoot"
}
catch {
    Save-Json (Join-Path $runRoot 'RESULT.json') @{status='failed';assertions=$script:assertions;error=$_.Exception.ToString();commands=$script:commands.ToArray()}
    throw
}
