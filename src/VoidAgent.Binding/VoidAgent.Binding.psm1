Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
if (-not (Test-Path -LiteralPath $filesystemModule -PathType Leaf)) {
    $filesystemModule = Join-Path $PSScriptRoot 'runtime\src\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
}
Import-Module $filesystemModule -Force
. (Join-Path (Split-Path -Parent $filesystemModule) 'Storage.ps1')
$registrationModule = Join-Path (Split-Path -Parent (Split-Path -Parent $filesystemModule)) 'VoidAgent.Registration/VoidAgent.Registration.psm1'

function Read-VoidAgentBindingJson {
    param([Parameter(Mandatory = $true)][string]$Path)

    return Read-VoidAgentJsonFile -Path $Path
}

function Get-VoidAgentDefaultBindingsPath {
    [CmdletBinding()]
    param([string]$RuntimePath)

    if ($RuntimePath) {
        $runtime = (Read-VoidAgentBindingJson -Path $RuntimePath).Value
        if ($runtime.PSObject.Properties.Name -contains 'bindingsPath') {
            $installedBindings = [string]$runtime.bindingsPath
            if (-not [IO.Path]::IsPathFullyQualified($installedBindings)) {
                throw "Installed runtime '$RuntimePath' must record an absolute bindingsPath."
            }
            return $installedBindings
        }
    }

    if ($env:LOCALAPPDATA) {
        return Join-Path $env:LOCALAPPDATA 'VoidAgentWorkplace\bindings.json'
    }

    if ($env:XDG_CONFIG_HOME) {
        return Join-Path $env:XDG_CONFIG_HOME 'void-agent-workplace/bindings.json'
    }

    $userProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    return Join-Path $userProfile '.config/void-agent-workplace/bindings.json'
}

function Get-VoidAgentDefaultProfilesPath {
    [CmdletBinding()]
    param()

    return [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\profiles'))
}

function Get-VoidAgentWorkplaceBindingsPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$BindingsPath)

    return Join-Path (Split-Path -Parent ([IO.Path]::GetFullPath($BindingsPath))) 'workplace-bindings.json'
}

function ConvertTo-VoidAgentLocalIdentity {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$BasePath
    )

    $candidate = $Path
    if (-not [IO.Path]::IsPathRooted($candidate)) {
        if (-not $BasePath) {
            throw "A relative local remote requires a repository base path."
        }

        $candidate = Join-Path $BasePath $candidate
    }

    $fullPath = [IO.Path]::GetFullPath($candidate).TrimEnd('\', '/')
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $fullPath = $fullPath.ToLowerInvariant()
    }

    return 'file:' + ($fullPath -replace '\\', '/')
}

function ConvertTo-VoidAgentRemoteIdentity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RemoteUrl,

        [string]$BasePath
    )

    $value = $RemoteUrl.Trim()
    if (-not $value) {
        throw 'Remote URL cannot be empty.'
    }

    if ([IO.Path]::IsPathRooted($value)) {
        return ConvertTo-VoidAgentLocalIdentity -Path $value -BasePath $BasePath
    }

    $uri = $null
    if ([Uri]::TryCreate($value, [UriKind]::Absolute, [ref]$uri)) {
        if ($uri.IsFile) {
            return ConvertTo-VoidAgentLocalIdentity -Path $uri.LocalPath -BasePath $BasePath
        }

        if (-not $uri.Host -or -not $uri.AbsolutePath) {
            throw 'The configured remote does not identify a repository.'
        }

        $hostIdentity = $uri.DnsSafeHost.ToLowerInvariant()
        if (-not $uri.IsDefaultPort) {
            $hostIdentity += ':' + $uri.Port
        }

        $repositoryPath = [Uri]::UnescapeDataString($uri.AbsolutePath)
        $repositoryPath = ($repositoryPath -replace '\\', '/').Trim('/')
        $repositoryPath = $repositoryPath -replace '(?i)\.git$', ''
        if (-not $repositoryPath) {
            throw 'The configured remote does not identify a repository path.'
        }

        return "remote:$hostIdentity/$repositoryPath"
    }

    if ($value -match '^(?:[^@/\s]+@)?(?<host>[^:/\s]+):(?<path>.+)$') {
        $hostIdentity = $Matches.host.ToLowerInvariant()
        $repositoryPath = ($Matches.path -replace '\\', '/').Trim('/')
        $repositoryPath = $repositoryPath -replace '(?i)\.git$', ''
        if (-not $repositoryPath) {
            throw 'The configured remote does not identify a repository path.'
        }

        return "remote:$hostIdentity/$repositoryPath"
    }

    if ($BasePath) {
        return ConvertTo-VoidAgentLocalIdentity -Path $value -BasePath $BasePath
    }

    throw 'The configured remote is not a supported hosted or local Git remote.'
}

