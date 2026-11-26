Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$versioningModule = Join-Path $PSScriptRoot '..\VoidAgent.Versioning\VoidAgent.Versioning.psm1'
Import-Module $filesystemModule -Force
Import-Module $versioningModule -Force

function Test-VoidAgentJsonDocument {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$SchemaPath
    )

    $errors = New-Object 'System.Collections.Generic.List[string]'
    try {
        $document = Read-VoidAgentJsonFile -Path $Path
        $resolvedSchemaPath = [IO.Path]::GetFullPath($SchemaPath)
        if (-not (Test-Path -LiteralPath $resolvedSchemaPath -PathType Leaf)) {
            throw "Schema does not exist: '$resolvedSchemaPath'."
        }

        $testJson = Get-Command Test-Json -ErrorAction SilentlyContinue
        if ($null -eq $testJson -or -not $testJson.Parameters.ContainsKey('SchemaFile')) {
            throw 'JSON Schema validation requires PowerShell 7 with Test-Json -SchemaFile.'
        }

        # PowerShell 7.6 stopped resolving a schema's sibling-file $ref by default; the record schemas
        # reference their siblings, so opt in where the parameter exists (older hosts resolve them anyway).
        $references = @{}
        if ($testJson.Parameters.ContainsKey('FetchExternalReference')) { $references.FetchExternalReference = $true }
        $valid = $document.Text | Test-Json -SchemaFile $resolvedSchemaPath @references -ErrorAction Stop
        if (-not $valid) {
            $errors.Add("Document '$($document.Path)' does not satisfy '$resolvedSchemaPath'.")
        }
    }
    catch {
        $errors.Add($_.Exception.Message)
    }

    return [pscustomobject]@{
        Valid = ($errors.Count -eq 0)
        Errors = @($errors)
        Path = [IO.Path]::GetFullPath($Path)
        SchemaPath = [IO.Path]::GetFullPath($SchemaPath)
    }
}

function Assert-VoidAgentJsonDocument {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$SchemaPath
    )

    $result = Test-VoidAgentJsonDocument -Path $Path -SchemaPath $SchemaPath
    if (-not $result.Valid) {
        throw "JSON contract validation failed: $($result.Errors -join ' | ')"
    }
    return $result
}

function New-VoidAgentRecordEnvelope {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('workflow-state', 'continuity-checkpoint', 'campaign-state', 'premise-evaluation', 'validation', 'documentation', 'package')]
        [string]$RecordType,

        [Parameter(Mandatory = $true)]
        [string]$RecordId,

        [Parameter(Mandatory = $true)]
        [string]$AgentId,

        [Parameter(Mandatory = $true)]
        [string]$AdapterId,

        [string]$ProjectIdentity,

        [string]$ProfileId,

        [string]$ProfileRevision,

        [string]$PlatformVersion,

        [Parameter(Mandatory = $true)]
        $Payload,

        [int]$Revision = 0,

        [string]$CreatedAtUtc,

        [string]$DocumentationSchemaPath,

        [string]$StateMachineDefinitionPath
    )

    if (-not $PlatformVersion) {
        $PlatformVersion = [string](Read-VoidAgentVersion).version
    }
    [void](ConvertTo-VoidAgentVersionParts -Version $PlatformVersion)
    $now = [DateTimeOffset]::UtcNow.ToString('o')
    if (-not $CreatedAtUtc) { $CreatedAtUtc = $now }
    $record = [pscustomobject]@{
        schemaVersion = 1
        contractId = 'void.multi-agent-record'
        contractVersion = '1'
        platformVersion = $PlatformVersion
        recordType = $RecordType
        recordId = $RecordId
        revision = $Revision
        producer = [pscustomobject]@{
            agentId = $AgentId
            adapterId = $AdapterId
        }
        scope = [pscustomobject]@{
            projectIdentity = if ($ProjectIdentity) { $ProjectIdentity } else { $null }
            profileId = if ($ProfileId) { $ProfileId } else { $null }
            profileRevision = if ($ProfileRevision) { $ProfileRevision } else { $null }
        }
        createdAtUtc = $CreatedAtUtc
        updatedAtUtc = $now
        payload = $Payload
    }
    return Assert-VoidAgentRecord -Record $record -DocumentationSchemaPath $DocumentationSchemaPath -StateMachineDefinitionPath $StateMachineDefinitionPath
}

function Assert-VoidAgentWorkflowTrajectory {
    param([Parameter(Mandatory = $true)]$Record, [Parameter(Mandatory = $true)]$Definition)

    $definitionSchema = Join-Path $PSScriptRoot '..\..\schemas\records\state-machine-definition.schema.json'
    Assert-VoidAgentJsonValue -Value $Definition -SchemaPath $definitionSchema | Out-Null
    $transitions = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($transition in @($Definition.transitions)) {
        $key = [string]$transition.from + [char]0 + [string]$transition.event
        if ($transitions.ContainsKey($key)) { throw 'State machine declares an ambiguous transition.' }
        if (@($Definition.terminalStates) -ccontains [string]$transition.from) {
            throw 'State machine declares an outgoing transition from a terminal state.'
        }
        $transitions.Add($key, $transition)
    }
    if ($Record.payload.machineId -cne $Definition.machineId -or
        $Record.payload.machineVersion -cne $Definition.machineVersion) {
        throw 'Workflow does not match the selected state machine ID/version.'
    }
    $history = @($Record.payload.history)
    if ($history.Count -eq 0 -or $Record.revision -ne ($history.Count - 1)) {
        throw 'Workflow revision must match a nonempty consecutive history starting at zero.'
    }
    $first = $history[0]
    if ($first.revision -ne 0 -or $first.event -cne 'initialize' -or
        $null -ne $first.from -or $first.to -cne $Definition.initialState) {
        throw 'Workflow history must initialize the selected machine at revision zero.'
    }
    $state = [string]$Definition.initialState
    for ($index = 1; $index -lt $history.Count; $index++) {
        $entry = $history[$index]
        $key = $state + [char]0 + [string]$entry.event
        if ($entry.revision -ne $index -or $entry.from -cne $state -or
            -not $transitions.ContainsKey($key) -or $entry.to -cne $transitions[$key].to) {
            throw "Workflow history contains an impossible transition at revision '$index'."
        }
        $state = [string]$entry.to
    }
    if ($Record.payload.state -cne $state) { throw 'Workflow state does not match the final history entry.' }
}

