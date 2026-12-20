# A workspace owns a set of registrations. Directory proximity alone never
# authorizes removal of a project or its governance tree.
function Test-LifecycleCreatedGovernance($Entry, [string]$Id) {
    $origin = $Entry['governanceId']
    if ($origin -isnot [string] -or $origin -cnotmatch '^[a-f0-9]{32}$') { return $false }
    $marker = Get-ActivationPath (Join-Path (Split-Path -Parent $Entry.activationPath) 'governance-origin.json')
    if (!(Test-Path -LiteralPath $marker -PathType Leaf)) { return $false }
    $proof = Read-ActivationMap $marker
    return $proof['governanceId'] -ceq $origin -and $proof['id'] -ceq $Id
}

function Get-LifecycleMemberTargets($Index, [string]$Id, [string]$Infrastructure, [string]$Root, [string]$Action) {
    $owner = $Index.activations[$Id]
    $targets = [ordered]@{}
    if ($owner['deletionId']) {
        if (!$owner.teardown.Contains('members')) { throw 'This workspace removal predates member review. Use its original recovery procedure.' }
        foreach ($saved in $owner.teardown.members) { $targets[$saved.id] = $saved }
    } elseif ($owner['deleted']) {
        # Only revisit the original VAW-created folders. A fresh installation
        # at a reused path is never part of a previous workspace's purge.
        foreach ($saved in $owner['removedMembers']) {
            $entry = $Index.activations[$saved.id]
            if (!$entry) { continue }
            if (!$entry['deleted'] -or $entry['governanceId'] -cne $saved.governanceId) {
                throw "Member '$($saved.id)' has been replaced. Review its registration independently."
            }
            $targets[$saved.id] = $saved
        }
    } else {
        $catalog = @(Get-VoidAgentScopeCatalog -InfrastructureRoot $Infrastructure -Path $Root)
        $parent = @($catalog | Where-Object { $_.id -ceq $Id -and $_.root -eq $Root })
        if ($parent.Count -ne 1 -or $parent[0].status -cne 'resolved') {
            throw "Cannot verify the membership of workspace '$Id'."
        }
        foreach ($row in $catalog) {
            if ($row['ownerId'] -cne $Id) { continue }
            if ($row.status -cne 'resolved' -or $row.type -cne 'project' -or $targets.Contains($row.id)) {
                throw "Member '$($row.id)' cannot be verified. Refresh the workspace before removing it."
            }
            $targets[$row.id] = [ordered]@{id=$row.id; root=$row.root; registered=[bool]$row.registered}
        }
    }
    foreach ($key in $Index.activations.Keys) {
        $child = $Index.activations[$key]
        if ($child['workspaceId'] -ceq $Id -and (!$targets.Contains($key) -or !$targets[$key].registered)) {
            throw "The workspace has an unresolved member '$key'."
        }
    }
    foreach ($key in @($targets.Keys | Sort-Object -CaseSensitive)) {
        $target = $targets[$key]
        $path = Get-ActivationPath $target.root
        if (![IO.Path]::GetDirectoryName($path).Equals($Root,$pathComparison) -or
            [IO.Path]::GetFileName($path) -eq '.governance') { throw "Invalid member root for '$key'." }
        $entry = $Index.activations[$key]
        $member = [ordered]@{id=$key; root=$path; registered=[bool]$target.registered; action='detach'}
        if ($member.registered) {
            if (!$entry -or $entry.type -cne 'project' -or
                !(Get-LifecycleTargetRoot $entry.activationPath).Equals($path,$pathComparison) -or
                ($entry['workspaceId'] -and $entry.workspaceId -cne $Id)) { throw "Registration changed for '$key'." }
            if ($owner['deletionId']) {
                if (!$entry['deletionId'] -or $entry['removalOwner'] -cne $Id -or
                    $entry.teardown.action -cne $target.action) { throw "Inconsistent removal journal for '$key'." }
                if ($target.action -ceq 'purge' -and (Test-Path -LiteralPath (Join-Path $path '.governance')) -and
                    ($entry['governanceId'] -cne $target.origin -or !(Test-LifecycleCreatedGovernance $entry $key))) {
                    throw "The original governance folder for '$key' cannot be verified."
                }
                $member.action = $target.action
            } else {
                if ($entry['deletionId']) { throw "Member '$key' already has a pending removal." }
                $member.action = if ($Action -ceq 'purge' -and (Test-LifecycleCreatedGovernance $entry $key)) { 'purge' } else { 'delete' }
            }
            $member.activationHash = if ($entry['deletionId']) { $entry['deletionActivationHash'] }
                elseif (!$entry['deleted']) { Get-VoidAgentFileHash $entry.activationPath }
            $member.policy = @((Get-VoidAgentOwnerPolicy -RuntimeRoot $Infrastructure -Path $path).effective)
            $member.origin = $entry['governanceId']
        } elseif ($entry) { throw "Member '$key' now has a conflicting registration." }
        $member
    }
}

