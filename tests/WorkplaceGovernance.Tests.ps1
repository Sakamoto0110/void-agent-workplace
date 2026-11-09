#requires -Version 7.5
[CmdletBinding()]
param([string]$Fixture)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))

function Write-Json($Value, [string]$Path) {
    [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 20))
}
function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

if ($Fixture) {
    $runtime = Join-Path $Fixture 'installed/project-binding/scripts/runtime'
    Import-Module (Join-Path $runtime 'src/VoidAgent.Controller/VoidAgent.Controller.psm1')
    $folder = Join-Path $Fixture 'members'
    $policyPath = Join-Path $Fixture 'policy.json'
    $policy = @{
        schemaVersion = 1; controllerId = 'hierarchy'; agentId = 'synthetic'
        limits = @{ maxRequests = 30; maxCorrections = 5; maxSeconds = 60; maxOperationSeconds = 10; maxResourceChars = 128 }
        workplace = @{
            path = $folder; bindingsPath = (Join-Path $Fixture 'registry/bindings.json')
            projects = @(@{ profileId = 'alpha'; routeIds = @('repository', 'build') },
                @{ profileId = 'beta'; routeIds = @('repository') })
        }
        resources = @()
        operations = @(@{
            id = 'finish'; description = 'Finish the synthetic session.'; handlerPath = 'finish.ps1'; requires = @()
            inputSchema = @{ type = 'object'; properties = @{}; required = @(); additionalProperties = $false }
        })
        completionOperation = 'finish'; context = @{}
    }
    [IO.File]::WriteAllText((Join-Path $Fixture 'finish.ps1'), @'
param([string]$InputPath, [string]$OutputPath)
Set-Content -LiteralPath $OutputPath -Value '{"done":true}'
'@)
    function Start-TestController([string]$Name) {
        Write-Json $policy $policyPath
        New-VoidAgentController -PolicyPath $policyPath -EvidenceDirectory (Join-Path $Fixture $Name)
    }
    function Assert-Rejected([string]$Name, [string]$Pattern) {
        $reason = ''
        try { Start-TestController $Name | Out-Null } catch { $reason = $_.Exception.Message }
        Assert-True ($reason -like $Pattern) "Expected '$Pattern', got '$reason'."
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $Fixture $Name))) 'Invalid policy created a session.'
    }

    $id = Start-TestController 'ready'
    try {
        $status = Invoke-VoidAgentController $id controller_status @{}
        $first = @($status.nextActions)
        Assert-True ($first.Count -eq 1 -and $first[0].authority.level -ceq 'workplace') 'Workspace authority must be first.'
        $blocked = Invoke-VoidAgentController $id finish @{}
        Assert-True ($blocked.code -ceq 'prerequisite_missing') 'An operation bypassed the hierarchy.'
        $blocked = Invoke-VoidAgentController $id controller_read @{ resourceId = 'vaw_governance_1'; offset = 0 }
        Assert-True ($blocked.code -ceq 'prerequisite_missing') 'A project read bypassed workspace authority.'
        $read = Invoke-VoidAgentController $id controller_read $first[0].arguments
        Assert-True ($read.data.complete -and $read.data.content -ceq 'Shared policy') 'Workspace authority was not delivered.'
        $local = @($read.nextActions)
        Assert-True ($local.Count -eq 3 -and @($local | Where-Object { $_.authority.level -cne 'project' }).Count -eq 0) 'Selected project resources were not exposed.'
        Assert-True (@($local | Where-Object { $_.authority.owner -ceq 'beta' }).Count -eq 1) 'The other member lost its own policy.'
        Assert-True (@($local | Where-Object { 'route:build' -cin $_.authority.origins }).Count -eq 1) 'Selected route authority is missing.'
        $blocked = Invoke-VoidAgentController $id finish @{}
        Assert-True ($blocked.code -ceq 'prerequisite_missing') 'Workspace authority alone admitted an operation.'
        foreach ($action in $local) {
            $read = Invoke-VoidAgentController $id controller_read $action.arguments
            Assert-True ($read.data.complete) 'Project authority was not delivered.'
        }
        $done = Invoke-VoidAgentController $id finish @{}
        Assert-True ($done.status -ceq 'completed' -and $done.data.done) "Governed operation failed: $($done.message)"
    }
    finally { Close-VoidAgentController $id }
    $initial = Get-Content -LiteralPath (Join-Path $Fixture 'ready/events.jsonl') -TotalCount 1 | ConvertFrom-Json
    Assert-True ($initial.workplaceGovernance.workplaceId -ceq 'hierarchy' -and
        @($initial.workplaceGovernance.authority).Count -eq 4) 'Evidence did not record both authority levels.'

    $policy.operations[0].id = 'publish'
    $policy.completionOperation = 'publish'
    Assert-Rejected 'blocked-operation' '*blocks controller operation*publish*'
    $policy.operations[0].id = 'finish'
    $policy.completionOperation = 'finish'
    $projects = $policy.workplace.projects
    $policy.workplace.projects = @($projects[0], $projects[0])
    Assert-Rejected 'duplicate-project' '*repeats project*alpha*'
    $policy.workplace.projects = @(@{ profileId = 'outsider'; routeIds = @() })
    Assert-Rejected 'unknown-project' '*outsider*not a member*'
    $policy.workplace.projects = @(@{ profileId = 'alpha'; routeIds = @('missing') })
    Assert-Rejected 'unknown-route' '*alpha*Unknown route ID*missing*'
    $policy.workplace.projects = @(@{ profileId = 'alpha'; routeIds = @() })
    Assert-Rejected 'unchecked-route' '*alpha*Missing: ABSENT.md*'
    $policy.workplace.projects = @()
    $id = Start-TestController 'workspace-only'
    try {
        $status = Invoke-VoidAgentController $id controller_status @{}
        $first = @($status.nextActions)
        Assert-True ($first.Count -eq 1 -and $first[0].authority.level -ceq 'workplace') 'Workspace-only session did not gate the operation.'
        $read = Invoke-VoidAgentController $id controller_read $first[0].arguments
        Assert-True ($read.data.complete -and $read.nextActions[0].operation -ceq 'finish') 'Workspace-only session required project authority.'
    }
    finally { Close-VoidAgentController $id }
    $policy.workplace.projects = $projects

    $id = Start-TestController 'project-drift'
    try {
        $projectPolicy = Join-Path $folder 'beta/PROJECT.md'
        $original = [IO.File]::ReadAllBytes($projectPolicy)
        try {
            [IO.File]::WriteAllText($projectPolicy, 'Changed project authority')
            $reply = Invoke-VoidAgentController $id finish @{}
            Assert-True ($reply.code -ceq 'input_changed') 'A change to project authority did not stop the session.'
        }
        finally { [IO.File]::WriteAllBytes($projectPolicy, $original) }
    }
    finally { Close-VoidAgentController $id }
    $id = Start-TestController 'drift'
    try {
        $authorityPath = Join-Path $folder 'WORKSPACE.md'
        [IO.File]::WriteAllText($authorityPath, 'Changed policy')
        $reply = Invoke-VoidAgentController $id finish @{}
        Assert-True ($reply.code -ceq 'input_changed') 'A change to workspace authority did not stop the session.'
    }
    finally { Close-VoidAgentController $id }
    return
}

Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1')
Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
$Fixture = Join-Path $temp ('VAW-governance-tests-' + [Guid]::NewGuid().ToString('N'))
$profiles = Join-Path $Fixture 'profiles'
$workplaces = Join-Path $Fixture 'workplaces'
$folder = Join-Path $Fixture 'members'
$definitionDir = Join-Path $workplaces 'hierarchy'
$registry = Join-Path $Fixture 'registry'
New-Item -ItemType Directory -Path $profiles, $definitionDir, $folder, $registry -Force | Out-Null
try {
    foreach ($id in @('alpha', 'beta')) {
        $profileDir = Join-Path $profiles $id
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/synthetic-profile/profiles/sample') -Destination $profileDir -Recurse
        $profilePath = Join-Path $profileDir 'profile.json'
        $profile = Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json
        $profile.id = $id
        $profile.acceptedRemoteIdentities = @("remote:example.test/acme/$id")
        $profile.authority = @{ policy = 'PROJECT.md' }
        $profile.routes += @(
            @{ id = 'build'; match = @('build/**'); authority = @('BUILD.md') },
            @{ id = 'optional'; match = @('optional/**'); authority = @('ABSENT.md') }
        )
        Write-Json $profile $profilePath
        foreach ($name in @('composition.json', 'adapter-registry.json')) {
            $path = Join-Path $profileDir $name
            $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            $record.profileId = $id
            Write-Json $record $path
        }
        $repository = Join-Path $folder $id
        New-Item -ItemType Directory -Path $repository | Out-Null
        git -C $repository init --quiet --initial-branch=main
        if ($LASTEXITCODE -ne 0) { throw 'Fixture git init failed.' }
        git -C $repository remote add origin "git@example.test:acme/$id.git"
        if ($LASTEXITCODE -ne 0) { throw 'Fixture remote failed.' }
        [IO.File]::WriteAllText((Join-Path $repository 'PROJECT.md'), "Local policy for $id")
        [IO.File]::WriteAllText((Join-Path $repository 'BUILD.md'), "Build policy for $id")
    }
    $definitionPath = Join-Path $definitionDir 'workplace.json'
    $definition = @{
        schemaVersion = 1; id = 'hierarchy'; revision = '1'; displayName = 'Synthetic hierarchy'
        platformVersion = (Get-Content -LiteralPath (Join-Path $root 'version.json') -Raw | ConvertFrom-Json).version
        profileRevision = '1'
        members = @(@{ profileId = 'alpha'; remoteName = 'origin' }, @{ profileId = 'beta'; remoteName = 'origin' })
        governance = @{ authority = @{ policy = 'WORKSPACE.md' }; blockedOperations = @('publish') }
    }
    $binding = @{
        WorkplacePath = $folder; BindingsPath = (Join-Path $registry 'bindings.json')
        ProfilesPath = $profiles; WorkplacesPath = $workplaces; CompatibilityScope = 'Common'
    }
    Write-Json $definition $definitionPath
    $result = Register-VoidAgentWorkplaceBinding @binding -WorkplaceId hierarchy -WorkplaceRevision 1
    Assert-True ($result.status -ceq 'workplace_misaligned' -and 'workspace_authority_invalid' -cin $result.findings.code) 'Missing workspace authority did not block registration.'
    Assert-True (-not (Test-Path -LiteralPath $binding.BindingsPath)) 'Invalid governance wrote project bindings.'
    $definition.governance.authority.policy = 'alpha/PROJECT.md'
    Write-Json $definition $definitionPath
    $result = Register-VoidAgentWorkplaceBinding @binding -WorkplaceId hierarchy -WorkplaceRevision 1
    Assert-True ($result.status -ceq 'workplace_misaligned' -and 'workspace_authority_invalid' -cin $result.findings.code) 'Member authority was accepted as workspace authority.'
    $definition.governance.authority.policy = 'WORKSPACE.md'
    Write-Json $definition $definitionPath
    [IO.File]::WriteAllText((Join-Path $folder 'WORKSPACE.md'), 'Shared policy')
    $result = Register-VoidAgentWorkplaceBinding @binding -WorkplaceId hierarchy -WorkplaceRevision 1
    Assert-True ($result.status -ceq 'registered') 'Governed workplace did not register.'
    $result = Resolve-VoidAgentWorkplaceBinding @binding
    Assert-True ($result.status -ceq 'workplace_bound_scoped' -and $result.governance.authority[0].relativePath -ceq 'WORKSPACE.md') 'Binding did not resolve shared authority.'
    $installed = Join-Path $Fixture 'installed'
    Install-VoidAgentProfileAdapter -ProfilePath (Join-Path $profiles 'alpha/profile.json') -Adapter codex `
        -DestinationRoot $installed -WorkplaceId hierarchy -WorkplacesPath $workplaces | Out-Null
    & pwsh -NoProfile -NonInteractive -File $PSCommandPath -Fixture $Fixture
    if ($LASTEXITCODE -ne 0) { throw 'Installed controller governance tests failed.' }
    'Workplace governance tests passed.'
}
finally {
    $full = [IO.Path]::GetFullPath($Fixture)
    if ($full.StartsWith($temp + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -and
        [IO.Path]::GetFileName($full).StartsWith('VAW-governance-tests-', [StringComparison]::Ordinal)) {
        Remove-Item -LiteralPath $full -Recurse -Force
    }
}
