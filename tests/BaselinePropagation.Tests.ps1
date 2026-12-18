param([string]$EvidenceRoot,[switch]$BarrierOnly,[string]$LegacySchemaPath)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repository=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if(-not $EvidenceRoot){$EvidenceRoot=Join-Path $repository '.local/tests/baseline-propagation'}
$runRoot=Join-Path ([IO.Path]::GetFullPath($EvidenceRoot)) ('run-'+[Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($runRoot)|Out-Null
Import-Module (Join-Path $repository 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1') -Force
$module=Get-Module VoidAgent.Baseline
$implementationHashes=@(foreach($name in @('VoidAgent.Baseline.psm1','Propagation.ps1','Admission.ps1')){$path=Join-Path $repository ('src/VoidAgent.Baseline/'+$name);@{path=$path;sha256=(Get-FileHash $path).Hash.ToLowerInvariant()}})
$script:assertions=0
function Write-Json($Path,$Value){[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null;$Value|ConvertTo-Json -Depth 64|Set-Content -LiteralPath $Path}
function Assert-Equal($Expected,$Actual,$Message){$script:assertions++;if($Expected -cne $Actual){throw "$Message Expected '$Expected', got '$Actual'."}}
function Assert-True($Condition,$Message){$script:assertions++;if(-not $Condition){throw $Message}}
function Assert-Rejected([scriptblock]$Action,$Pattern,$Message){$script:assertions++;try{& $Action|Out-Null}catch{if($_.Exception.Message -match $Pattern){return};throw "$Message Wrong failure: $($_.Exception.Message)"};throw "$Message Unexpected success."}
function Get-Pin($Path){@{path=[IO.Path]::GetFileName($Path);sha256=(Get-FileHash $Path).Hash.ToLowerInvariant()}}
function Copy-Value($Value){$Value|ConvertTo-Json -Depth 64|ConvertFrom-Json -AsHashtable -Depth 64}
function Test-OrderedProof($Steps,$Source,$Generation,$Snapshot){& $module {param($Steps,$Source,$Generation,$Snapshot) Test-BaselinePropagationStepProof $Steps[0] $Source $Generation $Snapshot $Steps 0 'one'} $Steps $Source $Generation $Snapshot}
$policyRoot=Join-Path $runRoot 'policy'
[IO.Directory]::CreateDirectory($policyRoot)|Out-Null
$adapter=Join-Path $policyRoot 'adapter.ps1'
@'
param([string]$RequestPath,[string]$ResponsePath)
$ErrorActionPreference='Stop'
$r=Get-Content $RequestPath -Raw|ConvertFrom-Json -AsHashtable
$output=$r.workspace.outputRoots[0]
$configuration=Join-Path $output 'effective.json'
if($r.phase -ne 'run'){
 $exists=Test-Path -LiteralPath $configuration
 $effective=if($exists){Get-Content $configuration -Raw|ConvertFrom-Json -AsHashtable}else{$null}
 @{schemaVersion=1;status=$(if($exists){'passed'}else{'blocked'});summary='Inspected the actual selected output slot.';artifacts=@(if($exists){@{id='sdk';root=$effective.sdk}});dimensions=$r.workspace.dimensions;evidence=@(if($exists){$configuration});inUseSnapshotId=$null}|ConvertTo-Json -Depth 32|Set-Content $ResponsePath
 exit 0
}
[IO.Directory]::CreateDirectory($output)|Out-Null
$counterPath=Join-Path $output ($r.operationName+'.count')
$count=if(Test-Path $counterPath){[int](Get-Content $counterPath)}else{0}
[IO.File]::WriteAllText($counterPath,[string]($count+1))
$log=Join-Path $output 'shared-handler.log'
[IO.File]::WriteAllText($log,($r.operationName+' '+[Guid]::NewGuid().ToString('N')))
if($r.operationName -eq 'configure'){
 @{sdk=$r.baseline.artifacts[0].root;stage='configured'}|ConvertTo-Json|Set-Content $configuration
 $outputs=@($configuration)
}else{
 if(Test-Path (Join-Path $PSScriptRoot ('sleep-'+$r.workspace.id))){[IO.File]::WriteAllText((Join-Path $PSScriptRoot ('started-'+$r.workspace.id)),'started');Start-Sleep -Seconds 30}
 if(Test-Path (Join-Path $PSScriptRoot ('block-'+$r.workspace.id))){@{schemaVersion=1;status='blocked';summary='Fixture blocker is set.';outputs=@();evidence=@($log)}|ConvertTo-Json|Set-Content $ResponsePath;exit 0}
 $effective=Get-Content $configuration -Raw|ConvertFrom-Json -AsHashtable
 @{sdk=$effective.sdk;stage='built'}|ConvertTo-Json|Set-Content $configuration
 $result=Join-Path $output 'result.txt'
 [IO.File]::WriteAllText($result,[IO.File]::ReadAllText((Join-Path $effective.sdk 'payload.txt')))
 $outputs=@($result,$configuration)
}
@{schemaVersion=1;status='passed';summary='Declared fixture operation completed.';outputs=$outputs;evidence=@($log)}|ConvertTo-Json -Depth 32|Set-Content $ResponsePath
'@|Set-Content $adapter
$argumentSchema=Join-Path $policyRoot 'arguments.schema.json'
Write-Json $argumentSchema @{'$schema'='https://json-schema.org/draft/2020-12/schema';type='object';additionalProperties=$false;properties=@{}}
$policy=@{schemaVersion=1;contractId='void.baseline/1';scopeId='propagation-test';storeKey='store';requiredEvidence=@();consumers=@(@{id='consumer';required=$true;artifactIds=@('sdk');sourceAnchor=$null;inspector=(Get-Pin $adapter);operations=@(@{id='configure';kind='prepare';handler=(Get-Pin $adapter);argumentsSchema=(Get-Pin $argumentSchema)},@{id='run';kind='execute';handler=(Get-Pin $adapter);argumentsSchema=(Get-Pin $argumentSchema)},@{id='publish';kind='publish';handler=(Get-Pin $adapter);argumentsSchema=(Get-Pin $argumentSchema)})})}
$policyPath=Join-Path $policyRoot 'policy.json'
Write-Json $policyPath $policy
$locations=@{schemaVersion=1;locations=@{store=(Join-Path $runRoot 'store')}}
foreach($name in @('alpha','beta')){$sdk=Join-Path $runRoot ('sdk-'+$name);[IO.Directory]::CreateDirectory($sdk)|Out-Null;[IO.File]::WriteAllText((Join-Path $sdk 'payload.txt'),$name);$locations.locations[$name]=$sdk}
$locationsPath=Join-Path $runRoot 'locations.json'
Write-Json $locationsPath $locations
$common=@{PolicyPath=$policyPath;LocationsPath=$locationsPath}
$approval=Join-Path $runRoot 'approval.txt'
[IO.File]::WriteAllText($approval,'Synthetic owner approval for both fixture snapshots.')
$snapshots=@{}
foreach($name in @('alpha','beta')){
 $candidate=@{schemaVersion=1;scopeId=$policy.scopeId;description=$name;artifacts=@(@{id='sdk';locationKey=$name;files=@();dimensions=@{configuration='Release'};source=@{commit=$null;contentId=$null}});evidence=@()}
 $candidatePath=Join-Path $runRoot ('candidate-'+$name+'.json');Write-Json $candidatePath $candidate
 $snapshots[$name]=(New-VoidAgentBaselineSnapshot @common -CandidatePath $candidatePath).snapshotId
 Approve-VoidAgentBaseline @common -SnapshotId $snapshots[$name] -ApprovalReference $approval|Out-Null
}
Set-VoidAgentBaseline @common -SnapshotId $snapshots.alpha -ExpectedGeneration 0 -Reason 'Initial fixture baseline'|Out-Null
$workspaces=@{}
foreach($id in @('one','two','historical')){
 $root=Join-Path $runRoot ('workspace-'+$id);[IO.Directory]::CreateDirectory($root)|Out-Null
 [IO.File]::WriteAllText((Join-Path $root 'source.txt'),'source')
 $workspace=@{schemaVersion=1;id=$id;consumerId='consumer';root=$root;purpose=$(if($id -eq 'historical'){'historical'}else{'current'});snapshotId=$(if($id -eq 'historical'){$snapshots.alpha}else{$null});dimensions=@{configuration='Release'};outputRoots=@((Join-Path $root 'output'));projectionPath='.vaw/baseline.json'}
 [IO.Directory]::CreateDirectory($workspace.outputRoots[0])|Out-Null
 [IO.File]::WriteAllText((Join-Path $workspace.outputRoots[0] 'legacy-cache.txt'),'preserve flat output')
 $workspacePath=Join-Path $runRoot ($id+'.workspace.json');Write-Json $workspacePath $workspace
 Register-VoidAgentBaselineWorkspace @common -WorkspacePath $workspacePath|Out-Null
 $workspaces[$id]=$workspace
}
$plan=@{schemaVersion=1;contractId='void.baseline-propagation/1';scopeId=$policy.scopeId;policySha256=(Get-FileHash $policyPath).Hash.ToLowerInvariant();consumers=@(@{id='consumer';dependsOn=@();outputMode='snapshot';steps=@(@{id='configure';kind='operation';operation='configure';arguments=@{};retry='idempotent'},@{id='run';kind='operation';operation='run';arguments=@{};retry='idempotent'})})}
$planPath=Join-Path $runRoot 'plan.json';Write-Json $planPath $plan
$propagation=@{PlanPath=$planPath;PlanSha256=(Get-FileHash $planPath).Hash.ToLowerInvariant()}
try{
 if ($BarrierOnly) {
     . (Join-Path $PSScriptRoot 'BaselineBarrier.ps1')
     return
 }
 $first=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 1
 Assert-Equal 'completed' $first.status 'Initial propagation.'
 Assert-Equal 2 @($first.workspaces|Where-Object status -eq adopted).Count 'Every current workspace participates.'
 Assert-Equal 'skipped' (@($first.workspaces|Where-Object workspaceId -eq historical)[0].status) 'Historical context remains explicit.'
 $alphaSlots=@{}
 foreach($id in @('one','two')){$alphaSlots[$id]=Join-Path $workspaces[$id].outputRoots[0] ('.vaw-baseline-slots/'+$snapshots.alpha.Substring(0,16));Assert-Equal 'alpha' ([IO.File]::ReadAllText((Join-Path $alphaSlots[$id] 'result.txt'))) 'Actual SDK content consumed.';Assert-Equal 'preserve flat output' ([IO.File]::ReadAllText((Join-Path $workspaces[$id].outputRoots[0] 'legacy-cache.txt'))) 'Original flat output preserved.'}
 $ordered=@($first.workspaces|Where-Object workspaceId -eq one)[0].steps
 $earlierShared=$ordered[0].outputs[0]
 $laterShared=@($ordered[1].outputs|Where-Object path -eq $earlierShared.path)[0]
 Assert-True ($earlierShared.sha256 -cne $laterShared.sha256) 'Later operation really rewrites the same declared output.'
 Assert-True (Test-OrderedProof $ordered $ordered[0].source 1 $snapshots.alpha) 'Complete later proof supersedes the earlier output hash.'
 foreach($status in @('failed','running','deferred')){$invalid=Copy-Value $ordered;$invalid[1].status=$status;Assert-True (-not(Test-OrderedProof $invalid $ordered[0].source 1 $snapshots.alpha)) 'A failed or uncertain writer cannot supersede an output.'}
 foreach($path in @($laterShared.path,(Join-Path $alphaSlots.one 'result.txt'))){$bytes=[IO.File]::ReadAllBytes($path);try{[IO.File]::WriteAllText($path,'external output drift');Assert-True (-not(Test-OrderedProof $ordered $ordered[0].source 1 $snapshots.alpha)) 'Every latest-writer output remains mandatory, including its exclusive outputs.'}finally{[IO.File]::WriteAllBytes($path,$bytes)}}
 foreach($index in @(0,1)){$path=$ordered[$index].evidence[0].copyPath;$bytes=[IO.File]::ReadAllBytes($path);try{[IO.File]::WriteAllText($path,'changed copied evidence');Assert-True (-not(Test-OrderedProof $ordered $ordered[0].source 1 $snapshots.alpha)) 'Shared-output progression preserves both original evidence proofs.'}finally{[IO.File]::WriteAllBytes($path,$bytes)}}
 $sourcePath=Join-Path $workspaces.one.root 'source.txt';$sourceBytes=[IO.File]::ReadAllBytes($sourcePath)
 try{[IO.File]::WriteAllText($sourcePath,'external source edit');$changedSource=& $module {param($Policy,$Locations) $context=Get-BaselineContext $Policy $Locations;$workspace=Get-BaselineWorkspace $context 'one';Get-BaselineWorkspaceSource $workspace (Get-BaselineConsumer $context $workspace.consumerId)} $policyPath $locationsPath;Assert-True (-not(Test-OrderedProof $ordered $changedSource 1 $snapshots.alpha)) 'Shared-output supersession cannot cross source fingerprints.'}finally{[IO.File]::WriteAllBytes($sourcePath,$sourceBytes)}
 Assert-True (-not(Test-OrderedProof $ordered $ordered[0].source 2 $snapshots.alpha)) 'Shared-output supersession cannot cross target generations.'
 Assert-True (-not(Test-OrderedProof $ordered $ordered[0].source 1 $snapshots.beta)) 'Shared-output supersession cannot cross target snapshots.'
 $repeat=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 1
 Assert-Equal 'completed' $repeat.status 'Idempotent repeat.'
 foreach($id in @('one','two')){Assert-Equal '1' ([IO.File]::ReadAllText((Join-Path $alphaSlots[$id] 'run.count'))) 'Completed handler is not replayed.'}
 $priorHash=(Get-FileHash (Join-Path $alphaSlots.one 'result.txt')).Hash
 $upgrade=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 1 -SnapshotId $snapshots.beta
 Assert-Equal 'completed' $upgrade.status 'Approved snapshot upgrade and propagation.'
 Assert-Equal 2 $upgrade.targetGeneration 'Upgrade activates once.'
 $betaSlot=Join-Path $workspaces.one.outputRoots[0] ('.vaw-baseline-slots/'+$snapshots.beta.Substring(0,16))
 Assert-Equal 'beta' ([IO.File]::ReadAllText((Join-Path $betaSlot 'result.txt'))) 'New SDK uses a new output slot.'
 Assert-Equal $priorHash (Get-FileHash (Join-Path $alphaSlots.one 'result.txt')).Hash 'Prior snapshot output preserved.'
 Assert-Equal 'completed' (Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 1 -SnapshotId $snapshots.beta).status 'Same activation request resumes without another generation.'
 Assert-Equal 2 (Get-VoidAgentBaseline @common).generation 'Repeat did not increment generation.'
 $module=Get-Module VoidAgent.Baseline
 Assert-Rejected {& $module {param($Policy,$Locations,$Snapshot) $context=Get-BaselineContext $Policy $Locations;$workspace=Get-BaselineWorkspace $context 'one';$collision=$Snapshot.Substring(0,16)+('0'*48);if($collision -ceq $Snapshot){$collision=$Snapshot.Substring(0,16)+('1'*48)};Resolve-BaselineExecutionWorkspace $context $workspace @{snapshotId=$collision}} $policyPath $locationsPath $snapshots.beta} 'slot_ownership_conflict' 'A compact path prefix never substitutes for the full snapshot identity.'
 Invoke-VoidAgentBaselineOperation @common -WorkspaceId one -Operation run|Out-Null
 Assert-Equal '2' ([IO.File]::ReadAllText((Join-Path $betaSlot 'run.count'))) 'Direct invoke resolves the adopted snapshot slot.'
 Assert-Rejected {Sync-VoidAgentBaselineWorkspace @common -WorkspaceId one -ExpectedGeneration 1 -ExpectedSnapshotId $snapshots.alpha} 'target_' 'Guard is enforced inside sync admission.'
 Assert-Rejected {Invoke-VoidAgentBaselineOperation @common -WorkspaceId one -Operation run -ExpectedGeneration 2 -ExpectedSnapshotId $snapshots.alpha} 'target_' 'Guard is enforced inside operation admission.'
 $blocker=Join-Path $policyRoot 'block-two';[IO.File]::WriteAllText($blocker,'blocked')
 $partial=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 2 -SnapshotId $snapshots.alpha
 Assert-Equal 'incomplete' $partial.status 'A known blocked handler prevents complete propagation.'
 Assert-Equal 'pending' (Get-VoidAgentBaseline @common).propagation 'Earlier prepare adoption cannot hide the failed recipe.'
 Assert-Equal 'superseded' (Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 0 -SnapshotId $snapshots.beta).status 'Stale notice is rejected.'
 Assert-Equal 'pending' (Get-VoidAgentBaseline @common).propagation 'Stale notice cannot erase the active target failure.'
 [IO.File]::Delete($blocker)
 $resumed=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 2 -SnapshotId $snapshots.alpha
 Assert-Equal 'completed' $resumed.status 'Declared idempotent failure retry completes remaining work.'
 Assert-Equal 3 (Get-VoidAgentBaseline @common).generation 'Partial retry does not activate twice.'
 $savedReceipt=Get-Content $resumed.receipt -Raw|ConvertFrom-Json -AsHashtable -Depth 64
 $uncertain=Copy-Value $savedReceipt
 @($uncertain.workspaces|Where-Object workspaceId -eq one)[0].steps[0].status='running'
 Write-Json $resumed.receipt $uncertain
 $deferred=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 2 -SnapshotId $snapshots.alpha
 Assert-Equal 'completed' $deferred.status 'Declared idempotent running step is reexecuted and reverified.'
 Write-Json $resumed.receipt $savedReceipt
 $module=Get-Module VoidAgent.Baseline
 $locks=& $module {param($Policy,$Locations) $context=Get-BaselineContext $Policy $Locations;Enter-BaselineWorkspaceLocks $context (Get-BaselineWorkspace $context 'one') 0} $policyPath $locationsPath
 try{$busy=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 3;Assert-Equal 'incomplete' $busy.status 'Busy workspace is deferred without waiting.';Assert-Equal 'deferred' (@($busy.workspaces|Where-Object workspaceId -eq one)[0].status) 'Lease preserves the in-flight workspace.'}finally{foreach($lock in $locks){$lock.Dispose()}}
 Assert-Equal 'completed' (Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 3).status 'Same command resumes after lease release.'
 $bad=Copy-Value $plan;$bad.consumers[0].steps[0].operation='publish';$badPath=Join-Path $runRoot 'bad-plan.json';Write-Json $badPath $bad
 Assert-Rejected {Invoke-VoidAgentBaselinePropagation @common -PlanPath $badPath -PlanSha256 (Get-FileHash $badPath).Hash.ToLowerInvariant() -ExpectedGeneration 3} 'publish_forbidden' 'Coordinator cannot publish.'
 Assert-Rejected {Invoke-VoidAgentBaselinePropagation @common -PlanPath $planPath -PlanSha256 ('0'*64) -ExpectedGeneration 3} 'plan_changed' 'Plan is pinned by exact bytes.'
 Assert-Equal 'superseded' (Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 1).status 'An old target cannot replay against a newer generation.'

 $missingLocations=Copy-Value $locations;$missingLocations.locations.store=Join-Path $runRoot 'missing-store'
 $missingLocationsPath=Join-Path $runRoot 'missing-locations.json';Write-Json $missingLocationsPath $missingLocations
 $missingCommon=@{PolicyPath=$policyPath;LocationsPath=$missingLocationsPath}
 $missingSnapshot=New-VoidAgentBaselineSnapshot @missingCommon -CandidatePath $candidatePath
 Approve-VoidAgentBaseline @missingCommon -SnapshotId $missingSnapshot.snapshotId -ApprovalReference $approval|Out-Null
 Set-VoidAgentBaseline @missingCommon -SnapshotId $missingSnapshot.snapshotId -ExpectedGeneration 0 -Reason 'Missing consumer fixture'|Out-Null
 $missing=Invoke-VoidAgentBaselinePropagation @missingCommon @propagation -ExpectedGeneration 1
 Assert-Equal 'incomplete' $missing.status 'Missing required consumer cannot qualify.'
 Assert-Equal 'consumer' $missing.missingConsumers[0] 'Missing consumer is identified.'

 $late=Copy-Value $workspaces.one;$late.id='late';$late.root=Join-Path $runRoot 'workspace-late';$late.outputRoots=@((Join-Path $late.root 'output'))
 [IO.Directory]::CreateDirectory($late.root)|Out-Null;[IO.File]::WriteAllText((Join-Path $late.root 'source.txt'),'late source')
 $latePath=Join-Path $runRoot 'late.workspace.json';Write-Json $latePath $late
 $changedPlan=Copy-Value $plan;$changedPlan.consumers[0].steps[0].id='configure-with-source-change'
 $changedPath=Join-Path $runRoot 'source-change-plan.json';Write-Json $changedPath $changedPlan
 $changedArgs=@{PlanPath=$changedPath;PlanSha256=(Get-FileHash $changedPath).Hash.ToLowerInvariant()}
 & $module {
  param($Policy,$Locations,$LatePath,$SourcePath)
  $script:PropagationSavedProof=${function:Save-BaselinePropagationStepProof}
  $script:PropagationTestHook=@{done=$false;policy=$Policy;locations=$Locations;late=$LatePath;source=$SourcePath}
  function script:Save-BaselinePropagationStepProof {
   param($Step,$ReceiptPath,$AttemptDirectory)
   & $script:PropagationSavedProof $Step $ReceiptPath $AttemptDirectory
   if(-not $script:PropagationTestHook.done){$script:PropagationTestHook.done=$true;[IO.File]::WriteAllText($script:PropagationTestHook.source,'changed between steps');Register-VoidAgentBaselineWorkspace -PolicyPath $script:PropagationTestHook.policy -LocationsPath $script:PropagationTestHook.locations -WorkspacePath $script:PropagationTestHook.late|Out-Null}
  }
 } $policyPath $locationsPath $latePath (Join-Path $workspaces.one.root 'source.txt')
 try{$changed=Invoke-VoidAgentBaselinePropagation @common @changedArgs -ExpectedGeneration 3}finally{& $module {Set-Item function:script:Save-BaselinePropagationStepProof $script:PropagationSavedProof;Remove-Variable PropagationSavedProof,PropagationTestHook -Scope Script}}
 Assert-Equal 'incomplete' $changed.status 'Source change and new registration keep propagation incomplete.'
 Assert-True ((@($changed.workspaces|Where-Object workspaceId -eq one)[0].summary) -match 'proof_changed') 'Final source must still match every completed step.'
 Assert-Equal 'pending' (@($changed.workspaces|Where-Object workspaceId -eq late)[0].status) 'New registration is reported for the next pass.'
 Assert-Equal 'completed' (Invoke-VoidAgentBaselinePropagation @common @changedArgs -ExpectedGeneration 3).status 'Same command rebuilds changed source and includes the new workspace.'

 $killPlan=Copy-Value $plan;$killPlan.consumers[0].steps[1].id='run-interrupted'
 $killPlanPath=Join-Path $runRoot 'kill-plan.json';Write-Json $killPlanPath $killPlan
 $killHash=(Get-FileHash $killPlanPath).Hash.ToLowerInvariant()
 $sleepMarker=Join-Path $policyRoot 'sleep-one';[IO.File]::WriteAllText($sleepMarker,'sleep')
 $childPath=Join-Path $runRoot 'propagate-child.ps1'
 @'
param($Module,$Policy,$Locations,$Plan,$Hash)
$ErrorActionPreference='Stop'
Import-Module $Module -Force
Invoke-VoidAgentBaselinePropagation -PolicyPath $Policy -LocationsPath $Locations -PlanPath $Plan -PlanSha256 $Hash -ExpectedGeneration 3|ConvertTo-Json -Depth 64
'@|Set-Content $childPath
 $start=[Diagnostics.ProcessStartInfo]::new();$start.FileName=(Get-Process -Id $PID).Path;$start.UseShellExecute=$false;$start.CreateNoWindow=$true;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
 foreach($argument in @('-NoProfile','-NonInteractive','-File',$childPath,'-Module',(Join-Path $repository 'src/VoidAgent.Baseline/VoidAgent.Baseline.psm1'),'-Policy',$policyPath,'-Locations',$locationsPath,'-Plan',$killPlanPath,'-Hash',$killHash)){$start.ArgumentList.Add($argument)}
 $process=[Diagnostics.Process]::Start($start);$childOut=$process.StandardOutput.ReadToEndAsync();$childError=$process.StandardError.ReadToEndAsync()
 $timer=[Diagnostics.Stopwatch]::StartNew()
 try{while(-not(Test-Path (Join-Path $policyRoot 'started-one'))){if($process.HasExited -or $timer.Elapsed.TotalSeconds -gt 30){throw 'Interrupted-step child did not reach its handler.'};Start-Sleep -Milliseconds 50};$process.Kill($true);$process.WaitForExit()}finally{if(-not $process.HasExited){$process.Kill($true);$process.WaitForExit()};$process.Dispose()}
 [IO.File]::Delete($sleepMarker)
 $killed=Get-ChildItem (Join-Path $locations.locations.store 'propagation/runs') -Directory|ForEach-Object{Get-Content (Join-Path $_.FullName 'receipt.json') -Raw|ConvertFrom-Json -AsHashtable -Depth 64}|Where-Object planSha256 -eq $killHash
 Assert-Equal 'running' (@($killed.workspaces|Where-Object workspaceId -eq one)[0].steps[1].status) 'Real killed handler leaves an unaccepted running receipt.'
 $afterKill=Invoke-VoidAgentBaselinePropagation @common -PlanPath $killPlanPath -PlanSha256 $killHash -ExpectedGeneration 3
 Assert-Equal 'completed' $afterKill.status 'Declared idempotent killed step reexecutes and is verified.'

 $manualPlan=Copy-Value $plan;$manualPlan.consumers[0].steps[1].retry='manual'
 $manualPath=Join-Path $runRoot 'manual-plan.json';Write-Json $manualPath $manualPlan
 $manualArgs=@{PlanPath=$manualPath;PlanSha256=(Get-FileHash $manualPath).Hash.ToLowerInvariant()}
 & $module {
  $script:PropagationSavedInvoke=${function:Invoke-VoidAgentBaselineOperation}
  $script:PropagationLeaseInjected=$false
  function script:Invoke-VoidAgentBaselineOperation {
   [CmdletBinding()]
   param([string]$PolicyPath,[string]$LocationsPath,[string]$WorkspaceId,[string]$Operation,[string]$ArgumentsPath,[Nullable[long]]$ExpectedGeneration,[string]$ExpectedSnapshotId,[int]$LockTimeoutMilliseconds)
   if(-not $script:PropagationLeaseInjected -and $WorkspaceId -eq 'one' -and $Operation -eq 'run'){$script:PropagationLeaseInjected=$true;throw 'baseline_lock_busy: injected before dispatch'}
   & $script:PropagationSavedInvoke @PSBoundParameters
  }
 }
 try{$manualBusy=Invoke-VoidAgentBaselinePropagation @common @manualArgs -ExpectedGeneration 3}finally{& $module {Set-Item function:script:Invoke-VoidAgentBaselineOperation $script:PropagationSavedInvoke;Remove-Variable PropagationSavedInvoke,PropagationLeaseInjected -Scope Script}}
 Assert-Equal 'deferred' (@($manualBusy.workspaces|Where-Object workspaceId -eq one)[0].status) 'Manual step defers on pre-dispatch contention.'
 Assert-Equal 0 (@($manualBusy.workspaces|Where-Object workspaceId -eq one)[0].steps[1].attempts) 'No-dispatch lease contention consumes no manual attempt.'
 $manual=Invoke-VoidAgentBaselinePropagation @common @manualArgs -ExpectedGeneration 3
 Assert-Equal 'completed' $manual.status 'Manual operation remains permitted after no-dispatch contention.'
 $manualRecord=Get-Content $manual.receipt -Raw|ConvertFrom-Json -AsHashtable -Depth 64
 @($manualRecord.workspaces|Where-Object workspaceId -eq one)[0].steps[1].status='running';Write-Json $manual.receipt $manualRecord
 Assert-Equal 'incomplete' (Invoke-VoidAgentBaselinePropagation @common @manualArgs -ExpectedGeneration 3).status 'Unknown manual effects block replay.'
 $bypass=Invoke-VoidAgentBaselinePropagation @common @propagation -ExpectedGeneration 3
 Assert-Equal 'incomplete' $bypass.status 'Changing the plan cannot bypass unresolved manual effects.'
 Assert-True ((@($bypass.workspaces|Where-Object workspaceId -eq one)[0].summary) -match 'unresolved_manual_effects') 'Cross-plan manual block identifies the unresolved operation.'
 foreach($implementation in $implementationHashes){Assert-Equal $implementation.sha256 (Get-FileHash $implementation.path).Hash.ToLowerInvariant() 'Implementation must remain unchanged throughout qualification.'}
 Write-Json (Join-Path $runRoot 'RESULT.json') @{status='passed';assertions=$script:assertions;runRoot=$runRoot;implementation=$implementationHashes;limitations=@('Synthetic local authority tests; product integration and installed adapters are separate evidence.','Idempotent interruption kills the actual coordinator and handler process tree; manual unknown state, lease admission and between-step source change use deterministic test injection, not power-loss qualification.')}
 Write-Output "Baseline propagation passed: $script:assertions assertions. Evidence: $runRoot"
}catch{Write-Json (Join-Path $runRoot 'RESULT.json') @{status='failed';assertions=$script:assertions;error=$_.Exception.Message;stack=$_.ScriptStackTrace;runRoot=$runRoot};throw}
