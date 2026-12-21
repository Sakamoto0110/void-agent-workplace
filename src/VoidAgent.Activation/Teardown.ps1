function Read-LifecycleRegistry([string]$Path, [string]$Field) {
    $path = Get-ActivationPath $Path
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $document = Read-ActivationMap $path
    if ($document['schemaVersion'] -ne 1 -or $document[$Field] -isnot [array]) {
        throw "Invalid $Field registry at '$path'."
    }
    return $document
}

function Get-LifecycleRemoteKey($Entry) {
    return ConvertTo-Json -InputObject @($Entry.remoteName, $Entry.remoteIdentity) -Compress
}

function Get-LifecycleProjectKey($Entry) {
    return ConvertTo-Json -InputObject @($Entry.remoteName, $Entry.remoteIdentity, $Entry.profileId, $Entry.profileRevision) -Compress
}

function Get-LifecyclePackage([string]$Path, [string]$Infrastructure) {
    $root = Get-ActivationPath $Path
    if (!(Test-Path -LiteralPath $root)) { return $null }
    $manifestPath = Join-Path $root 'void-package.json'
    $manifest = Read-ActivationMap $manifestPath
    $runtime = Read-ActivationMap (Join-Path $root 'project-binding/runtime.json')
    if ($manifest['schemaVersion'] -ne 1 -or $manifest.agentId -cnotin 'codex','claude' -or
        !$runtime['sourceRoot'] -or !(Get-ActivationPath $runtime.sourceRoot).Equals($Infrastructure, $pathComparison) -or
        $runtime.profileId -cne $manifest.profileId -or $runtime.profileRevision -cne $manifest.profileRevision -or
        !($runtime['commandRoot']) -or !(Get-ActivationPath $runtime.commandRoot).Equals((Join-Path $root 'project-binding'), $pathComparison) -or
        'project-binding' -cnotin $manifest.skills -or @($manifest.skills | Where-Object { $_ -cnotmatch '^[a-z0-9][a-z0-9-]*$' }).Count) {
        throw "Package ownership could not be verified at '$root'."
    }
    return [ordered]@{path=$root; manifestHash=(Get-VoidAgentFileHash $manifestPath); skills=@($manifest.skills)
        agent=$manifest.agentId; profileId=$manifest.profileId; profileRevision=$manifest.profileRevision
        workplace=$manifest['workplace']; bindingsPath=$runtime['bindingsPath']}
}

function Get-LifecycleOtherOwners($Index, [string]$Id, [string[]]$RemovingIds) {
    $records = @(foreach ($otherId in $Index.activations.Keys) {
        $entry = $Index.activations[$otherId]
        if ($otherId -ceq $Id -or $otherId -cin $RemovingIds -or $entry['deleted'] -or !(Test-Path -LiteralPath $entry.activationPath -PathType Leaf)) { continue }
        $root = Get-LifecycleTargetRoot $entry.activationPath
        $record = Read-ActivationMap $entry.activationPath
        $setupPath = Join-Path (Get-VawProjectState $root) 'project-setup.json'
        $setup = if ($entry.type -ceq 'project' -and (Test-Path -LiteralPath $setupPath -PathType Leaf)) { Read-ActivationMap $setupPath }
        [ordered]@{root=$root; record=$record; setup=$setup}
    })
    return ,$records
}

