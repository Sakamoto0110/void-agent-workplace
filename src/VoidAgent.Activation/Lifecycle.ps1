# This release is inspection-first. Removing a legacy marker cannot enable cutover.
function Assert-VawTransitionAllowed([string]$Action) {
    throw "VAW stabilization hold: '$Action' is suspended. Use read-only checks and plans."
}

function Get-LifecycleInfrastructureRoot([string]$RuntimeRoot) {
    $root = Get-ActivationPath ([IO.Path]::GetFullPath($RuntimeRoot))
    if ([IO.Path]::GetFileName($root) -ceq 'runtime' -and
        [IO.Path]::GetFileName((Split-Path -Parent $root)) -ceq 'scripts') {
        $locator = Join-Path $root '../../runtime.json'
        if (Test-Path -LiteralPath $locator -PathType Leaf) {
            return Get-ActivationPath (Read-ActivationMap ([IO.Path]::GetFullPath($locator))).sourceRoot
        }
    }
    return $root
}

function Test-LifecycleDescendant([string]$Path, [string]$Root) {
    $prefix = if ([IO.Path]::EndsInDirectorySeparator($Root)) { $Root } else { $Root + [IO.Path]::DirectorySeparatorChar }
    return $Path.StartsWith($prefix, $pathComparison)
}

function Get-VoidAgentActivationRestrictions {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$RuntimeRoot)

    $infrastructure = Get-LifecycleInfrastructureRoot $RuntimeRoot
    $indexPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Registry) 'activations.json')
    $index = Read-ActivationIndex $indexPath
    $result = @{paused=(Test-VawMaintenanceHold $infrastructure); skillsEnabled=$true; removed=$false; deleting=$false}
    $target = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path, (Get-Location).ProviderPath))
    foreach ($key in $index.activations.Keys) {
        $entry = $index.activations[$key]
        $journal = if ($entry.type -ceq 'workspace') { Join-Path $infrastructure "installations/adapter-updates/$key/state.json" }
        $hasJournal = $journal -and (Test-Path -LiteralPath $journal -ErrorAction Stop)
        if (!$hasJournal -and !$entry['paused'] -and !$entry['skillsDisabled'] -and !$entry['deletionId'] -and !$entry['deleted']) { continue }
        $root = Get-LifecycleTargetRoot $entry.activationPath
        if (!$target.Equals($root, $pathComparison) -and
            !($entry.type -ceq 'workspace' -and (Test-LifecycleDescendant $target $root))) { continue }
        if ($hasJournal -and (Get-AdapterJournal $journal).status -cin 'applying','rolling_back') {
            $result.adapterTransition=$true
            $result.paused=$true
            $result.skillsEnabled=$false
        }
        # A completed workspace removal does not retire an independent project
        # just because its checkout is inside the same directory.
        if ($entry.type -ceq 'workspace' -and $entry['deleted'] -and !$entry['deletionId'] -and
            (Test-LifecycleDescendant $target $root)) {
            $independent = $index.activations.Values | Where-Object {
                $_.type -ceq 'project' -and !$_['workspaceId'] -and !$_['deleted'] -and !$_['deletionId'] -and
                (Get-LifecycleTargetRoot $_.activationPath).Equals($target,$pathComparison) -and
                (Test-Path -LiteralPath $_.activationPath -PathType Leaf)
            }
            if ($independent) { continue }
        }
        if ($entry['deletionId']) { $result.deleting = $true }
        if ($entry['deletionId'] -or $entry['deleted']) { $result.removed = $true }
        if ($entry['paused'] -or $result.removed) { $result.paused = $true }
        if ($entry['skillsDisabled'] -or $result.removed) { $result.skillsEnabled = $false }
    }
    return $result
}

function Assert-VoidAgentActivationAllowsWork {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$RuntimeRoot)

    Assert-VawWritableGeneration (Get-LifecycleInfrastructureRoot $RuntimeRoot)
    $state = Get-VoidAgentActivationRestrictions -Path $Path -RuntimeRoot $RuntimeRoot
    if ($state.removed) { throw 'The VAW activation was deleted or is being deleted.' }
    if ($state.paused) { throw 'The VAW activation is paused. Resume it before starting this operation.' }
    if ('readOnly' -cin (Get-VoidAgentOwnerPolicy -RuntimeRoot $RuntimeRoot -Path $Path).effective) {
        throw 'Owner policy blocks changes to this installation.'
    }
}

function Assert-LifecycleOrdinaryTree([string]$Path, [switch]$Fingerprint) {
    $root = Get-ActivationPath $Path
    if ($Fingerprint) { $inventory = [Collections.Generic.List[string]]::new() }
    foreach ($item in Get-ChildItem -LiteralPath $root -Force -Recurse -ErrorAction Stop) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "The governance tree contains a symbolic link or junction: '$($item.FullName)'."
        }
        if ($Fingerprint) {
            $hash = if ($item.PSIsContainer) { 'directory' } else { Get-VoidAgentFileHash $item.FullName }
            $inventory.Add("$hash $([IO.Path]::GetRelativePath($root, $item.FullName))")
        }
    }
    if ($Fingerprint) {
        $inventory.Sort([StringComparer]::Ordinal)
        $bytes = [Text.Encoding]::UTF8.GetBytes(($inventory -join [char]0))
        return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    }
}

