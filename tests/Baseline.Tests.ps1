param([string]$EvidenceRoot)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repository = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$modulePath = Join-Path $repository 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1'
Import-Module $modulePath -Force
$script:assertions = 0
if (-not $EvidenceRoot) { $EvidenceRoot = Join-Path $repository '.local/tests/baseline' }
$runRoot = Join-Path ([IO.Path]::GetFullPath($EvidenceRoot)) ('run-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($runRoot) | Out-Null

function Assert-Equal($Expected,$Actual,[string]$Message) {
    $script:assertions++
    if ($Expected -cne $Actual) { throw "$Message Expected '$Expected', got '$Actual'." }
}
function Assert-True([bool]$Condition,[string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw $Message }
}
function Assert-Rejected([scriptblock]$Action,[string]$Pattern,[string]$Message) {
    $script:assertions++
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw "$Message Wrong failure: $($_.Exception.Message)" }
        return
    }
    throw "$Message Operation unexpectedly succeeded."
}
function Write-Json([string]$Path,$Value) {
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 64),[Text.UTF8Encoding]::new($false))
}
function Copy-Value($Value) { return $Value | ConvertTo-Json -Depth 64 | ConvertFrom-Json -AsHashtable -Depth 64 }
function Get-Pin([string]$Path) { return @{path=[IO.Path]::GetFileName($Path);sha256=(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()} }
function Start-TestProcess([string]$Script,[string[]]$Arguments=@()) {
    $start=[Diagnostics.ProcessStartInfo]::new()
    $start.FileName=(Get-Process -Id $PID).Path
    $start.UseShellExecute=$false
    $start.CreateNoWindow=$true
    $start.RedirectStandardOutput=$true
    $start.RedirectStandardError=$true
    foreach($argument in @('-NoProfile','-NonInteractive','-File',$Script)+$Arguments){$start.ArgumentList.Add($argument)}
    $process=[Diagnostics.Process]::Start($start)
    return @{process=$process;out=$process.StandardOutput.ReadToEndAsync();err=$process.StandardError.ReadToEndAsync()}
}
function Wait-TestProcess($Job) {
    try {
        if(-not $Job.process.WaitForExit(60000)){$Job.process.Kill($true);throw 'Test child timed out.'}
        return @{exitCode=$Job.process.ExitCode;stdout=$Job.out.GetAwaiter().GetResult();stderr=$Job.err.GetAwaiter().GetResult()}
    } finally {$Job.process.Dispose()}
}

$policyRoot=Join-Path $runRoot 'policy'
[IO.Directory]::CreateDirectory($policyRoot)|Out-Null
$inspectorPath=Join-Path $policyRoot 'inspect.ps1'
@'
param([string]$RequestPath,[string]$ResponsePath)
$ErrorActionPreference='Stop'
$request=Get-Content -LiteralPath $RequestPath -Raw|ConvertFrom-Json -AsHashtable
$effectivePath=Join-Path $request.workspace.root 'build/effective.json'
$effective=Get-Content -LiteralPath $effectivePath -Raw|ConvertFrom-Json -AsHashtable
$status=if($effective.Contains('blocked') -and $effective.blocked){'blocked'}else{'passed'}
$result=@{schemaVersion=1;status=$status;summary='Read effective fixture configuration.';artifacts=@(@{id='sdk';root=$effective.sdk});dimensions=$effective.dimensions;evidence=@($effectivePath);inUseSnapshotId=$null}
$result|ConvertTo-Json -Depth 32|Set-Content -LiteralPath $ResponsePath
'@ | Set-Content -LiteralPath $inspectorPath
$handlerPath=Join-Path $policyRoot 'run.ps1'
@'
param([string]$RequestPath,[string]$ResponsePath)
$ErrorActionPreference='Stop'
$r=Get-Content -LiteralPath $RequestPath -Raw|ConvertFrom-Json -AsHashtable
$effectivePath=Join-Path $r.workspace.root 'build/effective.json'
$effective=Get-Content -LiteralPath $effectivePath -Raw|ConvertFrom-Json -AsHashtable
$output=$r.workspace.outputRoots[0]
[IO.Directory]::CreateDirectory($output)|Out-Null
if($r.arguments.mode -eq 'prepare'){
 $effective.sdk=$r.baseline.artifacts[0].root
 $effective.dimensions=$r.workspace.dimensions
 $effective.blocked=$false
 $effective|ConvertTo-Json -Depth 20|Set-Content -LiteralPath $effectivePath
}
if($r.arguments.mode -eq 'source-drift'){Add-Content -LiteralPath (Join-Path $r.workspace.root 'source.txt') 'during-operation'}
if($r.arguments.mode -eq 'artifact-drift'){Add-Content -LiteralPath (Join-Path $effective.sdk 'payload.txt') 'during-operation'}
if($r.arguments.mode -eq 'delay'){
 [IO.File]::WriteAllText((Join-Path $output 'started.txt'),'started')
 Start-Sleep -Seconds 2
}
$resultPath=Join-Path $output 'result.txt'
[IO.File]::WriteAllText($resultPath,[IO.File]::ReadAllText((Join-Path $effective.sdk 'payload.txt')))
$status=if($r.arguments.mode -eq 'fail'){'failed'}else{'passed'}
@{schemaVersion=1;status=$status;summary='Consumed the actual configured SDK.';outputs=@($resultPath);evidence=@($resultPath)}|ConvertTo-Json -Depth 32|Set-Content -LiteralPath $ResponsePath
'@|Set-Content -LiteralPath $handlerPath
$argumentsSchema=Join-Path $policyRoot 'arguments.schema.json'
Write-Json $argumentsSchema @{'$schema'='https://json-schema.org/draft/2020-12/schema';type='object';additionalProperties=$false;required=@('mode');properties=@{mode=@{enum=@('normal','prepare','fail','delay','source-drift','artifact-drift')}}}
$policy=@{schemaVersion=1;contractId='void.baseline/1';scopeId='synthetic';storeKey='store';requiredEvidence=@('tests');consumers=@(@{id='consumer';required=$true;artifactIds=@('sdk');sourceAnchor=$null;inspector=(Get-Pin $inspectorPath);operations=@(@{id='prepare';kind='prepare';handler=(Get-Pin $handlerPath);argumentsSchema=(Get-Pin $argumentsSchema)},@{id='test';kind='execute';handler=(Get-Pin $handlerPath);argumentsSchema=(Get-Pin $argumentsSchema)},@{id='publish';kind='publish';handler=(Get-Pin $handlerPath);argumentsSchema=(Get-Pin $argumentsSchema)})})}
$policyPath=Join-Path $policyRoot 'policy.json'
Write-Json $policyPath $policy
$sdkOne=Join-Path $runRoot 'sdk-one'
$sdkTwo=Join-Path $runRoot 'sdk-two'
$sdkThree=Join-Path $runRoot 'sdk-three'
foreach($entry in @(@($sdkOne,'one'),@($sdkTwo,'two'),@($sdkThree,'three'))){[IO.Directory]::CreateDirectory($entry[0])|Out-Null;[IO.File]::WriteAllText((Join-Path $entry[0] 'payload.txt'),$entry[1])}
$locations=@{schemaVersion=1;locations=@{store=(Join-Path $runRoot 'store');'sdk-one'=$sdkOne;'sdk-two'=$sdkTwo;'sdk-three'=$sdkThree}}
$locationsPath=Join-Path $runRoot 'locations.json'
Write-Json $locationsPath $locations
$proof=Join-Path $runRoot 'test-evidence.txt'
[IO.File]::WriteAllText($proof,'Synthetic evidence; not product acceptance.')
$ownerDecision=Join-Path $runRoot 'approval.txt'
[IO.File]::WriteAllText($ownerDecision,'Synthetic explicit promotion approval.')
$candidate=@{schemaVersion=1;scopeId='synthetic';description='Fixture version labels do not identify payloads.';artifacts=@(@{id='sdk';locationKey='sdk-one';files=@();dimensions=@{configuration='Release'};source=@{commit=$null;contentId=$null}});evidence=@(@{id='tests';path=$proof})}
$candidatePath=Join-Path $runRoot 'candidate.json'
Write-Json $candidatePath $candidate
$common=@{PolicyPath=$policyPath;LocationsPath=$locationsPath}

try {
    Assert-Equal 'uninitialized' (Get-VoidAgentBaseline @common).status 'Empty authority status.'
    $temporary = Join-Path $runRoot 'scratch/.local/evidence.json'
    Write-Json $temporary @{fixture=$true}
    $disposable = Copy-Value $candidate
    $disposable.evidence[0].path = $temporary
    Write-Json (Join-Path $runRoot 'disposable.json') $disposable
    Assert-Rejected {New-VoidAgentBaselineSnapshot @common -CandidatePath (Join-Path $runRoot 'disposable.json')} 'disposable_input' 'A durable snapshot cannot reference disposable evidence.'
    Assert-True (-not(Test-Path -LiteralPath $locations.locations.store)) 'Status must not create the store.'
    $bad=Copy-Value $candidate
    $bad.unexpected=$true
    Write-Json (Join-Path $runRoot 'bad.json') $bad
    Assert-Rejected {New-VoidAgentBaselineSnapshot @common -CandidatePath (Join-Path $runRoot 'bad.json')} 'JSON|schema|properties' 'Unknown fields must be rejected.'
    $overlapLocations=Copy-Value $locations
    $overlapLocations.locations.store=$sdkOne
    Write-Json (Join-Path $runRoot 'overlap-locations.json') $overlapLocations
    Assert-Rejected {New-VoidAgentBaselineSnapshot -PolicyPath $policyPath -LocationsPath (Join-Path $runRoot 'overlap-locations.json') -CandidatePath $candidatePath} 'overlap' 'Store cannot overlap artifact.'
    Assert-True (-not(Test-Path -LiteralPath (Join-Path $sdkOne 'snapshots'))) 'Rejected overlap must not write inside SDK.'
    $first=New-VoidAgentBaselineSnapshot @common -CandidatePath $candidatePath
    Assert-Equal 'captured' $first.status 'Capture.'
    Assert-Rejected {Approve-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ApprovalReference $temporary} 'disposable_input' 'Approval must not rely on disposable storage.'
    Assert-Equal $first.snapshotId (New-VoidAgentBaselineSnapshot @common -CandidatePath $candidatePath).snapshotId 'Capture is content-idempotent.'
    Assert-Rejected {Set-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ExpectedGeneration 0 -Reason 'No approval'} 'missing|exist' 'Unapproved activation.'
    Approve-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ApprovalReference $ownerDecision|Out-Null
    $active=Set-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ExpectedGeneration 0 -Reason 'Initial selection'
    Assert-Equal 1 $active.generation 'First generation.'
    # The original immutable snapshot and approval can be verified after storage migration.
    $retained = Join-Path $runRoot 'retained'
    [IO.Directory]::CreateDirectory($retained) | Out-Null
    foreach ($original in $proof,$ownerDecision) {
        $copy = Join-Path $retained (Split-Path -Leaf $original)
        $hash = (Get-FileHash -LiteralPath $original).Hash.ToLowerInvariant()
        $material = [Text.Encoding]::UTF8.GetBytes($original + [char]0 + $hash)
        $slot = 'pinned-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($material)).ToLowerInvariant()
        $locations.locations[$slot] = $copy
        Copy-Item -LiteralPath $original -Destination $copy
    }
    Write-Json $locationsPath $locations
    [IO.File]::WriteAllText($copy,'Changed approval')
    Assert-Rejected {Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId -RequireApproval} 'approval_reference_changed' 'A good original cannot mask a changed mapped approval.'
    Copy-Item -LiteralPath $ownerDecision -Destination $copy -Force
    $mappedProof = Join-Path $retained (Split-Path -Leaf $proof)
    [IO.File]::WriteAllText($mappedProof,'Changed evidence')
    Assert-Rejected {Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId -RequireApproval} 'evidence_changed' 'A good original cannot mask changed mapped evidence.'
    Copy-Item -LiteralPath $proof -Destination $mappedProof -Force
    foreach ($original in $proof,$ownerDecision) { Remove-Item -LiteralPath $original }
    Assert-Equal 'verified' (Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId -RequireApproval).status 'Independent of both former paths.'
    Copy-Item -LiteralPath $copy -Destination $ownerDecision
    Copy-Item -LiteralPath $mappedProof -Destination $proof
    foreach ($key in @($locations.locations.Keys)) { if ($key.StartsWith('pinned-')) { $locations.locations.Remove($key) } }
    Write-Json $locationsPath $locations
    Assert-Rejected {Set-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ExpectedGeneration 0 -Reason 'Stale writer'} 'generation_conflict' 'Stale promoter.'
    [IO.File]::WriteAllText((Join-Path $sdkOne 'extra.txt'),'extra')
    Assert-Rejected {Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId} 'artifact_changed' 'Full inventory must reject added payload.'
    [IO.File]::Delete((Join-Path $sdkOne 'extra.txt'))
    Assert-Equal 'verified' (Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId).status 'Restored fixture identity.'
    $workspaceRoot=Join-Path $runRoot 'workspace'
    [IO.Directory]::CreateDirectory($workspaceRoot)|Out-Null
    $workspace=@{schemaVersion=1;id='work-one';consumerId='consumer';root=$workspaceRoot;purpose='current';snapshotId=$null;dimensions=@{configuration='Release'};outputRoots=@((Join-Path $workspaceRoot 'build'));projectionPath='.vaw/baseline.json'}
    $workspacePath=Join-Path $runRoot 'workspace.json'
    Write-Json $workspacePath $workspace
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Release'}}
    Assert-Equal 'registered' (Register-VoidAgentBaselineWorkspace @common -WorkspacePath $workspacePath).status 'Workspace registration.'
    Assert-Equal 'pending' (Get-VoidAgentBaseline @common).workspaces[0].status 'Registration is not adoption.'
    Assert-Equal 'current' (Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'work-one').status 'Observed adoption.'
    Assert-Equal 'fully-adopted' (Get-VoidAgentBaseline @common).propagation 'Required consumer adoption.'
    $argumentsPath=Join-Path $runRoot 'arguments.json'
    Write-Json $argumentsPath @{mode='normal'}
    $execution=Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'test' -ArgumentsPath $argumentsPath
    Assert-Equal 'passed' $execution.status 'Actual handler runs.'
    Assert-Equal 'one' ([IO.File]::ReadAllText((Join-Path $workspaceRoot 'build/result.txt'))) 'Actual configured SDK consumed.'
    $receipt=Get-Content -LiteralPath $execution.receipt -Raw|ConvertFrom-Json
    Assert-Equal $first.snapshotId $receipt.payload.snapshotId 'Receipt snapshot attribution.'
    Assert-Equal 1 $receipt.payload.outputs.Count 'Output fingerprint retained.'
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'shell' -ArgumentsPath $argumentsPath} 'operation_unknown' 'Undeclared command cannot run.'
    Write-Json $argumentsPath @{mode='normal';command='untrusted'}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'JSON|schema|properties' 'Closed operation arguments.'
    Write-Json $argumentsPath @{mode='normal'}
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkTwo;dimensions=@{configuration='Release'}}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'effective_artifact_mismatch' 'Wrong effective SDK blocks dispatch.'
    Assert-Equal 'one' ([IO.File]::ReadAllText((Join-Path $workspaceRoot 'build/result.txt'))) 'Wrong SDK did not dispatch.'
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Debug'}}
    Assert-Rejected {Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'work-one'} 'effective_dimensions_mismatch' 'Wrong effective compiler configuration.'
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Release'}}
    $inside=Copy-Value $workspace
    $inside.id='inside-output'
    $inside.root=Join-Path $workspaceRoot 'build/nested-source'
    [IO.Directory]::CreateDirectory($inside.root)|Out-Null
    $inside.outputRoots=@()
    $inside.projectionPath=$null
    Write-Json (Join-Path $runRoot 'inside.json') $inside
    Assert-Rejected {Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'inside.json')} 'inside_other_output' 'Source inside another writable output.'
    $secondCandidate=Copy-Value $candidate
    $secondCandidate.artifacts[0].locationKey='sdk-two'
    Write-Json (Join-Path $runRoot 'candidate-two.json') $secondCandidate
    $second=New-VoidAgentBaselineSnapshot @common -CandidatePath (Join-Path $runRoot 'candidate-two.json')
    Assert-True ($second.snapshotId -cne $first.snapshotId) 'Different payload has distinct snapshot.'
    Approve-VoidAgentBaseline @common -SnapshotId $second.snapshotId -ApprovalReference $ownerDecision|Out-Null
    Set-VoidAgentBaseline @common -SnapshotId $second.snapshotId -ExpectedGeneration 1 -Reason 'Upgrade'|Out-Null
    Assert-Equal 'stale' (Get-VoidAgentBaseline @common).workspaces[0].status 'Activation invalidates old adoption.'
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'effective_artifact_mismatch' 'Old SDK cannot follow new authority implicitly.'
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkTwo;dimensions=@{configuration='Release'}}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'cache_identity_mismatch' 'Old cache remains distinct from new arguments.'
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Release'};blocked=$true}
    Write-Json $argumentsPath @{mode='prepare'}
    Assert-Equal 'passed' (Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'work-one' -Operation 'prepare' -ArgumentsPath $argumentsPath).status 'Declared prepare reconciles then verifies.'
    Assert-Equal 'two' ([IO.File]::ReadAllText((Join-Path $workspaceRoot 'build/result.txt'))) 'Prepared operation consumed upgraded SDK.'
    $historical=Copy-Value $workspace
    $historical.id='history-one';$historical.root=Join-Path $runRoot 'historical';$historical.outputRoots=@((Join-Path $historical.root 'build'));$historical.purpose='historical';$historical.snapshotId=$first.snapshotId
    [IO.Directory]::CreateDirectory($historical.root)|Out-Null
    Write-Json (Join-Path $historical.root 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Release'}}
    Write-Json (Join-Path $runRoot 'historical.json') $historical
    Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'historical.json')|Out-Null
    Assert-Equal 'historical' (Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'history-one').status 'Explicit historical lane.'
    $isolation=Copy-Value $historical
    $isolation.id='isolation-one';$isolation.root=Join-Path $runRoot 'isolation';$isolation.outputRoots=@((Join-Path $isolation.root 'build'));$isolation.purpose='isolation'
    [IO.Directory]::CreateDirectory($isolation.root)|Out-Null
    Write-Json (Join-Path $isolation.root 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Release'}}
    Write-Json (Join-Path $runRoot 'isolation.json') $isolation
    Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'isolation.json')|Out-Null
    Assert-Equal 'isolation' (Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'isolation-one').status 'Isolation does not claim current adoption.'
    Write-Json $argumentsPath @{mode='normal'}
    $isolatedOperation=Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'isolation-one' -Operation 'test' -ArgumentsPath $argumentsPath
    Assert-Equal 'passed' $isolatedOperation.status 'Isolation can execute its approved snapshot.'
    $isolatedAdoption=Get-Content -LiteralPath (Join-Path $locations.locations.store 'workspaces/isolation-one/adoption.json') -Raw|ConvertFrom-Json
    Assert-Equal 'isolation' $isolatedAdoption.payload.status 'Operation preserves isolation adoption context.'
    Write-Json $argumentsPath @{mode='normal'}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'history-one' -Operation 'publish' -ArgumentsPath $argumentsPath} 'publish_requires_current' 'Historical context cannot publish as current.'
    $thirdCandidate=Copy-Value $candidate
    $thirdCandidate.artifacts[0].locationKey='sdk-three'
    $thirdCandidate.evidence=@()
    Write-Json (Join-Path $runRoot 'candidate-three.json') $thirdCandidate
    $third=New-VoidAgentBaselineSnapshot @common -CandidatePath (Join-Path $runRoot 'candidate-three.json')
    Assert-Equal 'verified' (Test-VoidAgentBaselineSnapshot @common -SnapshotId $third.snapshotId).status 'Incomplete candidate is still byte-verifiable.'
    Assert-Rejected {Approve-VoidAgentBaseline @common -SnapshotId $third.snapshotId -ApprovalReference $ownerDecision} 'required_evidence_missing' 'Incomplete qualification cannot be approved.'
    $candidateWorkspace=Copy-Value $workspace
    $candidateWorkspace.id='candidate-one';$candidateWorkspace.root=Join-Path $runRoot 'candidate-workspace';$candidateWorkspace.outputRoots=@((Join-Path $candidateWorkspace.root 'build'));$candidateWorkspace.purpose='candidate';$candidateWorkspace.snapshotId=$third.snapshotId
    [IO.Directory]::CreateDirectory($candidateWorkspace.root)|Out-Null
    Write-Json (Join-Path $candidateWorkspace.root 'build/effective.json') @{sdk=$sdkThree;dimensions=@{configuration='Release'}}
    Write-Json (Join-Path $runRoot 'candidate-workspace.json') $candidateWorkspace
    Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'candidate-workspace.json')|Out-Null
    Assert-Equal 'candidate' (Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'candidate-one').status 'Unpromoted candidate qualification remains explicit.'
    Assert-Rejected {Set-VoidAgentBaseline @common -SnapshotId $third.snapshotId -ExpectedGeneration 2 -Reason 'Unapproved'} 'missing|exist' 'Testable candidate still needs approval to activate.'
    $rollback=Set-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ExpectedGeneration 2 -Reason 'Explicit rollback'
    Assert-Equal 3 $rollback.generation 'Rollback advances generation.'
    Assert-Equal $first.snapshotId $rollback.snapshotId 'Rollback selects prior exact content.'
    $childScript=Join-Path $runRoot 'activate.ps1'
    @'