function Get-LifecycleTeardownPlan($Index, [string]$Id, [string]$Infrastructure, [string]$Root, [string]$Action, [string[]]$RemovingIds) {
    $entry = $Index.activations[$Id]
    $governance = Join-Path $Root '.governance'
    if ($entry['deletionId']) {
        # A retry keeps the original targets but reviews the remaining content.
        $remaining = [ordered]@{}
        foreach ($key in $entry.teardown.Keys) { $remaining[$key] = $entry.teardown[$key] }
        if ($Action -eq 'purge') {
            $remaining.governanceHash = Assert-LifecyclePurgeTarget $Index $Id $governance
            $staged = Get-ActivationPath (Join-Path $Root "recovery/vaw-deletions/$($entry.deletionId)")
            if (Test-Path -LiteralPath $staged) {
                if (Test-Path -LiteralPath $governance) { throw 'A different governance folder now occupies the removal target.' }
                $remaining.stagedHash = Assert-LifecycleOrdinaryTree $staged -Fingerprint
            }
        }
        return $remaining
    }
    $plan = [ordered]@{action=$Action; registries=@(); packages=@(); files=@(); generations=@()}
    # Bind consent to authored content too, not just VAW's managed records.
    if ($Action -eq 'purge') { $plan.governanceHash = Assert-LifecyclePurgeTarget $Index $Id $governance }
    if ($entry['deleted']) {
        $plan.generations = @($entry['generations'] | Where-Object { $_ })
        return $plan
    }
    $record = Read-ActivationMap $entry.activationPath
    $setupPath = Join-Path (Get-VawStateDirectory $governance Project) 'project-setup.json'
    $setup = if ($entry.type -ceq 'project' -and (Test-Path -LiteralPath $setupPath -PathType Leaf)) { Read-ActivationMap $setupPath }
    $otherOwners = Get-LifecycleOtherOwners $Index $Id $RemovingIds
    $otherPackages = @(foreach ($owner in $otherOwners) {
        $owner.record['packages'] | Where-Object { $_ }
        if ($owner.setup) { $owner.setup.adapters.Values | ForEach-Object { $_.destinationRoot } }
    })
    $packages = @(if ($entry.type -ceq 'workspace') {
        foreach ($path in @($record['packages'] | Where-Object { $_ })) {
            if (!(Test-LifecycleDescendant (Get-ActivationPath $path) (Get-VawStateDirectory $Infrastructure Selection))) {
                throw "Workspace package is outside the installation's local directory: '$path'."
            }
            $package = Get-LifecyclePackage $path $Infrastructure
            if ($package) {
                if (!$package.workplace -or $package.workplace.revision -cne $record.workplaceRevision) {
                    throw "Workspace package revision does not match its activation: '$path'."
                }
                $package
            }
        }
    } elseif ($setup) {
        foreach ($agent in $setup.adapters.Keys) {
            $destination = Resolve-VoidAgentProjectPackageDestination -RepositoryRoot $Root -Path $setup.adapters[$agent].destinationRoot
            $package = Get-LifecyclePackage $destination $Infrastructure
            if ($package) {
                if ($package.workplace -or $package.profileId -cne $setup.profileId -or
                    $package.profileRevision -cne $setup.profileRevision -or $package.agent -cne $agent) {
                    throw "Project package does not match its setup receipt: '$destination'."
                }
                $package
            }
        }
    })
    $plan.packages = @($packages | Where-Object path -NotIn $otherPackages)
    foreach ($package in $plan.packages) {
        foreach ($skill in $package.skills) {
            $directory = Get-ActivationPath (Join-Path $package.path $skill)
            if (Test-Path -LiteralPath $directory) { Assert-LifecycleOrdinaryTree $directory }
        }
    }
    $registryPaths = @(@($record['bindingsPath']) + @($record['registryMirrors']) + @($packages | ForEach-Object { $_.bindingsPath }) +
        @($(if ($setup) { $setup['bindingsPath'] })) | Where-Object { $_ } | ForEach-Object { Get-ActivationPath $_ } | Select-Object -Unique)
    if ($registryPaths.Count -and $entry.type -ceq 'workspace') {
        $selectedRegistries = Select-LifecycleRegistries $record $packages $registryPaths
        $registryPaths = $selectedRegistries.paths
        $plan.preservedRegistries = $selectedRegistries.preserved
    }
    if ($registryPaths.Count) {
        $plan.registries = @(Get-LifecycleRegistryTargets $entry.type $Root $record $setup $packages $registryPaths $otherOwners)
    }
    $selector = Get-ActivationPath (Join-Path (Get-VawStateDirectory $Infrastructure Selection) 'installation.json')
    $activationLock = Join-Path (Get-VawStateDirectory $governance Project) 'activation.lock'
    $setupLock = Join-Path (Get-VawStateDirectory $governance Project) 'project-setup.lock'
    $identity = if ($entry.type -ceq 'project' -and (Read-ProjectIdentity $Root $Infrastructure $Id)) {
        Join-Path $governance 'profile.json'
    }
    # Keep the activation locator until the receipt is gone, even on interruption.
    $plan.files = @(foreach ($file in $selector, $setupPath, $activationLock, $setupLock, $identity, $entry.activationPath) {
        if (!$file) { continue }
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        if ($file -eq $selector) {
            $selection = Read-ActivationMap $selector
            if (!$selection['activationPath'] -or
                ![IO.Path]::GetFullPath($selection.activationPath, $Infrastructure).Equals($entry.activationPath, $pathComparison)) { continue }
        }
        [ordered]@{path=$file; hash=(Get-VoidAgentFileHash (Get-ActivationPath $file))}
    })
    if ($record['packageInventoryPath']) {
        $inventory = Get-ActivationPath $record.packageInventoryPath
        $generation = Split-Path -Parent $inventory
        if ((Split-Path -Parent $generation).Equals((Join-Path (Get-VawStateDirectory $Infrastructure Selection) 'deployments'), $pathComparison) -and
            (Split-Path -Leaf $inventory) -ceq 'package-inventory.json') {
            if (!$record['packageInventorySha256'] -or (Get-VoidAgentFileHash $inventory) -ne $record.packageInventorySha256) {
                throw "The selected deployment inventory changed: '$inventory'."
            }
            $inventoryRecord = Read-ActivationMap $inventory
            $selectedPackages = @($record['packages'] | Where-Object { $_ })
            if (!$selectedPackages.Count -or (Compare-Object $selectedPackages $inventoryRecord.roots) -or
                @($selectedPackages | Where-Object { !(Test-LifecycleDescendant $_ $generation) }).Count) {
                throw "The selected packages do not match their deployment inventory: '$inventory'."
            }
            $plan.generations = @([ordered]@{path=$generation; hash=$record.packageInventorySha256})
        }
    }
    return $plan
}

