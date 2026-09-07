param(
    [Parameter(Mandatory = $true)]
    [string]$RepositoryPath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:assertions = 0

function Assert-True {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Condition,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:assertions++
    if (-not $Condition) {
        throw $Message
    }
}

$repositoryRoot = [IO.Path]::GetFullPath($RepositoryPath)
$profileRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\profiles\nekolib'))

$insideWorkTree = (& git -C $repositoryRoot rev-parse --is-inside-work-tree 2>$null) -eq 'true'
Assert-True $insideWorkTree 'RepositoryPath must identify a Git working tree.'

$versionablePaths = @(
    git -C $repositoryRoot ls-files --cached --others --exclude-standard |
        ForEach-Object { ([string]$_).Replace('\', '/') } |
        Where-Object { Test-Path -LiteralPath (Join-Path $repositoryRoot $_) -PathType Leaf }
)

$forbiddenFiles = @(
    'AGENTS.md',
    'CLAUDE.md',
    'src/Data/CLAUDE.md',
    'src/Navigation/CLAUDE.md',
    'docs/governance/agent-documentation-contract.md',
    'docs/schemas/agent-skill-registry.json',
    'eng/verify-skills.ps1'
)

foreach ($path in $forbiddenFiles) {
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $repositoryRoot $path))) "Agent-owned file remains in NekoLib: $path"
    Assert-True ($path -cnotin $versionablePaths) "Agent-owned path remains versionable in NekoLib: $path"
}

foreach ($prefix in @('.agents/', '.claude/skills/')) {
    $matches = @($versionablePaths | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) })
    Assert-True ($matches.Count -eq 0) "Agent-owned paths remain under '$prefix': $($matches -join ', ')"
}

$developmentGuide = 'docs/development.md'
Assert-True (Test-Path -LiteralPath (Join-Path $repositoryRoot $developmentGuide) -PathType Leaf) 'The project-owned development guide is missing.'
Assert-True ($developmentGuide -cin $versionablePaths) 'The project-owned development guide is ignored or otherwise not versionable.'

$activeProjectFiles = @(
    '.gitignore',
    'README.md',
    'docs/README.md',
    'docs/repository-layout.md',
    'docs/governance/documentation-policy.md',
    'docs/schemas/README.md',
    'docs/schemas/documentation-schema.json',
    'docs/templates/work-campaign.example.json',
    'eng/verify-docs.ps1'
)
$forbiddenReferences = @(
    'AGENTS.md',
    'CLAUDE.md',
    '.agents/',
    '.claude/skills/',
    'agent-documentation-contract',
    'agent-skill-registry',
    'verify-skills'
)

foreach ($relativePath in $activeProjectFiles) {
    $fullPath = Join-Path $repositoryRoot $relativePath
    Assert-True (Test-Path -LiteralPath $fullPath -PathType Leaf) "Active project file is missing: $relativePath"
    $text = [IO.File]::ReadAllText($fullPath)
    foreach ($token in $forbiddenReferences) {
        Assert-True (-not $text.Contains($token)) "Active project file '$relativePath' still references '$token'."
    }
}

$adapterFiles = @(Get-ChildItem -LiteralPath (Join-Path $profileRoot 'adapters') -File -Recurse)
Assert-True ($adapterFiles.Count -gt 0) 'No external NekoLib adapter files were found.'
foreach ($file in $adapterFiles) {
    $text = [IO.File]::ReadAllText($file.FullName)
    foreach ($token in $forbiddenReferences) {
        Assert-True (-not $text.Contains($token)) "External adapter '$($file.FullName)' still references removed project infrastructure '$token'."
    }
}

Write-Output "PASS: $script:assertions NekoLib decoupling assertions"
