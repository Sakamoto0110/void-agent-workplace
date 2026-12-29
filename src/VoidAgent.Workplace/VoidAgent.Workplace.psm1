Set-StrictMode -Version Latest

# Not forced: Adapters imports this module, and a forced nested import would unload
# Binding from a caller that already imported it.
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Binding\VoidAgent.Binding.psm1')
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Versioning\VoidAgent.Versioning.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1') -Force

$script:infrastructureRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$script:governanceDirectoryName = '.governance'
. (Join-Path $PSScriptRoot 'Root.ps1')
$script:pathComparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
    [StringComparison]::OrdinalIgnoreCase
} else { [StringComparison]::Ordinal }

function Get-VoidAgentWorkplaceSchemaPath {
    param([Parameter(Mandatory = $true)][string]$Name)

    return Join-Path $script:infrastructureRoot "schemas/platform/$Name.schema.json"
}

function New-VoidAgentWorkplaceFinding {
    param(
        [Parameter(Mandatory = $true)][string]$Code,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$ProfileId
    )

    return [pscustomobject]@{
        code = $Code
        profileId = if ($ProfileId) { $ProfileId } else { $null }
        message = $Message
    }
}

function Read-VoidAgentWorkplaceDefinition {
    param(
        [Parameter(Mandatory = $true)][string]$WorkplacesPath,
        [Parameter(Mandatory = $true)][string]$WorkplaceId
    )

    # The ID may come from a machine-local registry, so it must not reach a path unchecked.
    if ($WorkplaceId -cnotmatch '^[a-z0-9][a-z0-9-]*$') {
        throw "Workplace ID '$WorkplaceId' is not valid."
    }
    $path = Join-Path (Join-Path $WorkplacesPath $WorkplaceId) 'workplace.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Workplace '$WorkplaceId' was not found at '$path'."
    }
    $hash = Get-VoidAgentFileHash -Path $path
    Assert-VoidAgentJsonDocument -Path $path -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'workplace') | Out-Null
    $definition = (Read-VoidAgentJsonFile -Path $path).Value
    if ((Get-VoidAgentFileHash -Path $path) -cne $hash) { throw "Workplace '$WorkplaceId' changed while being read." }
    if ([string]$definition.id -cne $WorkplaceId) {
        throw "Workplace path '$WorkplaceId' contains workplace ID '$($definition.id)'."
    }
    $profileIds = @($definition.members | ForEach-Object { [string]$_.profileId })
    if (@($profileIds | Sort-Object -Unique -CaseSensitive).Count -ne $profileIds.Count) {
        throw "Workplace '$WorkplaceId' declares a member profile more than once."
    }

    return [pscustomobject]@{ Path = [IO.Path]::GetFullPath($path); Sha256 = $hash; Value = $definition }
}

function Get-VoidAgentWorkplaceGovernance {
    param($Definition, [string]$WorkplacePath, $Repositories)

    $declaration = $Definition.PSObject.Properties['governance']
    if ($null -eq $declaration) { return }
    $findings = [Collections.Generic.List[object]]::new()
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $authority = @(foreach ($entry in $declaration.Value.authority.PSObject.Properties | Sort-Object Name -CaseSensitive) {
        try {
            $path = Resolve-VoidAgentContainedPath -Root $WorkplacePath -RelativePath ([string]$entry.Value)
            foreach ($repository in $Repositories) {
                $prefix = $repository.Root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
                if ($path.StartsWith($prefix, $comparison)) {
                    throw "Workspace authority belongs outside member repositories: '$($entry.Value)'."
                }
            }
            $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if ($file.PSIsContainer) { throw "Expected an authority file: '$path'." }
            for ($item = $file; $null -ne $item; $item = if ($item -is [IO.FileInfo]) { $item.Directory } else { $item.Parent }) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    throw "Authority must not cross a symbolic link or junction: '$path'."
                }
            }
            [pscustomobject]@{ role = $entry.Name; relativePath = [string]$entry.Value; path = $path }
        }
        catch {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'workspace_authority_invalid' `
                -Message "Workspace authority '$($entry.Name)' failed: $($_.Exception.Message)"))
        }
    })
    $blocked = $declaration.Value.PSObject.Properties['blockedOperations']
    return [pscustomobject]@{
        Authority = $authority
        BlockedOperations = @(if ($null -ne $blocked) { $blocked.Value })
        Findings = @($findings)
    }
}

# Checks what the definition and member profiles say, independent of any folder.
function Get-VoidAgentWorkplaceProfileAlignment {
    param(
        [Parameter(Mandatory = $true)]$Definition,
        [Parameter(Mandatory = $true)][string]$ProfilesPath,
        [Parameter(Mandatory = $true)][string]$PlatformVersion
    )

    $findings = [Collections.Generic.List[object]]::new()
    if ($PlatformVersion -cne [string]$Definition.platformVersion) {
        $findings.Add((New-VoidAgentWorkplaceFinding -Code 'platform_version_mismatch' `
            -Message "The workplace pins platform '$($Definition.platformVersion)', but this runtime is '$PlatformVersion'."))
    }

    $members = @(foreach ($declared in @($Definition.members)) {
        $profileId = [string]$declared.profileId
        $member = [pscustomobject]@{
            ProfileId = $profileId
            RemoteName = [string]$declared.remoteName
            Record = $null
            Capabilities = $null
            LegacyDeployment = $false
            LegacyCleanup = $false
            Repository = $null
            RemoteIdentity = $null
        }
        try {
            $member.Record = Read-VoidAgentProfile -ProfilesPath $ProfilesPath -ProfileId $profileId
            $profile = $member.Record.Value
            if ([string]$profile.revision -cne [string]$Definition.profileRevision) {
                $findings.Add((New-VoidAgentWorkplaceFinding -Code 'profile_revision_mismatch' -ProfileId $profileId `
                    -Message "Profile '$profileId' is at revision '$($profile.revision)', but the workplace pins '$($Definition.profileRevision)'."))
            }
            $compositionPath = Resolve-VoidAgentContainedPath -Root (Split-Path -Parent $member.Record.Path) `
                -RelativePath ([string]$profile.composition)
            Assert-VoidAgentJsonDocument -Path $compositionPath `
                -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'profile-composition') | Out-Null
            $composition = (Read-VoidAgentJsonFile -Path $compositionPath).Value
            if ([string]$composition.profileId -cne $profileId -or
                [string]$composition.profileRevision -cne [string]$profile.revision) {
                $findings.Add((New-VoidAgentWorkplaceFinding -Code 'composition_mismatch' -ProfileId $profileId `
                    -Message "The composition of profile '$profileId' does not match its identity and revision."))
            }
            $effective = @(Get-VoidAgentEffectiveCapabilities $composition.capabilities)
            $member.LegacyDeployment = $effective.Count -lt $composition.capabilities.Count
            $member.LegacyCleanup = @($composition.capabilities | Where-Object { $_.id -ceq 'workspace-cleanup' -and $_.version -ceq '2' }).Count -eq 1
            $member.Capabilities = @($effective | ForEach-Object { "$($_.id)/$($_.version)" } | Sort-Object -CaseSensitive)
        }
        catch {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'profile_unavailable' -ProfileId $profileId `
                -Message $_.Exception.Message))
        }
        $member
    })

    $capabilitySets = @($members | Where-Object { $null -ne $_.Capabilities } |
        Group-Object -CaseSensitive -Property { $_.Capabilities -join ', ' })
    if ($capabilitySets.Count -gt 1) {
        $description = @($capabilitySets | ForEach-Object {
            "$(@($_.Group | ForEach-Object { $_.ProfileId }) -join ', '): [$($_.Name)]"
        }) -join '; '
        $findings.Add((New-VoidAgentWorkplaceFinding -Code 'capabilities_mismatch' `
            -Message "Member profiles select different capabilities. $description"))
    }

    return [pscustomobject]@{ Findings = @($findings); Members = $members }
}