function Get-LifecycleRegistryTargets([string]$Type, [string]$Root, $Record, $Setup, [array]$Packages, [array]$Paths, [array]$OtherOwners) {
    Import-Module (Join-Path $modules 'VoidAgent.Binding/VoidAgent.Binding.psm1')
    $workplaceIds = @(@($Record['workplaceId']) + @($Packages | ForEach-Object { if ($_.workplace) { $_.workplace.id } }) |
        Where-Object { $_ } | Select-Object -Unique)
    $companions = @($Paths | ForEach-Object { Get-VoidAgentWorkplaceBindingsPath $_ } | Select-Object -Unique)
    $workplaceKey = $null
    $remoteKeys = @()
    $sharedCompanions = @()
    if ($Type -eq 'workspace') {
        if ($workplaceIds.Count -ne 1) { throw 'The activation does not identify a unique workplace for registry teardown.' }
        $sharedCompanions = @(foreach ($owner in $OtherOwners) {
            $other = $owner.record
            if (!$other['workplacePath'] -or $other['workplaceRevision'] -cne $Record.workplaceRevision) { continue }
            $ownerCompanions = @(@($other['bindingsPath']) + @($other['registryMirrors']) | Where-Object { $_ } |
                ForEach-Object { Get-VoidAgentWorkplaceBindingsPath $_ } | Where-Object { $_ -in $companions })
            if (!$ownerCompanions.Count) { continue }
            $ownerId = $other['workplaceId']
            if (!$ownerId) {
                foreach ($path in @($other['packages'] | Where-Object { $_ })) {
                    $manifest = Get-ActivationPath (Join-Path $path 'void-package.json')
                    if (!(Test-Path -LiteralPath $manifest -PathType Leaf)) { continue }
                    $package = Read-ActivationMap $manifest
                    if ($package['workplace']) { $ownerId = $package.workplace.id; break }
                }
            }
            if (!$ownerId -or $ownerId -ceq $workplaceIds[0]) { $ownerCompanions }
        })
        $rows = @(foreach ($companion in $companions) {
            $doc = Read-LifecycleRegistry $companion 'workplaceBindings'
            if ($doc) { $doc.workplaceBindings | Where-Object workplaceId -CEQ $workplaceIds[0] }
        })
        foreach ($row in $rows) {
            if ($row.workplaceRevision -cne $Record.workplaceRevision) { throw 'A workplace mirror points to another revision.' }
            $pins = @($row.members | ForEach-Object { Get-LifecycleRemoteKey $_ } | Sort-Object -Unique)
            if ($remoteKeys.Count -and (Compare-Object $remoteKeys $pins -CaseSensitive)) {
                throw 'The workplace registry mirrors disagree about membership.'
            }
            $remoteKeys = $pins
        }
        if (!$remoteKeys.Count -and $Packages.Count) { throw 'No registry mirror identifies the enrolled workplace members.' }
        $workplaceKey = "$($workplaceIds[0])/$($Record.workplaceRevision)"
    } elseif ($Setup -and $Setup.bindingKind -ceq 'remote') {
        if ($Setup['remoteName'] -and $Setup['remoteIdentity']) {
            $remoteKeys = @(Get-LifecycleRemoteKey $Setup)
        } else {
            $remoteKeys = @( (Get-VoidAgentRepositoryContext -RepositoryPath $Root).Remotes | ForEach-Object {
                Get-LifecycleRemoteKey @{remoteName=$_.Name; remoteIdentity=$_.Identity}
            })
        }
    }
    $sharedRemotes = @(foreach ($owner in $OtherOwners) {
        if ($owner.setup -and $owner.setup.bindingKind -ceq 'remote') {
            if ($owner.setup['remoteName'] -and $owner.setup['remoteIdentity']) { Get-LifecycleRemoteKey $owner.setup }
            else {
                (Get-VoidAgentRepositoryContext -RepositoryPath $owner.root).Remotes | ForEach-Object {
                    Get-LifecycleRemoteKey @{remoteName=$_.Name; remoteIdentity=$_.Identity}
                }
            }
        }
    })
    $profileIds = @($Packages | ForEach-Object { $_.profileId } | Select-Object -Unique)
    foreach ($path in $Paths) {
        $doc = Read-LifecycleRegistry $path 'bindings'
        if (!$doc) { continue }
        $companion = Get-VoidAgentWorkplaceBindingsPath $path
        if ($companion -in $sharedCompanions) { continue }
        $workplaces = Read-LifecycleRegistry $companion 'workplaceBindings'
        $otherPins = @(if ($workplaces) {
            $workplaces.workplaceBindings | Where-Object { "$($_.workplaceId)/$($_.workplaceRevision)" -cne $workplaceKey } |
                ForEach-Object { $_.members } | ForEach-Object { Get-LifecycleRemoteKey $_ }
        })
        $keys = @(foreach ($row in $doc.bindings) {
            $key = Get-LifecycleRemoteKey $row
            if ($key -cnotin $remoteKeys -or $key -cin $otherPins -or $key -cin $sharedRemotes) { continue }
            if ($Type -eq 'workspace') {
                if (($profileIds.Count -and $row.profileId -cnotin $profileIds) -or $row.profileRevision -cne $Record.profileRevision) { continue }
            } elseif ($row.profileId -cne $Setup.profileId -or $row.profileRevision -cne $Setup.profileRevision) { continue }
            Get-LifecycleProjectKey $row
        })
        [ordered]@{path=$path; field='bindings'; keys=$keys; companion=$companion; workplaceKey=$workplaceKey; members=@($remoteKeys)}
    }
    if ($workplaceKey) {
        foreach ($path in $companions) {
            if ($path -in $sharedCompanions) { continue }
            [ordered]@{path=$path; field='workplaceBindings'; keys=@($workplaceKey); members=@($remoteKeys)}
        }
    }
}

