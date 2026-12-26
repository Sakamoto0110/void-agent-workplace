Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
$validationModule = Join-Path $PSScriptRoot '..\VoidAgent.Validation\VoidAgent.Validation.psm1'
$versioningModule = Join-Path $PSScriptRoot '..\VoidAgent.Versioning\VoidAgent.Versioning.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force
Import-Module $validationModule -Force
Import-Module $versioningModule -Force
# Not forced, so a caller's own import of the Binding module survives this one.
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Workplace\VoidAgent.Workplace.psm1')

function Read-VoidAgentAdapterPlan {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath,

        [Parameter(Mandatory = $true)]
        [string]$Adapter,

        [Parameter(Mandatory = $true)]
        [string]$InfrastructureRoot,

        [string[]]$CapabilityId,
        [string[]]$ExcludeProjectSkill,
        [switch]$DiscoveryOnly
    )

    $root = [IO.Path]::GetFullPath($InfrastructureRoot)
    $resolvedProfilePath = [IO.Path]::GetFullPath($ProfilePath)
    if (-not (Test-Path -LiteralPath $resolvedProfilePath -PathType Leaf)) {
        throw "Project profile was not found at '$resolvedProfilePath'."
    }
    $profileRoot = Split-Path -Parent $resolvedProfilePath
    $profilesRoot = Split-Path -Parent $profileRoot
    $profileDirectoryName = Split-Path -Leaf $profileRoot

    if (-not $DiscoveryOnly) {
        $agentIds = if ($CapabilityId) { @($Adapter) } else { @('codex', 'claude') }
        $verification = Test-VoidAgentPlatform `
            -InfrastructureRoot $root `
            -ProfilesPath $profilesRoot `
            -ProfileIds @($profileDirectoryName) `
            -AgentIds $agentIds
        if (-not $verification.Valid) {
            throw "Platform validation failed: $($verification.Errors -join ' | ')"
        }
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
    if ($DiscoveryOnly) {
        # Discovery checks metadata only; installation retains full validation.
        foreach ($document in @(
            @($resolvedProfilePath, 'project-profile'),
            @($compositionPath, 'profile-composition'),
            @($profileRegistryPath, 'profile-adapter-registry'),
            @($manifestPath, 'agent-adapter-manifest'),
            @((Join-Path $root 'capabilities/registry.json'), 'capability-registry')
        )) {
            Assert-VoidAgentJsonDocument -Path $document[0] `
                -SchemaPath (Join-Path $root "schemas/platform/$($document[1]).schema.json") | Out-Null
        }
        foreach ($document in @($composition, $profileRegistry)) {
            if ([string]$document.profileId -cne [string]$profile.id -or
                [string]$document.profileRevision -cne [string]$profile.revision) {
                throw 'Profile composition and adapter registry must match the bound profile revision.'
            }
        }
        if ([string]$agentManifest.agentId -cne $Adapter) { throw 'Agent manifest identity mismatch.' }
    }
    $agentRoot = Split-Path -Parent $manifestPath
    $composition.capabilities = @(Get-VoidAgentEffectiveCapabilities $composition.capabilities)
    $selectionKeys = @{}
    $capabilityRegistry = (Read-VoidAgentJsonFile -Path (Join-Path $root 'capabilities/registry.json')).Value
    $capabilityById = @{}
    foreach ($capability in @($capabilityRegistry.capabilities)) { $capabilityById[[string]$capability.id] = $capability }
    foreach ($selection in @($composition.capabilities)) {
        if ($selectionKeys.ContainsKey([string]$selection.id)) {
            throw "Profile '$($profile.id)' selects duplicate capability '$($selection.id)'."
        }
        if (-not $capabilityById.ContainsKey([string]$selection.id) -or
            [string]$capabilityById[[string]$selection.id].version -cne [string]$selection.version) {
            throw "Unsupported capability '$($selection.id)/$($selection.version)'."
        }
        $selectionKeys[[string]$selection.id] = [string]$selection.version
    }
    $excludedContracts = @()
    if ($CapabilityId) {
        foreach ($id in $CapabilityId) {
            if ($id -cnotin @($composition.capabilities.id)) { throw "Capability '$id' is outside profile '$($profile.id)'." }
        }
        $excludedContracts = @($composition.capabilities | Where-Object id -CNotIn $CapabilityId |
            ForEach-Object { $capabilityById[$_.id].contractIds })
        $composition.capabilities = @($composition.capabilities | Where-Object id -CIn $CapabilityId)
        foreach ($id in @($selectionKeys.Keys)) {
            if ($id -cnotin $CapabilityId) { $selectionKeys.Remove($id) }
        }
    }
    if ($selectionKeys.ContainsKey('baseline-propagation') -and
        (-not $selectionKeys.ContainsKey('baseline-management') -or $selectionKeys['baseline-management'] -cne '1')) {
        throw "Profile '$($profile.id)': baseline-propagation/1 requires baseline-management/1."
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
                ReadContracts = @($skill.readContracts)
                WriteContracts = @($skill.writeContracts)
                CapabilityIds = @($skill.capabilities | ForEach-Object id)
                Scope = 'platform'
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
        $requiresSkill = [bool]$capabilityById[[string]$selection.id].agentSkillRequired
        if ($coverage.Count -gt 1 -or ($requiresSkill -and $coverage.Count -ne 1)) {
            throw "Adapter '$Adapter' does not materialize selected capability '$($selection.id)' exactly once."
        }
    }

    $selectedContracts = @($composition.capabilities | ForEach-Object { @($capabilityById[[string]$_.id].contractIds) })
    $coveredContracts = @($selectedContracts) + @($globalSkills | ForEach-Object { $_.Contracts })
    $excludedContracts = @($excludedContracts | Where-Object { $_ -cnotin $coveredContracts })
    $profileSkills = @()
    foreach ($skill in @($profileRegistry.skills)) {
        if (@(@($skill.readContracts) + @($skill.writeContracts) | Where-Object { $_ -cin $excludedContracts }).Count) { continue }
        $property = @($skill.adapters.PSObject.Properties | Where-Object { $_.Name -ceq $Adapter })
        if ($property.Count -eq 1 -and $property[0].Value.declaredName -cnotin $ExcludeProjectSkill) {
            $profileSkills += [pscustomobject]@{
                Name = [string]$property[0].Value.declaredName
                SourcePath = Resolve-VoidAgentContainedPath -Root $profileRoot `
                    -RelativePath ([string]$property[0].Value.path)
                Contracts = @($skill.readContracts) + @($skill.writeContracts)
                ReadContracts = @($skill.readContracts)
                WriteContracts = @($skill.writeContracts)
                Scope = 'project'
            }
        }
    }

    $allSkills = @($globalSkills) + @($profileSkills)
    $names = @($allSkills | ForEach-Object { $_.Name })
    if (@($names | Sort-Object -Unique).Count -ne $names.Count) {
        throw "Adapter '$Adapter' package contains colliding skill names."
    }
    $contracts = @(@($allSkills | ForEach-Object { @($_.Contracts) }) + $selectedContracts | Sort-Object -Unique)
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
        CapabilityRegistry = $capabilityRegistry
        ProfileRegistry = $profileRegistry
        PlatformVersion = if ($DiscoveryOnly) {
            [string](Read-VoidAgentJsonFile -Path (Join-Path $root 'version.json')).Value.version
        } else { [string]$verification.PlatformVersion }
    }
}

