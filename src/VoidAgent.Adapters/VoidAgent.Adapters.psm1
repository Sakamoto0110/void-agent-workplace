Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
$validationModule = Join-Path $PSScriptRoot '..\VoidAgent.Validation\VoidAgent.Validation.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force
Import-Module $validationModule -Force

function Read-VoidAgentAdapterPlan {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath,

        [Parameter(Mandatory = $true)]
        [string]$Adapter,

        [Parameter(Mandatory = $true)]
        [string]$InfrastructureRoot
    )

    $root = [IO.Path]::GetFullPath($InfrastructureRoot)
    $resolvedProfilePath = [IO.Path]::GetFullPath($ProfilePath)
    if (-not (Test-Path -LiteralPath $resolvedProfilePath -PathType Leaf)) {
        throw "Project profile was not found at '$resolvedProfilePath'."
    }
    $profileRoot = Split-Path -Parent $resolvedProfilePath
    $profilesRoot = Split-Path -Parent $profileRoot
    $profileDirectoryName = Split-Path -Leaf $profileRoot

    $verification = Test-VoidAgentPlatform `
        -InfrastructureRoot $root `
        -ProfilesPath $profilesRoot `
        -ProfileIds @($profileDirectoryName) `
        -AgentIds @('codex', 'claude')
    if (-not $verification.Valid) {
        throw "Platform validation failed: $($verification.Errors -join ' | ')"
    }

    $profile = (Read-VoidAgentJsonFile -Path $resolvedProfilePath).Value
    if ([string]$profile.id -cne $profileDirectoryName) {
        throw "Profile directory '$profileDirectoryName' does not match profile ID '$($profile.id)'."
    }
    $compositionPath = Resolve-VoidAgentContainedPath -Root $profileRoot `
        -RelativePath ([string]$profile.composition)
    $profileRegistryPath = Resolve-VoidAgentContainedPath -Root $profileRoot `
        -RelativePath ([string]$profile.adapterRegistry)
    $composition = (Read-VoidAgentJsonFile -Path $compositionPath).Value
    $profileRegistry = (Read-VoidAgentJsonFile -Path $profileRegistryPath).Value

    $manifestPath = Join-Path $root "adapters\$Adapter\manifest.json"
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Agent adapter '$Adapter' is not available."
    }
    $agentManifest = (Read-VoidAgentJsonFile -Path $manifestPath).Value
    $agentRoot = Split-Path -Parent $manifestPath
    $selectionKeys = @{}
    foreach ($selection in @($composition.capabilities)) {
        $selectionKeys[[string]$selection.id] = [string]$selection.version
    }

    $globalSkills = @()
    foreach ($skill in @($agentManifest.skills)) {
        $coversOnlySelectedCapabilities = $true
        foreach ($capability in @($skill.capabilities)) {
            $id = [string]$capability.id
            if (-not $selectionKeys.ContainsKey($id) -or
                [string]$selectionKeys[$id] -cne [string]$capability.version) {
                $coversOnlySelectedCapabilities = $false
                break
            }
        }
        if ($coversOnlySelectedCapabilities) {
            $globalSkills += [pscustomobject]@{
                Name = [string]$skill.declaredName
                SourcePath = Resolve-VoidAgentContainedPath -Root $agentRoot `
                    -RelativePath ([string]$skill.path)
                Contracts = @($skill.readContracts) + @($skill.writeContracts)
            }
        }
    }
    foreach ($selection in @($composition.capabilities)) {
        $coverage = @($agentManifest.skills | Where-Object {
            $candidate = $_
            @($candidate.capabilities | Where-Object {
                [string]$_.id -ceq [string]$selection.id -and
                [string]$_.version -ceq [string]$selection.version
            }).Count -gt 0 -and
            @($candidate.capabilities | Where-Object {
                -not $selectionKeys.ContainsKey([string]$_.id) -or
                [string]$selectionKeys[[string]$_.id] -cne [string]$_.version
            }).Count -eq 0
        })
        if ($coverage.Count -ne 1) {
            throw "Adapter '$Adapter' does not materialize selected capability '$($selection.id)' exactly once."
        }
    }

    $profileSkills = @()
    foreach ($skill in @($profileRegistry.skills)) {
        $property = @($skill.adapters.PSObject.Properties | Where-Object { $_.Name -ceq $Adapter })
        if ($property.Count -eq 1) {
            $profileSkills += [pscustomobject]@{
                Name = [string]$property[0].Value.declaredName
                SourcePath = Resolve-VoidAgentContainedPath -Root $profileRoot `
                    -RelativePath ([string]$property[0].Value.path)
                Contracts = @($skill.readContracts) + @($skill.writeContracts)
            }
        }
    }

    $allSkills = @($globalSkills) + @($profileSkills)
    $names = @($allSkills | ForEach-Object { $_.Name })
    if (@($names | Sort-Object -Unique).Count -ne $names.Count) {
        throw "Adapter '$Adapter' package contains colliding skill names."
    }
    $contracts = @($allSkills | ForEach-Object { @($_.Contracts) } | Sort-Object -Unique)
    return [pscustomobject]@{
        InfrastructureRoot = $root
        ProfilePath = $resolvedProfilePath
        ProfileRoot = $profileRoot
        Profile = $profile
        Composition = $composition
        Adapter = $Adapter
        GlobalSkills = @($globalSkills)
        ProfileSkills = @($profileSkills)
        Skills = @($allSkills)
        Contracts = @($contracts)
        PlatformVersion = [string]$verification.PlatformVersion
    }
}