function Get-VoidAgentWorkplaceRepositories {
    param([Parameter(Mandatory = $true)][string]$WorkplacePath, [ref]$Declaration)

    # A folder that could not be listed must not read as having no repositories.
    $ErrorActionPreference = 'Stop'
    $root = [IO.Path]::GetFullPath($WorkplacePath)
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        throw "Workplace folder '$root' does not exist."
    }
    $manifest = $null
    if (Test-Path -LiteralPath (Join-Path $root '.git')) {
        $manifest = Get-VoidAgentWorkspaceRootRecord $root
    } elseif ((Test-Path -LiteralPath (Join-Path $root 'composition.json')) -and
        (Test-Path -LiteralPath (Join-Path $root 'workplace.json'))) {
        throw 'The declared workspace is missing its root Git repository.'
    }
    if ($Declaration) { $Declaration.Value = $manifest }

    return @(foreach ($child in @(Get-ChildItem -LiteralPath $root -Directory -Force | Sort-Object Name)) {
        if ($child.Name.Equals($script:governanceDirectoryName, $script:pathComparison)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $child.FullName '.git'))) { continue }
        if ($manifest) {
            $source = @($manifest.sources | Where-Object folder -CEQ $child.Name)
            if ($source.Count -ne 1 -or ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                !(Test-Path -LiteralPath (Join-Path $child.FullName '.git') -PathType Container) -or
                ([IO.File]::GetAttributes((Join-Path $child.FullName '.git')) -band [IO.FileAttributes]::ReparsePoint) -or
                ([IO.File]::GetAttributes((Join-Path $child.FullName '.git/config')) -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Unexpected or linked workspace member '$($child.Name)'."
            }
        }
        $repository = [pscustomobject]@{ Name = $child.Name; Root = $child.FullName; Remotes = @(); Error = $null
            DeclaredId = if ($manifest) { $source[0].id } }
        try {
            # A broken .git would otherwise resolve to an enclosing repository and adopt its identity.
            $relativeToTop = @(& git -C $child.FullName rev-parse --show-cdup 2>$null)
            if ($LASTEXITCODE -ne 0 -or ($relativeToTop -join '')) {
                throw "Folder '$($child.FullName)' contains .git but is not a repository root."
            }
            $context = Get-VoidAgentRepositoryContext -RepositoryPath $child.FullName
            if ($manifest) {
                $urls = @(& git --no-optional-locks --no-lazy-fetch -C $child.FullName remote get-url --all origin 2>$null)
                if ($LASTEXITCODE -or $urls.Count -ne 1 -or !$context.Root.Equals($child.FullName,$script:pathComparison) -or
                    ($urls[0] -creplace '\.git$','') -cne ($source[0].repository -creplace '\.git$','')) {
                    throw "The checkout for '$($child.Name)' differs from the declared owner."
                }
            }
            $repository.Root = $context.Root
            $repository.Remotes = @($context.Remotes)
        }
        catch { $repository.Error = $_.Exception.Message }
        $repository
    })
}

function Get-VoidAgentGovernanceDirectory {
    param([Parameter(Mandatory)][string]$Root)

    for ($path = $Root; $path; $path = [IO.Path]::GetDirectoryName($path)) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Governance cannot traverse a reparse point at '$path'."
        }
    }
    $governancePath = Join-Path $Root $script:governanceDirectoryName
    try {
        $directory = Get-Item -LiteralPath $governancePath -Force -ErrorAction Stop
    }
    catch [System.Management.Automation.ItemNotFoundException] {
        return [pscustomobject]@{ Path = $governancePath; Exists = $false }
    }
    if (-not $directory.PSIsContainer -or ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Governance path '$($directory.FullName)' must be a regular directory."
    }
    return [pscustomobject]@{ Path = $directory.FullName; Exists = $true }
}