function Remove-LifecycleRegistryEntries($Target) {
    $path = Get-ActivationPath $Target.path
    if (!$Target.keys.Count -or !(Test-Path -LiteralPath $path -PathType Leaf)) { return }
    $before = Get-VoidAgentFileHash $path
    $doc = Read-LifecycleRegistry $Target.path $Target.field
    if (!$doc) { return }
    $protected = @(if ($Target.field -eq 'bindings') {
        $workplaces = Read-LifecycleRegistry $Target.companion 'workplaceBindings'
        if ($workplaces) {
            foreach ($row in @($workplaces.workplaceBindings | Where-Object { "$($_.workplaceId)/$($_.workplaceRevision)" -ceq $Target.workplaceKey })) {
                $pins = @($row.members | ForEach-Object { Get-LifecycleRemoteKey $_ } | Sort-Object -Unique)
                if (Compare-Object $Target.members $pins -CaseSensitive) { throw 'Workplace membership changed during teardown.' }
            }
            $workplaces.workplaceBindings | Where-Object { "$($_.workplaceId)/$($_.workplaceRevision)" -cne $Target.workplaceKey } |
                ForEach-Object { $_.members } | ForEach-Object { Get-LifecycleRemoteKey $_ }
        }
    })
    $kept = @(foreach ($row in $doc[$Target.field]) {
        if ($Target.field -eq 'bindings') {
            if ((Get-LifecycleProjectKey $row) -cnotin $Target.keys -or (Get-LifecycleRemoteKey $row) -cin $protected) { $row }
        } else {
            $key = "$($row.workplaceId)/$($row.workplaceRevision)"
            if ($key -cnotin $Target.keys) { $row; continue }
            $members = @($row.members | ForEach-Object { Get-LifecycleRemoteKey $_ } | Sort-Object -Unique)
            if (Compare-Object $Target.members $members -CaseSensitive) { throw 'Workplace membership changed during teardown.' }
        }
    })
    if ($kept.Count -eq $doc[$Target.field].Count) { return }
    if ((Get-VoidAgentFileHash (Get-ActivationPath $Target.path)) -cne $before) { throw "Registry changed during teardown: '$($Target.path)'." }
    $doc[$Target.field] = $kept
    Write-VoidAgentJsonFile -Path $Target.path -Value $doc | Out-Null
}

