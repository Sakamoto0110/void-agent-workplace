# A guarded selector is the durable barrier. There is no second state flag
# whose update could race a selector change. The predecessor and any new
# activation remain immutable, including during recovery.
function Write-BaselineGuardedSelector {
    param($Context,$Record,[string]$RegistrationHash)
    $guard = @{
        contractId='void.baseline-admission/1'
        scopeId=$Context.Policy.scopeId
        policyHash=$Context.PolicyHash
        ownerSha256=Get-BaselineDigest $Context.BarrierId
        registrationHash=$RegistrationHash
        activationSha256=Get-BaselineDigest $Record
    }
    $hash = Get-BaselineDigest $guard
    Write-BaselineImmutable (Join-Path $Context.Store ('admission/' + $hash + '.json')) $guard
    $marker = @{schemaVersion=1;contractId=$guard.contractId;leaseSha256=$hash}
    Write-VoidAgentJsonFile -Path (Get-BaselinePath (Join-Path $Context.Store 'current.json')) -Value $marker | Out-Null
}

function Get-VoidAgentBaselineBarrier {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PolicyPath,
        [Parameter(Mandatory)][string]$LocationsPath,
        [string]$BarrierId
    )
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    $selector = Get-BaselineSelector $context -Probe
    return @{closed=($null -ne $selector.guard)}
}

function Assert-BaselineWorkspaceAdopted {
    param($Context,$Workspace,$State,$Current)
    if ($State.status -cne 'adopted' -or $State.consumerId -cne $Workspace.consumerId -or $State.steps.Count -lt 1) {
        throw "baseline_barrier_adoption_incomplete: $($Workspace.id)"
    }
    $path = Join-Path $Context.Store ('workspaces/' + $Workspace.id + '/adoption.json')
    $record = Read-BaselineJson (Get-BaselinePath $path -MustExist) 'state'
    $adoption = $record.payload
    if ($record.recordType -cne 'adoption' -or $record.scopeId -cne $Context.Policy.scopeId -or
        $adoption.workspaceId -cne $Workspace.id -or $adoption.status -cne 'current' -or
        $adoption.generation -ne $Current.generation -or $adoption.snapshotId -cne $Current.snapshotId) {
        throw "baseline_barrier_adoption_changed: $($Workspace.id)"
    }
    $source = Get-BaselineWorkspaceSource $Workspace (Get-BaselineConsumer $Context $Workspace.consumerId)
    if ((Get-BaselineDigest $source) -cne (Get-BaselineDigest $adoption.source)) { throw 'baseline_barrier_source_changed' }
    foreach ($pin in $adoption.evidence) {
        if ((Get-BaselineFile $pin.path).sha256 -cne $pin.sha256) { throw 'baseline_barrier_evidence_changed' }
    }
    for ($i=0; $i -lt $State.steps.Count; $i++) {
        if (-not (Test-BaselinePropagationStepProof $State.steps[$i] $source $Current.generation $Current.snapshotId $State.steps $i $Workspace.id)) {
            throw "baseline_barrier_step_changed: $($Workspace.id)"
        }
    }
}

function Assert-BaselineReadyToOpen {
    param($Context,$Current,$Workspaces,[string]$RegistrationHash,[string]$PlanSha256)
    Get-BaselineSnapshot $Context $Current.snapshotId -Verify | Out-Null
    if ((Get-BaselineDigest (Assert-BaselineApproval $Context $Current.snapshotId)) -cne (Get-BaselineDigest $Current.approval)) {
        throw 'baseline_barrier_approval_changed'
    }
    $target = Get-BaselinePropagationStatus $Context $Current.generation $Current.snapshotId
    if (-not $target -or $target.status -cne 'completed' -or $target.missingConsumers.Count -or
        ($PlanSha256 -and $target.planSha256 -cne $PlanSha256)) { throw 'baseline_barrier_propagation_incomplete' }
    $receipt = Read-BaselineJson $target.path 'propagation-receipt'
    $path = Join-Path $Context.Store ('propagation/runs/' + $target.runId + '/receipt.json')
    if ((Get-BaselineFile $path).sha256 -cne (Get-BaselineFile $target.path).sha256 -or
        $receipt.registrationHash -cne $RegistrationHash) { throw 'baseline_barrier_receipt_changed' }
    foreach ($workspace in $Workspaces) {
        if ($workspace.purpose -cne 'current') { continue }
        $state = @($receipt.workspaces | Where-Object workspaceId -CEQ $workspace.id)
        if ($state.Count -ne 1) { throw 'baseline_barrier_workspace_missing' }
        Assert-BaselineWorkspaceAdopted $Context $workspace $state[0] $Current
    }
}

function Set-VoidAgentBaselineBarrier {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PolicyPath,
        [Parameter(Mandatory)][string]$LocationsPath,
        [Parameter(Mandatory)][ValidatePattern('(?-i)\A[0-9a-f]{64}\z')][string]$BarrierId,
        [Parameter(Mandatory)][bool]$Closed,
        [Parameter(Mandatory)][long]$ExpectedGeneration,
        [Parameter(Mandatory)][string]$ExpectedSnapshotId,
        [string]$PlanSha256
    )
    $context = Get-BaselineContext $PolicyPath $LocationsPath
    $context.BarrierId = $BarrierId
    Assert-VoidAgentActivationAllowsWork -Path $context.Store -RuntimeRoot $script:baselineRuntimeRoot
    # Drain active consumers in the same lock order as propagation and
    # ordinary invocations. Busy means defer, never close over a live user.
    $locks = [Collections.Generic.List[IDisposable]]::new()
    try {
        $locks.Add((Enter-BaselineLock (Join-Path $context.Store 'locks/propagation.lock') 0))
        $workspaces = Get-BaselineRegisteredWorkspaces $context
        $registrationHash = Get-BaselineRegistrationDigest $workspaces
        foreach ($workspace in $workspaces) {
            foreach ($lock in (Enter-BaselineWorkspaceLocks $context $workspace 0)) { $locks.Add($lock) }
        }
        $locks.Add((Enter-BaselineLock (Join-Path $context.Store 'locks/authority.lock') 0))
        $selector = Get-BaselineSelector $context -Probe
        $current = $selector.record.payload
        Assert-BaselineTarget $current $ExpectedGeneration $ExpectedSnapshotId
        if ($current.policyHash -cne $context.PolicyHash -or
            $registrationHash -cne (Get-BaselineRegistrationDigest (Get-BaselineRegisteredWorkspaces $context)) -or
            ($selector.guard -and $selector.guard.registrationHash -cne $registrationHash)) {
            throw 'baseline_barrier_registration_changed'
        }
        Assert-BaselineContext $context
        if ($Closed -and -not $selector.guard) {
            Write-BaselineGuardedSelector $context $selector.record $registrationHash
        }
        elseif (-not $Closed -and $selector.guard) {
            Assert-BaselineReadyToOpen $context $current $workspaces $registrationHash $PlanSha256
            Assert-BaselineContext $context
            Write-BaselineState (Join-Path $context.Store 'current.json') $selector.record
        }
        $observed = Get-BaselineSelector $context -Probe
        if (($null -ne $observed.guard) -ne $Closed -or (Get-BaselineDigest $observed.record) -cne (Get-BaselineDigest $selector.record)) {
            throw 'baseline_barrier_transition_unconfirmed'
        }
        return @{closed=$Closed;generation=$current.generation;snapshotId=$current.snapshotId}
    }
    finally {
        for ($i=$locks.Count-1; $i -ge 0; $i--) { $locks[$i].Dispose() }
    }
}
