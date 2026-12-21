$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$source = Split-Path -Parent $PSScriptRoot
$script:assertions = 0

function Assert-True([bool]$Condition, [string]$Message) {
    $script:assertions++
    if (-not $Condition) { throw $Message }
}

function Invoke-Activation([string[]]$Arguments, [int]$ExpectedExit = 0) {
    $output = @(& pwsh -NoProfile -NonInteractive -File $activate @Arguments)
    Assert-True ($LASTEXITCODE -eq $ExpectedExit) "Unexpected activation exit: $($output -join ' ')"
    ($output | Where-Object { $_ -notlike 'What if:*' }) -join "`n" | ConvertFrom-Json
}

$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$fixture = [IO.Path]::GetFullPath((Join-Path $temp ('VAW-governance-tests-' + [guid]::NewGuid().ToString('N'))))
if (-not $fixture.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Unsafe governance fixture path.'
}
New-Item -ItemType Directory -Path $fixture | Out-Null

$settings = $env:VAW_SETUP_SETTINGS_DIR
try {
    $env:VAW_SETUP_SETTINGS_DIR = Join-Path $fixture 'settings'
    $infrastructure = Join-Path $fixture 'VAW'
    New-Item -ItemType Directory -Path (Join-Path $infrastructure 'scripts') | Out-Null
    Copy-Item -LiteralPath @((Join-Path $source 'Activate.ps1'),(Join-Path $source 'vaw.ps1')) -Destination $infrastructure
    Copy-Item -LiteralPath (Join-Path $source 'src') -Destination (Join-Path $infrastructure 'src') -Recurse
    # Registration materializes a private profile from the built-in template.
    Copy-Item -LiteralPath (Join-Path $source 'profiles/managed-project') -Destination (Join-Path $infrastructure 'profiles/managed-project') -Recurse
    Copy-Item -LiteralPath (Join-Path $source 'scripts/activation.ps1') -Destination (Join-Path $infrastructure 'scripts')
    $activate = Join-Path $infrastructure 'Activate.ps1'

    $workspace = Join-Path $fixture 'Workspace One'
    $otherWorkspace = Join-Path $fixture 'Workspace Two'
    $projectOne = Join-Path $workspace 'Project One'
    $projectTwo = Join-Path $workspace 'Project Two'
    $projectGovernance = Join-Path $projectOne '.governance'
    $workspaceGovernance = Join-Path $workspace '.governance'
    $originalPolicy = Join-Path $projectGovernance 'POLICY.md'
    New-Item -ItemType Directory -Path $projectGovernance, $projectTwo, $otherWorkspace | Out-Null
    Set-Content -LiteralPath $originalPolicy -Value 'Project-owned policy'
    $policyHash = (Get-FileHash -LiteralPath $originalPolicy).Hash
    foreach ($repository in @($projectOne, $projectTwo)) {
        & git -C $repository init --quiet
        if ($LASTEXITCODE -ne 0) { throw 'The fixture repository could not be initialized.' }
    }

    $project = Invoke-Activation @('-Type', 'Project', '-Root', $projectOne, '-RegisterOnly')
    Assert-True ($project.status -ceq 'ready' -and $project.governancePath -ceq $projectGovernance -and
        (Get-FileHash -LiteralPath $originalPolicy).Hash -ceq $policyHash) 'Project activation must keep existing governance.'
    Assert-True ($project.activation.id -ceq 'project-one' -and $project.resolution.status -ceq 'resolved' -and
        $project.resolution.root -ceq $projectOne) 'Project activation must derive the folder ID and run the VAW resolver.'
    $locator = Get-Content -LiteralPath (Join-Path $projectGovernance 'profile.json') -Raw | ConvertFrom-Json
    $profile = Get-Content -LiteralPath (Join-Path $infrastructure 'profiles/project-one/profile.json') -Raw | ConvertFrom-Json
    Assert-True ($locator.id -ceq 'project-one' -and $locator.infrastructureRoot -eq $infrastructure -and
        $locator.profileId -ceq $profile.id -and $profile.id -ceq 'project-one') 'Project identity did not resolve to its own VAW profile.'

    $lookUp = Invoke-Activation @('-Type', 'Workspace', '-Root', $workspace, '-ResolveOnly')
    Assert-True ($lookUp.status -ceq 'resolved' -and -not $lookUp.governanceExists -and
        -not (Test-Path -LiteralPath $workspaceGovernance)) 'Resolution must leave a missing governance directory untouched.'
    $preview = Invoke-Activation @('-Type', 'Workspace', '-Root', $workspace, '-WhatIf')
    Assert-True ($preview.status -ceq 'would_initialize' -and -not (Test-Path -LiteralPath $workspaceGovernance)) 'WhatIf must leave the workspace untouched.'

    $created = Invoke-Activation @('-Type', 'Workspace', '-Root', $workspace)
    Assert-True ($created.status -ceq 'initialized' -and $created.governancePath -ceq $workspaceGovernance -and
        (Test-Path -LiteralPath $workspaceGovernance -PathType Container)) 'Workspace governance must sit beside the member repositories.'
    Assert-True ($created.activation.id -ceq 'workspace-one' -and $created.resolution.status -ceq 'resolved') 'Workspace registration did not resolve its default ID.'
    Assert-True ($created.members.Count -eq 2 -and $created.members[0].authorityOrder[0] -ceq $projectGovernance -and
        $created.members[0].authorityOrder[1] -ceq $workspaceGovernance) 'The member governance path must precede the workspace governance path.'
    $missingMemberPath = Join-Path $projectTwo '.governance'
    Assert-True ($created.members[1].governancePath -ceq $missingMemberPath -and -not $created.members[1].governanceExists -and
        -not (Test-Path -LiteralPath $missingMemberPath)) 'Workspace setup must leave an uninitialized project directory untouched.'

    & git -C $workspaceGovernance init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'The fixture governance repository could not be initialized.' }
    $again = Invoke-Activation @('-Type', 'Workspace', '-Root', $workspace)
    Assert-True ($again.status -ceq 'ready' -and $again.members.Count -eq 2) 'The governance repository must not become a workspace member.'
    $other = Invoke-Activation @('-Type', 'Workspace', '-Root', $otherWorkspace)
    Assert-True ($other.governancePath -ceq (Join-Path $otherWorkspace '.governance')) 'Sibling workspaces must have separate governance directories.'

    $initializedProject = Invoke-Activation @('-Type', 'Project', '-Root', $projectTwo, '-RegisterOnly')
    Assert-True ($initializedProject.status -ceq 'initialized' -and (Test-Path -LiteralPath $missingMemberPath -PathType Container)) 'Project activation must initialize its own governance directory.'

    $subfolder = Join-Path $projectTwo 'Subfolder'
    New-Item -ItemType Directory -Path $subfolder | Out-Null
    $wrongRoot = Invoke-Activation @('-Type', 'Project', '-Root', $subfolder) 1
    Assert-True ($wrongRoot.message -like '*must be the Git repository root*' -and
        -not (Test-Path -LiteralPath (Join-Path $subfolder '.governance'))) 'A project subfolder must not acquire a separate governance directory.'
    $wrongType = Invoke-Activation @('-Type', 'Workspace', '-Root', $projectTwo) 1
    Assert-True ($wrongType.message -like '*is itself a Git repository*') 'Workspace setup must reject a Git project root.'

    Write-Output "PASS: $script:assertions governance layout assertions"
}
finally {
    $env:VAW_SETUP_SETTINGS_DIR = $settings
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