function Remove-LifecyclePackage($Package, [string]$Infrastructure, [string]$Root) {
    $path = Get-ActivationPath $Package.path
    if (!(Test-LifecycleDescendant $path $Root) -and !(Test-LifecycleDescendant $path (Get-VawStateDirectory $Infrastructure Selection))) {
        throw "Package destination is outside the teardown scope: '$path'."
    }
    $manifest = Get-ActivationPath (Join-Path $path 'void-package.json')
    if (!(Test-Path -LiteralPath $manifest -PathType Leaf)) { return }
    if ((Get-VoidAgentFileHash $manifest) -cne $Package.manifestHash) { throw "Package changed during teardown: '$path'." }
    foreach ($skill in $Package.skills) {
        if ($skill -cnotmatch '^[a-z0-9][a-z0-9-]*$') { throw "Invalid package skill path: '$skill'." }
        $directory = Get-ActivationPath (Join-Path $path $skill)
        if (!(Test-Path -LiteralPath $directory)) { continue }
        Assert-LifecycleOrdinaryTree $directory
        Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction Stop
    }
    Remove-Item -LiteralPath $manifest -Force -ErrorAction Stop
    if (!(Get-ChildItem -LiteralPath $path -Force | Select-Object -First 1)) { [IO.Directory]::Delete($path) }
}

function Remove-LifecycleGeneration($Generation, $OtherOwners, [string]$Infrastructure, [string]$DeletionId) {
    $path = Get-ActivationPath $Generation.path
    $parent = Join-Path (Get-VawStateDirectory $Infrastructure Selection) 'deployments'
    if (!(Split-Path -Parent $path).Equals($parent, $pathComparison)) { throw 'Purge generation is outside its expected deployment directory.' }
    foreach ($owner in $OtherOwners) {
        $references = @($owner.record['packages']) + @($owner.record['packageInventoryPath']) + @($owner.record['evidence'])
        foreach ($reference in @($references | Where-Object { $_ })) {
            $fullReference = [IO.Path]::GetFullPath($reference)
            if ($fullReference.Equals($path, $pathComparison) -or (Test-LifecycleDescendant $fullReference $path)) { return }
        }
    }
    $staged = Get-ActivationPath (Join-Path $parent ('.purge-' + $DeletionId))
    if (Test-Path -LiteralPath $path -PathType Container) {
        if ((Test-Path -LiteralPath $staged) -or
            (Get-VoidAgentFileHash (Get-ActivationPath (Join-Path $path 'package-inventory.json'))) -ne $Generation.hash) {
            throw "Deployment generation changed or its staging path is occupied: '$path'."
        }
        Assert-LifecycleOrdinaryTree $path
        [IO.Directory]::Move($path, $staged)
    }
    if (Test-Path -LiteralPath $staged -PathType Container) {
        Assert-LifecycleOrdinaryTree $staged
        Remove-Item -LiteralPath $staged -Recurse -Force -ErrorAction Stop
    }
}

function Assert-LifecycleSetupIdle([string]$Governance) {
    $setupLock = Get-ActivationPath (Join-Path (Get-VawStateDirectory $Governance Project) 'project-setup.lock')
    if (Test-Path -LiteralPath $setupLock -PathType Leaf) {
        $setupLease = [IO.File]::Open($setupLock, 'Open', 'ReadWrite', 'None')
        $setupLease.Dispose()
    }
}

function Start-LifecycleTeardown($Entry, $Plan, [string]$ActivationHash) {
    $Entry.deletionId = [Guid]::NewGuid().ToString('N')
    if ($ActivationHash) { $Entry.deletionActivationHash = $ActivationHash }
    $Entry.teardown = $Plan
}

