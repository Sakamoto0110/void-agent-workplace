function Get-BaselineOwnedOutputRoots {
    param($Workspace)
    if ($Workspace.Contains('_registeredOutputRoots')) { return @($Workspace._registeredOutputRoots) }
    return @($Workspace.outputRoots)
}

function Assert-BaselineTarget {
    param($Selection,[Nullable[long]]$ExpectedGeneration,[string]$ExpectedSnapshotId)
    if ($null -eq $Selection) { throw 'baseline_target_not_active' }
    if ($null -ne $ExpectedGeneration -and $Selection.generation -ne $ExpectedGeneration) { throw 'baseline_target_generation_changed' }
    if ($ExpectedSnapshotId -and $Selection.snapshotId -cne $ExpectedSnapshotId) { throw 'baseline_target_snapshot_changed' }
}

function Get-BaselineOutputLayout {
    param($Context,$Workspace)
    $directory = Join-Path $Context.Store ('workspaces/' + $Workspace.id)
    $path = Join-Path $directory 'output-layout.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $layout = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'output-layout'
    if ($layout.workspaceId -cne $Workspace.id -or $layout.policySha256 -cne $Context.PolicyHash -or
        $layout.registrationSha256 -cne (Get-BaselineFile (Join-Path $directory 'registration.json')).sha256) {
        throw 'baseline_output_layout_identity_mismatch'
    }
    return $layout
}

function Resolve-BaselineExecutionWorkspace {
    param($Context,$Workspace,$Selection)
    if ($Workspace.purpose -cne 'current' -or $null -eq (Get-BaselineOutputLayout $Context $Workspace)) { return $Workspace }
    $effective = @{} + $Workspace
    $effective._registeredOutputRoots = @($Workspace.outputRoots)
    $effective.outputRoots = @(foreach ($root in $Workspace.outputRoots) {
        $slot = Get-BaselinePath (Join-Path $root ('.vaw-baseline-slots/' + $Selection.snapshotId.Substring(0,16)))
        if (-not (Test-BaselineContains $root $slot) -or $slot -eq $root) { throw 'baseline_output_slot_escape' }
        $markerPath = Join-Path $slot '.vaw-baseline-slot.json'
        $marker = @{schemaVersion=1;contractId='void.baseline-propagation/1';workspaceId=$Workspace.id;snapshotId=$Selection.snapshotId;registeredRoot=$root}
        if (Test-Path -LiteralPath $markerPath) {
            $existing = Read-BaselineJson (Get-BaselinePath $markerPath -MustExist) 'output-slot'
            if ((Get-BaselineDigest $existing) -cne (Get-BaselineDigest $marker)) { throw 'baseline_output_slot_ownership_conflict' }
        }
        elseif (Test-Path -LiteralPath $slot) {
            if (-not (Test-Path -LiteralPath $slot -PathType Container) -or @(Get-ChildItem -LiteralPath $slot -Force).Count) { throw 'baseline_output_slot_not_owned' }
        }
        Assert-BaselineShape $marker 'output-slot'
        Write-BaselineImmutable $markerPath $marker
        $slot
    })
    return $effective
}

function Enable-BaselineOutputLayout {
    param($Context,$Workspace,$Recipe,[string]$PlanHash,[long]$Generation,[string]$SnapshotId)
    $locks = Enter-BaselineWorkspaceLocks $Context $Workspace 0
    try {
        $current = Get-BaselineCurrent $Context
        Assert-BaselineTarget $current $Generation $SnapshotId
        $existing = Get-BaselineOutputLayout $Context $Workspace
        if ($Recipe.outputMode -ceq 'registered') {
            if ($null -ne $existing) { throw 'baseline_output_layout_cannot_revert' }
            return
        }
        if ($null -ne $existing) { return }
        $directory = Join-Path $Context.Store ('workspaces/' + $Workspace.id)
        $layout = @{schemaVersion=1;contractId='void.baseline-propagation/1';workspaceId=$Workspace.id;policySha256=$Context.PolicyHash;registrationSha256=(Get-BaselineFile (Join-Path $directory 'registration.json')).sha256;planSha256=$PlanHash;mode='snapshot';createdAtUtc=[DateTime]::UtcNow.ToString('o')}
        Assert-BaselineShape $layout 'output-layout'
        Assert-BaselineContext $Context
        Write-BaselineImmutable (Join-Path $directory 'output-layout.json') $layout
    }
    finally { foreach ($lock in $locks) { $lock.Dispose() } }
}

