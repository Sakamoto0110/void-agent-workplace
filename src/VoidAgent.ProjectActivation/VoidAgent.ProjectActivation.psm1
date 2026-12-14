Set-StrictMode -Version Latest
$platformRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
foreach ($module in 'Filesystem','Binding','Adapters','Activation') {
    Import-Module (Join-Path $platformRoot "src/VoidAgent.$module/VoidAgent.$module.psm1")
}

function Get-VoidAgentRequiredProjectCapabilities {
    'project-binding'
    'skill-discovery'
}

function Get-VoidAgentProjectActivationPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryPath,
        [string[]]$Capability,
        [ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string]$ProfileId,
        [string]$ProfileRevision,
        [string]$ProfilesPath = (Join-Path $platformRoot 'profiles'),
        [string]$BindingsPath = (Get-VoidAgentDefaultBindingsPath),
        [string]$RemoteName,
        [switch]$Local
    )
    $context = Get-VoidAgentRepositoryContext -RepositoryPath $RepositoryPath
    $profiles = [IO.Path]::GetFullPath($ProfilesPath, (Get-Location).Path)
    $bindings = [IO.Path]::GetFullPath($BindingsPath, (Get-Location).Path)
    $activation = Get-VoidAgentProjectActivation -RepositoryRoot $context.Root
    $localBinding = if ($activation) { $activation.profileBinding }
    if ($Local -and $RemoteName) { throw 'Choose -Local or -RemoteName.' }
    if ($RemoteName -and $localBinding) {
        throw 'This checkout has a local binding. A remote selection cannot replace it implicitly.'
    }
    # An existing explicit local binding survives adding a remote to the checkout.
    $useLocal = !$RemoteName -and ($Local -or !$context.Remotes.Count -or $localBinding)
    $remoteProfiles = $null
    if (!$useLocal) {
        $current = Resolve-VoidAgentBinding -RepositoryPath $context.Root -ProfilesPath $profiles -BindingsPath $bindings -CompatibilityScope Common -RemoteOnly
        if ($current.status -cnotin 'bound_scoped','binding_required') {
            throw "Remote profile resolution stopped with '$($current.status)'. Review the binding, or explicitly select -Local."
        }
        if (!$ProfileId -and $current.status -ceq 'binding_required') {
            $remoteProfiles = @(foreach ($directory in Get-ChildItem -LiteralPath $profiles -Directory) {
                if (Test-Path -LiteralPath (Join-Path $directory.FullName 'profile.json') -PathType Leaf) {
                    $record = Read-VoidAgentProfile -ProfilesPath $profiles -ProfileId $directory.Name
                    if ($context.Remotes.Identity | Where-Object { $_ -cin @($record.Value.acceptedRemoteIdentities) }) { $record }
                }
            })
            if (!$RemoteName -and !$remoteProfiles.Count) {
                $gitDirectories = @(& git --no-optional-locks -C $context.Root rev-parse --path-format=absolute --git-dir --git-common-dir)
                if ($LASTEXITCODE -ne 0 -or $gitDirectories.Count -ne 2) {
                    throw 'Could not determine whether the Git checkout is a linked worktree.'
                }
                # An inherited remote may belong to a primary checkout with no VAW profile.
                $useLocal = $gitDirectories[0] -cne $gitDirectories[1]
            }
        }
    }
    $selected = $null
    if ($useLocal) {
        if (!$ProfileId) {
            $ProfileId = if ($localBinding) { $localBinding.profileId } else { 'local-project' }
            if ($ProfileId -ceq 'local-project' -and !(Test-Path -LiteralPath (Join-Path $profiles 'local-project/profile.json'))) {
                $profiles = Join-Path $platformRoot 'profiles'
            }
        }
        if (!$PSBoundParameters.ContainsKey('ProfilesPath') -and $ProfileId -cne 'local-project' -and
            !(Test-Path -LiteralPath (Join-Path $profiles "$ProfileId/profile.json") -PathType Leaf)) {
            $projectProfiles = Join-Path $context.Root '.governance/profiles'
            $projectProfile = Resolve-VoidAgentContainedPath -Root $projectProfiles -RelativePath "$ProfileId/profile.json"
            if (Test-Path -LiteralPath $projectProfile -PathType Leaf) {
                $profiles = $projectProfiles
            }
        }
        $selected = Read-VoidAgentProfile -ProfilesPath $profiles -ProfileId $ProfileId
        if (!$selected.Value.PSObject.Properties['allowLocalBinding'] -or !$selected.Value.allowLocalBinding) {
            throw "Profile '$ProfileId' does not allow local binding."
        }
        if ($localBinding -and ($ProfileId -cne $localBinding.profileId -or $selected.Value.revision -cne $localBinding.profileRevision)) {
            throw 'The local profile binding has a different identity or revision. Review and update the binding before activating adapters.'
        }
    } else {
        if (!$RemoteName -and $current.status -ceq 'bound_scoped' -and $current.bindingKind -ceq 'remote') {
            $RemoteName = $current.remoteName
        }
        if (!$RemoteName -and $context.Remotes.Count -eq 1) { $RemoteName = $context.Remotes[0].Name }
        $matches = @($context.Remotes | Where-Object Name -CEQ $RemoteName)
        if ($matches.Count -ne 1) { throw 'Select the exact configured remote with -RemoteName.' }
        $remote = $matches[0]
        if (!$ProfileId -and $current.status -ceq 'bound_scoped' -and $current.bindingKind -ceq 'remote' -and
            $current.remoteName -ceq $RemoteName) { $ProfileId = $current.profileId }
        if (!$ProfileId) {
            $candidates = @($remoteProfiles | Where-Object { $_ -and $remote.Identity -cin @($_.Value.acceptedRemoteIdentities) })
            if ($candidates.Count -ne 1) {
                $selection = [InvalidOperationException]::new("Select an approved profile for remote '$RemoteName' with -ProfileId.")
                $selection.Data['vaw.profileSelection'] = @{
                    status='profile_required'; remoteName=$RemoteName
                    profiles=@($candidates | ForEach-Object { $_.Value.id } | Sort-Object)
                }
                throw $selection
            }
            $selected = $candidates[0]
        } else {
            $selected = Read-VoidAgentProfile -ProfilesPath $profiles -ProfileId $ProfileId
        }
        if ($remote.Identity -cnotin @($selected.Value.acceptedRemoteIdentities)) {
            throw "Profile '$($selected.Value.id)' does not accept remote '$RemoteName'."
        }
    }
    $profile = $selected.Value
    if ($ProfileRevision -and $ProfileRevision -cne $profile.revision) { throw "Profile revision changed to '$($profile.revision)'." }
    $composition = Resolve-VoidAgentContainedPath -Root (Split-Path -Parent $selected.Path) -RelativePath $profile.composition
    $identity = if (!$useLocal) { $remote.Identity }
    $inventory = @(Get-VoidAgentCapabilityAvailability -CompositionPath $composition -HasGit -RemoteIdentity $identity)
    $available = @($inventory | Where-Object available | ForEach-Object id)
    $selection = if ($Capability) {
        $Capability | ForEach-Object { ($_ -split ',').Trim() }
    } else { $available }
    $effective = @(@(Get-VoidAgentRequiredProjectCapabilities) + @($selection) | Select-Object -Unique)
    foreach ($id in $effective) {
        if ($id -cnotin $available) {
            $entry = $inventory | Where-Object id -CEQ $id
            $reason = if ($entry) { $entry.reason } else { 'not_in_profile' }
            throw "Capability '$id' is unavailable: $reason."
        }
    }
    foreach ($entry in $inventory) {
        $entry | Add-Member -NotePropertyName selected -NotePropertyValue ($entry.id -cin $effective)
    }
    $adapters = @(foreach ($agent in 'codex','claude') {
        try {
            $skills = Get-VoidAgentSkills -ProfilePath $selected.Path -Agent $agent -InfrastructureRoot $platformRoot -CapabilityId $effective
            $diagnostic = if (!$skills.complete) { 'The adapter skill inventory is incomplete.' }
            [pscustomobject]@{id=$agent; available=$skills.complete; reason=$diagnostic; skills=@($skills.skills | ForEach-Object name)}
        } catch {
            [pscustomobject]@{id=$agent; available=$false; reason=$_.Exception.Message; skills=@()}
        }
    })
    return @{
        status='planned'; repositoryRoot=$context.Root; bindingKind=$(if ($useLocal) {'local'} else {'remote'})
        profileId=$profile.id; profileRevision=$profile.revision; profilePath=$selected.Path; profilesPath=$profiles; bindingsPath=$bindings
        remoteName=$(if (!$useLocal) {$remote.Name}); remoteIdentity=$identity
        capabilities=$inventory; capabilityIds=$effective; adapters=$adapters
    }
}

function Invoke-VoidAgentProjectActivationPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryPath,
        [string[]]$Adapter,
        [string[]]$Capability,
        [string]$ProfileId,
        [string]$ProfileRevision,
        [string]$ProfilesPath,
        [string]$BindingsPath,
        [string]$RemoteName,
        [switch]$Local,
        [string]$CodexDestination,
        [string]$ClaudeDestination,
        [switch]$ReplaceAdapters
    )
    $intent = @{RepositoryPath=$RepositoryPath}
    foreach ($name in 'Capability','ProfileId','ProfileRevision','ProfilesPath','BindingsPath','RemoteName','Local') {
        if ($PSBoundParameters[$name]) { $intent[$name] = $PSBoundParameters[$name] }
    }
    Assert-VoidAgentActivationAllowsWork -Path $RepositoryPath -RuntimeRoot $platformRoot
    $plan = Get-VoidAgentProjectActivationPlan @intent
    $agents = @(if ($Adapter) {
        $Adapter | ForEach-Object { ($_ -split ',').Trim().ToLowerInvariant() } | Select-Object -Unique
    } else { $plan.adapters | Where-Object available | ForEach-Object id })
    if (@($agents | Where-Object { $_ -cnotin 'codex','claude' }).Count) {
        throw 'Select one or more of codex and claude.'
    }
    if (!$agents.Count) {
        $reasons = $plan.adapters | ForEach-Object { "$($_.id): $($_.reason)" }
        throw "No project adapter is available. $($reasons -join ' | ')"
    }
    $statePath = Join-Path $plan.repositoryRoot '.governance/.local/project-setup.json'
    $root = Split-Path -Parent $statePath
    $destinations = @{}
    $overrides = @{codex=$CodexDestination; claude=$ClaudeDestination}
    foreach ($agent in $agents) {
        $choice = $plan.adapters | Where-Object id -CEQ $agent
        if (!$choice.available) { throw "Adapter '$agent' is unavailable: $($choice.reason)" }
        $target = if ($overrides[$agent]) { $overrides[$agent] } else { Join-Path $root "packages/$agent" }
        $destination = Resolve-VoidAgentProjectPackageDestination -RepositoryRoot $plan.repositoryRoot -Path $target
        foreach ($existing in $destinations.Values) {
            $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
            $separator = [IO.Path]::DirectorySeparatorChar
            if ($destination.Equals($existing,$comparison) -or $destination.StartsWith($existing + $separator,$comparison) -or
                $existing.StartsWith($destination + $separator,$comparison)) {
                throw 'Select separate adapter destinations.'
            }
        }
        $destinations[$agent] = $destination
    }

    $result = @{
        status='incomplete'; phase='binding'; profileId=$plan.profileId; profileRevision=$plan.profileRevision
        bindingKind=$plan.bindingKind; bindingsPath=$plan.bindingsPath; remoteName=$plan.remoteName; remoteIdentity=$plan.remoteIdentity
        capabilities=$plan.capabilities; adapters=[ordered]@{}; failure=$null
    }
    $activation = Get-VoidAgentProjectActivation -RepositoryRoot $plan.repositoryRoot
    if (!$activation -or $activation.infrastructureRoot -ne $platformRoot) {
        throw 'Register the project activation before applying its adapter plan.'
    }
    foreach ($path in $statePath,(Join-Path $root 'project-setup.lock')) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Project setup state cannot use a linked path: '$path'."
        }
    }
    function Save-ProjectSetup { Write-VoidAgentJsonFile -Path $statePath -Value $result | Out-Null }
    $lease = [IO.File]::Open((Join-Path $root 'project-setup.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        Assert-VoidAgentActivationAllowsWork -Path $plan.repositoryRoot -RuntimeRoot $platformRoot
        $fresh = Get-VoidAgentProjectActivationPlan @intent
        if ($fresh.profilePath -cne $plan.profilePath -or $fresh.profileRevision -cne $plan.profileRevision -or
            $fresh.bindingKind -cne $plan.bindingKind -or $fresh.remoteName -cne $plan.remoteName -or
            $fresh.remoteIdentity -cne $plan.remoteIdentity -or
            (Compare-Object $plan.capabilityIds $fresh.capabilityIds -CaseSensitive) -or
            (Compare-Object @($plan.adapters | Where-Object available | ForEach-Object id) @($fresh.adapters | Where-Object available | ForEach-Object id) -CaseSensitive)) {
            throw 'The project identity, profile, or availability changed during activation. Resolve a new plan.'
        }
        Save-ProjectSetup
        $bind = @{
            RepositoryPath=$plan.repositoryRoot; ProfilesPath=$plan.profilesPath; BindingsPath=$plan.bindingsPath
            ProfileId=$plan.profileId; ProfileRevision=$plan.profileRevision
        }
        if ($plan.bindingKind -eq 'local') { $bind.Local = $true }
        else { $bind.RemoteName = $plan.remoteName }
        Register-VoidAgentBinding @bind | Out-Null
        $result.phase = 'adapters'
        Save-ProjectSetup
        foreach ($agent in $agents) {
            $destination = $destinations[$agent]
            $manifest = Join-Path $destination 'void-package.json'
            $command = Join-Path $destination 'project-binding/vaw.ps1'
            $previous = if (Test-Path -LiteralPath $manifest -PathType Leaf) { (Read-VoidAgentJsonFile $manifest).Value }
            if (!$previous -or $ReplaceAdapters) {
                $install = @{
                    ProfilePath=$plan.profilePath; Adapter=$agent; DestinationRoot=$destination; BindingsPath=$plan.bindingsPath
                    InfrastructureRoot=$platformRoot; Replace=[bool]$previous; CapabilityId=$plan.capabilityIds
                }
                Install-VoidAgentProfileAdapter @install | Out-Null
                $previous = (Read-VoidAgentJsonFile $manifest).Value
            }
            $result.adapters[$agent] = @{status='installed'; destinationRoot=$destination; commandPath=$command}
            Save-ProjectSetup
            $platform = (Read-VoidAgentJsonFile (Join-Path $platformRoot 'version.json')).Value
            if ($previous.agentId -cne $agent -or $previous.profileId -cne $plan.profileId -or
                $previous.profileRevision -cne $plan.profileRevision -or $previous.platformVersion -cne $platform.version) {
                throw "The installed '$agent' package does not match the selected profile and platform."
            }
            if (Compare-Object $plan.capabilityIds @($previous.capabilities | ForEach-Object id) -CaseSensitive) {
                throw "The installed '$agent' package has a different capability selection. Use -ReplaceAdapters to refresh it."
            }
            $catalog = & $command skills list -RepositoryPath $plan.repositoryRoot -Json | ConvertFrom-Json
            if ($LASTEXITCODE -ne 0 -or !$catalog.complete -or $catalog.profileId -cne $plan.profileId -or !$catalog.PSObject.Properties['capabilities']) {
                throw "The installed '$agent' catalog did not validate. Use -ReplaceAdapters to explicitly refresh an older owned package."
            }
            $result.adapters[$agent].status = 'validated'
            $result.adapters[$agent].skills = @($catalog.skills | ForEach-Object name)
            Save-ProjectSetup
        }
        $result.status = 'completed'
        $result.phase = 'validated'
        Save-ProjectSetup
    } catch {
        $result.failure = $_.Exception.Message
        Save-ProjectSetup
    } finally { $lease.Dispose() }
    return $result
}

Export-ModuleMember -Function Get-VoidAgentRequiredProjectCapabilities, Get-VoidAgentProjectActivationPlan, Invoke-VoidAgentProjectActivationPlan
