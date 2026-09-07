Set-StrictMode -Version Latest

function Resolve-VoidAgentContainedPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root,

        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )

    if ([IO.Path]::IsPathRooted($RelativePath)) {
        throw "Profile-owned path '$RelativePath' must be relative."
    }

    $resolvedRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $candidate = [IO.Path]::GetFullPath((Join-Path $resolvedRoot $RelativePath))
    $comparison = [StringComparison]::Ordinal
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $comparison = [StringComparison]::OrdinalIgnoreCase
    }

    $rootPrefix = $resolvedRoot + [IO.Path]::DirectorySeparatorChar
    if (-not $candidate.Equals($resolvedRoot, $comparison) -and
        -not $candidate.StartsWith($rootPrefix, $comparison)) {
        throw "Profile-owned path '$RelativePath' escapes '$resolvedRoot'."
    }

    return $candidate
}

function Read-VoidAgentAdapterRegistry {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath
    )

    $resolvedProfilePath = [IO.Path]::GetFullPath($ProfilePath)
    if (-not (Test-Path -LiteralPath $resolvedProfilePath -PathType Leaf)) {
        throw "Project profile was not found at '$resolvedProfilePath'."
    }

    try {
        $profile = Get-Content -Raw -LiteralPath $resolvedProfilePath | ConvertFrom-Json
    }
    catch {
        throw "Project profile is not valid JSON: $($_.Exception.Message)"
    }

    $profileRoot = Split-Path -Parent $resolvedProfilePath
    $registryPath = Resolve-VoidAgentContainedPath -Root $profileRoot -RelativePath ([string]$profile.adapterRegistry)
    if (-not (Test-Path -LiteralPath $registryPath -PathType Leaf)) {
        throw "Profile adapter registry was not found at '$registryPath'."
    }

    try {
        $registry = Get-Content -Raw -LiteralPath $registryPath | ConvertFrom-Json
    }
    catch {
        throw "Profile adapter registry is not valid JSON: $($_.Exception.Message)"
    }

    return [pscustomobject]@{
        ProfilePath = $resolvedProfilePath
        ProfileRoot = $profileRoot
        Profile = $profile
        RegistryPath = $registryPath
        Registry = $registry
    }
}

