Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force

function Read-VoidAgentStateMachineDefinition {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\state-machine-definition.schema.json')
    )

    Assert-VoidAgentJsonDocument -Path $Path -SchemaPath $SchemaPath | Out-Null
    $definition = (Read-VoidAgentJsonFile -Path $Path).Value

    $states = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    [void]$states.Add([string]$definition.initialState)
    foreach ($terminal in @($definition.terminalStates)) { [void]$states.Add([string]$terminal) }

    $transitionKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($transition in @($definition.transitions)) {
        [void]$states.Add([string]$transition.from)
        [void]$states.Add([string]$transition.to)
        $key = [string]$transition.from + [char]0 + [string]$transition.event
        if (-not $transitionKeys.Add($key)) {
            throw "State machine '$($definition.machineId)' has an ambiguous transition from '$($transition.from)' on '$($transition.event)'."
        }
    }

    foreach ($terminal in @($definition.terminalStates)) {
        if (@($definition.transitions | Where-Object { [string]$_.from -ceq [string]$terminal }).Count -gt 0) {
            throw "Terminal state '$terminal' declares outgoing transitions."
        }
    }

    return $definition
}

function New-VoidAgentWorkflowRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DefinitionPath,

        [Parameter(Mandatory = $true)]
        [string]$RecordId,

        [Parameter(Mandatory = $true)]
        [string]$AgentId,

        [Parameter(Mandatory = $true)]
        [string]$AdapterId,

        [string]$ProjectIdentity,

        [string]$ProfileId,

        [string]$ProfileRevision,

        [hashtable]$Context = @{},

        [string]$Reason = 'Workflow record created.'
    )

    $definition = Read-VoidAgentStateMachineDefinition -Path $DefinitionPath
    $now = [DateTimeOffset]::UtcNow.ToString('o')
    $producer = [pscustomobject]@{ agentId = $AgentId; adapterId = $AdapterId }
    $payload = [pscustomobject]@{
        machineId = [string]$definition.machineId
        machineVersion = [string]$definition.machineVersion
        state = [string]$definition.initialState
        history = @([pscustomobject]@{
            revision = 0
            event = 'initialize'
            from = $null
            to = [string]$definition.initialState
            atUtc = $now
            producer = $producer
            reason = $Reason
        })
        context = [pscustomobject]$Context
    }

    return New-VoidAgentRecordEnvelope `
        -RecordType workflow-state `
        -RecordId $RecordId `
        -AgentId $AgentId `
        -AdapterId $AdapterId `
        -ProjectIdentity $ProjectIdentity `
        -ProfileId $ProfileId `
        -ProfileRevision $ProfileRevision `
        -Payload $payload `
        -StateMachineDefinitionPath $DefinitionPath `
        -CreatedAtUtc $now
}

function Move-VoidAgentWorkflowRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Record,

        [Parameter(Mandatory = $true)]
        [string]$DefinitionPath,

        [Parameter(Mandatory = $true)]
        [string]$Event,

        [Parameter(Mandatory = $true)]
        [string]$AgentId,

        [Parameter(Mandatory = $true)]
        [string]$AdapterId,

        [Parameter(Mandatory = $true)]
        [string]$Reason,

        [int]$ExpectedRevision = -1,
        [string]$ProfileId,
        [string]$ProfileRevision
    )

    $definition = Read-VoidAgentStateMachineDefinition -Path $DefinitionPath
    Assert-VoidAgentRecord -Record $Record -StateMachineDefinitionPath $DefinitionPath | Out-Null
    Assert-VoidAgentContinuationContext -Record $Record -ProfileId $ProfileId -ProfileRevision $ProfileRevision
    if ([string]$Record.recordType -cne 'workflow-state') {
        throw "Record '$($Record.recordId)' is not a workflow-state record."
    }
    if ([string]$Record.payload.machineId -cne [string]$definition.machineId -or
        [string]$Record.payload.machineVersion -cne [string]$definition.machineVersion) {
        throw "Record '$($Record.recordId)' does not match state machine '$($definition.machineId)' version '$($definition.machineVersion)'."
    }
    if ($ExpectedRevision -ge 0 -and [int]$Record.revision -ne $ExpectedRevision) {
        throw "Stale workflow revision. Expected '$ExpectedRevision', actual '$($Record.revision)'."
    }
    if (@($definition.terminalStates) -ccontains [string]$Record.payload.state) {
        throw "Workflow '$($Record.recordId)' is terminal at '$($Record.payload.state)'."
    }

    $matches = @($definition.transitions | Where-Object {
        [string]$_.from -ceq [string]$Record.payload.state -and
        [string]$_.event -ceq $Event
    })
    if ($matches.Count -ne 1) {
        throw "Event '$Event' is not valid from state '$($Record.payload.state)'."
    }

    $transition = $matches[0]
    $nextRevision = [int]$Record.revision + 1
    $now = [DateTimeOffset]::UtcNow.ToString('o')
    $producer = [pscustomobject]@{ agentId = $AgentId; adapterId = $AdapterId }
    $history = @($Record.payload.history) + @([pscustomobject]@{
        revision = $nextRevision
        event = $Event
        from = [string]$transition.from
        to = [string]$transition.to
        atUtc = $now
        producer = $producer
        reason = $Reason
    })

    $Record.revision = $nextRevision
    $Record.producer = $producer
    $Record.updatedAtUtc = $now
    $Record.payload.state = [string]$transition.to
    $Record.payload.history = $history
    return $Record
}