function Resolve-VoidAgentGovernanceLayout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Project', 'Workspace')][string]$Type,
        [Parameter(Mandatory)][string]$Root
    )

    $rootItem = Get-Item -LiteralPath $Root -Force -ErrorAction Stop
    if (-not $rootItem.PSIsContainer -or $rootItem.PSProvider.Name -ne 'FileSystem') {
        throw "Governance root '$Root' must be a filesystem directory."
    }
    $rootPath = $rootItem.FullName
    $governance = Get-VoidAgentGovernanceDirectory -Root $rootPath
    $members = @()
    if ($Type -eq 'Project') {
        $repository = Get-VoidAgentRepositoryContext -RepositoryPath $rootPath
        if (-not $repository.Root.Equals($rootPath, $script:pathComparison)) {
            throw "Project root '$rootPath' must be the Git repository root '$($repository.Root)'."
        }
    } else {
        $members = @(foreach ($repository in (Get-VoidAgentWorkplaceRepositories -WorkplacePath $rootPath)) {
            if ($repository.Error) { throw $repository.Error }
            $projectGovernance = Get-VoidAgentGovernanceDirectory -Root $repository.Root
            [pscustomobject]@{
                root = $repository.Root
                governancePath = $projectGovernance.Path
                governanceExists = $projectGovernance.Exists
                authorityOrder = @(
                    if ($projectGovernance.Exists) { $projectGovernance.Path }
                    if ($governance.Exists) { $governance.Path }
                )
            }
        })
    }
    return [pscustomobject]@{
        type = $Type.ToLowerInvariant()
        root = $rootPath
        governancePath = $governance.Path
        governanceExists = $governance.Exists
        members = $members
    }
}

function ConvertTo-VoidAgentWorkplaceRepositoryView {
    param($Repositories)

    return @(foreach ($repository in @($Repositories)) {
        [pscustomobject]@{
            name = $repository.Name
            remotes = @($repository.Remotes | ForEach-Object { [pscustomobject]@{ name = $_.Name; identity = $_.Identity } })
        }
    })
}

function Get-VoidAgentWorkplaceMembershipFindings {
    param(
        [Parameter(Mandatory = $true)]$Members,
        $Repositories
    )

    $findings = [Collections.Generic.List[object]]::new()
    $matched = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($member in @($Members | Where-Object { $null -ne $_.Record })) {
        $accepted = @($member.Record.Value.acceptedRemoteIdentities)
        $candidates = @(foreach ($repository in @($Repositories)) {
            if ($repository.DeclaredId -and $repository.DeclaredId -cne $member.ProfileId) { continue }
            $remote = @($repository.Remotes | Where-Object { $_.Name -ceq $member.RemoteName -and $accepted -ccontains $_.Identity })
            if ($remote.Count -eq 1) {
                [pscustomobject]@{ Repository = $repository; Identity = [string]$remote[0].Identity }
            }
        })
        foreach ($candidate in $candidates) { [void]$matched.Add($candidate.Repository.Name) }
        if ($candidates.Count -eq 0) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_missing' -ProfileId $member.ProfileId `
                -Message "No repository in the folder has remote '$($member.RemoteName)' with an identity accepted by profile '$($member.ProfileId)'."))
        }
        elseif ($candidates.Count -gt 1) {
            $names = @($candidates | ForEach-Object { $_.Repository.Name }) -join ', '
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_duplicated' -ProfileId $member.ProfileId `
                -Message "Profile '$($member.ProfileId)' matches more than one repository: $names."))
        }
        else {
            $member.Repository = $candidates[0].Repository
            $member.RemoteIdentity = $candidates[0].Identity
        }
    }
    foreach ($repository in @($Repositories)) {
        if ($repository.Error) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'repository_unreadable' `
                -Message "Repository '$($repository.Name)' could not be read: $($repository.Error)"))
        }
        elseif (-not $matched.Contains($repository.Name)) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'unexpected_repository' `
                -Message "Repository '$($repository.Name)' is in the folder but is not a declared member of the workplace."))
        }
    }

    return @($findings)
}

function Get-VoidAgentWorkplacePackageFindings {
    param(
        [Parameter(Mandatory = $true)]$Definition,
        [Parameter(Mandatory = $true)]$Members,
        [string[]]$PackageRoot = @()
    )

    $findings = [Collections.Generic.List[object]]::new()
    $counts = @{}
    $agents = [Collections.Generic.SortedSet[string]]::new([StringComparer]::Ordinal)
    foreach ($root in $PackageRoot) {
        $path = Join-Path $root 'void-package.json'
        $validation = Test-VoidAgentJsonDocument -Path $path -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'package-manifest')
        if (-not $validation.Valid) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_invalid' `
                -Message "Package '$root' is not valid: $($validation.Errors -join ' | ')"))
            continue
        }
        $package = (Read-VoidAgentJsonFile -Path $path).Value
        $profileId = [string]$package.profileId
        $agentId = [string]$package.agentId
        $member = @($Members | Where-Object { $_.ProfileId -ceq $profileId })
        if ($member.Count -eq 0) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_unexpected' -ProfileId $profileId `
                -Message "Package '$root' is for profile '$profileId', which is not a workplace member."))
            continue
        }
        [void]$agents.Add($agentId)
        $key = "$agentId/$profileId"
        $counts[$key] = 1 + [int]$counts[$key]
        if ([string]$package.profileRevision -cne [string]$Definition.profileRevision) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_profile_revision_mismatch' -ProfileId $profileId `
                -Message "Package '$root' has profile revision '$($package.profileRevision)', but the workplace pins '$($Definition.profileRevision)'."))
        }
        if ([string]$package.platformVersion -cne [string]$Definition.platformVersion) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_platform_mismatch' -ProfileId $profileId `
                -Message "Package '$root' has platform '$($package.platformVersion)', but the workplace pins '$($Definition.platformVersion)'."))
        }
        # Only a profile with the original selection can own a historical package.
        $declared = if (($member[0].LegacyDeployment -or 'workspace-deployment' -cnotin $package.capabilities.id) -and
                        ($member[0].LegacyCleanup -or 'workspace-cleanup' -cnotin $package.capabilities.id)) {
            Get-VoidAgentEffectiveCapabilities $package.capabilities
        } else { $package.capabilities }
        $packaged = @($declared | ForEach-Object { "$($_.id)/$($_.version)" } | Sort-Object -CaseSensitive)
        if (($packaged -join ', ') -cne (@($member[0].Capabilities) -join ', ')) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_capabilities_mismatch' -ProfileId $profileId `
                -Message "Package '$root' capabilities differ from profile '$profileId'."))
        }
        if ($package.PSObject.Properties.Name -contains 'workplace' -and
            ([string]$package.workplace.id -cne [string]$Definition.id -or
             [string]$package.workplace.revision -cne [string]$Definition.revision)) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_workplace_mismatch' -ProfileId $profileId `
                -Message "Package '$root' is for workplace '$($package.workplace.id)' revision '$($package.workplace.revision)'."))
        }
    }
    foreach ($agentId in $agents) {
        foreach ($member in @($Members)) {
            $count = [int]$counts["$agentId/$($member.ProfileId)"]
            if ($count -eq 0) {
                $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_missing' -ProfileId $member.ProfileId `
                    -Message "Packages for agent '$agentId' were given, but none is for profile '$($member.ProfileId)'."))
            }
            elseif ($count -gt 1) {
                $findings.Add((New-VoidAgentWorkplaceFinding -Code 'package_duplicated' -ProfileId $member.ProfileId `
                    -Message "More than one package for agent '$agentId' is for profile '$($member.ProfileId)'."))
            }
        }
    }

    return [pscustomobject]@{
        Findings = @($findings)
        View = [pscustomobject]@{ checked = (@($PackageRoot).Count -gt 0); agents = @($agents) }
    }
}

function New-VoidAgentWorkplaceResult {
    param(
        [Parameter(Mandatory = $true)][Collections.IDictionary]$First,
        [Parameter(Mandatory = $true)][Collections.IDictionary]$Rest
    )

    $result = [ordered]@{}
    foreach ($part in @($First, $Rest)) {
        foreach ($key in $part.Keys) { $result[$key] = $part[$key] }
    }
    return [pscustomobject]$result
}

function Get-VoidAgentWorkplaceMemberView {
    param([Parameter(Mandatory = $true)]$Members)

    return @(foreach ($member in @($Members)) {
        [pscustomobject]@{
            profileId = $member.ProfileId
            remoteName = $member.RemoteName
            remoteIdentity = $member.RemoteIdentity
            repositoryRoot = if ($member.Repository) { $member.Repository.Root } else { $null }
            profilePath = if ($member.Record) { $member.Record.Path } else { $null }
        }
    })
}

function Get-VoidAgentWorkplacePinKey {
    param($Pins)

    return @(@($Pins) | ForEach-Object { "$($_.remoteName)`n$($_.remoteIdentity)" } | Sort-Object -CaseSensitive) -join "`n`n"
}

function Read-VoidAgentCurrentWorkplaceBindings {
    param([Parameter(Mandatory = $true)][string]$BindingsPath)

    $path = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $BindingsPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @() }
    Assert-VoidAgentJsonDocument -Path $path -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'workplace-bindings') | Out-Null
    return @((Read-VoidAgentJsonFile -Path $path).Value.workplaceBindings)
}