param([string]$Module,[string]$Policy,[string]$Locations,[string]$Snapshot,[long]$Generation)
$ErrorActionPreference='Stop'
Import-Module $Module -Force
try {Set-VoidAgentBaseline -PolicyPath $Policy -LocationsPath $Locations -SnapshotId $Snapshot -ExpectedGeneration $Generation -Reason 'Concurrent test'|ConvertTo-Json -Depth 20;exit 0}catch{Write-Output $_.Exception.Message;exit 1}
'@|Set-Content -LiteralPath $childScript
    $childArgs=@('-Module',$modulePath,'-Policy',$policyPath,'-Locations',$locationsPath,'-Snapshot',$second.snapshotId,'-Generation','3')
    $one=Start-TestProcess $childScript $childArgs
    $two=Start-TestProcess $childScript $childArgs
    $oneResult=Wait-TestProcess $one
    $twoResult=Wait-TestProcess $two
    Assert-Equal 1 @(@($oneResult,$twoResult)|Where-Object{$_.exitCode -eq 0}).Count 'Exactly one concurrent activation wins.'
    Assert-Equal 1 @(@($oneResult,$twoResult)|Where-Object{$_.stdout -match 'generation_conflict'}).Count 'Losing writer reports conflict.'
    Assert-Equal 4 (Get-VoidAgentBaseline @common).generation 'Concurrent writers advance once.'
    $module=Get-Module VoidAgent.Baseline
    $injected=& $module {
        param($Policy,$Locations,$Snapshot)
        $saved=${function:Write-BaselineState}
        function script:Write-BaselineState {param($Path,$Value) throw 'injected_before_current_replace'}
        try {Set-VoidAgentBaseline -PolicyPath $Policy -LocationsPath $Locations -SnapshotId $Snapshot -ExpectedGeneration 4 -Reason 'Interrupted activation'}
        catch {$_.Exception.Message}
        finally {Set-Item -Path function:script:Write-BaselineState -Value $saved}
    } $policyPath $locationsPath $first.snapshotId
    Assert-True ($injected -match 'injected_before_current_replace') 'Injected interruption reached final replacement boundary.'
    Assert-Equal 4 (Get-VoidAgentBaseline @common).generation 'Interrupted activation retains old complete selection.'
    $afterInterruption=Set-VoidAgentBaseline @common -SnapshotId $second.snapshotId -ExpectedGeneration 4 -Reason 'Recovery after interrupted attempt'
    Assert-Equal 5 $afterInterruption.generation 'Staged orphan does not reserve generation.'
    Write-Json (Join-Path $workspaceRoot 'build/effective.json') @{sdk=$sdkTwo;dimensions=@{configuration='Release'}}
    Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'work-one'|Out-Null
    $invokeScript=Join-Path $runRoot 'invoke.ps1'
    @'
