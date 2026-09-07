param(
    [string]$RepositoryPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$adapterModulePath = Join-Path $PSScriptRoot '..\src\VoidAgent.Adapters\VoidAgent.Adapters.psm1'
$profilePath = Join-Path $PSScriptRoot '..\profiles\nekolib\profile.json'
Import-Module $adapterModulePath -Force

$script:assertions = 0

function Assert-Equal {
    param(
        [Parameter(Mandatory = $true)]
        $Expected,

        [Parameter(Mandatory = $true)]
        $Actual,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:assertions++
    if ($Expected -cne $Actual) {
        throw "$Message Expected '$Expected', got '$Actual'."
    }
}

function Assert-True {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Value,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:assertions++
    if (-not $Value) {
        throw $Message
    }
}

$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$testRoot = Join-Path $tempRoot ('VoidAgentWorkplace-adapter-tests-' + [Guid]::NewGuid().ToString('N'))
$resolvedTestRoot = [IO.Path]::GetFullPath($testRoot)
if (-not $resolvedTestRoot.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -or
    -not ([IO.Path]::GetFileName($resolvedTestRoot)).StartsWith('VoidAgentWorkplace-adapter-tests-', [StringComparison]::Ordinal)) {
    throw "Refusing to use unsafe test directory '$resolvedTestRoot'."
}

New-Item -ItemType Directory -Path $resolvedTestRoot | Out-Null

try {
    $verification = Test-VoidAgentAdapterRegistry -ProfilePath $profilePath
    Assert-True $verification.Valid "Adapter registry failed: $($verification.Errors -join ' | ')"
    Assert-Equal 'nekolib' $verification.ProfileId 'Profile ID mismatch.'
    Assert-Equal '4' $verification.ProfileRevision 'Profile revision mismatch.'
    Assert-Equal 2 $verification.AgentProfileCount 'Agent profile count mismatch.'
    Assert-Equal 7 $verification.SkillCount 'Logical skill count mismatch.'
    Assert-Equal 8 $verification.AdapterCount 'Adapter count mismatch.'

    $whatIfRoot = Join-Path $resolvedTestRoot 'what-if'
    $whatIfInstall = Install-VoidAgentProfileAdapter `
        -ProfilePath $profilePath `
        -Adapter codex `
        -DestinationRoot $whatIfRoot `
        -WhatIf
    Assert-Equal 'would_install' $whatIfInstall.status 'WhatIf installation status mismatch.'
    Assert-True (-not (Test-Path -LiteralPath $whatIfRoot)) 'WhatIf installation changed the destination.'

    $codexRoot = Join-Path $resolvedTestRoot 'codex'
    $codexInstall = Install-VoidAgentProfileAdapter `
        -ProfilePath $profilePath `
        -Adapter codex `
        -DestinationRoot $codexRoot
    Assert-Equal 'installed' $codexInstall.status 'Codex installation failed.'
    Assert-Equal 8 $codexInstall.installedSkillCount 'Codex installed skill count mismatch.'
    Assert-Equal 8 @(Get-ChildItem -Directory -LiteralPath $codexRoot).Count 'Codex destination count mismatch.'
    Assert-True (Test-Path -LiteralPath (Join-Path $codexRoot 'project-binding\scripts\VoidAgent.Binding.psm1')) 'Installed binder module is missing.'
    Assert-True (Test-Path -LiteralPath (Join-Path $codexRoot 'nekolib-navigation\SKILL.md')) 'Installed Navigation skill is missing.'

    $claudeRoot = Join-Path $resolvedTestRoot 'claude'
    $claudeInstall = Install-VoidAgentProfileAdapter `
        -ProfilePath $profilePath `
        -Adapter claude `
        -DestinationRoot $claudeRoot
    Assert-Equal 'installed' $claudeInstall.status 'Claude installation failed.'
    Assert-Equal 2 $claudeInstall.installedSkillCount 'Claude installed skill count mismatch.'
    Assert-Equal 2 @(Get-ChildItem -Directory -LiteralPath $claudeRoot).Count 'Claude destination count mismatch.'

    $overwriteBlocked = $false
    try {
        Install-VoidAgentProfileAdapter `
            -ProfilePath $profilePath `
            -Adapter codex `
            -DestinationRoot $codexRoot | Out-Null
    }
    catch {
        $overwriteBlocked = $true
    }
    Assert-True $overwriteBlocked 'Adapter installation must not overwrite existing skills.'

    if ($RepositoryPath) {
        $installedResolver = Join-Path $codexRoot 'project-binding\scripts\resolve-project-binding.ps1'
        $output = @(& $installedResolver -RepositoryPath $RepositoryPath)
        if ($LASTEXITCODE -ne 0) {
            throw "Installed binder failed with exit code '$LASTEXITCODE'."
        }
        $resolved = ($output -join [Environment]::NewLine) | ConvertFrom-Json
        Assert-Equal 'bound' $resolved.status 'Installed binder did not resolve the supplied repository.'
        Assert-Equal 'nekolib' $resolved.profileId 'Installed binder returned the wrong profile.'
        Assert-Equal '4' $resolved.profileRevision 'Installed binder returned the wrong revision.'
    }

    Write-Output "PASS: $script:assertions adapter assertions"
}
finally {
    if (Test-Path -LiteralPath $resolvedTestRoot) {
        Remove-Item -LiteralPath $resolvedTestRoot -Recurse -Force
    }
}