function Invoke-VoidAgentActivationLifecycle {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$InfrastructureRoot,
        [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$Id,
        [Parameter(Mandatory)][ValidateSet('pause','resume','disable','enable','delete','purge')][string]$Action,
        [switch]$Preview,
        [string]$ExpectedPreview,
        [switch]$ConfirmedRemoval,
        [string[]]$ReviewedMemberIds,
        [string]$PurgePhrase,
        [string]$PurgePath
    )

    $infrastructure = Get-ActivationPath $InfrastructureRoot
    $restrictOnly = $Action -in 'pause','disable'
    Assert-VawWritableGeneration $infrastructure -RestrictOnly:$restrictOnly
    $id = $Id.ToLowerInvariant()
    $indexPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Registry) 'activations.json')
    $index = Read-ActivationIndex $indexPath
    $selected = $index.activations[$id]
    if (!$selected) { throw "No activation is registered as '$id'." }
    $root = Get-LifecycleTargetRoot $selected.activationPath
    if (!$Preview -and (Get-VoidAgentActivationRestrictions -Path $root -RuntimeRoot $infrastructure)['adapterTransition']) {
        throw 'Recover the interrupted workspace adapter transition before changing this installation.'
    }
    $governance = Get-ActivationPath (Join-Path $root '.governance')
    $removing = $Action -in 'delete','purge'
    if ($removing) { Assert-VawNoRootMigration $root }
    if (!$removing -and ($selected['deleted'] -or $selected['deletionId'])) {
        throw "Activation '$id' was deleted or is being deleted."
    }
    if ($Action -eq 'delete' -and $selected['deleted'] -and !$selected['deletionId']) {
        return Get-VoidAgentLocalActivation -InfrastructureRoot $infrastructure -Id $id
    }
    if ($selected['deletionId'] -and (!$selected['teardown'] -or $selected.teardown.action -cne $Action)) {
        throw 'Finish the pending teardown with its original command. An earlier deletion journal requires its original runtime.'
    }
    $activationHash = $null
    if (!$selected['deletionId'] -and !$selected['deleted']) {
        $resolved = Get-VoidAgentLocalActivation -InfrastructureRoot $infrastructure -Id $id
        if ($resolved.status -cne 'resolved') { throw "Activation '$id' could not be resolved." }
        $activationHash = Get-VoidAgentFileHash -Path $resolved.activationPath
    }
    $plan = if ($removing) { Get-LifecycleRemovalPlan $index $id $infrastructure $root $Action }
    $snapshot = $selected | ConvertTo-Json -Depth 25 -Compress
    $previewToken = if ($removing) {
        $payload = [ordered]@{id=$id; root=$root; runtime=$infrastructure; action=$Action
            snapshot=$snapshot; activationHash=$activationHash; plan=$plan} | ConvertTo-Json -Depth 25 -Compress
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($payload)))
    }
    if ($ExpectedPreview -and $ExpectedPreview -cne $previewToken) {
        throw 'The removal plan changed. Review it again before applying.'
    }
    if ($Preview -or !$PSCmdlet.ShouldProcess($governance, "VAW activation $Action")) {
        if (!$removing) { return @{status='preview'; action=$Action; id=$id; governancePath=$governance} }
        $review = Get-LifecycleRemovalPreview $plan $id $root
        $review.status = 'preview'
        $review.previewToken = $previewToken
        return $review
    }
    # Only an explicitly approved, matching review can leave inspection mode.
    if ($removing -and (!$ConfirmedRemoval -or !$ExpectedPreview)) { Assert-VawTransitionAllowed $Action }
    if ($Action -eq 'purge') {
        if ($root.Equals($infrastructure, $pathComparison) -or (Test-LifecycleDescendant $infrastructure $governance)) {
            throw 'Purge cannot remove governance from the VAW runtime itself.'
        }
        $prompt = !$PSBoundParameters.ContainsKey('PurgePhrase') -and !$PSBoundParameters.ContainsKey('PurgePath')
        if ($prompt) { $PurgePhrase = Read-Host "Permanently purge '$id', its managed artifacts and its governance, including tracked files? Type PURGE $id" }
        if ($PurgePhrase -cne "PURGE $id") {
            return @{status='cancelled'; id=$id}
        }
        if ($prompt) { $PurgePath = Read-Host "Confirm again by typing the full governance path: $governance" }
        if ($PurgePath -cne $governance) {
            return @{status='cancelled'; id=$id}
        }
    }

    $lockPath = Get-ActivationPath (Join-Path (Split-Path -Parent $indexPath) 'activations.lock')
    $lease = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        Assert-VawWritableGeneration $infrastructure -RestrictOnly:$restrictOnly
        if ((Get-VoidAgentActivationRestrictions -Path $root -RuntimeRoot $infrastructure)['adapterTransition']) {
            throw 'Recover the interrupted workspace adapter transition before changing this installation.'
        }
        $index = Read-ActivationIndex $indexPath
        $current = $index.activations[$id]
        if (!$current -or ($current | ConvertTo-Json -Depth 25 -Compress) -cne $snapshot -or
            ($activationHash -and (Get-VoidAgentFileHash -Path (Get-ActivationPath $current.activationPath)) -cne $activationHash)) {
            throw 'The activation changed during the operation. Resolve it again before retrying.'
        }
        if ($removing) {
            Assert-VawNoRootMigration $root
            $rules = @((Get-VoidAgentOwnerPolicy -RuntimeRoot $infrastructure -Path $root).effective)
            if ($current.type -ceq 'workspace') {
                if ($current['memberPolicies']) {
                    foreach ($member in $current.memberPolicies.Values) { $rules += $member.rules }
                }
                foreach ($child in $index.activations.Values) {
                    if ($child.type -cne 'project' -or $child['deleted']) { continue }
                    $childRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($child.activationPath,'../../..'))
                    if (Test-LifecycleDescendant $childRoot $root) { $rules += $child['ownerPolicy'] }
                }
            }
            if ('protectRemoval' -cin $rules -or 'readOnly' -cin $rules) {
                throw 'Owner policy protects this installation against removal.'
            }
            $fresh = Get-LifecycleRemovalPlan $index $id $infrastructure $root $Action
            if (($fresh | ConvertTo-Json -Depth 25 -Compress) -cne ($plan | ConvertTo-Json -Depth 25 -Compress)) {
                throw 'The teardown target changed. Preview the operation again before retrying.'
            }
            Assert-LifecycleMemberApproval $fresh $ReviewedMemberIds $infrastructure
            Complete-LifecycleTeardown $index $indexPath $id $infrastructure $root $governance $activationHash $fresh
            if ($Action -eq 'purge') {
                return @{status='purged'; id=$id; type=$current.type; root=$root; governancePath=$governance}
            }
        } else {
            switch ($Action) {
                'pause' { $current.paused = $true }
                'resume' { $current.paused = $false }
                'disable' { $current.skillsDisabled = $true }
                'enable' { $current.skillsDisabled = $false }
            }
            if (($current | ConvertTo-Json -Depth 25 -Compress) -cne $snapshot) {
                Write-VoidAgentJsonFile -Path $indexPath -Value $index | Out-Null
            }
        }
    } finally { $lease.Dispose() }
    return Get-VoidAgentLocalActivation -InfrastructureRoot $infrastructure -Id $id
}