function Invoke-VoidAgentGit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments
    )

    $output = @(& git -C $RepositoryPath @Arguments 2>$null)
    if ($LASTEXITCODE -ne 0) {
        throw "Git command failed in '$RepositoryPath': git $($Arguments -join ' ')"
    }

    return $output
}

function Get-VoidAgentRepositoryContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath
    )

    $rootOutput = @(Invoke-VoidAgentGit -RepositoryPath $RepositoryPath -Arguments @('rev-parse', '--show-toplevel'))
    $root = [IO.Path]::GetFullPath([string]$rootOutput[0])
    if (Test-VawWorkspaceDeclaration $root) {
        throw "Select Workspace for '$root'. A workspace definition cannot be bound as a product."
    }
    $remoteNames = @(Invoke-VoidAgentGit -RepositoryPath $root -Arguments @('remote'))
    $remotes = @()

    foreach ($remoteName in $remoteNames) {
        if (-not $remoteName) {
            continue
        }

        $urlOutput = @(Invoke-VoidAgentGit -RepositoryPath $root -Arguments @('remote', 'get-url', [string]$remoteName))
        $identity = ConvertTo-VoidAgentRemoteIdentity -RemoteUrl ([string]$urlOutput[0]) -BasePath $root
        $remotes += [pscustomobject]@{
            Name = [string]$remoteName
            Identity = $identity
        }
    }

    return [pscustomobject]@{
        Root = $root
        Remotes = @($remotes)
    }
}

function Read-VoidAgentProfile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProfilesPath,

        [Parameter(Mandatory = $true)]
        [string]$ProfileId
    )

    $profilePath = Join-Path (Join-Path $ProfilesPath $ProfileId) 'profile.json'
    if (-not (Test-Path -LiteralPath $profilePath -PathType Leaf)) {
        throw "Profile '$ProfileId' was not found at '$profilePath'."
    }

    $profileDocument = Read-VoidAgentBindingJson -Path $profilePath
    $profile = $profileDocument.Value

    if ($profile.schemaVersion -ne 2) {
        throw "Profile '$ProfileId' has unsupported schemaVersion '$($profile.schemaVersion)'."
    }

    if ($profile.PSObject.Properties.Name -contains '$schema') {
        $schemaPath = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $profilePath) ([string]$profile.'$schema')))
        $testJson = Get-Command Test-Json -ErrorAction SilentlyContinue
        if ($null -eq $testJson -or -not $testJson.Parameters.ContainsKey('SchemaFile')) {
            throw 'Project profile schema validation requires PowerShell 7 with Test-Json -SchemaFile.'
        }
        if (-not ($profileDocument.Text | Test-Json -SchemaFile $schemaPath -ErrorAction Stop)) {
            throw "Profile '$ProfileId' does not satisfy '$schemaPath'."
        }
    }

    if ([string]$profile.id -cne $ProfileId) {
        throw "Profile path '$ProfileId' contains profile id '$($profile.id)'."
    }

    return [pscustomobject]@{
        Path = [IO.Path]::GetFullPath($profilePath)
        Value = $profile
    }
}

