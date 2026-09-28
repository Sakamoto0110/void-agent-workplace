param([string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
$schema = Join-Path $InfrastructureRoot 'profiles\nekolib\schemas\documentation-record.schema.json'
$profile = Get-Content -Raw -LiteralPath (Join-Path $InfrastructureRoot 'profiles\nekolib\profile.json') | ConvertFrom-Json
$script:assertions = 0
function Assert-True { param([bool]$Value, [string]$Message) $script:assertions++; if (-not $Value) { throw $Message } }
function Assert-Rejected { param([scriptblock]$Action, [string]$Message) $rejected = $false; try { & $Action | Out-Null } catch { $rejected = $true }; Assert-True $rejected $Message }

foreach ($agent in @('codex', 'claude')) {
    foreach ($mode in @('inventory/design', 'migrate-structure', 'populate-module', 'validate-module')) {
        $payload = [pscustomobject]@{
            authoringContract = 'nekolib.documentation-authoring/1'; mode = $mode
            boundary = if ($mode.EndsWith('-module')) { 'Example' } else { $null }
            baseline = @{ commit = ('0' * 40); treeState = 'dirty' }
            documentPaths = @('docs/example.md'); status = 'paused'; summary = 'Synthetic profile contract check.'
            authorityReferences = @('test:owner-request'); evidenceReferences = @('test:profile-schema')
            validationRecordIds = @(); limitations = @('No NekoLib checkout was read or changed.')
            stopReason = 'Test boundary reached.'; nextAction = $null
        }
        $record = New-VoidAgentRecordEnvelope -RecordType documentation -RecordId profile-test `
            -AgentId $agent -AdapterId nekolib-documentation -ProjectIdentity 'test:nekolib' `
            -ProfileId nekolib -ProfileRevision $profile.revision -Payload $payload -DocumentationSchemaPath $schema
        Assert-True ($record.payload.mode -ceq $mode) 'Profile must preserve mode independently of producer.'
        Assert-True ($null -ne (Assert-VoidAgentJsonValue -Value $record -SchemaPath $schema)) 'Profile schema must enforce the complete record shape directly.'
    }
}
foreach ($mutate in @(
    { param($r) $r.payload.authoringContract = 'nekolib.documentation-authoring/2' },
    { param($r) $r.payload.authoringContract = 'other.documentation/1' },
    { param($r) $r.payload.mode = 'validate-module Example' },
    { param($r) $r.payload.mode = 'publish' },
    { param($r) $r.payload.boundary = $null },
    { param($r) $r.scope.profileId = 'other' },
    { param($r) $r.scope.profileRevision = $null },
    { param($r) $r.scope.projectIdentity = $null },
    { param($r) $r.payload | Add-Member agentAlias 7 }
)) {
    $bad = $record | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    & $mutate $bad
    Assert-Rejected { Assert-VoidAgentRecord -Record $bad -DocumentationSchemaPath $schema } 'Unsupported profile output must fail before interpretation.'
}
Write-Output "PASS: $script:assertions NekoLib documentation contract assertions (synthetic records only)"