function Read-BaselinePropagationPlan {
    param($Context,[string]$PlanPath,[string]$PlanSha256)
    if ($PlanSha256 -cnotmatch '^[0-9a-f]{64}$') { throw 'baseline_propagation_plan_hash_invalid' }
    $file = Get-BaselineFile $PlanPath
    if ($file.sha256 -cne $PlanSha256) { throw 'baseline_propagation_plan_changed' }
    $plan = Read-BaselineJson $file.path 'propagation-plan'
    if ($plan.policySha256 -cne $Context.PolicyHash -or $plan.scopeId -cne $Context.Policy.scopeId) { throw 'baseline_propagation_policy_mismatch' }
    $recipes = @{}
    foreach ($recipe in $plan.consumers) {
        if ($recipes.Contains($recipe.id)) { throw 'baseline_propagation_duplicate_consumer' }
        $consumer = Get-BaselineConsumer $Context $recipe.id
        $stepIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($dependency in $recipe.dependsOn) { Get-BaselineConsumer $Context $dependency | Out-Null }
        foreach ($step in $recipe.steps) {
            if (-not $stepIds.Add($step.id)) { throw 'baseline_propagation_duplicate_step' }
            if ($step.kind -ceq 'sync') { continue }
            $operations = @($consumer.operations | Where-Object { $_.id -ceq $step.operation })
            if ($operations.Count -ne 1) { throw 'baseline_propagation_operation_unknown' }
            if ($operations[0].kind -ceq 'publish') { throw 'baseline_propagation_publish_forbidden' }
            $schema = Get-BaselinePin $Context $operations[0].argumentsSchema
            if (-not ((ConvertTo-BaselineJson $step.arguments) | Test-Json -SchemaFile $schema -ErrorAction Stop)) { throw 'baseline_propagation_arguments_invalid' }
        }
        $recipes[$recipe.id] = $recipe
    }
    $remaining = @{} + $recipes
    $ordered = [Collections.Generic.List[object]]::new()
    while ($remaining.Count) {
        $progress = $false
        foreach ($id in @($remaining.Keys | Sort-Object)) {
            $dependenciesPending = @($remaining[$id].dependsOn | Where-Object { $remaining.Contains($_) }).Count
            if ($dependenciesPending) { continue }
            $ordered.Add($remaining[$id]); $remaining.Remove($id); $progress = $true
        }
        if (-not $progress) { throw 'baseline_propagation_dependency_cycle' }
    }
    return @{definition=$plan;recipes=$recipes;ordered=@($ordered);path=$file.path;sha256=$PlanSha256}
}

function Assert-BaselinePropagationPlan {
    param($Context,$Plan)
    Assert-BaselineContext $Context
    if ((Get-BaselineFile $Plan.path).sha256 -cne $Plan.sha256) { throw 'baseline_propagation_plan_changed' }
}

function Get-BaselineRegisteredWorkspaces {
    param($Context)
    $root = Join-Path $Context.Store 'workspaces'
    return ,@(foreach ($directory in Get-ChildItem -LiteralPath $root -Directory | Sort-Object Name) {
        if (Test-BaselineRetired $Context $directory.Name) { continue }
        Get-BaselineWorkspace $Context $directory.Name
    })
}

function Get-BaselineRegistrationDigest {
    param($Workspaces)
    return Get-BaselineDigest @($Workspaces | Where-Object { $_.purpose -ceq 'current' } | Sort-Object id)
}