function Get-VoidAgentCapabilityAvailability {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CompositionPath,
        [string]$RemoteIdentity,
        [switch]$HasGit,
        [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '../..')
    )
    $composition = (Read-VoidAgentJsonFile -Path $CompositionPath).Value
    $registry = (Read-VoidAgentJsonFile -Path (Join-Path $InfrastructureRoot 'capabilities/registry.json')).Value
    $remote = if ($RemoteIdentity -clike 'remote:*') { 'hosted' }
        elseif ($RemoteIdentity -clike 'file:*') { 'configured' } else { 'none' }
    $ranks = @{none=0; configured=1; hosted=2}
    foreach ($selected in Get-VoidAgentEffectiveCapabilities $composition.capabilities) {
        $entry = @($registry.capabilities | Where-Object { $_.id -ceq $selected.id -and $_.version -ceq $selected.version })
        if ($entry.Count -ne 1) { throw "Unsupported capability '$($selected.id)/$($selected.version)'." }
        $capability = $entry[0]
        $required = if ($capability.PSObject.Properties['remoteRequirement']) { [string]$capability.remoteRequirement } else { 'none' }
        $needsGit = ($capability.PSObject.Properties['requiresGit'] -and $capability.requiresGit) -or $required -ne 'none'
        $reason = if ($needsGit -and !$HasGit) { 'git_required' }
            elseif ($ranks[$remote] -lt $ranks[$required]) { "$($required)_remote_required" }
        $operations = @(if ($capability.PSObject.Properties['operations']) {
            foreach ($operation in $capability.operations.PSObject.Properties) {
                $operationReason = if ($reason) { $reason }
                    elseif (!$HasGit -and $operation.Value -ne 'none') { 'git_required' }
                    elseif ($ranks[$remote] -lt $ranks[$operation.Value]) { "$($operation.Value)_remote_required" }
                [pscustomobject]@{
                    id=$operation.Name; remoteRequirement=$operation.Value
                    available=!$operationReason; reason=$operationReason
                }
            }
        })
        [pscustomobject]@{
            id=$selected.id; version=$selected.version; requiresGit=$needsGit; remoteRequirement=$required
            available=!$reason; reason=$reason; operations=$operations
        }
    }
}