param([string]$Module,[string]$Policy,[string]$Locations,[string]$Arguments)
$ErrorActionPreference='Stop'
Import-Module $Module -Force
try {Invoke-VoidAgentBaselineOperation -PolicyPath $Policy -LocationsPath $Locations -WorkspaceId 'work-one' -Operation test -ArgumentsPath $Arguments|ConvertTo-Json -Depth 20;exit 0}catch{Write-Output $_.Exception.Message;exit 1}
'@|Set-Content -LiteralPath $invokeScript
    Write-Json $argumentsPath @{mode='delay'}
    $operationJob=Start-TestProcess $invokeScript @('-Module',$modulePath,'-Policy',$policyPath,'-Locations',$locationsPath,'-Arguments',$argumentsPath)
    $started=Join-Path $workspaceRoot 'build/started.txt'
    $wait=[Diagnostics.Stopwatch]::StartNew()
    while(-not(Test-Path -LiteralPath $started)){if($wait.Elapsed.TotalSeconds -gt 20){throw 'Delayed handler did not start.'};Start-Sleep -Milliseconds 50}
    Set-VoidAgentBaseline @common -SnapshotId $first.snapshotId -ExpectedGeneration 5 -Reason 'Concurrent upgrade during test'|Out-Null
    $operationResult=Wait-TestProcess $operationJob
    Assert-Equal 0 $operationResult.exitCode 'Pinned old operation can finish.'
    Assert-Equal 'superseded' ($operationResult.stdout|ConvertFrom-Json).status 'Old operation does not qualify current generation.'
    $newPolicy=Copy-Value $policy
    $newPolicy.requiredEvidence=@('tests','new-requirement')
    Write-Json $policyPath $newPolicy
    Assert-Rejected {Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId} 'snapshot_policy_mismatch' 'Changed policy invalidates old snapshot approval.'
    Write-Json $policyPath $policy
    [IO.File]::WriteAllText($proof,'changed evidence')
    Assert-Rejected {Test-VoidAgentBaselineSnapshot @common -SnapshotId $first.snapshotId} 'evidence_changed' 'Evidence cannot change under approval.'
    [IO.File]::WriteAllText($proof,'Synthetic evidence; not product acceptance.')

    $expanded=Copy-Value $candidate
    $extraArtifact=Copy-Value $expanded.artifacts[0]
    $extraArtifact.id='other-sdk';$extraArtifact.locationKey='sdk-two'
    $expanded.artifacts+=@($extraArtifact)
    Write-Json (Join-Path $runRoot 'expanded-candidate.json') $expanded
    $expandedSnapshot=New-VoidAgentBaselineSnapshot @common -CandidatePath (Join-Path $runRoot 'expanded-candidate.json')
    $overlapping=Copy-Value $candidateWorkspace
    $overlapping.id='other-artifact-output';$overlapping.root=Join-Path $runRoot 'overlap-workspace';$overlapping.snapshotId=$expandedSnapshot.snapshotId;$overlapping.outputRoots=@((Join-Path $sdkTwo 'new-build'))
    [IO.Directory]::CreateDirectory($overlapping.root)|Out-Null
    Write-Json (Join-Path $runRoot 'overlap-workspace.json') $overlapping
    Assert-Rejected {Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'overlap-workspace.json')} 'path_overlap' 'Every snapshot artifact is protected, including other consumer artifacts.'

    $gitRoot=Join-Path $runRoot 'source-workspace'
    [IO.Directory]::CreateDirectory($gitRoot)|Out-Null
    [IO.File]::WriteAllText((Join-Path $gitRoot 'source.txt'),'initial source')
    & git -C $gitRoot init -q
    & git -C $gitRoot add source.txt
    & git -C $gitRoot -c user.name=BaselineTest -c user.email=baseline-test@invalid -c commit.gpgsign=false commit -q -m 'Fixture source'
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the source fixture repository.' }
    $sourceWorkspace=Copy-Value $workspace
    $sourceWorkspace.id='source-one';$sourceWorkspace.root=$gitRoot;$sourceWorkspace.outputRoots=@((Join-Path $gitRoot 'build'))
    Write-Json (Join-Path $gitRoot 'build/effective.json') @{sdk=$sdkOne;dimensions=@{configuration='Release'}}
    Write-Json (Join-Path $runRoot 'source-workspace.json') $sourceWorkspace
    $sourceRegistration=Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'source-workspace.json')
    Assert-True ($null -ne $sourceRegistration.source.contentId) 'Actual repository content is captured.'
    Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'source-one'|Out-Null
    Write-Json $argumentsPath @{mode='normal'}
    Assert-Equal 'passed' (Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'source-one' -Operation 'test' -ArgumentsPath $argumentsPath).status 'Owned generated output and projection do not count as source drift.'
    [IO.File]::WriteAllText((Join-Path $gitRoot 'source.txt'),'ordinary incremental edit')
    Assert-Equal 'passed' (Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'source-one' -Operation 'test' -ArgumentsPath $argumentsPath).status 'Ordinary incremental edits remain allowed.'
    Write-Json $argumentsPath @{mode='source-drift'}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'source-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'source_changed_during_operation' 'Source changing during dispatch cannot qualify.'
    Write-Json $argumentsPath @{mode='artifact-drift'}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'source-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'effective_artifact_mismatch|artifact_changed' 'Mutated SDK payload cannot qualify after dispatch.'
    [IO.File]::WriteAllText((Join-Path $sdkOne 'payload.txt'),'one')
    $projection=Join-Path $gitRoot '.vaw/baseline.json'
    $projectionBytes=[IO.File]::ReadAllText($projection)
    [IO.File]::WriteAllText($projection,'{"owner":"somebody-else"}')
    Assert-Rejected {Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'source-one'} 'projection_ownership_conflict' 'Sync does not overwrite a foreign projection.'
    [IO.File]::WriteAllText($projection,$projectionBytes)

    [IO.File]::WriteAllText((Join-Path $candidateWorkspace.root 'source.txt'),'non-git source')
    Write-Json $argumentsPath @{mode='source-drift'}
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'candidate-one' -Operation 'test' -ArgumentsPath $argumentsPath} 'source_changed_during_operation' 'Non-Git workspace content is fingerprinted independently of its parent checkout.'

    # Retirement: a moved workspace is registered again under a new ID and the old immutable registration is retired.
    $countCurrent = { @((Get-VoidAgentBaseline @common).consumers | Where-Object consumerId -ceq 'consumer')[0].workspaceCount }
    $c0 = & $countCurrent
    $movedOld = Copy-Value $workspace
    $movedOld.id='moved-old'; $movedOld.root=Join-Path $runRoot 'moved-old'; $movedOld.outputRoots=@((Join-Path $movedOld.root 'build')); $movedOld.projectionPath=$null
    [IO.Directory]::CreateDirectory($movedOld.root)|Out-Null
    Write-Json (Join-Path $runRoot 'moved-old.json') $movedOld
    Assert-Equal 'registered' (Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'moved-old.json')).status 'Registration before the move.'
    $duplicate = Copy-Value $movedOld; $duplicate.id='same-root'; $duplicate.outputRoots=@((Join-Path $runRoot 'same-root-build'))
    Write-Json (Join-Path $runRoot 'same-root.json') $duplicate
    Assert-Rejected {Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'same-root.json')} 'root_already_registered' 'An active registration owns its root.'
    $registrationFile = Join-Path (Join-Path $runRoot 'store') 'workspaces/moved-old/registration.json'
    $registrationHash = (Get-FileHash -LiteralPath $registrationFile -Algorithm SHA256).Hash
    $movedNewRoot = Join-Path $runRoot 'moved-new'
    [IO.Directory]::Move($movedOld.root, $movedNewRoot)
    Assert-Rejected {Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'moved-old'} 'exist|missing|not found|required' 'A registration whose root moved cannot be used.'
    $movedNew = Copy-Value $movedOld
    $movedNew.id='moved-new'; $movedNew.root=$movedNewRoot; $movedNew.outputRoots=@((Join-Path $movedNewRoot 'build'))
    Write-Json (Join-Path $runRoot 'moved-new.json') $movedNew
    Assert-Equal 'registered' (Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'moved-new.json')).status 'The moved workspace registers under a new ID.'
    Assert-Equal ($c0 + 2) (& $countCurrent) 'Both registrations count as current before retirement.'
    Assert-Rejected {Disable-VoidAgentBaselineWorkspace @common -WorkspaceId 'moved-old' -Reason ' '} 'Reason' 'A retirement needs a reason.'
    Assert-Rejected {Disable-VoidAgentBaselineWorkspace @common -WorkspaceId 'never-registered' -Reason 'x'} 'exist|missing|not found|required' 'Only a registration can be retired.'
    $retired = Disable-VoidAgentBaselineWorkspace @common -WorkspaceId 'moved-old' -Reason 'Workspace moved; registered again as moved-new.'
    Assert-True ($retired.status -ceq 'retired' -and -not $retired.alreadyRetired -and (Test-Path -LiteralPath $retired.path)) 'Retirement with a missing root.'
    Assert-Equal $registrationHash (Get-FileHash -LiteralPath $registrationFile -Algorithm SHA256).Hash 'Retirement leaves the registration as written.'
    Assert-True (Disable-VoidAgentBaselineWorkspace @common -WorkspaceId 'moved-old' -Reason 'again').alreadyRetired 'Retiring again is idempotent and keeps the first reason.'
    $state = @((Get-VoidAgentBaseline @common).workspaces | Where-Object workspaceId -ceq 'moved-old')[0]
    Assert-True ($state.status -ceq 'retired' -and $state.retirementReason -like 'Workspace moved*') 'Status reports the retirement.'
    Assert-Equal ($c0 + 1) (& $countCurrent) 'A retired registration no longer counts for its consumer.'
    Assert-Rejected {Sync-VoidAgentBaselineWorkspace @common -WorkspaceId 'moved-old'} 'baseline_workspace_retired' 'A retired registration refuses sync.'
    Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId 'moved-old' -Operation 'test' -ArgumentsPath $argumentsPath} 'baseline_workspace_retired' 'A retired registration refuses operations.'
    $selected = & (Get-Module VoidAgent.Baseline) { param($p,$l) @(Get-BaselineRegisteredWorkspaces (Get-BaselineContext $p $l) | ForEach-Object { $_.id }) } $policyPath $locationsPath
    Assert-True ('moved-old' -cnotin $selected -and 'moved-new' -cin $selected) 'Propagation skips the retired registration.'
    [IO.Directory]::CreateDirectory($movedOld.root)|Out-Null
    Assert-Equal 'registered' (Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'same-root.json')).status 'A retired root can be registered again under a new ID.'
    Assert-Rejected {Register-VoidAgentBaselineWorkspace @common -WorkspacePath (Join-Path $runRoot 'moved-old.json')} 'retired' 'A retired ID is not reused.'
    [IO.File]::WriteAllText($registrationFile, [IO.File]::ReadAllText($registrationFile).Replace('Release','Debug'))
    Assert-Rejected {Get-VoidAgentBaseline @common} 'retirement_invalid' 'A retirement is pinned to the bytes of the registration it retires.'
    [IO.File]::WriteAllText($registrationFile, [IO.File]::ReadAllText($registrationFile).Replace('Debug','Release'))

    Write-Json (Join-Path $runRoot 'RESULT.json') @{status='passed';assertions=$script:assertions;runRoot=$runRoot;limitations=@('Synthetic local-filesystem and trusted-handler tests; no product SDK or GUI acceptance.','Interruption test injects failure immediately before current replacement; it is not a power-loss/disk-durability test.')}
    Write-Output "Baseline tests passed: $script:assertions assertions. Evidence: $runRoot"
} catch {
    Write-Json (Join-Path $runRoot 'RESULT.json') @{status='failed';assertions=$script:assertions;error=$_.Exception.Message;stack=$_.ScriptStackTrace;runRoot=$runRoot}
    throw
}