function New-BaselinePropagationStep {
    param($Definition)
    return @{id=$Definition.id;kind=$Definition.kind;operation=$Definition.operation;retry=$Definition.retry;status='pending';attempts=0;summary='';source=$null;receiptPath=$null;receiptSha256=$null;outputs=@();evidence=@()}
}

function Write-BaselinePropagationReceipt {
    param($Context,$Receipt,[string]$Directory)
    $Receipt.updatedAtUtc = [DateTime]::UtcNow.ToString('o')
    Assert-BaselineShape $Receipt 'propagation-receipt'
    Write-VoidAgentJsonFile -Path (Get-BaselinePath (Join-Path $Directory 'receipt.json')) -Value $Receipt -Depth 64 | Out-Null
    Write-VoidAgentJsonFile -Path (Get-BaselinePath (Join-Path $Context.Store 'propagation/latest.json')) -Value $Receipt -Depth 64 | Out-Null
    if ($null -ne $Receipt.targetGeneration -and $Receipt.targetSnapshotId) {
        $targetPath = Join-Path $Context.Store ('propagation/targets/' + $Receipt.targetGeneration + '-' + $Receipt.targetSnapshotId + '.json')
        Write-VoidAgentJsonFile -Path (Get-BaselinePath $targetPath) -Value $Receipt -Depth 64 | Out-Null
    }
}

function Get-BaselinePropagationStatus {
    param($Context,[long]$Generation,[string]$SnapshotId)
    if (-not $SnapshotId) { return $null }
    $path = Join-Path $Context.Store ('propagation/targets/' + $Generation + '-' + $SnapshotId + '.json')
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $receipt = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'propagation-receipt'
    if ($receipt.scopeId -cne $Context.Policy.scopeId -or $receipt.policySha256 -cne $Context.PolicyHash) { throw 'baseline_propagation_receipt_scope_mismatch' }
    if ($receipt.targetGeneration -ne $Generation -or $receipt.targetSnapshotId -cne $SnapshotId) { return $null }
    return @{status=$receipt.status;runId=$receipt.runId;planSha256=$receipt.planSha256;missingConsumers=$receipt.missingConsumers;path=$path}
}

function Assert-BaselineManualEffectsResolved {
    param($Context,[string]$WorkspaceId,[string]$Operation)
    if (-not $Operation) { return }
    $runs = Join-Path $Context.Store 'propagation/runs'
    foreach ($directory in Get-ChildItem -LiteralPath $runs -Directory) {
        $path = Join-Path $directory.FullName 'receipt.json'
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $record = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'propagation-receipt'
        foreach ($workspace in @($record.workspaces | Where-Object workspaceId -CEQ $WorkspaceId)) {
            foreach ($step in $workspace.steps) {
                if ($step.operation -ceq $Operation -and $step.retry -ceq 'manual' -and $step.attempts -gt 0 -and $step.status -in @('running','deferred','failed')) { throw 'baseline_propagation_unresolved_manual_effects' }
            }
        }
    }
}

function Get-BaselinePropagationResult {
    param($Receipt,[string]$Directory)
    $result = @{} + $Receipt
    $result.receipt = Join-Path $Directory 'receipt.json'
    return $result
}

function Copy-BaselinePropagationFile {
    param([string]$Source,[string]$Destination)
    $sourceFile = Get-BaselineFile $Source
    $target = Get-BaselinePath $Destination
    [IO.Directory]::CreateDirectory((Split-Path -Parent $target)) | Out-Null
    if (-not (Test-Path -LiteralPath $target)) { [IO.File]::Copy($sourceFile.path,$target,$false) }
    if ((Get-BaselineFile $target).sha256 -cne $sourceFile.sha256) { throw 'baseline_propagation_evidence_copy_changed' }
    return @{path=$sourceFile.path;sha256=$sourceFile.sha256;copyPath=$target}
}