function Resolve-VoidAgentProjectPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )

    if ([IO.Path]::IsPathRooted($RelativePath)) {
        throw "Profile path '$RelativePath' must be relative to the repository root."
    }

    $root = [IO.Path]::GetFullPath($RepositoryRoot).TrimEnd('\', '/')
    $candidate = [IO.Path]::GetFullPath((Join-Path $root $RelativePath))
    $comparison = [StringComparison]::Ordinal
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $comparison = [StringComparison]::OrdinalIgnoreCase
    }

    $rootPrefix = $root + [IO.Path]::DirectorySeparatorChar
    if (-not $candidate.Equals($root, $comparison) -and
        -not $candidate.StartsWith($rootPrefix, $comparison)) {
        throw "Profile path '$RelativePath' escapes the repository root."
    }

    return $candidate
}

function Test-VoidAgentProfileCompatibility {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryRoot,

        [Parameter(Mandatory = $true)]
        $Profile,

        [ValidateSet('All', 'Common', 'Routes')]
        [string]$CompatibilityScope = 'All',

        [string[]]$RouteId = @()
    )

    if ($CompatibilityScope -eq 'Routes' -and $RouteId.Count -eq 0) {
        throw 'Routes compatibility requires at least one explicit RouteId.'
    }
    if ($CompatibilityScope -ne 'Routes' -and $RouteId.Count -gt 0) {
        throw 'RouteId is only valid with Routes compatibility.'
    }
    $selectedRoutes = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in $RouteId) {
        if (-not $selectedRoutes.Add($id)) { throw "Route selection contains duplicate ID '$id'." }
    }
    $routeIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($route in @($Profile.routes)) {
        if ([string]::IsNullOrWhiteSpace([string]$route.id) -or -not $routeIds.Add([string]$route.id)) {
            throw "Profile contains an empty or duplicate route ID '$($route.id)'."
        }
    }
    foreach ($id in $selectedRoutes) {
        if (-not $routeIds.Contains($id)) { throw "Unknown route ID '$id'." }
    }

    $declaredPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($path in @($Profile.compatibility.requiredPaths)) {
        [void]$declaredPaths.Add([string]$path)
    }
    foreach ($property in @($Profile.authority.PSObject.Properties)) {
        [void]$declaredPaths.Add([string]$property.Value)
    }
    $requiredPaths = [Collections.Generic.HashSet[string]]::new($declaredPaths, [StringComparer]::Ordinal)
    $checkedRouteIds = @()
    foreach ($route in @($Profile.routes)) {
        $checkRoute = $CompatibilityScope -eq 'All' -or $selectedRoutes.Contains([string]$route.id)
        if ($checkRoute) { $checkedRouteIds += [string]$route.id }
        foreach ($path in @($route.authority)) {
            [void]$declaredPaths.Add([string]$path)
            if ($checkRoute) { [void]$requiredPaths.Add([string]$path) }
        }
    }

    $missingPaths = @()
    $invalidPaths = @()
    foreach ($relativePath in @($declaredPaths | Sort-Object)) {
        try {
            $fullPath = Resolve-VoidAgentProjectPath -RepositoryRoot $RepositoryRoot -RelativePath $relativePath
            # Validate every declared path's containment, but defer existence
            # checks for authority that belongs only to an unselected route.
            if ($requiredPaths.Contains($relativePath) -and -not (Test-Path -LiteralPath $fullPath)) {
                $missingPaths += $relativePath
            }
        }
        catch {
            $invalidPaths += $relativePath
        }
    }

    return [pscustomobject]@{
        Compatible = ($missingPaths.Count -eq 0 -and $invalidPaths.Count -eq 0)
        MissingPaths = @($missingPaths)
        InvalidPaths = @($invalidPaths)
        Scope = $CompatibilityScope.ToLowerInvariant()
        CheckedRouteIds = @($checkedRouteIds | Sort-Object)
        UncheckedRouteIds = @($routeIds | Where-Object { $checkedRouteIds -cnotcontains $_ } | Sort-Object)
    }
}