function Assert-LifecyclePurgeTarget($Index, [string]$Id, [string]$Governance) {
    foreach ($otherId in $Index.activations.Keys) {
        if ($otherId -cne $Id -and (Test-LifecycleDescendant ([IO.Path]::GetFullPath($Index.activations[$otherId].activationPath)) $Governance)) {
            throw "The governance directory contains another registered activation ('$otherId')."
        }
    }
    if (Test-Path -LiteralPath $Governance -PathType Container) {
        try { return Assert-LifecycleOrdinaryTree $Governance -Fingerprint }
        catch {
            $entry = $Index.activations[$Id]
            $hint = if (!$entry['deletionId'] -and !$entry['deleted']) {
                ' Choose Uninstall to keep the governance folders.'
            }
            throw "Permanent uninstall blocked. VAW cannot verify every item in '$Governance'.$hint $($_.Exception.Message)"
        }
    }
}

function Remove-LifecycleGovernance($Target, [string]$Root, [string]$Governance) {
    $stagingRoot = Get-ActivationPath (Join-Path $Root 'recovery/vaw-deletions')
    $staged = Get-ActivationPath (Join-Path $stagingRoot $Target.deletionId)
    if (Test-Path -LiteralPath $Governance) {
        if (Test-Path -LiteralPath $staged) { throw 'The deletion staging path is already occupied.' }
        if ($Target['deletionActivationHash'] -and (Get-VoidAgentFileHash -Path (Get-ActivationPath $Target.activationPath)) -cne $Target.deletionActivationHash) {
            throw 'The original activation changed after purge was recorded.'
        }
        Assert-LifecycleOrdinaryTree $Governance
        Protect-ActivationFiles $stagingRoot @($staged)
        [IO.Directory]::Move((Get-ActivationPath $Governance), (Get-ActivationPath $staged))
    }
    if (Test-Path -LiteralPath $staged) {
        Assert-LifecycleOrdinaryTree $staged
        if (!(Test-LifecycleDescendant $staged $Root) -or !(Split-Path -Parent $staged).Equals($stagingRoot, $pathComparison)) {
            throw 'Unsafe governance staging path.'
        }
        Remove-Item -LiteralPath $staged -Recurse -Force -ErrorAction Stop
    }
}