function Save-BaselinePropagationStepProof {
    param($Step,[string]$ReceiptPath,[string]$AttemptDirectory)
    $proof = Copy-BaselinePropagationFile $ReceiptPath (Join-Path $AttemptDirectory 'receipt.json')
    $record = Read-BaselineJson $proof.copyPath 'state'
    if ($record.recordType -notin @('adoption','operation')) { throw 'baseline_propagation_step_receipt_invalid' }
    $Step.receiptPath = $proof.copyPath
    $Step.receiptSha256 = $proof.sha256
    $Step.source = if ($record.recordType -ceq 'operation') { $record.payload.sourceAfter } else { $record.payload.source }
    $Step.outputs = @()
    if ($record.recordType -ceq 'operation') { $Step.outputs = @($record.payload.outputs) }
    $Step.evidence = @(foreach ($item in $record.payload.evidence) {
        $copy = Copy-BaselinePropagationFile $item.path (Join-Path $AttemptDirectory ('evidence/' + $item.sha256 + '.bin'))
        if ($copy.sha256 -cne $item.sha256) { throw 'baseline_propagation_original_evidence_changed' }
        $copy
    })
}

function Test-BaselinePropagationStepProof {
    param($Step,$Source,[long]$Generation,[string]$SnapshotId,[object[]]$OrderedSteps=@(),[int]$StepIndex=-1,[string]$WorkspaceId)
    if ($Step.status -cne 'passed' -or -not $Step.receiptPath -or $null -eq $Step.source) { return $false }
    try {
        if ((Get-BaselineDigest $Step.source) -cne (Get-BaselineDigest $Source)) { return $false }
        if ((Get-BaselineFile $Step.receiptPath).sha256 -cne $Step.receiptSha256) { return $false }
        $record = Read-BaselineJson $Step.receiptPath 'state'
        if ($record.payload.generation -ne $Generation -or $record.payload.snapshotId -cne $SnapshotId) { return $false }
        if ($WorkspaceId -and $record.payload.workspaceId -cne $WorkspaceId) { return $false }
        if ($Step.kind -ceq 'operation') {
            if ($record.recordType -cne 'operation' -or $record.payload.status -cne 'passed' -or $record.payload.operation -cne $Step.operation) { return $false }
            $recordSource = $record.payload.sourceAfter
            $recordOutputs = @($record.payload.outputs)
        }
        else {
            if ($record.recordType -cne 'adoption' -or $record.payload.status -cne 'current') { return $false }
            $recordSource = $record.payload.source
            $recordOutputs = @()
        }
        if ((Get-BaselineDigest $recordSource) -cne (Get-BaselineDigest $Step.source) -or (Get-BaselineDigest $recordOutputs) -cne (Get-BaselineDigest @($Step.outputs))) { return $false }
        $recordedEvidence = @($Step.evidence | ForEach-Object { @{path=$_.path;sha256=$_.sha256} })
        if ((Get-BaselineDigest $recordedEvidence) -cne (Get-BaselineDigest @($record.payload.evidence))) { return $false }
        foreach ($file in $Step.evidence) { if ((Get-BaselineFile $file.copyPath).sha256 -cne $file.sha256) { return $false } }
        if ($OrderedSteps.Count -gt 0 -and ($StepIndex -lt 0 -or $StepIndex -ge $OrderedSteps.Count -or $OrderedSteps[$StepIndex].id -cne $Step.id)) { return $false }
        $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
        foreach ($file in $Step.outputs) {
            $path = [IO.Path]::GetFullPath($file.path)
            $lastWriter = -1
            for ($index=$StepIndex+1; $index -lt $OrderedSteps.Count; $index++) {
                if ($OrderedSteps[$index].status -cne 'passed') { continue }
                foreach ($laterOutput in $OrderedSteps[$index].outputs) {
                    if ([IO.Path]::GetFullPath($laterOutput.path).Equals($path,$comparison)) { $lastWriter=$index; break }
                }
            }
            if ($lastWriter -ge 0) {
                if (-not (Test-BaselinePropagationStepProof $OrderedSteps[$lastWriter] $Source $Generation $SnapshotId $OrderedSteps $lastWriter $record.payload.workspaceId)) { return $false }
            }
            else {
                $current = Get-BaselineFile $file.path
                if ($current.sha256 -cne $file.sha256 -or $current.length -ne $file.length) { return $false }
            }
        }
        return $true
    }
    catch { return $false }
}