function Test-VoidAgentAdapterRegistry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath,

        [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..\..')
    )

    $resolvedProfilePath = [IO.Path]::GetFullPath($ProfilePath)
    $profileRoot = Split-Path -Parent $resolvedProfilePath
    $result = Test-VoidAgentPlatform `
        -InfrastructureRoot $InfrastructureRoot `
        -ProfilesPath (Split-Path -Parent $profileRoot) `
        -ProfileIds @((Split-Path -Leaf $profileRoot)) `
        -AgentIds @('codex', 'claude')
    $profile = if (Test-Path -LiteralPath $resolvedProfilePath -PathType Leaf) {
        (Read-VoidAgentJsonFile -Path $resolvedProfilePath).Value
    }
    else { $null }
    return [pscustomobject]@{
        Valid = [bool]$result.Valid
        Errors = @($result.Errors)
        ProfileId = if ($profile) { [string]$profile.id } else { $null }
        ProfileRevision = if ($profile) { [string]$profile.revision } else { $null }
        AgentCount = [int]$result.AgentCount
        GlobalSkillCount = [int]$result.GlobalSkillCount
        ProfileSkillCount = [int]$result.ProfileSkillCount
        CapabilityCount = [int]$result.CapabilityCount
        PlatformVersion = [string]$result.PlatformVersion
    }
}