function Get-LifecycleRemovalPlan($Index, [string]$Id, [string]$Infrastructure, [string]$Root, [string]$Action) {
    $entry = $Index.activations[$Id]
    if ($entry['removalOwner']) { throw "Finish removal from workspace '$($entry.removalOwner)'." }
    if ($entry.type -cne 'workspace') {
        if ($entry['workspaceId']) { throw "Review this project through workspace '$($entry.workspaceId)'." }
        return Get-LifecycleTeardownPlan $Index $Id $Infrastructure $Root $Action
    }
    $members = @(Get-LifecycleMemberTargets $Index $Id $Infrastructure $Root $Action)
    $batch = @($Id) + @($members | Where-Object registered | ForEach-Object id)
    $plan = Get-LifecycleTeardownPlan $Index $Id $Infrastructure $Root $Action $batch
    foreach ($member in $members) {
        if (!$member.registered) { continue }
        $member.plan = Get-LifecycleTeardownPlan $Index $member.id $Infrastructure $member.root $member.action $batch
    }
    $plan.members = $members
    if (!$entry['deletionId']) {
        $plan.exposure = @(Get-LifecycleExposureLinks $Root $members $plan.packages)
    }
    return $plan
}

function Get-LifecycleRemovalPreview($Plan, [string]$Id, [string]$Root) {
    $review = [ordered]@{
        id=$Id; root=$Root; registered=$true; action=$Plan.action
        governancePath=(Join-Path $Root '.governance')
        registryPaths=@($Plan.registries | ForEach-Object path)
        packagePaths=@($Plan.packages | ForEach-Object path)
        managedFiles=@($Plan.files | ForEach-Object path)
        purgeDirectories=@(if ($Plan.action -eq 'purge') { $Plan.generations | ForEach-Object path })
    }
    if ($Plan.Contains('members')) {
        $review.preservedRegistries = @($Plan['preservedRegistries'] | Where-Object { $_ })
        $review.exposureLinks = @($Plan['exposure'] | ForEach-Object { if ($_) { $_.path } })
        $review.members = @(foreach ($member in $Plan.members) {
            if ($member.registered) { Get-LifecycleRemovalPreview $member.plan $member.id $member.root }
            else { $member }
        })
    }
    return $review
}

