[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$WorkplacePath,

    [Parameter(Mandatory = $true)]
    [string]$WorkplaceId,

    [Parameter(Mandatory = $true)]
    [string]$WorkplaceRevision,

    # codex, claude, or both; "codex,claude" also works from pwsh -File.
    [Parameter(Mandatory = $true)]
    [string[]]$Adapter,

    # Where each package goes: {repository} is the member's repository root,
    # {profile} its profile ID, and {agent} the adapter. Every result must differ.
    [Parameter(Mandatory = $true)]
    [string]$DestinationTemplate,

    [string]$BindingsPath,

    [string]$ProfilesPath,

    [string]$WorkplacesPath,

    # Replaces a package that differs from the one this run would install.
    [switch]$Replace,

    [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
)

# Registers every member of a workplace, installs one package per member and agent,
# then resolves the folder with those packages. It never passes -Force: a registration
# that needs it stops here for the owner.
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$dryRun = [bool]$WhatIfPreference
$packages = [Collections.Generic.List[object]]::new()

function Write-Result {
    param([System.Collections.IDictionary]$Result, [int]$ExitCode)
    $Result.packages = @($packages)
    [pscustomobject]$Result | ConvertTo-Json -Depth 10
    exit $ExitCode
}

try {
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'runtime') -PathType Container) {
        throw 'bind-workplace.ps1 runs from a VAW source checkout, not from an installed package.'
    }
    $agents = @($Adapter | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Sort-Object -Unique)
    foreach ($agent in $agents) {
        if ($agent -cnotin @('codex', 'claude')) { throw "Unknown adapter '$agent'. Use codex, claude, or both." }
    }
    if ($agents.Count -eq 0) { throw 'Name at least one adapter.' }
    Import-Module (Join-Path $root 'src/VoidAgent.Binding/VoidAgent.Binding.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Adapters/VoidAgent.Adapters.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
    Import-Module (Join-Path $root 'src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1') -Force

    if (-not $BindingsPath) { $BindingsPath = Get-VoidAgentDefaultBindingsPath }
    $BindingsPath = [IO.Path]::GetFullPath($BindingsPath)
    $common = @{ BindingsPath = $BindingsPath }
    if ($ProfilesPath) { $common.ProfilesPath = $ProfilesPath }
    $locations = @{}
    if ($WorkplacesPath) { $locations.WorkplacesPath = $WorkplacesPath }

    $registration = Register-VoidAgentWorkplaceBinding -WorkplacePath $WorkplacePath -WorkplaceId $WorkplaceId `
        -WorkplaceRevision $WorkplaceRevision -CompatibilityScope $CompatibilityScope @common @locations -WhatIf:$dryRun
    if ($registration.status -ceq 'workplace_misaligned') {
        Write-Result ([ordered]@{
            status = 'workplace_misaligned'
            stage = 'registration'
            findings = @($registration.findings)
            members = @($registration.members)
        }) 9
    }

    # Every destination is computed and checked before anything is installed.
    $plan = [Collections.Generic.List[object]]::new()
    foreach ($member in @($registration.members)) {
        foreach ($agent in $agents) {
            $destination = $DestinationTemplate.Replace('{repository}', [string]$member.repositoryRoot).
                Replace('{profile}', [string]$member.profileId).Replace('{agent}', $agent)
            $plan.Add([pscustomobject]@{
                ProfileId = [string]$member.profileId; ProfilePath = [string]$member.profilePath
                Agent = $agent; Destination = [IO.Path]::GetFullPath($destination)
            })
        }
    }
    $duplicates = @($plan | Group-Object { $_.Destination.ToLowerInvariant() } | Where-Object { $_.Count -gt 1 })
    if ($duplicates.Count -gt 0) {
        throw "Destination '$($duplicates[0].Group[0].Destination)' would hold more than one package. Use {repository}, {profile}, or {agent} in -DestinationTemplate."
    }

    $platformVersion = [string](Read-VoidAgentJsonFile -Path (Join-Path $root 'version.json')).Value.version
    foreach ($entry in $plan) {
        $manifestPath = Join-Path $entry.Destination 'void-package.json'
        $commandRoot = Join-Path $entry.Destination 'project-binding'
        $activationContractPath = Join-Path $commandRoot 'activation.md'
        if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
            $existing = (Read-VoidAgentJsonFile -Path $manifestPath).Value
            $profileRevision = [string](Read-VoidAgentJsonFile -Path $entry.ProfilePath).Value.revision
            $same = [string]$existing.agentId -ceq $entry.Agent -and [string]$existing.profileId -ceq $entry.ProfileId -and
                [string]$existing.profileRevision -ceq $profileRevision -and [string]$existing.platformVersion -ceq $platformVersion -and
                $existing.PSObject.Properties.Name -contains 'workplace' -and
                [string]$existing.workplace.id -ceq $WorkplaceId -and [string]$existing.workplace.revision -ceq $WorkplaceRevision
            if ($same) {
                $runtimePath = Join-Path $commandRoot 'runtime.json'
                $runtime = if (Test-Path -LiteralPath $runtimePath -PathType Leaf) {
                    (Read-VoidAgentJsonFile -Path $runtimePath).Value
                }
                if ($runtime.sourceRoot -ceq $root -and $runtime.commandRoot -ceq $commandRoot -and
                    $runtime.bindingsPath -ceq $BindingsPath -and (Test-Path -LiteralPath $activationContractPath -PathType Leaf)) {
                    $packages.Add([ordered]@{ profileId = $entry.ProfileId; agent = $entry.Agent; destination = $entry.Destination;
                        status = 'already_installed'; commandRoot = $commandRoot; activationContractPath = $activationContractPath })
                    continue
                }
            }
            if (-not $Replace) {
                throw "'$($entry.Destination)' holds a different package. Pass -Replace to replace it."
            }
        }
        $install = Install-VoidAgentProfileAdapter -ProfilePath $entry.ProfilePath -Adapter $entry.Agent `
            -DestinationRoot $entry.Destination -BindingsPath $BindingsPath -WorkplaceId $WorkplaceId @locations `
            -Replace:(Test-Path -LiteralPath $manifestPath -PathType Leaf) -WhatIf:$dryRun
        $packages.Add([ordered]@{ profileId = $entry.ProfileId; agent = $entry.Agent; destination = $entry.Destination;
            status = [string]$install.status; commandRoot = $commandRoot; activationContractPath = $activationContractPath })
    }

    if ($dryRun) {
        Write-Result ([ordered]@{ status = 'would_bind'; registration = [string]$registration.status }) 0
    }
    $resolution = Resolve-VoidAgentWorkplaceBinding -WorkplacePath $WorkplacePath -CompatibilityScope $CompatibilityScope `
        -PackageRoot @($plan | ForEach-Object { $_.Destination }) @common @locations
    $bound = $resolution.status -ceq 'workplace_bound' -or $resolution.status -ceq 'workplace_bound_scoped'
    Write-Result ([ordered]@{
        status = $(if ($bound) { 'bound' } else { [string]$resolution.status })
        registration = [string]$registration.status
        resolution = [string]$resolution.status
        findings = @(if ($resolution.PSObject.Properties.Name -contains 'findings') { $resolution.findings })
    }) $(if ($bound) { 0 } elseif ($resolution.status -ceq 'workplace_misaligned') { 9 } else { 1 })
}
catch {
    Write-Result ([ordered]@{ status = 'error'; message = $_.Exception.Message }) 1
}