function Invoke-VoidAgentBaselinePropagation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PolicyPath,
        [Parameter(Mandatory)][string]$LocationsPath,
        [Parameter(Mandatory)][string]$PlanPath,
        [Parameter(Mandatory)][string]$PlanSha256,
        [Parameter(Mandatory)][ValidateRange(0,[long]::MaxValue)][long]$ExpectedGeneration,
        [string]$SnapshotId,
        [string]$Reason='Propagate the approved baseline.',
        [string]$BarrierId,
        [string]$ConsumerId,
        [string]$ExpectedSnapshotId
    )
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    $plan = Read-BaselinePropagationPlan $context $PlanPath $PlanSha256
    if ($ConsumerId -and (-not $BarrierId -or -not $plan.recipes.Contains($ConsumerId))) { throw 'baseline_barrier_unknown_consumer' }
    if ($BarrierId -and $SnapshotId) { throw 'baseline_barrier_select_separately' }
    Get-BaselinePath $context.Store -MustExist | Out-Null
    $requested = if ($SnapshotId) { $SnapshotId } else { $null }
    $runId = Get-BaselineDigest @{policySha256=$context.PolicyHash;planSha256=$PlanSha256;expectedGeneration=$ExpectedGeneration;requestedSnapshotId=$requested}
    $directory = Join-Path $context.Store ('propagation/runs/' + $runId)
    try { $coordinatorLock = Enter-BaselineLock (Join-Path $context.Store 'locks/propagation.lock') 0 }
    catch {
        if ($_.Exception.Message -notmatch 'baseline_lock_busy') { throw }
        return @{status='deferred';runId=$runId;summary='Another propagation coordinator is active.';workspaces=@();missingConsumers=@();receipt=$null}
    }
    $receipt = $null
    try {
        $admission = Get-BaselineCurrent $context
        if ($BarrierId -or $ExpectedSnapshotId) { Assert-BaselineTarget $admission $ExpectedGeneration $ExpectedSnapshotId }
        $receiptPath = Join-Path $directory 'receipt.json'
        if (Test-Path -LiteralPath $receiptPath) {
            $receipt = Read-BaselineJson (Get-BaselinePath $receiptPath -MustExist) 'propagation-receipt'
            if ($receipt.runId -cne $runId -or $receipt.planSha256 -cne $PlanSha256 -or $receipt.policySha256 -cne $context.PolicyHash) { throw 'baseline_propagation_run_identity_mismatch' }
        }
        else {
            $receipt = @{schemaVersion=1;contractId='void.baseline-propagation/1';runId=$runId;scopeId=$context.Policy.scopeId;policySha256=$context.PolicyHash;planSha256=$PlanSha256;expectedGeneration=$ExpectedGeneration;requestedSnapshotId=$requested;targetGeneration=$null;targetSnapshotId=$null;activationReason=('VAW propagation ' + $runId + ': ' + $Reason);registrationHash=$null;status='running';createdAtUtc=[DateTime]::UtcNow.ToString('o');updatedAtUtc=[DateTime]::UtcNow.ToString('o');missingConsumers=@();workspaces=@()}
            Write-BaselinePropagationReceipt $context $receipt $directory
        }
        $current = Get-BaselineCurrent $context
        $actualGeneration = if ($null -eq $current) { 0L } else { [long]$current.generation }
        if ($null -eq $receipt.targetGeneration) {
            if ($actualGeneration -eq $ExpectedGeneration) {
                if ($SnapshotId -and ($null -eq $current -or $current.snapshotId -cne $SnapshotId)) {
                    $activated = Set-VoidAgentBaseline -PolicyPath $PolicyPath -LocationsPath $LocationsPath -SnapshotId $SnapshotId -ExpectedGeneration $ExpectedGeneration -Reason $receipt.activationReason
                    $receipt.targetGeneration = $activated.generation; $receipt.targetSnapshotId = $activated.snapshotId
                }
                else {
                    if ($null -eq $current) { throw 'baseline_not_active' }
                    $receipt.targetGeneration = $current.generation; $receipt.targetSnapshotId = $current.snapshotId
                }
            }
            elseif ($SnapshotId -and $actualGeneration -eq ($ExpectedGeneration+1) -and $current.snapshotId -ceq $SnapshotId -and $current.reason -ceq $receipt.activationReason) {
                $receipt.targetGeneration = $current.generation; $receipt.targetSnapshotId = $current.snapshotId
            }
            else { $receipt.status='superseded'; Write-BaselinePropagationReceipt $context $receipt $directory; return Get-BaselinePropagationResult $receipt $directory }
        }
        $current = Get-BaselineCurrent $context
        if ($null -eq $current -or $current.generation -ne $receipt.targetGeneration -or $current.snapshotId -cne $receipt.targetSnapshotId) {
            $receipt.status='superseded'; Write-BaselinePropagationReceipt $context $receipt $directory; return Get-BaselinePropagationResult $receipt $directory
        }
        Get-BaselineSnapshot $context $receipt.targetSnapshotId -Verify | Out-Null
        Assert-BaselineApproval $context $receipt.targetSnapshotId | Out-Null
        Assert-BaselinePropagationPlan $context $plan
        $receipt.status = 'running'
        $registered = Get-BaselineRegisteredWorkspaces $context
        $receipt.registrationHash = Get-BaselineRegistrationDigest $registered
        $states = @{}
        foreach ($state in $receipt.workspaces) { $states[$state.workspaceId] = $state }
        foreach ($workspace in $registered) {
            if (-not $states.Contains($workspace.id)) {
                $states[$workspace.id] = @{workspaceId=$workspace.id;consumerId=$workspace.consumerId;purpose=$workspace.purpose;status='pending';summary='';steps=@()}
            }
            $state = $states[$workspace.id]
            if ($workspace.purpose -cne 'current') { $state.status='skipped'; $state.summary='Explicit noncurrent workspace is outside propagation.'; continue }
            # A bounded installation call adopts one consumer. Keep the same
            # run and revalidate completed prerequisites across invocations.
            if ($ConsumerId -and $workspace.consumerId -cne $ConsumerId -and $state.status -ceq 'adopted') {
                try { Assert-BaselineWorkspaceAdopted $context $workspace $state $current }
                catch { $state.status='blocked'; $state.summary=$_.Exception.Message }
                continue
            }
            $state.status='pending'; $state.summary='Awaiting recipe admission.'
            if (-not $plan.recipes.Contains($workspace.consumerId)) { $state.status='blocked'; $state.summary='No propagation recipe for the enrolled consumer.'; continue }
            if ($state.steps.Count -eq 0) { $state.steps=@($plan.recipes[$workspace.consumerId].steps | ForEach-Object { New-BaselinePropagationStep $_ }) }
        }
        $receipt.workspaces = @($states.Values | Sort-Object workspaceId)
        $receipt.missingConsumers = @($context.Policy.consumers | Where-Object { $_.required -and @($registered | Where-Object consumerId -CEQ $_.id | Where-Object purpose -CEQ 'current').Count -eq 0 } | ForEach-Object { $_.id })
        Write-BaselinePropagationReceipt $context $receipt $directory
        foreach ($recipe in $plan.ordered) {
            if ($ConsumerId -and $recipe.id -cne $ConsumerId) { continue }
            foreach ($workspace in @($registered | Where-Object { $_.purpose -ceq 'current' -and $_.consumerId -ceq $recipe.id })) {
                $state = $states[$workspace.id]
                $dependencyFailed = $false
                foreach ($dependency in $recipe.dependsOn) {
                    $dependencies = @($receipt.workspaces | Where-Object { $_.purpose -ceq 'current' -and $_.consumerId -ceq $dependency })
                    if ($dependencies.Count -eq 0 -or @($dependencies | Where-Object status -CNE 'adopted').Count) { $dependencyFailed=$true; break }
                }
                if ($dependencyFailed) { $state.status='blocked';$state.summary='A required consumer dependency has not completed.';continue }
                try {
                    Assert-BaselinePropagationPlan $context $plan
                    Assert-VoidAgentActivationAllowsWork -Path $workspace.root -RuntimeRoot $script:baselineRuntimeRoot
                    Enable-BaselineOutputLayout $context $workspace $recipe $PlanSha256 $receipt.targetGeneration $receipt.targetSnapshotId
                    $consumer = Get-BaselineConsumer $context $workspace.consumerId
                    $source = Get-BaselineWorkspaceSource $workspace $consumer
                    $guard = @{PolicyPath=$PolicyPath;LocationsPath=$LocationsPath;WorkspaceId=$workspace.id;ExpectedGeneration=$receipt.targetGeneration;ExpectedSnapshotId=$receipt.targetSnapshotId;LockTimeoutMilliseconds=0}
                    if ($BarrierId) { $guard.BarrierId = $BarrierId }
                    if ($state.steps.Count -ne $recipe.steps.Count) { throw 'baseline_propagation_receipt_recipe_mismatch' }
                    for ($stepIndex=0; $stepIndex -lt $recipe.steps.Count; $stepIndex++) {
                        $definition = $recipe.steps[$stepIndex]
                        $step = $state.steps[$stepIndex]
                        if ($step.id -cne $definition.id -or $step.kind -cne $definition.kind -or $step.operation -cne $definition.operation -or $step.retry -cne $definition.retry) { throw 'baseline_propagation_receipt_recipe_mismatch' }
                        Assert-BaselineManualEffectsResolved $context $workspace.id $definition.operation
                        if (Test-BaselinePropagationStepProof $step $source $receipt.targetGeneration $receipt.targetSnapshotId $state.steps $stepIndex $workspace.id) { continue }
                        if ($step.attempts -gt 0 -and $definition.retry -ceq 'manual') { $state.status='blocked';$state.summary='The project requires manual review before replaying this step.';break }
                        Assert-VoidAgentActivationAllowsWork -Path $workspace.root -RuntimeRoot $script:baselineRuntimeRoot
                        $attemptDirectory = Join-Path $directory ('workspaces/' + $workspace.id + '/' + $definition.id + '/' + [Guid]::NewGuid().ToString('N'))
                        $step.status='running';$step.attempts++;$step.summary='Dispatching the declared step.'
                        Write-BaselinePropagationReceipt $context $receipt $directory
                        try {
                            if ($definition.kind -ceq 'sync') {
                                $result = Sync-VoidAgentBaselineWorkspace @guard
                                $stepReceipt = $result.path
                            }
                            else {
                                $argumentsPath = Join-Path $attemptDirectory 'arguments.json'
                                Write-BaselineImmutable $argumentsPath $definition.arguments
                                $result = Invoke-VoidAgentBaselineOperation @guard -Operation $definition.operation -ArgumentsPath $argumentsPath
                                $stepReceipt = $result.receipt
                            }
                            if ($result.status -ceq 'superseded') { $state.status='superseded';$state.summary='The step completed against an earlier active generation.';$step.status='failed';break }
                            Save-BaselinePropagationStepProof $step $stepReceipt $attemptDirectory
                            $step.status='passed';$step.summary='Declared step completed with recorded evidence.'
                            Write-BaselinePropagationReceipt $context $receipt $directory
                        }
                        catch {
                            $failure = $_
                            $step.summary = $failure.Exception.Message
                            if ($failure.Exception.Message -match 'baseline_lock_busy' -and -not $failure.Exception.Data.Contains('BaselineReceiptPath')) { $step.status='pending';$step.attempts--;$state.status='deferred' }
                            elseif ($failure.Exception.Message -match 'baseline_target_|generation_changed') { $step.status='failed';$state.status='superseded' }
                            elseif ($failure.Exception.Data.Contains('BaselineReceiptPath')) {
                                $failedPath = [string]$failure.Exception.Data['BaselineReceiptPath']
                                $failedRecord = Read-BaselineJson $failedPath 'state'
                                if ($failedRecord.payload.status -ceq 'failed') {
                                    Save-BaselinePropagationStepProof $step $failedPath $attemptDirectory
                                    $step.status='failed';$state.status='failed'
                                }
                                else { $step.status='deferred';$state.status='deferred' }
                            }
                            else { $step.status='failed';$state.status='blocked' }
                            $state.summary = $step.summary
                            Write-BaselinePropagationReceipt $context $receipt $directory
                            break
                        }
                    }
                    if ($state.status -ceq 'pending' -and @($state.steps | Where-Object status -CNE 'passed').Count -eq 0) {
                        $final = Sync-VoidAgentBaselineWorkspace @guard
                        $finalAdoption = Read-BaselineJson $final.path 'state'
                        for ($proofIndex=0; $proofIndex -lt $state.steps.Count; $proofIndex++) {
                            if (-not (Test-BaselinePropagationStepProof $state.steps[$proofIndex] $finalAdoption.payload.source $receipt.targetGeneration $receipt.targetSnapshotId $state.steps $proofIndex $workspace.id)) { throw 'baseline_propagation_step_proof_changed_before_adoption' }
                        }
                        Assert-BaselinePropagationPlan $context $plan
                        $state.status='adopted';$state.summary='All declared steps and final effective-input inspection completed.'
                    }
                }
                catch {
                    $state.summary=$_.Exception.Message
                    $state.status = if ($state.summary -match 'baseline_lock_busy') { 'deferred' } elseif ($state.summary -match 'baseline_target_|generation_changed') { 'superseded' } else { 'blocked' }
                }
                Write-BaselinePropagationReceipt $context $receipt $directory
            }
        }
        try { $authorityLock = Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock') 0 }
        catch {
            if ($_.Exception.Message -notmatch 'baseline_lock_busy') { throw }
            $receipt.status='deferred';Write-BaselinePropagationReceipt $context $receipt $directory
            return Get-BaselinePropagationResult $receipt $directory
        }
        try {
            Assert-BaselinePropagationPlan $context $plan
            $current = Get-BaselineCurrent $context
            $latestRegistered = Get-BaselineRegisteredWorkspaces $context
            $registrationChanged = (Get-BaselineRegistrationDigest $latestRegistered) -cne $receipt.registrationHash
            if ($current.generation -ne $receipt.targetGeneration -or $current.snapshotId -cne $receipt.targetSnapshotId) { $receipt.status='superseded' }
            elseif ($registrationChanged -or $receipt.missingConsumers.Count -gt 0 -or @($receipt.workspaces | Where-Object { $_.purpose -ceq 'current' -and $_.status -cne 'adopted' }).Count -gt 0) { $receipt.status='incomplete' }
            else { $receipt.status='completed' }
            if ($registrationChanged) {
                foreach ($newWorkspace in $latestRegistered) {
                    if ($newWorkspace.purpose -ceq 'current' -and -not $states.Contains($newWorkspace.id)) {
                        $receipt.workspaces += @{workspaceId=$newWorkspace.id;consumerId=$newWorkspace.consumerId;purpose='current';status='pending';summary='Registered during propagation; repeat the same command to reconcile it.';steps=@()}
                    }
                }
            }
            Write-BaselinePropagationReceipt $context $receipt $directory
        }
        finally { $authorityLock.Dispose() }
        return Get-BaselinePropagationResult $receipt $directory
    }
    catch {
        if ($null -ne $receipt) {
            $receipt.status = if ($_.Exception.Message -match 'baseline_target_|generation_conflict|generation_changed') { 'superseded' } else { 'incomplete' }
            Write-BaselinePropagationReceipt $context $receipt $directory
        }
        throw
    }
    finally { $coordinatorLock.Dispose() }
}