function Read-VoidAgentBindings {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BindingsPath
    )

    if (-not (Test-Path -LiteralPath $BindingsPath -PathType Leaf)) {
        return $null
    }

    $config = (Read-VoidAgentBindingJson -Path $BindingsPath).Value

    if ($config.schemaVersion -ne 1) {
        throw "Binding registry '$BindingsPath' has unsupported schemaVersion '$($config.schemaVersion)'."
    }

    if ($config.PSObject.Properties.Name -notcontains 'bindings') {
        throw "Binding registry '$BindingsPath' does not contain a bindings array."
    }

    return $config
}

function Get-VoidAgentWorkplaceMemberships {
    param(
        [Parameter(Mandatory = $true)][string]$BindingsPath,
        [Parameter(Mandatory = $true)]$Remote
    )

    $path = Get-VoidAgentWorkplaceBindingsPath -BindingsPath $BindingsPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @() }
    $config = (Read-VoidAgentBindingJson -Path $path).Value
    if ($config.schemaVersion -ne 1 -or $config.PSObject.Properties.Name -notcontains 'workplaceBindings') {
        throw "Workplace binding registry '$path' is not supported."
    }

    return @(foreach ($entry in @($config.workplaceBindings)) {
        if (@($entry.members | Where-Object {
            [string]$_.remoteName -ceq [string]$Remote.Name -and [string]$_.remoteIdentity -ceq [string]$Remote.Identity
        }).Count -gt 0) {
            [pscustomobject]@{ workplaceId = [string]$entry.workplaceId; workplaceRevision = [string]$entry.workplaceRevision }
        }
    })
}