function Read-VoidAgentSkillDescription {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)

    $reader = [IO.File]::OpenText($Path)
    try {
        if ($reader.ReadLine() -cne '---') { throw "Missing skill frontmatter: '$Path'." }
        $header = [Collections.Generic.List[string]]::new()
        while ($null -ne ($line = $reader.ReadLine()) -and $line -cne '---') { $header.Add($line) }
        if ($null -eq $line) { throw "Unclosed skill frontmatter: '$Path'." }
        $text = $header -join "`n"
        $declared = [regex]::Match($text, '(?m)^name:[ \t]*(.+)$').Groups[1].Value.Trim().Trim('"', "'")
        $descriptionMatch = [regex]::Match($text, '(?m)^description:[ \t]*(?<value>[^\n]+)(?<continuation>(?:\n[ \t]+[^\n]*)*)')
        $description = $descriptionMatch.Groups['value'].Value.Trim().Trim('"', "'")
        if ($description -match '^[>|][+-]?$') {
            $description = ($descriptionMatch.Groups['continuation'].Value.Trim() -split '\n' | ForEach-Object { $_.Trim() }) -join ' '
        }
        if ($declared -cne $Name -or [string]::IsNullOrWhiteSpace($description)) {
            throw "Skill '$Path' must declare its registered name and a description."
        }
        return $description
    } finally { $reader.Dispose() }
}