function Install-VoidAgentProfileAdapter {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath,

        [Parameter(Mandatory = $true)]
        [ValidateSet('codex', 'claude')]
        [string]$Adapter,

        [Parameter(Mandatory = $true)]
        [string]$DestinationRoot,

        [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..\..')
    )

    $plan = Read-VoidAgentAdapterPlan `
        -ProfilePath $ProfilePath -Adapter $Adapter -InfrastructureRoot $InfrastructureRoot
    $resolvedDestination = [IO.Path]::GetFullPath($DestinationRoot)
    $packageManifestName = 'void-package.json'
    $targetNames = @($plan.Skills | ForEach-Object { $_.Name })
    foreach ($targetName in $targetNames) {
        $targetPath = Join-Path $resolvedDestination $targetName
        if (Test-Path -LiteralPath $targetPath) {
            throw "Refusing to overwrite existing adapter path '$targetPath'."
        }
    }
    $packageManifestPath = Join-Path $resolvedDestination $packageManifestName
    if (Test-Path -LiteralPath $packageManifestPath) {
        throw "Refusing to overwrite existing package manifest '$packageManifestPath'."
    }

    if (-not $PSCmdlet.ShouldProcess($resolvedDestination, "Install '$Adapter' capability package")) {
        return [pscustomobject]@{
            status = 'would_install'
            adapter = $Adapter
            destinationRoot = $resolvedDestination
            globalSkillCount = $plan.GlobalSkills.Count
            profileSkillCount = $plan.ProfileSkills.Count
            installedSkillCount = $plan.Skills.Count
        }
    }

    if (-not (Test-Path -LiteralPath $resolvedDestination -PathType Container)) {
        New-Item -ItemType Directory -Path $resolvedDestination -Force | Out-Null
    }
    $stageRoot = Join-Path $resolvedDestination ('.voidagent-install-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stageRoot | Out-Null
    $movedTargets = New-Object 'System.Collections.Generic.List[string]'
    try {
        foreach ($skill in $plan.Skills) {
            Copy-Item -LiteralPath $skill.SourcePath -Destination (Join-Path $stageRoot $skill.Name) -Recurse
        }

        $binder = Join-Path $stageRoot 'project-binding'
        if (-not (Test-Path -LiteralPath $binder -PathType Container)) {
            throw "Adapter '$Adapter' package does not contain project-binding."
        }
        $binderScripts = Join-Path $binder 'scripts'
        $runtimeRoot = Join-Path $binderScripts 'runtime'
        New-Item -ItemType Directory -Path $binderScripts -Force | Out-Null
        New-Item -ItemType Directory -Path $runtimeRoot -Force | Out-Null
        foreach ($directory in @('adapters', 'capabilities', 'contracts', 'schemas', 'src')) {
            Copy-Item -LiteralPath (Join-Path $plan.InfrastructureRoot $directory) `
                -Destination (Join-Path $runtimeRoot $directory) -Recurse
        }
        Copy-Item -LiteralPath (Join-Path $plan.InfrastructureRoot 'version.json') `
            -Destination (Join-Path $runtimeRoot 'version.json')
        $runtimeProfiles = Join-Path $runtimeRoot 'profiles'
        New-Item -ItemType Directory -Path $runtimeProfiles | Out-Null
        Copy-Item -LiteralPath $plan.ProfileRoot `
            -Destination (Join-Path $runtimeProfiles ([string]$plan.Profile.id)) -Recurse

        $sharedScripts = Join-Path $plan.InfrastructureRoot 'adapters\shared\project-binding\scripts'
        Copy-Item -Path (Join-Path $sharedScripts '*.ps1') -Destination $binderScripts
        Copy-Item -LiteralPath (Join-Path $plan.InfrastructureRoot 'src\VoidAgent.Binding\VoidAgent.Binding.psm1') `
            -Destination (Join-Path $binderScripts 'VoidAgent.Binding.psm1')
        foreach ($scriptName in @(
            'new-workflow-state.ps1',
            'move-workflow-state.ps1',
            'save-continuity-checkpoint.ps1',
            'test-continuity-checkpoint.ps1',
            'invoke-campaign.ps1',
            'evaluate-premise.ps1',
            'get-version.ps1',
            'update-version.ps1',
            'verify-platform.ps1'
            'read-record.ps1'
        )) {
            $scriptPath = Join-Path $plan.InfrastructureRoot "scripts\$scriptName"
            if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
                throw "Runtime script is missing: '$scriptPath'."
            }
            Copy-Item -LiteralPath $scriptPath -Destination (Join-Path $binderScripts $scriptName)
        }

        $runtime = [pscustomobject]@{
            schemaVersion = 1
            infrastructureRoot = 'scripts/runtime'
            profilesPath = 'scripts/runtime/profiles'
            profileId = [string]$plan.Profile.id
            profileRevision = [string]$plan.Profile.revision
            platformVersion = [string]$plan.PlatformVersion
        }
        Write-VoidAgentJsonFile -Path (Join-Path $binder 'runtime.json') -Value $runtime | Out-Null

        $packageManifest = [pscustomobject]@{
            schemaVersion = 1
            platformVersion = [string]$plan.PlatformVersion
            agentId = $Adapter
            profileId = [string]$plan.Profile.id
            profileRevision = [string]$plan.Profile.revision
            capabilities = @($plan.Composition.capabilities)
            skills = @($targetNames | Sort-Object)
            contracts = @($plan.Contracts | Sort-Object -Unique)
        }
        $stagedManifestPath = Join-Path $stageRoot $packageManifestName
        Write-VoidAgentJsonFile -Path $stagedManifestPath -Value $packageManifest | Out-Null
        Assert-VoidAgentJsonDocument -Path $stagedManifestPath `
            -SchemaPath (Join-Path $plan.InfrastructureRoot 'schemas\platform\package-manifest.schema.json') | Out-Null

        foreach ($targetName in $targetNames) {
            $targetPath = Join-Path $resolvedDestination $targetName
            Move-Item -LiteralPath (Join-Path $stageRoot $targetName) -Destination $targetPath
            $movedTargets.Add($targetPath)
        }
        Move-Item -LiteralPath $stagedManifestPath -Destination $packageManifestPath
        $movedTargets.Add($packageManifestPath)
    }
    catch {
        foreach ($movedTarget in @($movedTargets | Sort-Object -Descending)) {
            if (Test-Path -LiteralPath $movedTarget -PathType Container) {
                Remove-Item -LiteralPath $movedTarget -Recurse -Force
            }
            elseif (Test-Path -LiteralPath $movedTarget -PathType Leaf) {
                Remove-Item -LiteralPath $movedTarget -Force
            }
        }
        throw
    }
    finally {
        if (Test-Path -LiteralPath $stageRoot -PathType Container) {
            Remove-Item -LiteralPath $stageRoot -Recurse -Force
        }
    }

    return [pscustomobject]@{
        status = 'installed'
        adapter = $Adapter
        destinationRoot = $resolvedDestination
        packageManifestPath = $packageManifestPath
        globalSkillCount = $plan.GlobalSkills.Count
        profileSkillCount = $plan.ProfileSkills.Count
        installedSkillCount = $plan.Skills.Count
    }
}

Export-ModuleMember -Function @(
    'Install-VoidAgentProfileAdapter',
    'Test-VoidAgentAdapterRegistry'
)
