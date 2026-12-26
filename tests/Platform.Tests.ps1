$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot '..\src\VoidAgent.Validation\VoidAgent.Validation.psm1') -Force
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$profiles = Join-Path $PSScriptRoot 'fixtures\synthetic-profile\profiles'
$result = Test-VoidAgentPlatform `
    -InfrastructureRoot $root `
    -ProfilesPath $profiles `
    -ProfileIds @('sample') `
    -AgentIds @('codex', 'claude')
if (-not $result.Valid) { throw "Platform validation failed: $($result.Errors -join ' | ')" }
if ($result.CapabilityCount -ne 24) { throw 'Expected twenty-four active catalog entries including deployment/1.' }
$catalog = (Get-Content (Join-Path $root 'capabilities/registry.json') -Raw | ConvertFrom-Json).capabilities
if ('workspace-deployment' -in $catalog.id -or @($catalog | Where-Object { $_.id -ceq 'deployment' -and $_.version -ceq '1' }).Count -ne 1) {
    throw 'Only the current deployment capability belongs in the catalog.'
}
if ($result.AgentCount -ne 2) { throw 'Expected two native agent adapters.' }
if ($result.ProfileSkillCount -ne 1) { throw 'Synthetic profile must contain one logical project skill.' }
Import-Module (Join-Path $root 'src\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force
$temporaryBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$temporaryRoot = [IO.Path]::GetFullPath((Join-Path $temporaryBase ('VoidAgentWorkplace-schema-path-tests-' + [Guid]::NewGuid().ToString('N'))))
if (-not $temporaryRoot.StartsWith($temporaryBase + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($temporaryRoot)).StartsWith('VoidAgentWorkplace-schema-path-tests-', [StringComparison]::Ordinal)) {
    throw 'Unsafe platform test directory.'
}
New-Item -ItemType Directory -Path $temporaryRoot | Out-Null
try {
    $copiedProfiles = Join-Path $temporaryRoot 'profiles'
    Copy-Item -LiteralPath $profiles -Destination $copiedProfiles -Recurse
    $registryPath = Join-Path $copiedProfiles 'sample\adapter-registry.json'
    $registry = (Read-VoidAgentJsonFile -Path $registryPath).Value
    $registry.skills[0].sharedContracts[0].schemaPaths = @('schemas/missing-record.schema.json')
    Write-VoidAgentJsonFile -Path $registryPath -Value $registry | Out-Null
    $missing = Test-VoidAgentPlatform -InfrastructureRoot $root -ProfilesPath $copiedProfiles -ProfileIds @('sample')
    if ($missing.Valid -or ($missing.Errors -join ' ') -notlike '*record schema*is missing*') {
        throw 'Platform validation must reject missing profile record schemas.'
    }
}
finally {
    if (Test-Path -LiteralPath $temporaryRoot) { Remove-Item -LiteralPath $temporaryRoot -Recurse -Force }
}
Write-Output 'PASS: 5 platform assertions'