function Test-VoidAgentAdapterRegistry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath
    )

    $record = Read-VoidAgentAdapterRegistry -ProfilePath $ProfilePath
    $profile = $record.Profile
    $registry = $record.Registry
    $errors = New-Object 'System.Collections.Generic.List[string]'

    if ($registry.schemaVersion -ne 1) {
        $errors.Add("Unsupported adapter registry schemaVersion '$($registry.schemaVersion)'.")
    }
    if ([string]$registry.profileId -cne [string]$profile.id) {
        $errors.Add("Adapter registry profileId '$($registry.profileId)' does not match '$($profile.id)'.")
    }
    if ([string]$registry.profileRevision -cne [string]$profile.revision) {
        $errors.Add("Adapter registry revision '$($registry.profileRevision)' does not match '$($profile.revision)'.")
    }

    $agentProfiles = @($registry.agentProfiles)
    if (@($agentProfiles | Sort-Object -Unique).Count -ne $agentProfiles.Count) {
        $errors.Add('Adapter registry contains duplicate agent profiles.')
    }

    $skills = @($registry.skills)
    $skillIds = @($skills | ForEach-Object { [string]$_.id })
    if (@($skillIds | Sort-Object -Unique).Count -ne $skillIds.Count) {
        $errors.Add('Adapter registry contains duplicate logical skill IDs.')
    }

    $adapterCount = 0
    foreach ($skill in $skills) {
        $adapterProperties = @($skill.adapters.PSObject.Properties)
        $adapterCount += $adapterProperties.Count
        $sharedContract = ''
        if ($skill.PSObject.Properties.Name -contains 'sharedContract') {
            $sharedContract = [string]$skill.sharedContract
        }
        $commonModes = @()
        if ($skill.PSObject.Properties.Name -contains 'commonModes') {
            $commonModes = @($skill.commonModes)
        }

        foreach ($requiredProfile in @($skill.requiredProfiles)) {
            if ($agentProfiles -cnotcontains [string]$requiredProfile) {
                $errors.Add("Skill '$($skill.id)' requires unknown profile '$requiredProfile'.")
            }
            if (@($adapterProperties | Where-Object { $_.Name -ceq [string]$requiredProfile }).Count -ne 1) {
                $errors.Add("Skill '$($skill.id)' does not contain exactly one '$requiredProfile' adapter.")
            }
        }

        if ($adapterProperties.Count -ne @($skill.requiredProfiles).Count) {
            $errors.Add("Skill '$($skill.id)' adapter set differs from its required profile set.")
        }

        if ([string]$skill.parityPolicy -ceq 'single-profile' -and
            @($skill.requiredProfiles).Count -ne 1) {
            $errors.Add("Single-profile skill '$($skill.id)' must require exactly one profile.")
        }

        if ([string]$skill.parityPolicy -cne 'single-profile' -and
            $commonModes.Count -eq 0) {
            $errors.Add("Parity skill '$($skill.id)' must declare common modes.")
        }

        if ([string]$skill.parityPolicy -cne 'single-profile' -and -not $sharedContract) {
            $errors.Add("Skill '$($skill.id)' requires a shared contract for parity '$($skill.parityPolicy)'.")
        }

        if ($sharedContract) {
            try {
                $contractPath = Resolve-VoidAgentContainedPath -Root $record.ProfileRoot -RelativePath $sharedContract
                if (-not (Test-Path -LiteralPath $contractPath -PathType Leaf)) {
                    $errors.Add("Skill '$($skill.id)' shared contract is missing: '$sharedContract'.")
                }
            }
            catch {
                $errors.Add($_.Exception.Message)
            }
        }

        foreach ($adapterProperty in $adapterProperties) {
            $agentProfile = [string]$adapterProperty.Name
            $adapter = $adapterProperty.Value
            if ($agentProfiles -cnotcontains $agentProfile) {
                $errors.Add("Skill '$($skill.id)' declares unknown adapter profile '$agentProfile'.")
            }

            try {
                $adapterPath = Resolve-VoidAgentContainedPath -Root $record.ProfileRoot -RelativePath ([string]$adapter.path)
                $skillPath = Join-Path $adapterPath 'SKILL.md'
                if (-not (Test-Path -LiteralPath $skillPath -PathType Leaf)) {
                    $errors.Add("Skill '$($skill.id)' adapter '$agentProfile' is missing SKILL.md.")
                    continue
                }

                $skillText = Get-Content -Raw -LiteralPath $skillPath
                $nameMatch = [regex]::Match($skillText, '(?m)^name:[ \t]*(?<value>[^\r\n]+?)[ \t]*\r?$')
                if (-not $nameMatch.Success -or
                    $nameMatch.Groups['value'].Value.Trim() -cne [string]$adapter.declaredName) {
                    $errors.Add("Skill '$($skill.id)' adapter '$agentProfile' declares the wrong skill name.")
                }

                foreach ($mode in $commonModes) {
                    if ($skillText.IndexOf([string]$mode, [StringComparison]::Ordinal) -lt 0) {
                        $errors.Add("Skill '$($skill.id)' adapter '$agentProfile' is missing common mode '$mode'.")
                    }
                }
            }
            catch {
                $errors.Add($_.Exception.Message)
            }
        }
    }

    return [pscustomobject]@{
        Valid = ($errors.Count -eq 0)
        Errors = @($errors)
        ProfileId = [string]$profile.id
        ProfileRevision = [string]$profile.revision
        AgentProfileCount = $agentProfiles.Count
        SkillCount = $skills.Count
        AdapterCount = $adapterCount
        RegistryPath = $record.RegistryPath
    }
}

