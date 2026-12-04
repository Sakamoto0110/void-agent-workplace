Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
$versioningModule = Join-Path $PSScriptRoot '..\VoidAgent.Versioning\VoidAgent.Versioning.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force
Import-Module $versioningModule -Force

function Get-VoidAgentSkillDeclaredName {
    param([Parameter(Mandatory = $true)][string]$SkillPath)

    $skillFile = Join-Path $SkillPath 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) { return $null }
    $text = [IO.File]::ReadAllText($skillFile)
    $match = [regex]::Match($text, '(?m)^name:[ \t]*(?<value>[^\r\n]+?)[ \t]*\r?$')
    if (-not $match.Success) { return $null }
    return $match.Groups['value'].Value.Trim().Trim('"', "'")
}

function Add-VoidAgentValidationError {
    param(
        [Collections.Generic.List[string]]$Errors,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )
    $Errors.Add($Message)
}

function Test-VoidAgentPlatform {
    [CmdletBinding()]
    param(
        [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..\..'),

        [string]$ProfilesPath,

        [string[]]$ProfileIds = @(),

        [string[]]$AgentIds = @('codex', 'claude')
    )

    $root = [IO.Path]::GetFullPath($InfrastructureRoot)
    if (-not $ProfilesPath) { $ProfilesPath = Join-Path $root 'profiles' }
    $profilesRoot = [IO.Path]::GetFullPath($ProfilesPath)
    $errors = New-Object 'System.Collections.Generic.List[string]'
    $capabilityById = @{}
    $platformContractIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $agentManifests = @{}
    $skillCount = 0
    $profileSkillCount = 0
    $platformVersion = $null

    try {
        $versionDocument = Read-VoidAgentVersion -Path (Join-Path $root 'version.json') `
            -SchemaPath (Join-Path $root 'schemas\platform\version.schema.json')
        $platformVersion = [string]$versionDocument.version
        $packageRoot = Get-VoidAgentInstalledPackageRoot -Path (Join-Path $root 'version.json')
        if ($packageRoot) {
            $packageManifestPath = Join-Path $packageRoot 'void-package.json'
            Assert-VoidAgentJsonDocument -Path $packageManifestPath `
                -SchemaPath (Join-Path $root 'schemas\platform\package-manifest.schema.json') | Out-Null
            $packageManifest = (Read-VoidAgentJsonFile -Path $packageManifestPath).Value
            $runtimeManifest = (Read-VoidAgentJsonFile -Path (Join-Path $packageRoot 'project-binding\runtime.json')).Value
            if ([string]$packageManifest.platformVersion -cne $platformVersion -or
                [string]$runtimeManifest.platformVersion -cne $platformVersion) {
                throw 'Installed package and binder manifests must retain the same platform version as the packaged runtime.'
            }
        }
    }
    catch {
        Add-VoidAgentValidationError -Errors $errors -Message $_.Exception.Message
    }

    $capabilityRegistryPath = Join-Path $root 'capabilities\registry.json'
    $capabilitySchemaPath = Join-Path $root 'schemas\platform\capability-registry.schema.json'
    $capabilityValidation = Test-VoidAgentJsonDocument `
        -Path $capabilityRegistryPath -SchemaPath $capabilitySchemaPath
    foreach ($errorMessage in @($capabilityValidation.Errors)) {
        Add-VoidAgentValidationError -Errors $errors -Message $errorMessage
    }
    if ($capabilityValidation.Valid) {
        $registry = (Read-VoidAgentJsonFile -Path $capabilityRegistryPath).Value
        foreach ($capability in @($registry.capabilities)) {
            $id = [string]$capability.id
            if ($capabilityById.ContainsKey($id)) {
                Add-VoidAgentValidationError -Errors $errors `
                    -Message "Capability registry contains duplicate ID '$id'."
                continue
            }
            $capabilityById[$id] = $capability
            foreach ($relativePath in @($capability.contractPaths) + @($capability.schemaPaths)) {
                try {
                    $path = Resolve-VoidAgentContainedPath -Root $root -RelativePath ([string]$relativePath)
                    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                        Add-VoidAgentValidationError -Errors $errors `
                            -Message "Capability '$id' references missing path '$relativePath'."
                    }
                }
                catch {
                    Add-VoidAgentValidationError -Errors $errors -Message $_.Exception.Message
                }
            }
            $contractText = @($capability.contractPaths | ForEach-Object {
                $contractPath = Resolve-VoidAgentContainedPath -Root $root -RelativePath ([string]$_)
                if (Test-Path -LiteralPath $contractPath -PathType Leaf) {
                    [IO.File]::ReadAllText($contractPath)
                }
            }) -join [Environment]::NewLine
            foreach ($contractId in @($capability.contractIds)) {
                [void]$platformContractIds.Add([string]$contractId)
                if ($contractText.IndexOf([string]$contractId, [StringComparison]::Ordinal) -lt 0) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Capability '$id' contract ID '$contractId' is not declared by its contract files."
                }
            }
        }
    }

    $adapterSchemaPath = Join-Path $root 'schemas\platform\agent-adapter-manifest.schema.json'
    foreach ($agentId in $AgentIds) {
        $manifestPath = Join-Path $root "adapters\$agentId\manifest.json"
        $validation = Test-VoidAgentJsonDocument -Path $manifestPath -SchemaPath $adapterSchemaPath
        foreach ($errorMessage in @($validation.Errors)) {
            Add-VoidAgentValidationError -Errors $errors -Message $errorMessage
        }
        if (-not $validation.Valid) { continue }

        $manifest = (Read-VoidAgentJsonFile -Path $manifestPath).Value
        if ([string]$manifest.agentId -cne $agentId) {
            Add-VoidAgentValidationError -Errors $errors `
                -Message "Adapter path '$agentId' contains agentId '$($manifest.agentId)'."
        }
        $agentManifests[$agentId] = $manifest
        $ids = @($manifest.skills | ForEach-Object { [string]$_.id })
        if (@($ids | Sort-Object -Unique).Count -ne $ids.Count) {
            Add-VoidAgentValidationError -Errors $errors `
                -Message "Agent '$agentId' contains duplicate native skill IDs."
        }

        foreach ($skill in @($manifest.skills)) {
            $skillCount++
            try {
                $agentRoot = Join-Path $root "adapters\$agentId"
                $skillPath = Resolve-VoidAgentContainedPath -Root $agentRoot -RelativePath ([string]$skill.path)
                $declaredName = Get-VoidAgentSkillDeclaredName -SkillPath $skillPath
                if ($declaredName -cne [string]$skill.declaredName) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Agent '$agentId' skill '$($skill.id)' declares name '$declaredName'."
                }
            }
            catch {
                Add-VoidAgentValidationError -Errors $errors -Message $_.Exception.Message
            }

            foreach ($selection in @($skill.capabilities)) {
                $capabilityId = [string]$selection.id
                if (-not $capabilityById.ContainsKey($capabilityId)) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Agent '$agentId' skill '$($skill.id)' selects unknown capability '$capabilityId'."
                }
                elseif ([string]$capabilityById[$capabilityId].version -cne [string]$selection.version) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Agent '$agentId' skill '$($skill.id)' selects unsupported '$capabilityId' version '$($selection.version)'."
                }
                else {
                    foreach ($contractId in @($capabilityById[$capabilityId].contractIds)) {
                        if (@($skill.readContracts) -cnotcontains [string]$contractId -and
                            @($skill.writeContracts) -cnotcontains [string]$contractId) {
                            Add-VoidAgentValidationError -Errors $errors `
                                -Message "Agent '$agentId' skill '$($skill.id)' omits capability contract '$contractId'."
                        }
                    }
                }
            }
            foreach ($contractId in @($skill.readContracts) + @($skill.writeContracts)) {
                if (-not $platformContractIds.Contains([string]$contractId)) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Agent '$agentId' skill '$($skill.id)' declares unknown platform contract '$contractId'."
                }
            }
            foreach ($contractId in @($skill.writeContracts)) {
                if (@($skill.readContracts) -cnotcontains [string]$contractId) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Agent '$agentId' skill '$($skill.id)' writes contract '$contractId' but cannot read it."
                }
            }
        }
    }

    foreach ($capability in @($capabilityById.Values | Where-Object { [bool]$_.agentSkillRequired })) {
        foreach ($agentId in $AgentIds) {
            if (-not $agentManifests.ContainsKey($agentId)) { continue }
            $implementations = @($agentManifests[$agentId].skills | Where-Object {
                @($_.capabilities | Where-Object { [string]$_.id -ceq [string]$capability.id }).Count -gt 0
            })
            if ($implementations.Count -ne 1) {
                Add-VoidAgentValidationError -Errors $errors `
                    -Message "Agent '$agentId' must implement capability '$($capability.id)' exactly once."
            }
        }
    }

    foreach ($capabilityId in @($capabilityById.Keys)) {
        $implementations = @()
        foreach ($agentId in $AgentIds) {
            if (-not $agentManifests.ContainsKey($agentId)) { continue }
            foreach ($skill in @($agentManifests[$agentId].skills | Where-Object {
                @($_.capabilities | Where-Object { [string]$_.id -ceq $capabilityId }).Count -gt 0
            })) {
                $implementations += [pscustomobject]@{ AgentId = $agentId; Skill = $skill }
            }
        }
        $writtenContracts = @($implementations | ForEach-Object { @($_.Skill.writeContracts) } | Sort-Object -Unique)
        foreach ($implementation in $implementations) {
            foreach ($contract in $writtenContracts) {
                if (@($implementation.Skill.readContracts) -cnotcontains [string]$contract) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Agent '$($implementation.AgentId)' cannot read written contract '$contract' for capability '$capabilityId'."
                }
            }
        }
    }

    if ($ProfileIds.Count -eq 0 -and (Test-Path -LiteralPath $profilesRoot -PathType Container)) {
        $ProfileIds = @(Get-ChildItem -LiteralPath $profilesRoot -Directory | Where-Object {
            Test-Path -LiteralPath (Join-Path $_.FullName 'profile.json') -PathType Leaf
        } | ForEach-Object { $_.Name })
    }
    $profileSchemaPath = Join-Path $root 'schemas\platform\project-profile.schema.json'
    $compositionSchemaPath = Join-Path $root 'schemas\platform\profile-composition.schema.json'
    $profileRegistrySchemaPath = Join-Path $root 'schemas\platform\profile-adapter-registry.schema.json'
    foreach ($profileId in $ProfileIds) {
        $profileRoot = Join-Path $profilesRoot $profileId
        $profilePath = Join-Path $profileRoot 'profile.json'
        $validation = Test-VoidAgentJsonDocument -Path $profilePath -SchemaPath $profileSchemaPath
        foreach ($errorMessage in @($validation.Errors)) {
            Add-VoidAgentValidationError -Errors $errors -Message $errorMessage
        }
        if (-not $validation.Valid) { continue }

        $profile = (Read-VoidAgentJsonFile -Path $profilePath).Value
        if ([string]$profile.id -cne $profileId) {
            Add-VoidAgentValidationError -Errors $errors `
                -Message "Profile path '$profileId' contains ID '$($profile.id)'."
        }
        try {
            $compositionPath = Resolve-VoidAgentContainedPath -Root $profileRoot `
                -RelativePath ([string]$profile.composition)
            $profileRegistryPath = Resolve-VoidAgentContainedPath -Root $profileRoot `
                -RelativePath ([string]$profile.adapterRegistry)
        }
        catch {
            Add-VoidAgentValidationError -Errors $errors -Message $_.Exception.Message
            continue
        }

        $compositionValidation = Test-VoidAgentJsonDocument `
            -Path $compositionPath -SchemaPath $compositionSchemaPath
        $registryValidation = Test-VoidAgentJsonDocument `
            -Path $profileRegistryPath -SchemaPath $profileRegistrySchemaPath
        foreach ($errorMessage in @($compositionValidation.Errors) + @($registryValidation.Errors)) {
            Add-VoidAgentValidationError -Errors $errors -Message $errorMessage
        }
        if (-not $compositionValidation.Valid -or -not $registryValidation.Valid) { continue }

        $composition = (Read-VoidAgentJsonFile -Path $compositionPath).Value
        $profileRegistry = (Read-VoidAgentJsonFile -Path $profileRegistryPath).Value
        foreach ($document in @($composition, $profileRegistry)) {
            if ([string]$document.profileId -cne [string]$profile.id -or
                [string]$document.profileRevision -cne [string]$profile.revision) {
                Add-VoidAgentValidationError -Errors $errors `
                    -Message "Profile '$profileId' composition or adapter registry identity does not match profile.json."
            }
        }

        $selectedCapabilityIds = @($composition.capabilities | ForEach-Object { [string]$_.id })
        if (@($selectedCapabilityIds | Sort-Object -Unique).Count -ne $selectedCapabilityIds.Count) {
            Add-VoidAgentValidationError -Errors $errors `
                -Message "Profile '$profileId' selects duplicate capabilities."
        }
        if ($selectedCapabilityIds -ccontains 'worktree-closure') {
            $closurePolicy = Test-VoidAgentJsonDocument -Path (Join-Path $profileRoot 'worktree-closure.json') `
                -SchemaPath (Join-Path $root 'schemas/platform/worktree-closure-policy.schema.json')
            foreach ($issue in $closurePolicy.Errors) { Add-VoidAgentValidationError -Errors $errors -Message $issue }
        }
        if ($selectedCapabilityIds -ccontains 'baseline-propagation' -and
            @($composition.capabilities | Where-Object { $_.id -ceq 'baseline-management' -and $_.version -ceq '1' }).Count -ne 1) {
            Add-VoidAgentValidationError -Errors $errors `
                -Message "Profile '$profileId': baseline-propagation/1 requires baseline-management/1."
        }
        foreach ($selection in @($composition.capabilities)) {
            $capabilityId = [string]$selection.id
            if (-not $capabilityById.ContainsKey($capabilityId)) {
                Add-VoidAgentValidationError -Errors $errors `
                    -Message "Profile '$profileId' selects unknown capability '$capabilityId'."
            }
            elseif ([string]$capabilityById[$capabilityId].version -cne [string]$selection.version) {
                Add-VoidAgentValidationError -Errors $errors `
                    -Message "Profile '$profileId' selects unsupported '$capabilityId' version '$($selection.version)'."
            }
        }

        $logicalIds = @($profileRegistry.skills | ForEach-Object { [string]$_.id })
        if (@($logicalIds | Sort-Object -Unique).Count -ne $logicalIds.Count) {
            Add-VoidAgentValidationError -Errors $errors `
                -Message "Profile '$profileId' contains duplicate logical skill IDs."
        }
        foreach ($skill in @($profileRegistry.skills)) {
            $profileSkillCount++
            $adapterProperties = @($skill.adapters.PSObject.Properties)
            $requiredAgents = @($skill.requiredAgents)
            $actualAgentKey = (@($adapterProperties.Name | Sort-Object) -join [char]0)
            $requiredAgentKey = (@($requiredAgents | Sort-Object) -join [char]0)
            if (@($adapterProperties.Name | Sort-Object -Unique).Count -ne $adapterProperties.Count -or
                $actualAgentKey -cne $requiredAgentKey) {
                Add-VoidAgentValidationError -Errors $errors `
                    -Message "Profile '$profileId' skill '$($skill.id)' adapter set differs from requiredAgents."
            }
            foreach ($agentId in $requiredAgents) {
                if (-not $agentManifests.ContainsKey([string]$agentId) -and
                    ($agentId -cin $AgentIds -or $agentId -cnotin 'codex','claude')) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Profile '$profileId' skill '$($skill.id)' requires unknown agent '$agentId'."
                }
            }
            $sharedContracts = if ($skill.PSObject.Properties.Name -contains 'sharedContracts') {
                @($skill.sharedContracts)
            }
            else { @() }
            $commonModes = if ($skill.PSObject.Properties.Name -contains 'commonModes') {
                @($skill.commonModes)
            }
            else { @() }
            $allowedContracts = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach ($contractId in $platformContractIds) { [void]$allowedContracts.Add($contractId) }
            foreach ($contract in $sharedContracts) {
                try {
                    $resolvedContract = Resolve-VoidAgentContainedPath -Root $profileRoot `
                        -RelativePath ([string]$contract.path)
                    if (-not (Test-Path -LiteralPath $resolvedContract -PathType Leaf)) {
                        Add-VoidAgentValidationError -Errors $errors `
                            -Message "Profile '$profileId' skill '$($skill.id)' shared contract '$($contract.path)' is missing."
                    }
                    elseif (([IO.File]::ReadAllText($resolvedContract)).IndexOf(
                        [string]$contract.id, [StringComparison]::Ordinal) -lt 0) {
                        Add-VoidAgentValidationError -Errors $errors `
                            -Message "Profile '$profileId' skill '$($skill.id)' contract file does not declare '$($contract.id)'."
                    }
                    [void]$allowedContracts.Add([string]$contract.id)
                    if ($contract.PSObject.Properties.Name -contains 'schemaPaths') {
                        foreach ($schemaReference in @($contract.schemaPaths)) {
                            $recordSchema = Resolve-VoidAgentContainedPath -Root $profileRoot -RelativePath ([string]$schemaReference)
                            if (-not (Test-Path -LiteralPath $recordSchema -PathType Leaf)) {
                                throw "Profile '$profileId' contract '$($contract.id)' record schema '$schemaReference' is missing."
                            }
                            Read-VoidAgentJsonFile -Path $recordSchema | Out-Null
                        }
                    }
                }
                catch {
                    Add-VoidAgentValidationError -Errors $errors -Message $_.Exception.Message
                }
            }
            foreach ($contractId in @($skill.readContracts) + @($skill.writeContracts)) {
                if (-not $allowedContracts.Contains([string]$contractId)) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Profile '$profileId' skill '$($skill.id)' declares unknown contract '$contractId'."
                }
            }
            foreach ($contractId in @($skill.writeContracts)) {
                if (@($skill.readContracts) -cnotcontains [string]$contractId) {
                    Add-VoidAgentValidationError -Errors $errors `
                        -Message "Profile '$profileId' skill '$($skill.id)' writes contract '$contractId' but cannot read it."
                }
            }
            foreach ($adapterProperty in $adapterProperties) {
                try {
                    $skillPath = Resolve-VoidAgentContainedPath -Root $profileRoot `
                        -RelativePath ([string]$adapterProperty.Value.path)
                    $declaredName = Get-VoidAgentSkillDeclaredName -SkillPath $skillPath
                    if ($declaredName -cne [string]$adapterProperty.Value.declaredName) {
                        Add-VoidAgentValidationError -Errors $errors `
                            -Message "Profile '$profileId' skill '$($skill.id)' agent '$($adapterProperty.Name)' declares name '$declaredName'."
                    }
                    $skillText = [IO.File]::ReadAllText((Join-Path $skillPath 'SKILL.md'))
                    foreach ($mode in $commonModes) {
                        if ($skillText.IndexOf([string]$mode, [StringComparison]::Ordinal) -lt 0) {
                            Add-VoidAgentValidationError -Errors $errors `
                                -Message "Profile '$profileId' skill '$($skill.id)' agent '$($adapterProperty.Name)' omits common mode '$mode'."
                        }
                    }
                }
                catch {
                    Add-VoidAgentValidationError -Errors $errors -Message $_.Exception.Message
                }
            }
        }
    }

    return [pscustomobject]@{
        Valid = ($errors.Count -eq 0)
        Errors = @($errors)
        InfrastructureRoot = $root
        ProfilesPath = $profilesRoot
        CapabilityCount = $capabilityById.Count
        AgentCount = $agentManifests.Count
        GlobalSkillCount = $skillCount
        ProfileCount = @($ProfileIds).Count
        ProfileSkillCount = $profileSkillCount
        PlatformVersion = $platformVersion
    }
}

Export-ModuleMember -Function 'Test-VoidAgentPlatform'
