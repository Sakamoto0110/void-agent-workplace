function Add-ControllerAuthorityResource {
    param($Resources, [string]$Path, [string]$Level, [string]$Owner, [string]$Origin, [string[]]$Requires)

    $key = "$Level`n$Owner`n$Path"
    if ($Resources.Contains($key)) {
        $Resources[$key].authority.origins += $Origin
        return
    }
    Assert-ControllerFile $Path
    $Resources[$key] = @{
        id = "vaw_governance_$($Resources.Count)"
        path = $Path
        sha256 = Get-VoidAgentFileHash -Path $Path
        requires = $Requires
        authority = @{ level = $Level; owner = $Owner; origins = @($Origin) }
    }
}

function Get-ControllerWorkplaceGovernance {
    param($Session)

    $selection = $Session.policy.workplace
    foreach ($path in @($selection.path, $selection.bindingsPath)) {
        if (-not [IO.Path]::IsPathFullyQualified($path)) { throw 'Controller workplace and bindings paths must be absolute.' }
    }
    Add-ControllerPin $Session $selection.bindingsPath | Out-Null
    Add-ControllerPin $Session (Get-VoidAgentWorkplaceBindingsPath -BindingsPath $selection.bindingsPath) | Out-Null
    $binding = Resolve-VoidAgentWorkplaceBinding -WorkplacePath $selection.path -BindingsPath $selection.bindingsPath `
        -CompatibilityScope Common
    if ($binding.status -cne 'workplace_bound_scoped') {
        $findings = $binding.PSObject.Properties['findings']
        $reason = if ($null -ne $findings) { @($findings.Value | ForEach-Object message) -join ' ' } else { '' }
        throw "Controller workplace binding failed: $($binding.status). $reason"
    }
    if ($null -eq $binding.PSObject.Properties['governance']) {
        throw "Workplace '$($binding.workplaceId)' has no declared governance."
    }
    Add-ControllerPin $Session $binding.definitionPath $binding.governance.definitionSha256 | Out-Null
    foreach ($operation in $Session.policy.operations) {
        if ($operation.id -cin $binding.governance.blockedOperations) {
            throw "Workplace '$($binding.workplaceId)' blocks controller operation '$($operation.id)'."
        }
    }

    $pathComparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $resources = [Collections.Specialized.OrderedDictionary]::new($pathComparer)
    foreach ($entry in $binding.governance.authority) {
        Add-ControllerAuthorityResource $resources $entry.path workplace $binding.workplaceId "authority:$($entry.role)" @()
    }
    $workspaceReads = @($resources.Values | ForEach-Object { $_.id })
    $selected = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $Session.workplaceProjectRoots = @()
    foreach ($project in $selection.projects) {
        $profileId = [string]$project.profileId
        if (-not $selected.Add($profileId)) { throw "Controller workplace repeats project '$profileId'." }
        $members = @($binding.members | Where-Object { $_.profileId -ceq $profileId })
        if ($members.Count -ne 1) { throw "Project '$profileId' is not a member of workplace '$($binding.workplaceId)'." }
        $member = $members[0]
        $Session.workplaceProjectRoots += [string]$member.repositoryRoot
        Add-ControllerPin $Session $member.profilePath | Out-Null
        $parameters = @{
            RepositoryPath = $member.repositoryRoot
            BindingsPath = $selection.bindingsPath
            CompatibilityScope = 'All'
        }
        if ($project.routeIds.Count -gt 0) {
            $parameters.CompatibilityScope = 'Routes'
            $parameters.RouteId = $project.routeIds
        }
        try { $resolved = Resolve-VoidAgentBinding @parameters }
        catch { throw "Controller project '$profileId' route resolution failed: $($_.Exception.Message)" }
        if ($resolved.status -cnotin @('bound', 'bound_scoped') -or $resolved.profileId -cne $profileId -or
            $resolved.profilePath -cne $member.profilePath -or $resolved.remoteName -cne $member.remoteName -or
            $resolved.remoteIdentity -cne $member.remoteIdentity) {
            $missing = $resolved.PSObject.Properties['missingPaths']
            $reason = if ($null -ne $missing) { " Missing: $($missing.Value -join ', ')." } else { '' }
            throw "Controller project '$profileId' failed its profile/route check: $($resolved.status).$reason"
        }
        foreach ($entry in $resolved.authority.PSObject.Properties | Sort-Object Name -CaseSensitive) {
            $path = Resolve-VoidAgentContainedPath -Root $member.repositoryRoot -RelativePath ([string]$entry.Value)
            Add-ControllerAuthorityResource $resources $path project $profileId "authority:$($entry.Name)" $workspaceReads
        }
        foreach ($route in $resolved.routes | Where-Object { $_.id -cin $resolved.compatibility.checkedRouteIds }) {
            foreach ($relativePath in $route.authority) {
                $path = Resolve-VoidAgentContainedPath -Root $member.repositoryRoot -RelativePath $relativePath
                Add-ControllerAuthorityResource $resources $path project $profileId "route:$($route.id)" $workspaceReads
            }
        }
    }
    return @{
        workplaceId = $binding.workplaceId
        workplaceRevision = $binding.workplaceRevision
        resources = @($resources.Values)
    }
}