function Select-LifecycleRegistries($Record, $Packages, $Paths) {
    $selection = [ordered]@{paths=@(); preserved=@()}
    if (!$Record['workplaceId'] -or !$Record['bindingsPath']) {
        $selection.paths = @($Paths)
        return $selection
    }
    Import-Module (Join-Path $modules 'VoidAgent.Binding/VoidAgent.Binding.psm1')
    $primary = Get-ActivationPath $Record.bindingsPath
    $required = @($primary) + @($Packages | ForEach-Object { if ($_['bindingsPath']) { Get-ActivationPath $_.bindingsPath } })
    $mirrors = @($Record['registryMirrors'] | Where-Object { $_ } | ForEach-Object { Get-ActivationPath $_ })
    $verified = $false
    foreach ($path in $Paths) {
        $companion = Get-VoidAgentWorkplaceBindingsPath $path
        $doc = Read-LifecycleRegistry $companion 'workplaceBindings'
        $rows = @(if ($doc) { $doc.workplaceBindings | Where-Object workplaceId -CEQ $Record.workplaceId })
        if ($rows.Count -gt 1) { throw "Ambiguous workplace revisions in '$companion'." }
        if ($rows.Count -and $rows[0].workplaceRevision -cne $Record.workplaceRevision) {
            # A historical secondary mirror can belong to another runtime.
            # Never remove its bindings or ignore a mismatch on an active route.
            if ($path -in $required -or $path -notin $mirrors) {
                throw "Active registry '$companion' has a different workplace revision."
            }
            $selection.preserved += "$path (revision $($rows[0].workplaceRevision), unchanged)"
            $selection.preserved += "$companion (unchanged)"
            continue
        }
        if ($path -eq $primary -and $rows.Count) { $verified = $true }
        $selection.paths += $path
    }
    if ($selection.preserved.Count -and !$verified) { throw 'The primary workspace registry is unverified.' }
    return $selection
}

function Get-LifecycleExposureLinks([string]$Root, $Members, $Packages) {
    $owned = @($Packages | ForEach-Object path)
    if (!$owned.Count) { return }
    $folders = @($Root) + @($Members | ForEach-Object root)
    foreach ($folder in $folders) {
        foreach ($relative in '.agents/skills','.claude/skills') {
            $path = [IO.Path]::GetFullPath($relative,$folder)
            $parent = Get-ActivationPath ([IO.Path]::GetDirectoryName($path))
            $link = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
            if (!$link -or $link.LinkType -notin 'Junction','SymbolicLink' -or !$link.PSIsContainer) { continue }
            $target = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([string]@($link.Target)[0],$parent))
            if ($target -in $owned) { [ordered]@{path=$path; target=$target; kind=$link.LinkType} }
        }
    }
}

function Remove-LifecycleExposureLink($Link, [string]$Root, $Members, $Packages) {
    $null = Get-ActivationPath ([IO.Path]::GetDirectoryName($Link.path))
    if (!(Get-Item -LiteralPath $Link.path -Force -ErrorAction SilentlyContinue)) { return }
    $matching = @(Get-LifecycleExposureLinks $Root $Members $Packages | Where-Object {
        $_.path -eq $Link.path -and $_.target -eq $Link.target -and $_.kind -ceq $Link.kind
    })
    if ($matching.Count -ne 1) { throw "Managed skill link changed: '$($Link.path)'." }
    # Remove the junction or directory symlink itself, never recurse through it.
    [IO.Directory]::Delete($matching[0].path, $false)
}

function Assert-LifecycleMemberApproval($Plan, $ReviewedIds, [string]$Infrastructure) {
    $members = @($Plan['members'] | Where-Object { $_ })
    # The parent confirmation covers exactly the children shown in its review.
    if (@($ReviewedIds | Where-Object { $null -ne $_ }).Count -ne $members.Count) {
        throw 'Review all affected projects before confirming the workspace removal.'
    }
    foreach ($member in $members) {
        if ($member.id -cnotin $ReviewedIds) { throw 'The reviewed workspace membership changed.' }
        if (!$member.registered) { continue }
        if ('protectRemoval' -cin $member.policy -or 'readOnly' -cin $member.policy) {
            throw "Owner policy protects workspace member '$($member.id)' against removal."
        }
        if ($member.action -cne 'purge') { continue }
        $folder = Join-Path $member.root '.governance'
        if ($member.root.Equals($Infrastructure,$pathComparison) -or (Test-LifecycleDescendant $Infrastructure $folder)) {
            throw 'A member cannot purge the VAW runtime.'
        }
    }
}
