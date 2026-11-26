param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$ProfilesPath = (Join-Path $PSScriptRoot 'fixtures\synthetic-profile\profiles'),
    [string]$ReaderScriptPath = (Join-Path $PSScriptRoot '..\scripts\read-record.ps1')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
$schema = Join-Path $InfrastructureRoot 'schemas\records\multi-agent-record.schema.json'
$documentationSchema = Join-Path $ProfilesPath 'sample\schemas\documentation-record.schema.json'
$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Rejected { param([scriptblock]$Action, [string]$Message) $rejected = $false; try { & $Action | Out-Null } catch { $rejected = $true }; Assert-True $rejected $Message }
function Copy-Record { param($Record) return ($Record | ConvertTo-Json -Depth 30 | ConvertFrom-Json) }

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('VoidAgentWorkplace-record-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $testRoot.StartsWith($tempRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($testRoot)).StartsWith('VoidAgentWorkplace-record-tests-', [StringComparison]::Ordinal)) {
    throw "Unsafe test directory '$testRoot'."
}
New-Item -ItemType Directory -Path $testRoot | Out-Null
try {
    $validationPayload = [pscustomobject]@{
        validationId = 'schema-check'; outcomeScope = 'platform'; status = 'passed'
        checks = @([pscustomobject]@{ id = 'shape'; status = 'passed'; summary = 'Synthetic schema check passed.'; evidenceReferences = @('test:shape') })
        limitations = @('Synthetic evidence only; no product runtime claim.')
    }
    $documentationPayload = [pscustomobject]@{
        authoringContract = 'sample.review-output/1'; mode = 'review'; boundary = 'Example'
        baseline = [pscustomobject]@{ commit = ('0' * 40); treeState = 'clean' }
        documentPaths = @('docs/example.md'); status = 'paused'; summary = 'Synthetic review checkpoint.'
        authorityReferences = @('test:owner-request'); evidenceReferences = @('test:review')
        validationRecordIds = @('validation-codex'); limitations = @('No real project reviewed.')
        stopReason = 'Owner acceptance required.'; nextAction = 'Wait for owner acceptance.'
    }
    $records = @()
    foreach ($agent in @('codex', 'claude', 'future-agent')) {
        foreach ($kind in @('validation', 'documentation')) {
            $payload = if ($kind -ceq 'validation') { $validationPayload } else { $documentationPayload }
            $record = New-VoidAgentRecordEnvelope -RecordType $kind -RecordId "$kind-$agent" `
                -AgentId $agent -AdapterId "$agent-native" -ProfileId sample -ProfileRevision 1 `
                -ProjectIdentity 'test:sample' -Payload $payload -DocumentationSchemaPath $documentationSchema
            $path = Join-Path $testRoot "$kind-$agent.json"
            Save-VoidAgentRecord -Record $record -Path $path -DocumentationSchemaPath $documentationSchema | Out-Null
            $read = Read-VoidAgentRecord -Path $path -DocumentationSchemaPath $documentationSchema
            Assert-True ($read.producer.agentId -ceq $agent) 'Reading must preserve producer identity.'
            Assert-True (($read.payload | ConvertTo-Json -Depth 20 -Compress) -ceq ($payload | ConvertTo-Json -Depth 20 -Compress)) 'Cross-agent payload must round-trip without translation.'
            Assert-True (Test-VoidAgentJsonDocument -Path $path -SchemaPath $schema).Valid 'Complete schema must accept a supported record.'
            $cliOutput = @(& pwsh -NoProfile -NonInteractive -File $ReaderScriptPath -Path $path -DocumentationSchemaPath $documentationSchema)
            if ($LASTEXITCODE -ne 0) { throw 'Record reader CLI failed.' }
            $cliRead = ($cliOutput -join "`n") | ConvertFrom-Json
            Assert-True (($cliRead.payload | ConvertTo-Json -Depth 20 -Compress) -ceq ($payload | ConvertTo-Json -Depth 20 -Compress)) 'CLI reader must preserve a foreign-agent payload.'
            $records += $read
        }
    }
    # An old producer's record is readable without rewriting its historical pins.
    $legacy = Copy-Record $records[1]
    $legacy.platformVersion = '0.7.0.0'
    $legacy.scope.profileRevision = 'legacy-1'
    $legacy.createdAtUtc = '2026-11-01T10:15:00Z'
    $legacy.updatedAtUtc = '2026-11-01T10:15:00Z'
    $legacyPath = Join-Path $testRoot 'legacy-documentation.json'
    Write-VoidAgentJsonFile -Path $legacyPath -Value $legacy | Out-Null
    $legacyHash = (Get-FileHash -LiteralPath $legacyPath).Hash
    $legacyRead = Read-VoidAgentRecord -Path $legacyPath -DocumentationSchemaPath $documentationSchema
    Assert-True ($legacyRead.platformVersion -ceq '0.7.0.0' -and $legacyRead.scope.profileRevision -ceq 'legacy-1') 'Reading rewrote historical compatibility pins.'
    Assert-True ((Get-FileHash -LiteralPath $legacyPath).Hash -ceq $legacyHash) 'Reading changed old record bytes.'
    $valid = $records[0]
    foreach ($payload in @(@{ passed = $true }, @{ status = 'success'; unexpectedAgentAlias = 7 })) {
        $bad = Copy-Record $valid; $bad.payload = $payload
        Assert-Rejected { Assert-VoidAgentJsonValue -Value $bad -SchemaPath $schema } 'Original R08 incompatible payload must fail the complete schema.'
        Assert-Rejected { New-VoidAgentRecordEnvelope -RecordType validation -RecordId bad -AgentId codex -AdapterId test -Payload $payload } 'Constructor must reject an incompatible payload.'
    }
    foreach ($mutate in @(
        { param($r) $r.contractVersion = '2' },
        { param($r) $r.schemaVersion = 2 },
        { param($r) $r.recordType = 'agent-private' },
        { param($r) $r.payload.PSObject.Properties.Remove('limitations') },
        { param($r) $r.payload | Add-Member alias 7 },
        { param($r) $r.producer | Add-Member alias 7 },
        { param($r) $r.payload.checks[0] | Add-Member alias 7 },
        { param($r) $r.payload.status = 'success' },
        { param($r) $r.payload.checks[0].status = 'failed' },
        { param($r) $r.payload.checks[0].evidenceReferences = @() },
        { param($r) $r.payload.checks = @() },
        { param($r) $r.payload.checks += (Copy-Record $r.payload.checks[0]) }
    )) {
        $bad = Copy-Record $valid; & $mutate $bad
        $badPath = Join-Path $testRoot 'bad.json'
        Write-VoidAgentJsonFile -Path $badPath -Value $bad | Out-Null
        Assert-Rejected { Read-VoidAgentRecord -Path $badPath } 'Reader must reject invalid output before interpretation.'
        $protectedPath = Join-Path $testRoot 'validation-codex.json'
        $before = (Get-FileHash -LiteralPath $protectedPath).Hash
        Assert-Rejected { Save-VoidAgentRecord -Record $bad -Path $protectedPath } 'Writer must reject invalid output.'
        Assert-True ((Get-FileHash -LiteralPath $protectedPath).Hash -ceq $before) 'Rejected write must preserve the existing record.'
    }
    foreach ($status in @('failed', 'blocked', 'not-run')) {
        $record = Copy-Record $valid
        $record.payload.status = $status; $record.payload.checks[0].status = $status
        Assert-True ($null -ne (Assert-VoidAgentRecord -Record $record)) "Supported status '$status' rejected."
        $record.payload.status = 'passed'
        Assert-Rejected { Assert-VoidAgentRecord -Record $record } 'Non-pass check must not become a passing validation.'
    }
    $doc = $records[1]
    Assert-Rejected { Assert-VoidAgentRecord -Record $doc } 'Documentation interpretation requires a trusted profile schema.'
    foreach ($mutate in @(
        { param($r) $r.payload.authoringContract = 'sample.review-output/2' },
        { param($r) $r.payload.mode = 'implicit-next-stage' },
        { param($r) $r.payload.baseline | Add-Member alias 7 },
        { param($r) $r.payload.PSObject.Properties.Remove('stopReason') }
    )) {
        $bad = Copy-Record $doc; & $mutate $bad
        Assert-Rejected { Assert-VoidAgentRecord -Record $bad -DocumentationSchemaPath $documentationSchema } 'Unsupported documentation semantics must fail.'
    }
    $whatIfPath = Join-Path $testRoot 'what-if.json'
    Save-VoidAgentRecord -Record $valid -Path $whatIfPath -WhatIf | Out-Null
    Assert-True (-not (Test-Path -LiteralPath $whatIfPath)) 'WhatIf must not persist a record.'

    $packagePayload = [pscustomobject]@{
        schemaVersion = 1; platformVersion = $valid.platformVersion; agentId = 'claude'; profileId = 'sample'; profileRevision = '1'
        capabilities = @(@{ id = 'validation'; version = '1' }); skills = @('void-package-validation'); contracts = @('void.multi-agent-record/1')
    }
    $package = New-VoidAgentRecordEnvelope -RecordType package -RecordId package -AgentId codex -AdapterId test `
        -ProfileId sample -ProfileRevision 1 -Payload $packagePayload
    Assert-True ($null -ne (Assert-VoidAgentRecord -Record $package)) 'Package manifest payload must validate.'
    $package.payload.platformVersion = '9.9.9.9'
    Assert-Rejected { Assert-VoidAgentRecord -Record $package } 'Package provenance mismatch must fail.'
    $package.payload = @{}
    Assert-Rejected { Assert-VoidAgentRecord -Record $package } 'Package must not retain an arbitrary payload loophole.'
    Write-Output "PASS: $script:assertions shared record assertions"
}
finally {
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force }
}
