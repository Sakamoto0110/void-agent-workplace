# Owner restrictions are attached to the installation, never to a portable profile.
# A child can add restrictions but cannot grant an exception to an ancestor.
function Get-VoidAgentOwnerPolicy {
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)][string]$Path)
    $infrastructure = Get-LifecycleInfrastructureRoot $RuntimeRoot
    $index = Read-ActivationIndex (Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Registry) 'activations.json'))
    $target = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    $own = @()
    $memberRules = @()
    $inherited = @()
    $sources = @()
    $identity = @()
    foreach ($id in ($index.activations.Keys | Sort-Object)) {
        $entry = $index.activations[$id]
        if ($entry['deleted']) { continue }
        # Ignore unrelated registrations before resolving their filesystem paths.
        $candidate = [IO.Path]::GetFullPath([IO.Path]::Combine($entry.activationPath, '../../..'))
        if (!$candidate.Equals($target, $pathComparison) -and !(Test-LifecycleDescendant $target $candidate)) { continue }
        $root = Get-LifecycleTargetRoot $entry.activationPath
        $direct = $root.Equals($target, $pathComparison)
        if (!$direct -and !(Test-LifecycleDescendant $target $root)) { continue }
        $rules = @($entry['ownerPolicy'] | Where-Object { $_ })
        $identity += "$id|$root|$($rules -join ',')"
        if (!$direct -and $entry['memberPolicies']) {
            foreach ($memberId in $entry.memberPolicies.Keys) {
                $record = $entry.memberPolicies[$memberId]
                $memberRoot = Get-ActivationPath $record.root
                if (![IO.Path]::GetDirectoryName($memberRoot).Equals($root,$pathComparison)) { throw 'Invalid member policy root.' }
                if (!$memberRoot.Equals($target,$pathComparison) -and !(Test-LifecycleDescendant $target $memberRoot)) { continue }
                $memberRules += @($record.rules)
                $identity += "$id|$memberId|$memberRoot|$($record.profileId)|$($record.rules -join ',')"
            }
        }
        if ($direct) { $own = $rules }
        elseif ($rules.Count) {
            $inherited += $rules
            $sources += @{id=$id; rules=$rules}
        }
    }
    $own += $memberRules
    # Keep restrictions from older installations effective across the catalog transition.
    $aliases = @(foreach ($rule in ($own + $inherited)) {
        if ($rule -ceq 'deny/workspace-cleanup') { 'deny/build-artifacts' }
        if ($rule -cmatch '^hide/(codex|claude)/void-workspace-cleanup$') { "hide/$($Matches[1])/void-build-artifacts" }
    })
    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($identity -join "`n")))
    return @{status='policy'; own=$own; inherited=@($inherited | Sort-Object -Unique); sources=$sources
        effective=@($own + $inherited + $aliases | Sort-Object -Unique); token=[Convert]::ToHexString($hash)}
}

function Set-VoidAgentOwnerPolicy {
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$ExpectedToken,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Rules)
    $root = Get-LifecycleInfrastructureRoot $RuntimeRoot
    Assert-VawWritableGeneration $root
    $allowed = @('readOnly','protectRemoval','protectPackages','blockCodex','blockClaude')
    $registry = Read-ActivationMap (Join-Path $root 'capabilities/registry.json')
    $allowed += @($registry.capabilities | Where-Object id -CNotIn @('project-binding','skill-discovery','workspace-deployment','deployment','worktree-closure') |
        ForEach-Object { "deny/$($_.id)" })
    foreach ($key in $Rules) {
        if ($key -cmatch '^hide/(codex|claude)/[a-z0-9][a-z0-9._-]{0,99}$' -and $key -cnotmatch '/project-binding$') { continue }
        if ($key -cnotin $allowed) { throw "Unsupported policy rule '$key'." }
    }
    $indexPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $root Registry) 'activations.json')
    $lockPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $root Registry) 'activations.lock')
    $lease = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        $target = Get-VoidAgentLocalActivation -InfrastructureRoot $root -Id $Id
        if ($target.status -ceq 'not_registered') {
            $target = Resolve-VoidAgentScope -InfrastructureRoot $root -Id $Id -Path $Path
            if (!$target['ownerId'] -or $target.registered) { throw 'Member registration changed. Refresh first.' }
        }
        if ($target.status -cne 'resolved' -or !$target.root.Equals($Path, $pathComparison)) {
            throw 'The installation identity changed. Refresh before editing policy.'
        }
        if ((Get-VoidAgentActivationRestrictions -RuntimeRoot $root -Path $Path)['adapterTransition']) {
            throw 'Recover the interrupted workspace adapter transition before editing policy.'
        }
        $current = Get-VoidAgentOwnerPolicy -RuntimeRoot $root -Path $Path
        if ($current.token -cne $ExpectedToken) { throw 'Policy changed. Reload before saving.' }
        $index = Read-ActivationIndex $indexPath
        $normalized = @($Rules | Sort-Object -Unique)
        if ($target['ownerId']) {
            $owner = $index.activations[$target.ownerId]
            if (!$owner['memberPolicies']) { $owner.memberPolicies = @{} }
            $existing = $owner.memberPolicies[$Id]
            if ($existing -and (!$existing.root.Equals($target.root,$pathComparison) -or $existing.profileId -cne $target.profileId)) {
                throw 'This policy belongs to another member. Reconcile its identity first.'
            }
            if ($normalized.Count) {
                $owner.memberPolicies[$Id] = @{root=$target.root;profileId=$target.profileId;rules=$normalized}
            } else {
                # Clear only this member. An empty record still blocks a later registration.
                $owner.memberPolicies.Remove($Id)
                if (!$owner.memberPolicies.get_Count()) { $owner.Remove('memberPolicies') }
            }
        } else { $index.activations[$Id].ownerPolicy = $normalized }
        Write-VoidAgentJsonFile -Path $indexPath -Value $index | Out-Null
        return Get-VoidAgentOwnerPolicy -RuntimeRoot $root -Path $Path
    } finally { $lease.Dispose() }
}

function Assert-VoidAgentPackagePolicy {
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)][string]$Path,
        [string[]]$Agents, [string[]]$Capabilities, [switch]$Replace)
    Assert-VawWritableGeneration $RuntimeRoot
    $rules = (Get-VoidAgentOwnerPolicy -RuntimeRoot $RuntimeRoot -Path $Path).effective
    if ('readOnly' -cin $rules) { throw 'Owner policy blocks changes to this installation.' }
    if ($Replace -and 'protectPackages' -cin $rules) { throw 'Owner policy protects installed packages from replacement.' }
    foreach ($agent in $Agents) {
        if ("block$agent" -in $rules) { throw "Owner policy blocks $agent installation." }
    }
    foreach ($capability in $Capabilities) {
        if ("deny/$capability" -cin $rules) { throw "Owner policy blocks installation of '$capability'." }
    }
}