function Complete-LifecycleTeardown($Index, [string]$IndexPath, [string]$Id, [string]$Infrastructure, [string]$Root, [string]$Governance, [string]$ActivationHash, $Plan, [switch]$Nested) {
    $entry = $Index.activations[$Id]
    $purge = $Plan.action -ceq 'purge'
    $children = @($Plan['members'] | Where-Object { $_ -and $_.registered })
    Assert-LifecycleSetupIdle $Governance
    foreach ($child in $children) { Assert-LifecycleSetupIdle (Join-Path $child.root '.governance') }
    if (!$entry['deletionId']) {
        if ($Nested) { throw 'Missing workspace removal journal.' }
        Start-LifecycleTeardown $entry $Plan $ActivationHash
        foreach ($child in $children) {
            $target = $Index.activations[$child.id]
            Start-LifecycleTeardown $target $child.plan $child.activationHash
            $target.removalOwner = $Id
        }
        # Persist the entire batch before touching a package. A partial run
        # remains unavailable and can be resumed only through its parent.
        Write-VoidAgentJsonFile -Path $IndexPath -Value $Index | Out-Null
    }
    # A registered workspace owns one local queue. Its nested uninstalls
    # cannot retire that queue. Flush the administrative event before purge.
    if (!$Nested -and ((Test-Path -LiteralPath (Join-Path $Infrastructure 'mcp/bridge-scoped.required')) -or
            (Test-Path -LiteralPath (Join-Path $Infrastructure 'mcp/bridge-scopes.json')) -or
            (Test-Path -LiteralPath (Join-Path $Governance 'databases/main.sqlite')) -or
            (Test-Path -LiteralPath (Join-Path $Governance 'mcp/bridge.sqlite')))) {
        $bridge = Join-Path $Infrastructure 'tools/bridge/Vaw.Bridge.exe'
        if (!(Test-Path -LiteralPath $bridge -PathType Leaf)) { throw 'Install the matching Bridge host before resuming removal.' }
        & $bridge --retire-store $Infrastructure $Id $Root $entry.deletionId
        if ($LASTEXITCODE -ne 0) { throw 'Bridge retirement incomplete. Resume this removal after checking the local store and audit.' }
    }
    foreach ($link in $Plan['exposure']) {
        Remove-LifecycleExposureLink $link $Root $Plan.members $Plan.packages
    }
    foreach ($child in $children) {
        $folder = Get-ActivationPath (Join-Path $child.root '.governance')
        Complete-LifecycleTeardown $Index $IndexPath $child.id $Infrastructure $child.root $folder $child.activationHash $child.plan -Nested
    }
    foreach ($target in $Plan.registries) { Remove-LifecycleRegistryEntries $target }
    foreach ($package in $Plan.packages) { Remove-LifecyclePackage $package $Infrastructure $Root }
    foreach ($file in $Plan.files) {
        $path = Get-ActivationPath $file.path
        if ($purge -and (Test-LifecycleDescendant $path $Governance)) { continue }
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        if ((Get-VoidAgentFileHash $path) -cne $file.hash) { throw "Installation record changed during teardown: '$path'." }
        Remove-Item -LiteralPath $path -Force -ErrorAction Stop
    }
    if ($purge) {
        $otherOwners = Get-LifecycleOtherOwners $Index $Id
        foreach ($generation in $Plan.generations) { Remove-LifecycleGeneration $generation $otherOwners $Infrastructure $entry.deletionId }
        Remove-LifecycleGovernance $entry $Root $Governance
        $Index.activations.Remove($Id) | Out-Null
    } else {
        $completed = @{type=$entry.type; activationPath=$entry.activationPath; deleted=$true}
        if ($entry['governanceId']) { $completed.governanceId = $entry.governanceId }
        if ($children.Count) {
            $completed.removedMembers = @(foreach ($child in $children) {
                if ($child.origin) {
                    [ordered]@{id=$child.id; root=$child.root; registered=$true; governanceId=$child.origin}
                }
            })
        }
        if ($Plan.generations.Count) { $completed.generations = $Plan.generations }
        $Index.activations[$Id] = $completed
    }
    if (!$Nested) { Write-VoidAgentJsonFile -Path $IndexPath -Value $Index | Out-Null }
}