function Get-VoidAgentSkills {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ProfilePath,
        [Parameter(Mandatory = $true)][ValidateSet('codex', 'claude')][string]$Agent,
        [string]$Name,
        [string[]]$CapabilityId,
        [string[]]$ExcludeProjectSkill,
        [switch]$SuppressSkills,
        [switch]$IncludeSelection,
        [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '../..')
    )

    $ErrorActionPreference = 'Stop'
    $packageRoot = Get-VoidAgentInstalledPackageRoot -Path (Join-Path $InfrastructureRoot 'version.json')
    if ($packageRoot) {
        if ($CapabilityId -or $ExcludeProjectSkill) { throw 'Installed discovery uses the package capability selection.' }
        $package = (Read-VoidAgentJsonFile -Path (Join-Path $packageRoot 'void-package.json')).Value
        $runtime = (Read-VoidAgentJsonFile -Path (Join-Path $packageRoot 'project-binding/runtime.json')).Value
        if ($runtime.PSObject.Properties['capabilityIds']) {
            $CapabilityId = @($runtime.capabilityIds)
            if ($runtime.PSObject.Properties['excludeProjectSkills']) {
                $ExcludeProjectSkill = @($runtime.excludeProjectSkills)
            }
            if (!$CapabilityId.Count -or $package.PSObject.Properties['workplace']) {
                throw 'Invalid standalone package capability selection.'
            }
        }
    }
    $plan = Read-VoidAgentAdapterPlan -ProfilePath $ProfilePath -Adapter $Agent `
        -InfrastructureRoot $InfrastructureRoot -CapabilityId $CapabilityId -ExcludeProjectSkill $ExcludeProjectSkill -DiscoveryOnly
    if ($packageRoot) {
        foreach ($document in @($package, $runtime)) {
            if ([string]$document.profileId -cne [string]$plan.Profile.id -or
                [string]$document.profileRevision -cne [string]$plan.Profile.revision -or
                [string]$document.platformVersion -cne $plan.PlatformVersion) {
                throw 'Installed package identity or version mismatch.'
            }
        }
        if ([string]$package.agentId -cne $Agent -or
            (Compare-Object @($plan.Skills.Name | Sort-Object) @($package.skills | Sort-Object) -CaseSensitive) -or
            (Compare-Object @($plan.Contracts | Sort-Object) @($package.contracts | Sort-Object) -CaseSensitive) -or
            (Compare-Object @($plan.Composition.capabilities | ForEach-Object { "$($_.id)/$($_.version)" } | Sort-Object) `
                @($package.capabilities | ForEach-Object { "$($_.id)/$($_.version)" } | Sort-Object) -CaseSensitive)) {
            throw 'Installed package inventory does not match the selected agent and profile.'
        }
    }

    $selection = @(if (!$SuppressSkills) {
        $plan.Skills | Where-Object { !$Name -or $_.Name -ceq $Name } | Sort-Object Name
    })
    if ($Name -and $selection.Count -ne 1) {
        throw "Skill '$Name' is not available for agent '$Agent' in profile '$($plan.Profile.id)'. Use skills list."
    }
    $diagnostics = [Collections.Generic.List[object]]::new()
    $entries = @(foreach ($skill in $selection) {
        $skillRoot = if ($packageRoot) {
            Resolve-VoidAgentContainedPath -Root $packageRoot -RelativePath $skill.Name
        } else { $skill.SourcePath }
        $path = Join-Path $skillRoot 'SKILL.md'
        # Only frontmatter is needed for a catalog entry; never emit unrelated bodies.
        try {
            $description = Read-VoidAgentSkillDescription -Path $path -Name $skill.Name
        }
        catch {
            if ($Name) { throw }
            $diagnostics.Add([pscustomobject]@{
                code = 'skill_unavailable'; name = $skill.Name; path = $path
                message = $_.Exception.Message
            })
            continue
        }
        $entry = [ordered]@{ name = $skill.Name; description = $description; scope = $skill.Scope; path = $path }
        if ($IncludeSelection) {
            if ($skill.Scope -eq 'platform') {
                $entry.capabilityIds = @($skill.CapabilityIds)
            } else {
                $entry.capabilityIds = @($plan.Composition.capabilities | Where-Object {
                    $capability = $_
                    $entryDefinition = $plan.CapabilityRegistry.capabilities | Where-Object {
                        $_.id -ceq $capability.id -and $_.version -ceq $capability.version
                    }
                    @($entryDefinition.contractIds | Where-Object { $_ -cin $skill.Contracts }).Count
                } | ForEach-Object id)
            }
            $entry.readContracts = @($skill.ReadContracts)
            $entry.writeContracts = @($skill.WriteContracts)
        }
        if ($Name) {
            $entry.content = [IO.File]::ReadAllText($path)
            $entry.contracts = @(foreach ($id in @($skill.Contracts | Sort-Object -Unique)) {
                $matches = @(
                    foreach ($capability in @($plan.CapabilityRegistry.capabilities)) {
                        for ($index = 0; $index -lt @($capability.contractIds).Count; $index++) {
                            if ([string]$capability.contractIds[$index] -ceq $id) {
                                [pscustomobject]@{ root = $plan.InfrastructureRoot; path = $capability.contractPaths[$index]; schemas = @($capability.schemaPaths) }
                            }
                        }
                    }
                    foreach ($registered in @($plan.ProfileRegistry.skills)) {
                        if ($registered.PSObject.Properties.Name -contains 'sharedContracts') {
                            foreach ($contract in @($registered.sharedContracts)) {
                                if ([string]$contract.id -ceq $id) {
                                    $schemas = if ($contract.PSObject.Properties.Name -contains 'schemaPaths') { @($contract.schemaPaths) } else { @() }
                                    [pscustomobject]@{ root = $plan.ProfileRoot; path = $contract.path; schemas = $schemas }
                                }
                            }
                        }
                    }
                )
                if ($matches.Count -ne 1) { throw "Contract '$id' must resolve to exactly one declared resource." }
                $dependency = $matches[0]
                $contractPath = Resolve-VoidAgentContainedPath -Root $dependency.root -RelativePath $dependency.path
                $schemaPaths = @($dependency.schemas | ForEach-Object {
                    Resolve-VoidAgentContainedPath -Root $dependency.root -RelativePath $_
                })
                $missingPaths = @(foreach ($resource in @($contractPath) + $schemaPaths) {
                    if (-not (Test-Path -LiteralPath $resource -PathType Leaf)) {
                        $diagnostics.Add([pscustomobject]@{
                            code = 'dependency_missing'; name = $skill.Name; contractId = $id
                            path = $resource; message = "Missing skill dependency '$resource'."
                        })
                        $resource
                    }
                })
                [pscustomobject]@{
                    id = $id; path = $contractPath; schemaPaths = $schemaPaths
                    available = ($missingPaths.Count -eq 0); missingPaths = $missingPaths
                    read = @($skill.ReadContracts) -ccontains $id
                    write = @($skill.WriteContracts) -ccontains $id
                }
            })
        }
        [pscustomobject]$entry
    })
    [pscustomobject]@{
        status = if ($Name) { 'skill' } else { 'catalog' }
        agent = $Agent; profileId = [string]$plan.Profile.id
        profileRevision = [string]$plan.Profile.revision; platformVersion = $plan.PlatformVersion
        capabilityIds = @($plan.Composition.capabilities.id)
        skills = $entries
        complete = ($diagnostics.Count -eq 0)
        diagnostics = @($diagnostics)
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

# All or nothing on one volume, whereas Move-Item can fall back to moving files one by one.
function Move-VoidAgentPackageItem {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    if (Test-Path -LiteralPath $Source -PathType Container) { [IO.Directory]::Move($Source, $Destination) }
    else { [IO.File]::Move($Source, $Destination) }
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

        [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..\..'),

        [string]$WorkplaceId,

        [string]$WorkplacesPath,

        [switch]$Replace,

        [string]$BindingsPath,
        [string[]]$CapabilityId,
        [string[]]$ExcludeProjectSkill
    )

    # A move that only warned would skip the rollback and leave a mixed package.
    $ErrorActionPreference = 'Stop'
    if ($ExcludeProjectSkill -and !$CapabilityId) { throw 'Skill selection requires a standalone capability selection.' }
    if ($WorkplaceId -and $CapabilityId) { throw 'Workplace packages require their full pinned profile composition.' }
    $plan = Read-VoidAgentAdapterPlan `
        -ProfilePath $ProfilePath -Adapter $Adapter -InfrastructureRoot $InfrastructureRoot -CapabilityId $CapabilityId -ExcludeProjectSkill $ExcludeProjectSkill
    $workplace = $null
    if ($WorkplaceId) {
        $workplace = Get-VoidAgentWorkplacePackagePlan -WorkplaceId $WorkplaceId `
            -WorkplacesPath $(if ($WorkplacesPath) { $WorkplacesPath } else { Join-Path $plan.InfrastructureRoot 'workplaces' }) `
            -ProfilesPath (Split-Path -Parent $plan.ProfileRoot) -ProfileId ([string]$plan.Profile.id) `
            -PlatformVersion ([string]$plan.PlatformVersion)
    }
    elseif ($WorkplacesPath) {
        throw '-WorkplacesPath is only valid with -WorkplaceId.'
    }
    $resolvedDestination = [IO.Path]::GetFullPath($DestinationRoot)
    $commandRoot = Join-Path $resolvedDestination 'project-binding'
    $activationContractPath = Join-Path $commandRoot 'activation.md'
    if ($BindingsPath) { $BindingsPath = [IO.Path]::GetFullPath($BindingsPath) }
    $packageManifestName = 'void-package.json'
    $targetNames = @($plan.Skills | ForEach-Object { $_.Name })
    $packageManifestPath = Join-Path $resolvedDestination $packageManifestName
    # Only what the previous package's manifest declares may be replaced.
    $replacedPaths = @()
    if ($Replace) {
        if (-not (Test-Path -LiteralPath $packageManifestPath -PathType Leaf)) {
            throw "Refusing to replace '$resolvedDestination': it has no adapter package."
        }
        Assert-VoidAgentJsonDocument -Path $packageManifestPath `
            -SchemaPath (Join-Path $plan.InfrastructureRoot 'schemas\platform\package-manifest.schema.json') | Out-Null
        $previousPackage = (Read-VoidAgentJsonFile -Path $packageManifestPath).Value
        if ([string]$previousPackage.agentId -cne $Adapter -or [string]$previousPackage.profileId -cne [string]$plan.Profile.id) {
            throw "Refusing to replace a package for agent '$($previousPackage.agentId)' and profile '$($previousPackage.profileId)'."
        }
        if ($previousPackage.PSObject.Properties.Name -contains 'workplace' -and $null -eq $workplace) {
            throw "The package at '$resolvedDestination' belongs to workplace '$($previousPackage.workplace.id)'. Specify -WorkplaceId."
        }
        $replacedPaths = @($previousPackage.skills | ForEach-Object {
            Resolve-VoidAgentContainedPath -Root $resolvedDestination -RelativePath ([string]$_)
        })
    }
    foreach ($targetName in $targetNames) {
        $targetPath = Join-Path $resolvedDestination $targetName
        if ((Test-Path -LiteralPath $targetPath) -and $replacedPaths -notcontains $targetPath) {
            throw "Refusing to overwrite existing adapter path '$targetPath'."
        }
    }
    if ((Test-Path -LiteralPath $packageManifestPath) -and -not $Replace) {
        throw "Refusing to overwrite existing package manifest '$packageManifestPath'."
    }

    $operation = if ($Replace) { 'Replace' } else { 'Install' }
    if (-not $PSCmdlet.ShouldProcess($resolvedDestination, "$operation '$Adapter' capability package")) {
        return [pscustomobject]@{
            status = if ($Replace) { 'would_replace' } else { 'would_install' }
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
    $backupRoot = Join-Path $resolvedDestination ('.voidagent-replaced-' + [Guid]::NewGuid().ToString('N'))
    $backedUp = New-Object 'System.Collections.Generic.List[object]'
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
        $runtimeExamples = Join-Path $runtimeRoot 'examples'
        New-Item -ItemType Directory -Path $runtimeExamples | Out-Null
        Copy-Item -LiteralPath (Join-Path $plan.InfrastructureRoot 'examples/documentation') `
            -Destination (Join-Path $runtimeExamples 'documentation') -Recurse
        Copy-Item -LiteralPath (Join-Path $plan.InfrastructureRoot 'version.json') `
            -Destination (Join-Path $runtimeRoot 'version.json')
        $runtimeProfiles = Join-Path $runtimeRoot 'profiles'
        New-Item -ItemType Directory -Path $runtimeProfiles | Out-Null
        Copy-Item -LiteralPath $plan.ProfileRoot `
            -Destination (Join-Path $runtimeProfiles ([string]$plan.Profile.id)) -Recurse
        if ($null -ne $workplace) {
            $runtimeWorkplaces = Join-Path $runtimeRoot 'workplaces'
            New-Item -ItemType Directory -Path $runtimeWorkplaces | Out-Null
            Copy-Item -LiteralPath $workplace.Root -Destination (Join-Path $runtimeWorkplaces $workplace.Id) -Recurse
            foreach ($member in @($workplace.MemberProfiles | Where-Object { $_.Id -cne [string]$plan.Profile.id })) {
                Copy-Item -LiteralPath $member.Root -Destination (Join-Path $runtimeProfiles $member.Id) -Recurse
            }
        }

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
            'start-controller.ps1'
            'skills.ps1'
            'baseline.ps1'
            'shared-store.ps1'
            'build-artifacts.ps1'
            if ('changelog' -cin $plan.Composition.capabilities.id) { 'changelog.ps1' }
            'workspace-deployment.ps1'
            'deployment.ps1'
            'worktree-release.ps1'
            'worktree-links.ps1'
            'checkdocs.ps1'
            'installation.ps1'
            'activation.ps1'
            'inspect.ps1'
            'lifecycle.ps1'
            'prepare-workplace-update.ps1'
            'register-workplace-binding.ps1'
            'resolve-workplace-binding.ps1'
        )) {
            $scriptPath = Join-Path $plan.InfrastructureRoot "scripts\$scriptName"
            if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
                throw "Runtime script is missing: '$scriptPath'."
            }
            Copy-Item -LiteralPath $scriptPath -Destination (Join-Path $binderScripts $scriptName)
        }
        Copy-Item -LiteralPath (Join-Path $plan.InfrastructureRoot 'vaw.ps1') `
            -Destination (Join-Path $binder 'vaw.ps1')

        $runtime = [pscustomobject]@{
            schemaVersion = 1
            infrastructureRoot = 'scripts/runtime'
            profilesPath = 'scripts/runtime/profiles'
            sourceRoot = [string]$plan.InfrastructureRoot
            commandRoot = $commandRoot
            profileId = [string]$plan.Profile.id
            profileRevision = [string]$plan.Profile.revision
            platformVersion = [string]$plan.PlatformVersion
        }
        if ($BindingsPath) { $runtime | Add-Member -NotePropertyName bindingsPath -NotePropertyValue $BindingsPath }
        if ($ExcludeProjectSkill) { $runtime | Add-Member -NotePropertyName excludeProjectSkills -NotePropertyValue @($ExcludeProjectSkill) }
        if ($CapabilityId) { $runtime | Add-Member -NotePropertyName capabilityIds -NotePropertyValue @($plan.Composition.capabilities.id) }
        Write-VoidAgentJsonFile -Path (Join-Path $binder 'runtime.json') -Value $runtime | Out-Null

        $locations = @(
            '# VAW activation contract'
            ''
            'This package supplies the VAW commands for this activation. Use the installed commands from any working directory.'
            ''
            ('- VAW source checkout `{0}`' -f $runtime.sourceRoot)
            ('- Installed VAW command root `{0}`' -f $commandRoot)
            ('- Installed VAW command `{0}`' -f (Join-Path $commandRoot 'vaw.ps1'))
            ('- Installed VAW scripts `{0}`' -f (Join-Path $commandRoot 'scripts'))
            ('- Installed project resolver `{0}`' -f (Join-Path $commandRoot 'scripts/resolve-project-binding.ps1'))
            ('- Bundled VAW runtime `{0}`' -f (Join-Path $commandRoot $runtime.infrastructureRoot))
            ('- Installed runtime configuration `{0}`' -f (Join-Path $commandRoot 'runtime.json'))
            if ($BindingsPath) { '- Binding registry `{0}`' -f $BindingsPath }
            ''
            'Install or activate again at the final destination after moving the package or changing its registry.'
        )
        [IO.File]::WriteAllLines((Join-Path $binder 'activation.md'), [string[]]$locations)
        Add-Content -LiteralPath (Join-Path $binder 'SKILL.md') -Encoding utf8 -Value @(
            ''
            '## Installed VAW paths'
            ''
            ('- VAW command root `{0}`' -f $commandRoot)
            ('- Activation contract `{0}`' -f $activationContractPath)
        )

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
        if ($null -ne $workplace) {
            $packageManifest | Add-Member -NotePropertyName workplace -NotePropertyValue ([pscustomobject]@{
                id = $workplace.Id
                revision = $workplace.Revision
            })
        }
        $stagedManifestPath = Join-Path $stageRoot $packageManifestName
        Write-VoidAgentJsonFile -Path $stagedManifestPath -Value $packageManifest | Out-Null
        Assert-VoidAgentJsonDocument -Path $stagedManifestPath `
            -SchemaPath (Join-Path $plan.InfrastructureRoot 'schemas\platform\package-manifest.schema.json') | Out-Null

        if ($Replace) {
            New-Item -ItemType Directory -Path $backupRoot | Out-Null
            foreach ($previousPath in @($replacedPaths) + $packageManifestPath) {
                if (-not (Test-Path -LiteralPath $previousPath)) { continue }
                $backupPath = Join-Path $backupRoot ([Guid]::NewGuid().ToString('N'))
                Move-VoidAgentPackageItem -Source $previousPath -Destination $backupPath
                $backedUp.Add([pscustomobject]@{ Original = $previousPath; Backup = $backupPath })
            }
        }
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
        foreach ($item in $backedUp) {
            Move-VoidAgentPackageItem -Source $item.Backup -Destination $item.Original
        }
        if (Test-Path -LiteralPath $backupRoot -PathType Container) {
            Remove-Item -LiteralPath $backupRoot -Recurse -Force
        }
        throw
    }
    finally {
        if (Test-Path -LiteralPath $stageRoot -PathType Container) {
            Remove-Item -LiteralPath $stageRoot -Recurse -Force
        }
    }
    if (Test-Path -LiteralPath $backupRoot -PathType Container) {
        Remove-Item -LiteralPath $backupRoot -Recurse -Force
    }

    return [pscustomobject]@{
        status = if ($Replace) { 'replaced' } else { 'installed' }
        adapter = $Adapter
        destinationRoot = $resolvedDestination
        packageManifestPath = $packageManifestPath
        commandRoot = $commandRoot
        activationContractPath = $activationContractPath
        bindingsPath = $BindingsPath
        globalSkillCount = $plan.GlobalSkills.Count
        profileSkillCount = $plan.ProfileSkills.Count
        installedSkillCount = $plan.Skills.Count
    }
}

Export-ModuleMember -Function @(
    'Get-VoidAgentCapabilityAvailability',
    'Get-VoidAgentSkills',
    'Read-VoidAgentSkillDescription',
    'Install-VoidAgentProfileAdapter',
    'Test-VoidAgentAdapterRegistry'
)