function Resolve-VoidAgentBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),

        [string]$ProfilesPath = (Get-VoidAgentDefaultProfilesPath),

        [ValidateSet('All', 'Common', 'Routes')]
        [string]$CompatibilityScope = 'All',

        [string[]]$RouteId = @(),

        [switch]$RemoteOnly
    )

    $context = Get-VoidAgentRepositoryContext -RepositoryPath $RepositoryPath
    $availableRemotes = @($context.Remotes | ForEach-Object {
        [pscustomobject]@{ name = $_.Name; identity = $_.Identity }
    })

    $local = $null
    if (!$RemoteOnly -and (Test-Path -LiteralPath (Join-Path (Get-VawProjectState $context.Root) 'activation.json') -PathType Leaf)) {
        Import-Module $registrationModule
        $activation = Get-VoidAgentProjectActivation -RepositoryRoot $context.Root
        if ($activation -and $activation.profileBinding) { $local = $activation.profileBinding }
    }
    if (!$local -and $context.Remotes.Count -eq 0) {
        return [pscustomobject]@{
            status = 'remote_required'
            repositoryRoot = $context.Root
            availableRemotes = @()
            bindingsPath = [IO.Path]::GetFullPath($BindingsPath)
        }
    }

    $matches = @()
    if ($local) {
        $matches += [pscustomobject]@{ Binding = $local; Remote = $null }
    } else {
        $config = Read-VoidAgentBindings -BindingsPath $BindingsPath
        if ($config) {
            foreach ($binding in @($config.bindings)) {
                foreach ($remote in @($context.Remotes)) {
                    if ([string]$binding.remoteName -ceq [string]$remote.Name -and
                        [string]$binding.remoteIdentity -ceq [string]$remote.Identity) {
                        $matches += [pscustomobject]@{ Binding = $binding; Remote = $remote }
                    }
                }
            }
        }
    }

    if ($matches.Count -eq 0) {
        return [pscustomobject]@{
            status = 'binding_required'
            repositoryRoot = $context.Root
            availableRemotes = $availableRemotes
            bindingsPath = [IO.Path]::GetFullPath($BindingsPath)
        }
    }

    if ($matches.Count -gt 1) {
        return [pscustomobject]@{
            status = 'binding_ambiguous'
            repositoryRoot = $context.Root
            availableRemotes = $availableRemotes
            bindingsPath = [IO.Path]::GetFullPath($BindingsPath)
        }
    }

    $match = $matches[0]
    $profileRecord = Read-VoidAgentProfile -ProfilesPath $ProfilesPath -ProfileId ([string]$match.Binding.profileId)
    $profile = $profileRecord.Value

    if ([string]$profile.revision -cne [string]$match.Binding.profileRevision) {
        return [pscustomobject]@{
            status = 'profile_revision_mismatch'
            repositoryRoot = $context.Root
            profileId = [string]$match.Binding.profileId
            expectedRevision = [string]$match.Binding.profileRevision
            actualRevision = [string]$profile.revision
            profilePath = $profileRecord.Path
        }
    }

    if ($local -and (!$profile.PSObject.Properties['allowLocalBinding'] -or !$profile.allowLocalBinding)) {
        return [pscustomobject]@{status='profile_local_binding_not_allowed'; repositoryRoot=$context.Root; profileId=$profile.id}
    }
    if (!$local -and @($profile.acceptedRemoteIdentities) -cnotcontains [string]$match.Remote.Identity) {
        return [pscustomobject]@{
            status = 'profile_remote_mismatch'
            repositoryRoot = $context.Root
            remoteName = [string]$match.Remote.Name
            remoteIdentity = [string]$match.Remote.Identity
            profileId = [string]$profile.id
            profilePath = $profileRecord.Path
        }
    }

    $compatibility = Test-VoidAgentProfileCompatibility -RepositoryRoot $context.Root -Profile $profile `
        -CompatibilityScope $CompatibilityScope -RouteId $RouteId
    $checkedScope = [pscustomobject]@{
        scope = $compatibility.Scope
        checkedRouteIds = @($compatibility.CheckedRouteIds)
        uncheckedRouteIds = @($compatibility.UncheckedRouteIds)
    }
    if (-not $compatibility.Compatible) {
        return [pscustomobject]@{
            status = 'profile_incompatible'
            repositoryRoot = $context.Root
            profileId = [string]$profile.id
            profileRevision = [string]$profile.revision
            profilePath = $profileRecord.Path
            missingPaths = @($compatibility.MissingPaths)
            invalidPaths = @($compatibility.InvalidPaths)
            compatibility = $checkedScope
        }
    }

    return [pscustomobject]@{
        status = if ($CompatibilityScope -eq 'All') { 'bound' } else { 'bound_scoped' }
        compatibility = $checkedScope
        repositoryRoot = $context.Root
        bindingKind = if ($local) { 'local' } else { 'remote' }
        remoteName = if (!$local) { [string]$match.Remote.Name }
        remoteIdentity = if (!$local) { [string]$match.Remote.Identity }
        profileId = [string]$profile.id
        profileRevision = [string]$profile.revision
        profilePath = $profileRecord.Path
        compositionPath = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $profileRecord.Path) ([string]$profile.composition)))
        adapterRegistryPath = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $profileRecord.Path) ([string]$profile.adapterRegistry)))
        authority = $profile.authority
        routes = @($profile.routes)
        validation = @($profile.validation)
        workplaces = @(if (!$local) { Get-VoidAgentWorkplaceMemberships -BindingsPath $BindingsPath -Remote $match.Remote })
    }
}

function Register-VoidAgentBinding {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [string]$RemoteName,

        [switch]$Local,

        [Parameter(Mandatory = $true)]
        [string]$ProfileId,

        [Parameter(Mandatory = $true)]
        [string]$ProfileRevision,

        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),

        [string]$ProfilesPath = (Get-VoidAgentDefaultProfilesPath),

        [switch]$Force,

        [ValidateSet('All', 'Common')]
        [string]$CompatibilityScope = 'All'
    )

    $context = Get-VoidAgentRepositoryContext -RepositoryPath $RepositoryPath
    if ($Local) {
        if ($RemoteName) { throw 'Choose a local binding or a Git remote.' }
        Import-Module $registrationModule
        $activation = Get-VoidAgentProjectActivation -RepositoryRoot $context.Root
        if (!$activation) { throw 'Register the standalone project activation before binding a local profile.' }
        $chosen = Read-VoidAgentProfile -ProfilesPath $ProfilesPath -ProfileId $ProfileId
        $profile = $chosen.Value
        if ($profile.revision -cne $ProfileRevision) { throw "Profile '$ProfileId' revision does not match '$ProfileRevision'." }
        if (!$profile.PSObject.Properties['allowLocalBinding'] -or !$profile.allowLocalBinding) {
            throw "Profile '$ProfileId' does not allow local binding."
        }
        $compatibility = Test-VoidAgentProfileCompatibility -RepositoryRoot $context.Root -Profile $profile -CompatibilityScope $CompatibilityScope
        if (!$compatibility.Compatible) { throw "Profile '$ProfileId' is incompatible: $(@($compatibility.MissingPaths) + @($compatibility.InvalidPaths) -join ', ')." }
        $status = 'would_register'
        if ($PSCmdlet.ShouldProcess($context.Root,"Bind local profile '$ProfileId/$ProfileRevision'")) {
            $registration = @{
                Id=$activation.id; Type='project'; Root=$context.Root; InfrastructureRoot=$activation.infrastructureRoot
                ProfileId=$ProfileId; ProfileRevision=$ProfileRevision; ReplaceProfile=$Force
            }
            Register-VoidAgentLocalActivation @registration | Out-Null
            $status = 'registered'
        }
        return [pscustomobject]@{
            status=$status; bindingKind='local'; repositoryRoot=$context.Root; activationId=$activation.id
            profileId=$ProfileId; profileRevision=$ProfileRevision; profilePath=$chosen.Path
            compatibilityScope=$CompatibilityScope.ToLowerInvariant()
        }
    }
    if ($context.Remotes.Count -eq 0) {
        throw "Repository '$($context.Root)' has no configured Git remote."
    }
    if (!$RemoteName) { throw 'Specify the configured remote name for a remote binding.' }

    $selectedRemotes = @($context.Remotes | Where-Object { $_.Name -ceq $RemoteName })
    if ($selectedRemotes.Count -ne 1) {
        throw "Repository '$($context.Root)' does not contain exactly one remote named '$RemoteName'."
    }

    $selectedRemote = $selectedRemotes[0]
    $profileRecord = Read-VoidAgentProfile -ProfilesPath $ProfilesPath -ProfileId $ProfileId
    $profile = $profileRecord.Value

    if ([string]$profile.revision -cne $ProfileRevision) {
        throw "Profile '$ProfileId' revision is '$($profile.revision)', not requested revision '$ProfileRevision'."
    }

    if (@($profile.acceptedRemoteIdentities) -cnotcontains [string]$selectedRemote.Identity) {
        throw "Remote '$RemoteName' identity '$($selectedRemote.Identity)' is not accepted by profile '$ProfileId'."
    }

    $compatibility = Test-VoidAgentProfileCompatibility -RepositoryRoot $context.Root -Profile $profile `
        -CompatibilityScope $CompatibilityScope
    if (-not $compatibility.Compatible) {
        $problems = @($compatibility.MissingPaths) + @($compatibility.InvalidPaths)
        throw "Profile '$ProfileId' is incompatible with '$($context.Root)': $($problems -join ', ')"
    }

    $config = Read-VoidAgentBindings -BindingsPath $BindingsPath
    if ($null -eq $config) {
        $config = [pscustomobject]@{
            schemaVersion = 1
            bindings = @()
        }
    }

    $bindings = @($config.bindings)
    $existing = @($bindings | Where-Object {
        [string]$_.remoteName -ceq $RemoteName -and
        [string]$_.remoteIdentity -ceq [string]$selectedRemote.Identity
    })

    if ($existing.Count -gt 1) {
        throw "Binding registry '$BindingsPath' contains duplicate entries for '$RemoteName' and '$($selectedRemote.Identity)'."
    }

    if ($existing.Count -eq 1) {
        $sameBinding = ([string]$existing[0].profileId -ceq $ProfileId -and
            [string]$existing[0].profileRevision -ceq $ProfileRevision)
        if ($sameBinding) {
            return [pscustomobject]@{
                status = 'already_bound'
                compatibilityScope = $compatibility.Scope
                bindingsPath = [IO.Path]::GetFullPath($BindingsPath)
                remoteName = $RemoteName
                remoteIdentity = [string]$selectedRemote.Identity
                profileId = $ProfileId
                profileRevision = $ProfileRevision
            }
        }

        if (-not $Force) {
            throw "A different binding already exists for '$RemoteName' and '$($selectedRemote.Identity)'. Use -Force to replace it."
        }

        $bindings = @($bindings | Where-Object { $_ -ne $existing[0] })
    }

    $bindings += [pscustomobject]@{
        remoteName = $RemoteName
        remoteIdentity = [string]$selectedRemote.Identity
        profileId = $ProfileId
        profileRevision = $ProfileRevision
    }

    $newConfig = [pscustomobject]@{
        schemaVersion = 1
        bindings = @($bindings | Sort-Object remoteIdentity, remoteName, profileId)
    }

    $fullBindingsPath = [IO.Path]::GetFullPath($BindingsPath)
    $writeApproved = $PSCmdlet.ShouldProcess($fullBindingsPath, 'Write local project binding')
    if ($writeApproved) {
        Write-VoidAgentJsonFile -Path $fullBindingsPath -Value $newConfig -Depth 10 -Confirm:$false | Out-Null
    }

    return [pscustomobject]@{
        status = if ($writeApproved) { 'registered' } else { 'would_register' }
        compatibilityScope = $compatibility.Scope
        bindingsPath = $fullBindingsPath
        remoteName = $RemoteName
        remoteIdentity = [string]$selectedRemote.Identity
        profileId = $ProfileId
        profileRevision = $ProfileRevision
    }
}