function Assert-VoidAgentRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Record,
        [string]$DocumentationSchemaPath,
        [string]$StateMachineDefinitionPath
    )

    $schemaPath = Join-Path $PSScriptRoot '..\..\schemas\records\multi-agent-record.schema.json'
    Assert-VoidAgentJsonValue -Value $Record -SchemaPath $schemaPath | Out-Null
    if ($Record.recordType -ceq 'workflow-state') {
        if (-not $StateMachineDefinitionPath) {
            $StateMachineDefinitionPath = Join-Path $PSScriptRoot '..\..\capabilities\workflow-state\state-machine.json'
        }
        # The definition comes from the caller/runtime, never a path in the record.
        $definition = (Read-VoidAgentJsonFile -Path $StateMachineDefinitionPath).Value
        Assert-VoidAgentWorkflowTrajectory -Record $Record -Definition $definition
    }
    if ($Record.recordType -ceq 'documentation') {
        if (-not $DocumentationSchemaPath) {
            throw 'Documentation records require the authoring schema selected by the trusted active profile.'
        }
        Assert-VoidAgentJsonValue -Value $Record -SchemaPath $DocumentationSchemaPath | Out-Null
    }
    if ($Record.recordType -ceq 'validation') {
        $ids = @($Record.payload.checks | ForEach-Object { [string]$_.id })
        $uniqueIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($id in $ids) {
            if (-not $uniqueIds.Add($id)) { throw "Validation check ID '$id' is duplicated." }
        }
    }
    if ($Record.recordType -ceq 'package') {
        if ($Record.platformVersion -cne $Record.payload.platformVersion -or
            $Record.scope.profileId -cne $Record.payload.profileId -or
            $Record.scope.profileRevision -cne $Record.payload.profileRevision) {
            throw 'Package payload provenance must match the outer record version and profile.'
        }
    }
    return $Record
}

function Read-VoidAgentRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$DocumentationSchemaPath,
        [string]$StateMachineDefinitionPath
    )

    # Validate the same snapshot that is returned to the reader.
    $record = (Read-VoidAgentJsonFile -Path $Path).Value
    return Assert-VoidAgentRecord -Record $record -DocumentationSchemaPath $DocumentationSchemaPath -StateMachineDefinitionPath $StateMachineDefinitionPath
}

function Assert-VoidAgentContinuationContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Record,
        [string]$ProfileId,
        [string]$ProfileRevision
    )
    $version = [string](Read-VoidAgentVersion).version
    if ($Record.platformVersion -cne $version) {
        throw "Historical record platform '$($Record.platformVersion)' differs from runtime '$version'; read-only inspection is allowed, continuation is not."
    }
    if ($Record.scope.profileId -or $Record.scope.profileRevision -or $ProfileId -or $ProfileRevision) {
        if (-not $ProfileId -or -not $ProfileRevision) {
            throw 'Continuation requires an explicit current profile ID and revision; never infer them from the historical record.'
        }
        if ($Record.scope.profileId -cne $ProfileId -or $Record.scope.profileRevision -cne $ProfileRevision) {
            throw 'Record profile ID/revision does not match the current continuation context.'
        }
    }
}

function Save-VoidAgentRecord {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]$Record,
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$DocumentationSchemaPath
    )

    Assert-VoidAgentRecord -Record $Record -DocumentationSchemaPath $DocumentationSchemaPath | Out-Null
    if (@('validation', 'documentation', 'package') -cnotcontains [string]$Record.recordType) {
        throw 'Use the capability-specific writer for state, checkpoint, premise, or campaign records; campaign writes remain frozen.'
    }
    return Write-VoidAgentJsonFile -Path $Path -Value $Record -WhatIf:$WhatIfPreference
}

function Assert-VoidAgentJsonValue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Value,

        [Parameter(Mandatory = $true)]
        [string]$SchemaPath
    )

    $temporaryPath = Join-Path ([IO.Path]::GetTempPath()) (
        'void-contract-' + [Guid]::NewGuid().ToString('N') + '.json')
    try {
        Write-VoidAgentJsonFile -Path $temporaryPath -Value $Value | Out-Null
        Assert-VoidAgentJsonDocument -Path $temporaryPath -SchemaPath $SchemaPath | Out-Null
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath -PathType Leaf) {
            Remove-Item -LiteralPath $temporaryPath -Force -WhatIf:$false
        }
    }
    return $Value
}

Export-ModuleMember -Function @(
    'Assert-VoidAgentContinuationContext',
    'Assert-VoidAgentJsonValue',
    'Assert-VoidAgentJsonDocument',
    'Assert-VoidAgentRecord',
    'New-VoidAgentRecordEnvelope',
    'Read-VoidAgentRecord',
    'Save-VoidAgentRecord',
    'Test-VoidAgentJsonDocument'
)