function Get-VoidAgentRuntimePlatformVersion {
    $version = Read-VoidAgentVersion -Path (Join-Path $script:infrastructureRoot 'version.json') `
        -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'version')
    return [string]$version.version
}

function Resolve-VoidAgentWorkplaceBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WorkplacePath,
        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),
        [string]$ProfilesPath = (Join-Path $script:infrastructureRoot 'profiles'),
        [string]$WorkplacesPath = (Join-Path $script:infrastructureRoot 'workplaces'),
        [string[]]$PackageRoot = @(),
        [string]$InspectionRoot,
        [hashtable]$InspectionSelection,
        [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
    )

    $manifest = $null
    $repositories = @(Get-VoidAgentWorkplaceRepositories -WorkplacePath $WorkplacePath -Declaration ([ref]$manifest))
    $present = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($repository in @($repositories)) {
        foreach ($remote in @($repository.Remotes)) { [void]$present.Add("$($remote.Name)`n$($remote.Identity)") }
    }
    $stop = {
        param([string]$Status)
        [pscustomobject]@{
            status = $Status
            workplacePath = [IO.Path]::GetFullPath($WorkplacePath)
            repositories = @(ConvertTo-VoidAgentWorkplaceRepositoryView -Repositories $repositories)
            workplaceBindingsPath = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $BindingsPath
        }
    }

    $entries = @(Read-VoidAgentCurrentWorkplaceBindings -BindingsPath $BindingsPath)
    $overlapping = @($entries | Where-Object {
        @($_.members | Where-Object { $present.Contains("$($_.remoteName)`n$($_.remoteIdentity)") }).Count -gt 0
    })
    $exact = @($overlapping | Where-Object {
        $entry = $_
        @($repositories).Count -eq @($entry.members).Count -and
        @($entry.members | Where-Object { -not $present.Contains("$($_.remoteName)`n$($_.remoteIdentity)") }).Count -eq 0
    })
    $selected = @(if ($exact.Count -gt 0) { $exact } else { $overlapping })
    if ($selected.Count -eq 0) { return & $stop 'workplace_binding_required' }
    if ($selected.Count -gt 1) { return & $stop 'workplace_binding_ambiguous' }
    $entry = $selected[0]

    $definitionRecord = Read-VoidAgentWorkplaceDefinition -WorkplacesPath $WorkplacesPath -WorkplaceId ([string]$entry.workplaceId)
    if ($manifest -and $manifest.workplaceSha256 -cne $definitionRecord.Sha256) {
        throw 'The active workplace projection differs from the committed workspace declaration.'
    }
    $definition = $definitionRecord.Value
    if ([string]$definition.revision -cne [string]$entry.workplaceRevision) {
        return [pscustomobject]@{
            status = 'workplace_revision_mismatch'
            workplacePath = [IO.Path]::GetFullPath($WorkplacePath)
            workplaceId = [string]$definition.id
            expectedRevision = [string]$entry.workplaceRevision
            actualRevision = [string]$definition.revision
            definitionPath = $definitionRecord.Path
        }
    }

    if ($InspectionSelection -and !$InspectionRoot) { throw 'Selection inspection requires a runtime root.' }
    $alignment = Get-VoidAgentWorkplaceProfileAlignment -Definition $definition -ProfilesPath $ProfilesPath `
        -PlatformVersion $(if ($InspectionRoot) {
            if ($CompatibilityScope -ne 'Common' -or $PackageRoot.Count) { throw 'An external root is only valid for membership inspection.' }
            $hostVersion = (Read-VoidAgentVersion -Path (Join-Path $InspectionRoot 'version.json') -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'version')).version
            if ($InspectionSelection -and $hostVersion -cne $InspectionSelection.platformVersion) {
                . (Join-Path $PSScriptRoot '../VoidAgent.Filesystem/Storage.ps1')
                $mode = Get-VawGenerationContext $InspectionRoot
                if (!$mode.inspectionOnly -or $mode.selectedVersion -cne $InspectionSelection.platformVersion -or
                    ![IO.Path]::GetFullPath($WorkplacePath).Equals([IO.Path]::GetFullPath($InspectionSelection.workplacePath),$script:pathComparison)) {
                    throw 'The requested workspace has no supported generation for inspection.'
                }
                $verified = Test-VawGenerationInventory $InspectionRoot $InspectionSelection
                if ($definition.id -cne $verified.workplaceId -or $definition.revision -cne $InspectionSelection.workplaceRevision -or
                    $definition.profileRevision -cne $InspectionSelection.profileRevision) {
                    throw 'The workspace or profile revision differs from the selected generation.'
                }
                $mode.selectedVersion
            } else { $hostVersion }
        } else { Get-VoidAgentRuntimePlatformVersion })
    $members = $alignment.Members
    $findings = [Collections.Generic.List[object]]::new()
    foreach ($finding in @($alignment.Findings)) { $findings.Add($finding) }
    foreach ($finding in @(Get-VoidAgentWorkplaceMembershipFindings -Members $members -Repositories $repositories)) { $findings.Add($finding) }

    $governance = Get-VoidAgentWorkplaceGovernance -Definition $definition -WorkplacePath $WorkplacePath -Repositories $repositories
    if ($null -ne $governance) {
        foreach ($finding in $governance.Findings) { $findings.Add($finding) }
    }

    $expectedStatus = if ($CompatibilityScope -eq 'All') { 'bound' } else { 'bound_scoped' }
    foreach ($member in @($members | Where-Object { $null -ne $_.Repository })) {
        try {
            $project = Resolve-VoidAgentBinding -RepositoryPath $member.Repository.Root -BindingsPath $BindingsPath `
                -ProfilesPath $ProfilesPath -CompatibilityScope $CompatibilityScope -RemoteOnly
            if ([string]$project.status -cne $expectedStatus) {
                $detail = if ($project.PSObject.Properties.Name -contains 'missingPaths') {
                    " Missing: $(@($project.missingPaths) -join ', ')."
                } else { '' }
                $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_binding_invalid' -ProfileId $member.ProfileId `
                    -Message "The project binding of '$($member.ProfileId)' resolved as '$($project.status)'.$detail"))
            }
            elseif ([string]$project.profileId -cne $member.ProfileId -or [string]$project.remoteName -cne $member.RemoteName) {
                $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_binding_invalid' -ProfileId $member.ProfileId `
                    -Message "The repository of '$($member.ProfileId)' is bound to profile '$($project.profileId)' through remote '$($project.remoteName)'."))
            }
        }
        catch {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_binding_invalid' -ProfileId $member.ProfileId `
                -Message $_.Exception.Message))
        }
    }

    if (@($members | Where-Object { $null -eq $_.Repository }).Count -eq 0) {
        $actualPins = @($members | ForEach-Object { [pscustomobject]@{ remoteName = $_.RemoteName; remoteIdentity = $_.RemoteIdentity } })
        if ((Get-VoidAgentWorkplacePinKey $actualPins) -cne (Get-VoidAgentWorkplacePinKey @($entry.members))) {
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_pin_mismatch' `
                -Message "The members found differ from those pinned when workplace '$($definition.id)' was registered."))
        }
    }

    $packages = Get-VoidAgentWorkplacePackageFindings -Definition $definition -Members $members -PackageRoot $PackageRoot
    foreach ($finding in @($packages.Findings)) { $findings.Add($finding) }

    $common = [ordered]@{
        workplacePath = [IO.Path]::GetFullPath($WorkplacePath)
        workplaceId = [string]$definition.id
        workplaceRevision = [string]$definition.revision
        definitionPath = $definitionRecord.Path
        compatibilityScope = $CompatibilityScope.ToLowerInvariant()
        members = @(Get-VoidAgentWorkplaceMemberView -Members $members)
        packages = $packages.View
    }
    if ($findings.Count -gt 0) {
        return New-VoidAgentWorkplaceResult -First ([ordered]@{ status = 'workplace_misaligned'; findings = @($findings) }) -Rest $common
    }
    if ($null -ne $governance) {
        $common['governance'] = [pscustomobject]@{
            authority = $governance.Authority
            blockedOperations = $governance.BlockedOperations
            definitionSha256 = $definitionRecord.Sha256
        }
    }
    return New-VoidAgentWorkplaceResult -Rest $common -First ([ordered]@{
        status = if ($CompatibilityScope -eq 'All') { 'workplace_bound' } else { 'workplace_bound_scoped' }
        platformVersion = [string]$definition.platformVersion
        profileRevision = [string]$definition.profileRevision
        capabilities = @($members[0].Capabilities)
    })
}