function Unregister-VoidAgentBinding {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BindingsPath,
        [Parameter(Mandatory = $true)][string]$ProfileId,
        [Parameter(Mandatory = $true)][string]$RemoteName
    )

    $config = Read-VoidAgentBindings -BindingsPath $BindingsPath
    if ($null -eq $config) { return 0 }
    $bindings = @($config.bindings)
    $kept = @($bindings | Where-Object { [string]$_.profileId -cne $ProfileId -or [string]$_.remoteName -cne $RemoteName })
    if ($kept.Count -eq $bindings.Count) { return 0 }
    $newConfig = [pscustomobject]@{
        schemaVersion = 1
        bindings = @($kept | Sort-Object remoteIdentity, remoteName, profileId)
    }
    Write-VoidAgentJsonFile -Path ([IO.Path]::GetFullPath($BindingsPath)) -Value $newConfig -Depth 10 -Confirm:$false | Out-Null
    return $bindings.Count - $kept.Count
}

Export-ModuleMember -Function @(
    'ConvertTo-VoidAgentRemoteIdentity',
    'Get-VoidAgentDefaultBindingsPath',
    'Get-VoidAgentDefaultProfilesPath',
    'Get-VoidAgentRepositoryContext',
    'Get-VoidAgentWorkplaceBindingsPath',
    'Read-VoidAgentBindings',
    'Read-VoidAgentProfile',
    'Register-VoidAgentBinding',
    'Resolve-VoidAgentBinding',
    'Test-VoidAgentProfileCompatibility',
    'Unregister-VoidAgentBinding'
)