function Install-VoidAgentProfileAdapter {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilePath,

        [Parameter(Mandatory = $true)]
        [string]$Adapter,

        [Parameter(Mandatory = $true)]
        [string]$DestinationRoot
    )

    $record = Read-VoidAgentAdapterRegistry -ProfilePath $ProfilePath
    $verification = Test-VoidAgentAdapterRegistry -ProfilePath $ProfilePath
    if (-not $verification.Valid) {
        throw "Adapter registry is invalid: $($verification.Errors -join ' | ')"
    }

    if (@($record.Registry.agentProfiles) -cnotcontains $Adapter) {
        throw "Adapter profile '$Adapter' is not registered for '$($record.Profile.id)'."
    }

    $selectedSkills = @()
    foreach ($skill in @($record.Registry.skills)) {
        $property = @($skill.adapters.PSObject.Properties | Where-Object { $_.Name -ceq $Adapter })
        if ($property.Count -eq 1) {
            $sourcePath = Resolve-VoidAgentContainedPath -Root $record.ProfileRoot -RelativePath ([string]$property[0].Value.path)
            $selectedSkills += [pscustomobject]@{
                Name = [string]$property[0].Value.declaredName
                SourcePath = $sourcePath
            }
        }
    }

    $infrastructureRoot = [IO.Path]::GetFullPath((Join-Path $record.ProfileRoot '..\..'))
    $binderSource = Join-Path $infrastructureRoot 'skills\project-binding'
    $bindingModuleSource = Join-Path $infrastructureRoot 'src\VoidAgent.Binding\VoidAgent.Binding.psm1'
    $bindingScriptsSource = Join-Path $infrastructureRoot 'adapters\shared\project-binding\scripts'
    foreach ($requiredSource in @($binderSource, $bindingModuleSource, $bindingScriptsSource)) {
        if (-not (Test-Path -LiteralPath $requiredSource)) {
            throw "Shared binding installation source is missing: '$requiredSource'."
        }
    }

    $resolvedDestination = [IO.Path]::GetFullPath($DestinationRoot)
    $targetNames = @('project-binding') + @($selectedSkills | ForEach-Object { $_.Name })
    foreach ($targetName in $targetNames) {
        $targetPath = Join-Path $resolvedDestination $targetName
        if (Test-Path -LiteralPath $targetPath) {
            throw "Refusing to overwrite existing adapter path '$targetPath'."
        }
    }

    $approved = $PSCmdlet.ShouldProcess($resolvedDestination, "Install '$Adapter' project-profile adapter")
    if (-not $approved) {
        return [pscustomobject]@{
            status = 'would_install'
            adapter = $Adapter
            destinationRoot = $resolvedDestination
            profileSkillCount = $selectedSkills.Count
        }
    }

    if (-not (Test-Path -LiteralPath $resolvedDestination)) {
        New-Item -ItemType Directory -Path $resolvedDestination -Force | Out-Null
    }

    $stageName = '.voidagent-install-' + [Guid]::NewGuid().ToString('N')
    $stageRoot = Join-Path $resolvedDestination $stageName
    New-Item -ItemType Directory -Path $stageRoot | Out-Null

    $movedTargets = @()
    try {
        $stageBinder = Join-Path $stageRoot 'project-binding'
        Copy-Item -LiteralPath $binderSource -Destination $stageBinder -Recurse
        $stageBinderScripts = Join-Path $stageBinder 'scripts'
        New-Item -ItemType Directory -Path $stageBinderScripts -Force | Out-Null
        Copy-Item -LiteralPath $bindingModuleSource -Destination (Join-Path $stageBinderScripts 'VoidAgent.Binding.psm1')
        Copy-Item -Path (Join-Path $bindingScriptsSource '*.ps1') -Destination $stageBinderScripts

        $runtime = [pscustomobject]@{
            schemaVersion = 1
            profilesPath = [IO.Path]::GetFullPath((Join-Path $record.ProfileRoot '..'))
        }
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText(
            (Join-Path $stageBinder 'runtime.json'),
            ($runtime | ConvertTo-Json -Depth 5) + [Environment]::NewLine,
            $utf8NoBom)

        foreach ($skill in $selectedSkills) {
            Copy-Item -LiteralPath $skill.SourcePath -Destination (Join-Path $stageRoot $skill.Name) -Recurse
        }

        foreach ($targetName in $targetNames) {
            $targetPath = Join-Path $resolvedDestination $targetName
            Move-Item -LiteralPath (Join-Path $stageRoot $targetName) -Destination $targetPath
            $movedTargets += $targetPath
        }
    }
    catch {
        foreach ($movedTarget in @($movedTargets | Sort-Object -Descending)) {
            if (Test-Path -LiteralPath $movedTarget) {
                Remove-Item -LiteralPath $movedTarget -Recurse -Force
            }
        }
        throw
    }
    finally {
        if (Test-Path -LiteralPath $stageRoot) {
            Remove-Item -LiteralPath $stageRoot -Recurse -Force
        }
    }

    return [pscustomobject]@{
        status = 'installed'
        adapter = $Adapter
        destinationRoot = $resolvedDestination
        profileSkillCount = $selectedSkills.Count
        installedSkillCount = $selectedSkills.Count + 1
    }
}

Export-ModuleMember -Function @(
    'Install-VoidAgentProfileAdapter',
    'Test-VoidAgentAdapterRegistry'
)