# Everything a registration must verify, for a definition that may not be written yet.
function Get-VoidAgentWorkplaceRegistrationCheck {
    param(
        [Parameter(Mandatory = $true)]$Definition,
        [string]$DefinitionSha256,
        [Parameter(Mandatory = $true)][string]$WorkplacePath,
        [Parameter(Mandatory = $true)][string]$BindingsPath,
        [Parameter(Mandatory = $true)][string]$ProfilesPath,
        [string[]]$PackageRoot = @(),
        [switch]$Force,
        [Parameter(Mandatory = $true)][string]$CompatibilityScope
    )

    $manifest = $null
    $repositories = @(Get-VoidAgentWorkplaceRepositories -WorkplacePath $WorkplacePath -Declaration ([ref]$manifest))
    if ($manifest -and $manifest.workplaceSha256 -cne $DefinitionSha256) {
        throw 'Review the Git workspace declaration and its installed projection before changing membership.'
    }
    $alignment = Get-VoidAgentWorkplaceProfileAlignment -Definition $Definition -ProfilesPath $ProfilesPath `
        -PlatformVersion (Get-VoidAgentRuntimePlatformVersion)
    $members = $alignment.Members
    $findings = [Collections.Generic.List[object]]::new()
    foreach ($finding in @($alignment.Findings)) { $findings.Add($finding) }
    foreach ($finding in @(Get-VoidAgentWorkplaceMembershipFindings -Members $members -Repositories $repositories)) { $findings.Add($finding) }
    $governance = Get-VoidAgentWorkplaceGovernance -Definition $Definition -WorkplacePath $WorkplacePath -Repositories $repositories
    if ($null -ne $governance) {
        foreach ($finding in $governance.Findings) { $findings.Add($finding) }
    }
    foreach ($member in @($members | Where-Object { $null -ne $_.Repository })) {
        $compatibility = Test-VoidAgentProfileCompatibility -RepositoryRoot $member.Repository.Root `
            -Profile $member.Record.Value -CompatibilityScope $CompatibilityScope
        if (-not $compatibility.Compatible) {
            $problems = @($compatibility.MissingPaths) + @($compatibility.InvalidPaths)
            $findings.Add((New-VoidAgentWorkplaceFinding -Code 'member_incompatible' -ProfileId $member.ProfileId `
                -Message "Profile '$($member.ProfileId)' is incompatible with its repository: $($problems -join ', ')."))
        }
    }
    $packages = Get-VoidAgentWorkplacePackageFindings -Definition $Definition -Members $members -PackageRoot $PackageRoot
    foreach ($finding in @($packages.Findings)) { $findings.Add($finding) }

    $conflicts = [Collections.Generic.List[string]]::new()
    $missingProjectBinding = $false
    $pins = @()
    $entries = @(Read-VoidAgentCurrentWorkplaceBindings -BindingsPath $BindingsPath)
    if ($findings.Count -eq 0) {
        $projectRegistry = Read-VoidAgentBindings -BindingsPath $BindingsPath
        $projectBindings = if ($null -ne $projectRegistry) { @($projectRegistry.bindings) } else { @() }
        foreach ($member in @($members)) {
            $current = $false
            foreach ($remote in @($member.Repository.Remotes)) {
                foreach ($binding in @($projectBindings | Where-Object {
                    [string]$_.remoteName -ceq [string]$remote.Name -and [string]$_.remoteIdentity -ceq [string]$remote.Identity
                })) {
                    if ([string]$remote.Name -cne $member.RemoteName) {
                        $conflicts.Add("Remote '$($remote.Name)' of '$($member.ProfileId)' has its own project binding, which would make resolution ambiguous.")
                    }
                    elseif ([string]$binding.profileId -ceq $member.ProfileId -and
                        [string]$binding.profileRevision -ceq [string]$Definition.profileRevision) {
                        $current = $true
                    }
                    elseif (-not $Force) {
                        $conflicts.Add("Remote '$($remote.Name)' of '$($member.ProfileId)' is bound to '$($binding.profileId)' revision '$($binding.profileRevision)'. Use -Force to replace it.")
                    }
                }
            }
            if (-not $current) { $missingProjectBinding = $true }
        }
        $pins = @($members | ForEach-Object { [pscustomobject]@{ remoteName = $_.RemoteName; remoteIdentity = $_.RemoteIdentity } })
        $pinKey = Get-VoidAgentWorkplacePinKey $pins
        foreach ($other in @($entries | Where-Object { [string]$_.workplaceId -cne [string]$Definition.id })) {
            if ((Get-VoidAgentWorkplacePinKey @($other.members)) -ceq $pinKey) {
                $conflicts.Add("Workplace '$($other.workplaceId)' is registered with the same members, which would make resolution ambiguous.")
            }
        }
    }

    return [pscustomobject]@{
        Findings = @($findings)
        Conflicts = @($conflicts)
        Members = $members
        Packages = $packages.View
        Pins = $pins
        Entries = $entries
        MissingProjectBinding = $missingProjectBinding
    }
}

# The workplace entry goes last, so an interruption can only leave it unbound.
function Write-VoidAgentWorkplaceRegistration {
    param(
        [Parameter(Mandatory = $true)]$Definition,
        [Parameter(Mandatory = $true)]$Check,
        [Parameter(Mandatory = $true)][string]$BindingsPath,
        [Parameter(Mandatory = $true)][string]$ProfilesPath,
        [switch]$Force,
        [Parameter(Mandatory = $true)][string]$CompatibilityScope
    )

    foreach ($member in @($Check.Members)) {
        Register-VoidAgentBinding -RepositoryPath $member.Repository.Root -RemoteName $member.RemoteName `
            -ProfileId $member.ProfileId -ProfileRevision ([string]$Definition.profileRevision) `
            -BindingsPath $BindingsPath -ProfilesPath $ProfilesPath -Force:$Force `
            -CompatibilityScope $CompatibilityScope -Confirm:$false | Out-Null
    }
    $kept = @($Check.Entries | Where-Object { [string]$_.workplaceId -cne [string]$Definition.id })
    $added = [pscustomobject]@{
        workplaceId = [string]$Definition.id
        workplaceRevision = [string]$Definition.revision
        members = @($Check.Pins)
    }
    $registry = [pscustomobject]@{
        schemaVersion = 1
        workplaceBindings = @(@($kept) + $added | Sort-Object workplaceId)
    }
    Write-VoidAgentJsonFile -Path (Get-VoidAgentWorkplaceBindingsPath -BindingsPath $BindingsPath) `
        -Value $registry -Depth 10 -Confirm:$false | Out-Null
}

function Register-VoidAgentWorkplaceBinding {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$WorkplacePath,
        [Parameter(Mandatory = $true)][string]$WorkplaceId,
        [Parameter(Mandatory = $true)][string]$WorkplaceRevision,
        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),
        [string]$ProfilesPath = (Join-Path $script:infrastructureRoot 'profiles'),
        [string]$WorkplacesPath = (Join-Path $script:infrastructureRoot 'workplaces'),
        [string[]]$PackageRoot = @(),
        [switch]$Force,
        [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
    )

    $record = Read-VoidAgentWorkplaceDefinition -WorkplacesPath $WorkplacesPath -WorkplaceId $WorkplaceId
    $definition = $record.Value
    if ([string]$definition.revision -cne $WorkplaceRevision) {
        throw "Workplace '$WorkplaceId' revision is '$($definition.revision)', not requested revision '$WorkplaceRevision'."
    }
    $check = Get-VoidAgentWorkplaceRegistrationCheck -Definition $definition -WorkplacePath $WorkplacePath `
        -BindingsPath $BindingsPath -ProfilesPath $ProfilesPath -PackageRoot $PackageRoot -Force:$Force -DefinitionSha256 $record.Sha256 `
        -CompatibilityScope $CompatibilityScope
    if (@($check.Findings).Count -gt 0) {
        return [pscustomobject]@{
            status = 'workplace_misaligned'
            workplaceId = $WorkplaceId
            workplaceRevision = $WorkplaceRevision
            compatibilityScope = $CompatibilityScope.ToLowerInvariant()
            findings = @($check.Findings)
            members = @(Get-VoidAgentWorkplaceMemberView -Members $check.Members)
            packages = $check.Packages
        }
    }

    $conflicts = [Collections.Generic.List[string]]::new()
    foreach ($conflict in @($check.Conflicts)) { $conflicts.Add($conflict) }
    $existing = @($check.Entries | Where-Object { [string]$_.workplaceId -ceq $WorkplaceId })
    if ($existing.Count -gt 1) { throw "Workplace registry contains duplicate entries for '$WorkplaceId'." }
    $unchanged = $existing.Count -eq 1 -and [string]$existing[0].workplaceRevision -ceq $WorkplaceRevision -and
        (Get-VoidAgentWorkplacePinKey @($existing[0].members)) -ceq (Get-VoidAgentWorkplacePinKey $check.Pins)
    if ($existing.Count -eq 1 -and -not $unchanged -and -not $Force) {
        $conflicts.Add("A different binding already exists for workplace '$WorkplaceId'. Use -Force to replace it.")
    }
    if ($conflicts.Count -gt 0) { throw ($conflicts -join ' ') }

    $response = [ordered]@{
        workplaceId = $WorkplaceId
        workplaceRevision = $WorkplaceRevision
        compatibilityScope = $CompatibilityScope.ToLowerInvariant()
        workplaceBindingsPath = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $BindingsPath
        members = @(Get-VoidAgentWorkplaceMemberView -Members $check.Members)
        packages = $check.Packages
    }
    if ($unchanged -and -not $check.MissingProjectBinding) {
        return New-VoidAgentWorkplaceResult -First ([ordered]@{ status = 'already_bound' }) -Rest $response
    }

    $approved = $PSCmdlet.ShouldProcess($response.workplaceBindingsPath, 'Write local workplace binding')
    if ($approved) {
        Write-VoidAgentWorkplaceRegistration -Definition $definition -Check $check -BindingsPath $BindingsPath `
            -ProfilesPath $ProfilesPath -Force:$Force -CompatibilityScope $CompatibilityScope
    }

    return New-VoidAgentWorkplaceResult -Rest $response -First ([ordered]@{
        status = if ($approved) { 'registered' } else { 'would_register' }
    })
}

function Invoke-VoidAgentWorkplaceMembershipChange {
    param(
        [Parameter(Mandatory = $true)]$Cmdlet,
        [Parameter(Mandatory = $true)]$Record,
        [Parameter(Mandatory = $true)]$Members,
        [Parameter(Mandatory = $true)][ValidateSet('add', 'remove')][string]$Operation,
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [Parameter(Mandatory = $true)][string]$RemoteName,
        [Parameter(Mandatory = $true)][string]$WorkplacePath,
        [Parameter(Mandatory = $true)][string]$BindingsPath,
        [Parameter(Mandatory = $true)][string]$ProfilesPath,
        [Parameter(Mandatory = $true)][string]$CompatibilityScope
    )

    $previousRevision = [string]$Record.Value.revision
    if ($previousRevision -cnotmatch '^[0-9]+$') {
        throw "Workplace revision '$previousRevision' is not a number, so it cannot be incremented."
    }
    $next = $Record.Value | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    $next.revision = ([bigint]$previousRevision + 1).ToString()
    $next.members = @($Members)
    Assert-VoidAgentJsonValue -Value $next -SchemaPath (Get-VoidAgentWorkplaceSchemaPath 'workplace') | Out-Null

    $pinned = @(Read-VoidAgentCurrentWorkplaceBindings -BindingsPath $BindingsPath |
        Where-Object { [string]$_.workplaceId -ceq [string]$next.id })
    if (@($pinned | Where-Object { [string]$_.workplaceRevision -cne $previousRevision }).Count -gt 0) {
        throw "This machine has workplace '$($next.id)' pinned at another revision than '$previousRevision'. Resolve that first."
    }

    $check = Get-VoidAgentWorkplaceRegistrationCheck -Definition $next -WorkplacePath $WorkplacePath `
        -BindingsPath $BindingsPath -ProfilesPath $ProfilesPath -CompatibilityScope $CompatibilityScope
    $response = [ordered]@{
        workplaceId = [string]$next.id
        profileId = $ProfileId
        previousRevision = $previousRevision
        workplaceRevision = [string]$next.revision
        definitionPath = $Record.Path
        compatibilityScope = $CompatibilityScope.ToLowerInvariant()
        workplaceBindingsPath = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $BindingsPath
        members = @(Get-VoidAgentWorkplaceMemberView -Members $check.Members)
    }
    if (@($check.Findings).Count -gt 0) {
        return New-VoidAgentWorkplaceResult -Rest $response -First ([ordered]@{
            status = 'workplace_misaligned'
            findings = @($check.Findings)
        })
    }
    if (@($check.Conflicts).Count -gt 0) { throw (@($check.Conflicts) -join ' ') }

    if (-not $Cmdlet.ShouldProcess($Record.Path, "$Operation workplace member '$ProfileId'")) {
        $preview = if ($Operation -ceq 'add') { 'would_add_member' } else { 'would_remove_member' }
        return New-VoidAgentWorkplaceResult -First ([ordered]@{ status = $preview }) -Rest $response
    }

    # Workplace membership never owns the lifetime of an independent project binding.
    # The definition precedes the registry, so an interruption fails closed as a revision mismatch.
    if ($Operation -ceq 'remove') {
        $projectRegistry = Read-VoidAgentBindings -BindingsPath $BindingsPath
        $bound = if ($null -ne $projectRegistry) {
            @($projectRegistry.bindings | Where-Object { [string]$_.profileId -ceq $ProfileId -and [string]$_.remoteName -ceq $RemoteName })
        } else { @() }
        $otherEntries = @($check.Entries | Where-Object { [string]$_.workplaceId -cne [string]$next.id })
        $shared = @($bound | Where-Object {
            $binding = $_
            @($otherEntries | Where-Object {
                @($_.members | Where-Object {
                    [string]$_.remoteName -ceq [string]$binding.remoteName -and
                    [string]$_.remoteIdentity -ceq [string]$binding.remoteIdentity
                }).Count -gt 0
            }).Count -gt 0
        })
        if ($shared.Count -gt 0) { $response.projectBinding = 'kept_for_other_workplace' }
        elseif ($bound.Count -eq 0) { $response.projectBinding = 'absent' }
        else { $response.projectBinding = 'kept' }
    }
    Write-VoidAgentJsonFile -Path $Record.Path -Value $next -Depth 10 -Confirm:$false | Out-Null
    Write-VoidAgentWorkplaceRegistration -Definition $next -Check $check -BindingsPath $BindingsPath `
        -ProfilesPath $ProfilesPath -CompatibilityScope $CompatibilityScope

    $status = if ($Operation -ceq 'add') { 'member_added' } else { 'member_removed' }
    return New-VoidAgentWorkplaceResult -First ([ordered]@{ status = $status }) -Rest $response
}

function Add-VoidAgentWorkplaceMember {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$WorkplacePath,
        [Parameter(Mandatory = $true)][string]$WorkplaceId,
        [Parameter(Mandatory = $true)][string]$ExpectedWorkplaceRevision,
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [Parameter(Mandatory = $true)][string]$RemoteName,
        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),
        [string]$ProfilesPath = (Join-Path $script:infrastructureRoot 'profiles'),
        [string]$WorkplacesPath = (Join-Path $script:infrastructureRoot 'workplaces'),
        [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
    )

    $record = Read-VoidAgentWorkplaceDefinition -WorkplacesPath $WorkplacesPath -WorkplaceId $WorkplaceId
    if ([string]$record.Value.revision -cne $ExpectedWorkplaceRevision) {
        throw "Workplace '$WorkplaceId' is at revision '$($record.Value.revision)', not expected revision '$ExpectedWorkplaceRevision'."
    }
    if (@($record.Value.members | Where-Object { [string]$_.profileId -ceq $ProfileId }).Count -gt 0) {
        throw "Profile '$ProfileId' is already a member of workplace '$WorkplaceId'."
    }
    $members = @($record.Value.members) + [pscustomobject]@{ profileId = $ProfileId; remoteName = $RemoteName }

    return Invoke-VoidAgentWorkplaceMembershipChange -Cmdlet $PSCmdlet -Record $record -Members $members -Operation add `
        -ProfileId $ProfileId -RemoteName $RemoteName -WorkplacePath $WorkplacePath -BindingsPath $BindingsPath `
        -ProfilesPath $ProfilesPath -CompatibilityScope $CompatibilityScope
}