function Save-VoidAgentWorkflowRecord {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        $Record,

        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\workflow-state-record.schema.json'),

        [string]$DefinitionPath,

        [ValidateRange(-1, 2147483647)][int]$ExpectedRevision = -1,
        [string]$ProfileId,
        [string]$ProfileRevision
    )

    Assert-VoidAgentJsonValue -Value $Record -SchemaPath $SchemaPath | Out-Null
    Assert-VoidAgentRecord -Record $Record -StateMachineDefinitionPath $DefinitionPath | Out-Null
    Assert-VoidAgentContinuationContext -Record $Record -ProfileId $ProfileId -ProfileRevision $ProfileRevision
    if (Test-Path -LiteralPath $Path) {
        if ($ExpectedRevision -lt 0) { throw 'Existing workflow requires an explicit expected persisted revision.' }
        $persisted = Read-VoidAgentWorkflowRecord -Path $Path -DefinitionPath $DefinitionPath
        Assert-VoidAgentContinuationContext -Record $persisted -ProfileId $ProfileId -ProfileRevision $ProfileRevision
        if ($persisted.revision -ne $ExpectedRevision) {
            throw "Stale persisted workflow revision. Expected '$ExpectedRevision', actual '$($persisted.revision)'."
        }
        if ($Record.revision -ne ($ExpectedRevision + 1) -or $Record.recordId -cne $persisted.recordId) {
            throw 'Workflow persistence requires the same record identity and exactly one new revision.'
        }
        if ([DateTimeOffset]$Record.createdAtUtc -ne [DateTimeOffset]$persisted.createdAtUtc) {
            throw 'Workflow creation provenance cannot change during an update.'
        }
        foreach ($field in @('projectIdentity', 'profileId', 'profileRevision')) {
            if ($Record.scope.$field -cne $persisted.scope.$field) { throw 'Workflow scope cannot change during an update.' }
        }
        for ($index = 0; $index -lt @($persisted.payload.history).Count; $index++) {
            $before = $persisted.payload.history[$index]
            $after = $Record.payload.history[$index]
            foreach ($field in @('revision', 'event', 'from', 'to', 'reason')) {
                if ($before.$field -cne $after.$field) { throw 'Persisted workflow history is append-only.' }
            }
            if ([DateTimeOffset]$before.atUtc -ne [DateTimeOffset]$after.atUtc -or
                $before.producer.agentId -cne $after.producer.agentId -or
                $before.producer.adapterId -cne $after.producer.adapterId) {
                throw 'Persisted workflow history provenance is append-only.'
            }
        }
    }
    elseif ($ExpectedRevision -ne -1) { throw 'Expected persisted workflow is missing.' }
    # Optimistic rejection only: this read/check and the atomic file replacement
    # are not a compare-and-swap transaction and do not serialize concurrent writers.
    $saved = Write-VoidAgentJsonFile -Path $Path -Value $Record -WhatIf:$WhatIfPreference
    if (!$WhatIfPreference) {
        try {
            $root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
            . (Join-Path $root 'src/VoidAgent.Activation/Activity.ps1')
            if ([IO.Path]::GetFileName($root) -ceq 'runtime' -and (Test-Path -LiteralPath (Join-Path $root '../../runtime.json'))) {
                $root = (Get-Content -LiteralPath (Join-Path $root '../../runtime.json') -Raw | ConvertFrom-Json).sourceRoot
            }
            $transition = $Record.payload.history[-1]
            Write-VawActivityEvent -Source 'Workflow' -Runtime $root -Target $saved -State $Record.payload.state `
                -Operation "$($transition.producer.adapterId) / $($transition.event) / r$($Record.revision)" -EventId ([Guid]::NewGuid().ToString('N'))
        } catch { # Observability must not turn a successful save into a failure.
        }
    }
    return $saved
}

function Read-VoidAgentWorkflowRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\workflow-state-record.schema.json'),

        [string]$DefinitionPath
    )

    $record = (Read-VoidAgentJsonFile -Path $Path).Value
    Assert-VoidAgentJsonValue -Value $record -SchemaPath $SchemaPath | Out-Null
    return Assert-VoidAgentRecord -Record $record -StateMachineDefinitionPath $DefinitionPath
}

Export-ModuleMember -Function @(
    'Move-VoidAgentWorkflowRecord',
    'New-VoidAgentWorkflowRecord',
    'Read-VoidAgentStateMachineDefinition',
    'Read-VoidAgentWorkflowRecord',
    'Save-VoidAgentWorkflowRecord'
)
