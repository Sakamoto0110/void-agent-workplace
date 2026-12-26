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
if ($result.CapabilityCount -ne 25) { throw 'Expected twenty-five active catalog entries including changelog/1.' }
$catalog = (Get-Content (Join-Path $root 'capabilities/registry.json') -Raw | ConvertFrom-Json).capabilities
$changelog = @($catalog | Where-Object id -CEQ 'changelog')
if ($changelog.Count -ne 1 -or $changelog[0].version -cne '1' -or
    ($changelog[0].contractIds -join ',') -cne 'void.changelog/1' -or
    !$changelog[0].requiresGit -or $changelog[0].remoteRequirement -cne 'none') {
    throw 'Changelog history must support local Git repositories without a remote.'
}
if ('workspace-deployment' -in $catalog.id -or @($catalog | Where-Object { $_.id -ceq 'deployment' -and $_.version -ceq '1' }).Count -ne 1) {
    throw 'Only the current deployment capability belongs in the catalog.'
}
$artifacts = @($catalog | Where-Object id -CEQ 'build-artifacts')
if ('workspace-cleanup' -in $catalog.id -or $artifacts.Count -ne 1 -or $artifacts[0].version -cne '1' -or
    ($artifacts[0].contractIds -join ',') -cne 'void.build-artifacts/1' -or
    'schemas/platform/build-seed.schema.json' -cnotin $artifacts[0].schemaPaths) {
    throw 'The active catalog must contain only the current build artifact contract and its seed schema.'
}
$retired = Get-Content (Join-Path $root 'capabilities/retired.json') -Raw | ConvertFrom-Json
$cleanup = @($retired.capabilities | Where-Object id -CEQ 'workspace-cleanup')
$skill = @($retired.skills | Where-Object name -CEQ 'void-workspace-cleanup')
if ($cleanup.Count -ne 1 -or $cleanup[0].version -cne '2' -or $skill.Count -ne 1 -or
    ($skill[0].capabilityIds -join ',') -cne 'workspace-cleanup' -or (Compare-Object @('codex','claude') $skill[0].agents -CaseSensitive)) {
    throw 'The retired catalog must retain both workspace-cleanup/2 adapters.'
}
foreach ($agent in 'codex','claude') {
    $adapter = Join-Path $root "adapters/$agent"
    $manifest = Get-Content (Join-Path $adapter 'manifest.json') -Raw | ConvertFrom-Json
    $notes = @($manifest.skills | Where-Object declaredName -CEQ 'void-changelog')
    if ($notes.Count -ne 1 -or $notes[0].capabilities.Count -ne 1 -or $notes[0].capabilities[0].id -cne 'changelog' -or
        $notes[0].capabilities[0].version -cne '1' -or ($notes[0].readContracts -join ',') -cne 'void.changelog/1' -or
        $notes[0].writeContracts.Count) {
        throw "The $agent changelog skill must read only the release note contract."
    }
    $active = @($manifest.skills | Where-Object declaredName -CEQ 'void-build-artifacts')
    if ($active.Count -ne 1 -or $active[0].capabilities.Count -ne 1 -or $active[0].capabilities[0].id -cne 'build-artifacts' -or
        $active[0].capabilities[0].version -cne '1' -or ($active[0].writeContracts -join ',') -cne 'void.build-artifacts/1' -or
        (Compare-Object @('void.build-artifacts/1','void.validation-workspace/1') $active[0].readContracts -CaseSensitive) -or
        'void-workspace-cleanup' -in $manifest.skills.declaredName -or (Test-Path -LiteralPath (Join-Path $adapter 'skills/void-workspace-cleanup/SKILL.md'))) {
        throw "The $agent adapter did not replace the complete cleanup selection."
    }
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
Write-Output 'PASS: platform validation, active and retired catalogs, native adapters and profile schemas'