function Remove-VoidAgentWorkplaceMember {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$WorkplacePath,
        [Parameter(Mandatory = $true)][string]$WorkplaceId,
        [Parameter(Mandatory = $true)][string]$ExpectedWorkplaceRevision,
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),
        [string]$ProfilesPath = (Join-Path $script:infrastructureRoot 'profiles'),
        [string]$WorkplacesPath = (Join-Path $script:infrastructureRoot 'workplaces'),
        [ValidateSet('All', 'Common')][string]$CompatibilityScope = 'All'
    )

    $record = Read-VoidAgentWorkplaceDefinition -WorkplacesPath $WorkplacesPath -WorkplaceId $WorkplaceId
    if ([string]$record.Value.revision -cne $ExpectedWorkplaceRevision) {
        throw "Workplace '$WorkplaceId' is at revision '$($record.Value.revision)', not expected revision '$ExpectedWorkplaceRevision'."
    }
    $removed = @($record.Value.members | Where-Object { [string]$_.profileId -ceq $ProfileId })
    if ($removed.Count -eq 0) { throw "Profile '$ProfileId' is not a member of workplace '$WorkplaceId'." }
    $members = @($record.Value.members | Where-Object { [string]$_.profileId -cne $ProfileId })
    if ($members.Count -eq 0) { throw "Profile '$ProfileId' is the only member of workplace '$WorkplaceId', which needs at least one." }

    return Invoke-VoidAgentWorkplaceMembershipChange -Cmdlet $PSCmdlet -Record $record -Members $members -Operation remove `
        -ProfileId $ProfileId -RemoteName ([string]$removed[0].remoteName) -WorkplacePath $WorkplacePath -BindingsPath $BindingsPath `
        -ProfilesPath $ProfilesPath -CompatibilityScope $CompatibilityScope
}

function Get-VoidAgentWorkplacePackagePlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$WorkplaceId,
        [Parameter(Mandatory = $true)][string]$WorkplacesPath,
        [Parameter(Mandatory = $true)][string]$ProfilesPath,
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [Parameter(Mandatory = $true)][string]$PlatformVersion
    )

    $record = Read-VoidAgentWorkplaceDefinition -WorkplacesPath $WorkplacesPath -WorkplaceId $WorkplaceId
    $definition = $record.Value
    if (@($definition.members | Where-Object { [string]$_.profileId -ceq $ProfileId }).Count -ne 1) {
        throw "Profile '$ProfileId' is not a member of workplace '$WorkplaceId'."
    }
    $alignment = Get-VoidAgentWorkplaceProfileAlignment -Definition $definition -ProfilesPath $ProfilesPath `
        -PlatformVersion $PlatformVersion
    if (@($alignment.Findings).Count -gt 0) {
        throw "Workplace '$WorkplaceId' is misaligned: $(@($alignment.Findings | ForEach-Object { $_.message }) -join ' ')"
    }

    return [pscustomobject]@{
        Id = [string]$definition.id
        Revision = [string]$definition.revision
        Root = Split-Path -Parent $record.Path
        MemberProfiles = @($alignment.Members | ForEach-Object {
            [pscustomobject]@{ Id = $_.ProfileId; Root = Split-Path -Parent $_.Record.Path }
        })
    }
}

Export-ModuleMember -Function @(
    'Assert-VoidAgentWorkspaceRoot',
    'Add-VoidAgentWorkplaceMember',
    'Get-VoidAgentWorkplacePackagePlan',
    'Register-VoidAgentWorkplaceBinding',
    'Remove-VoidAgentWorkplaceMember',
    'Resolve-VoidAgentGovernanceLayout',
    'Resolve-VoidAgentWorkplaceBinding'
)
