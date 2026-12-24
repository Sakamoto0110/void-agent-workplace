# Installation commands for agents (VAW-OPS-R008): which installation a command targets, the two pause
# levels with their native skill exposure, and the update check, apply and rollback steps.

function Resolve-VoidAgentInstallationTarget {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path)

    $infrastructure = Get-ActivationPath $InfrastructureRoot
    $indexPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Registry) 'activations.json')
    $index = Read-ActivationIndex $indexPath
    if ($Id) {
        $key = $Id.ToLowerInvariant()
        $entry = $index.activations[$key]
        if (!$entry) { throw "No installation is registered as '$key'. List them with 'vaw.ps1 activation list'." }
        return [ordered]@{ id = $key; type = [string]$entry.type; root = (Get-LifecycleTargetRoot $entry.activationPath)
            activationPath = [string]$entry.activationPath; infrastructureRoot = $infrastructure }
    }
    $start = if ($Path) { $Path } else { (Get-Location).ProviderPath }
    $target = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($start))
    $found = @(foreach ($key in @($index.activations.Keys)) {
        $entry = $index.activations[$key]
        try { $root = Get-LifecycleTargetRoot $entry.activationPath } catch { continue }
        if ($target.Equals($root, $pathComparison) -or (Test-LifecycleDescendant $target $root)) {
            [pscustomobject]@{ id = [string]$key; type = [string]$entry.type; root = $root; activationPath = [string]$entry.activationPath }
        }
    }) | Sort-Object { $_.root.Length } -Descending
    $found = @($found)
    if ($found.Count -eq 0) {
        throw "'$target' is not inside a registered installation. Pass -Id (see 'vaw.ps1 activation list')."
    }
    if ($found.Count -gt 1 -and $found[0].root.Length -eq $found[1].root.Length) {
        throw "More than one installation matches '$target'. Pass -Id."
    }
    return [ordered]@{ id = $found[0].id; type = $found[0].type; root = $found[0].root
        activationPath = $found[0].activationPath; infrastructureRoot = $infrastructure }
}

# ---- native skill exposure -------------------------------------------------------------------------

function Get-VoidAgentExposureLinks {
    param([Parameter(Mandatory)]$Target)
    $managedRoot = Get-VawStateDirectory $Target.infrastructureRoot Selection
    $folders = @($Target.root)
    if ($Target.type -ceq 'workspace') {
        $folders += @(Get-ChildItem -LiteralPath $Target.root -Directory -Force |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') } | ForEach-Object FullName)
    }
    foreach ($folder in $folders) {
        foreach ($relative in '.agents/skills', '.claude/skills') {
            $path = Join-Path $folder $relative
            $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
            if (!$item) { continue }
            if ($item.LinkType -in 'Junction', 'SymbolicLink') {
                $linkTarget = [IO.Path]::GetFullPath([string]@($item.Target)[0], (Split-Path -Parent $path))
                [pscustomobject]@{ path = $path; target = $linkTarget; kind = [string]$item.LinkType
                    managed = (Test-LifecycleDescendant $linkTarget $managedRoot) }
            } else {
                [pscustomobject]@{ path = $path; target = $null; kind = 'directory'; managed = $false }
            }
        }
    }
}

function Set-VoidAgentLink([string]$Path, [string]$Target) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item) {
        if ($item.LinkType -notin 'Junction', 'SymbolicLink') { throw "Refusing to replace '$Path': it is not a link." }
        [IO.Directory]::Delete($Path, $false)   # removes the link itself, never its target
    }
    New-Item -ItemType Junction -Path $Path -Target $Target | Out-Null
}

function Get-VoidAgentPausedPackage {
    param([Parameter(Mandatory)]$Target, [Parameter(Mandatory)][string]$CommandPath)
    $root = Get-ActivationPath (Join-Path (Get-VawStateDirectory $Target.infrastructureRoot Selection) "paused-skills/$($Target.id)")
    $package = Join-Path $root 'package'
    $skill = Join-Path $package 'vaw-resume'
    [IO.Directory]::CreateDirectory($skill) | Out-Null
    $text = @"
---
name: vaw-resume
description: VAW is fully paused for this installation by its owner. Read this before using any VAW command.
---

# VAW is paused

The owner fully paused VAW for installation ``$($Target.id)`` (``$($Target.root)``).
VAW skills are hidden and VAW operations that change anything are refused.
Read-only commands still work, for example ``& '$CommandPath' check``.

Resume only when the owner asks for it:

``````powershell
& '$CommandPath' resume -Id $($Target.id)
``````
"@
    [IO.File]::WriteAllText((Join-Path $skill 'SKILL.md'), $text, [Text.UTF8Encoding]::new($false))
    return [ordered]@{ root = $root; package = $package; record = (Join-Path $root 'exposure.json') }
}

function Set-VoidAgentPausedExposure {
    param([Parameter(Mandatory)]$Target, [Parameter(Mandatory)][string]$CommandPath)
    $paused = Get-VoidAgentPausedPackage $Target $CommandPath
    $links = @(Get-VoidAgentExposureLinks $Target)
    $previous = if (Test-Path -LiteralPath $paused.record) { @((Read-ActivationMap $paused.record).links) } else { @() }
    $swapped = [Collections.Generic.List[object]]::new()
    foreach ($row in $previous) { $swapped.Add($row) }
    foreach ($link in $links) {
        if (!$link.managed -or $link.target.Equals($paused.package, $pathComparison)) { continue }
        $swapped.Add([ordered]@{ path = $link.path; target = $link.target })
        Write-VoidAgentJsonFile -Path $paused.record -Value ([ordered]@{ id = $Target.id; links = $swapped.ToArray() }) | Out-Null
        Set-VoidAgentLink $link.path $paused.package
    }
    return [ordered]@{ swapped = @($swapped | ForEach-Object { $_.path })
        unmanaged = @($links | Where-Object { !$_.managed } | ForEach-Object { $_.path }) }
}

function Restore-VoidAgentExposure {
    param([Parameter(Mandatory)]$Target)
    $record = Get-ActivationPath (Join-Path (Get-VawStateDirectory $Target.infrastructureRoot Selection) "paused-skills/$($Target.id)/exposure.json")
    if (!(Test-Path -LiteralPath $record -PathType Leaf)) { return [ordered]@{ restored = @() } }
    $package = Join-Path (Split-Path -Parent $record) 'package'
    $restored = foreach ($row in @((Read-ActivationMap $record).links)) {
        $item = Get-Item -LiteralPath $row.path -Force -ErrorAction SilentlyContinue
        $current = if ($item -and $item.LinkType) { [IO.Path]::GetFullPath([string]@($item.Target)[0], (Split-Path -Parent $row.path)) }
        if (!$item -or ($current -and $current.Equals($package, $pathComparison))) {
            Set-VoidAgentLink $row.path $row.target
            $row.path
        }
    }
    Remove-Item -LiteralPath $record
    return [ordered]@{ restored = @($restored) }
}

# ---- pause and resume ------------------------------------------------------------------------------

function Invoke-VoidAgentPause {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [switch]$All, [Parameter(Mandatory)][string]$CommandPath)
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $InfrastructureRoot -Id $target.id -Action pause -Confirm:$false | Out-Null
    $exposure = $null
    if ($All) {
        Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $InfrastructureRoot -Id $target.id -Action disable -Confirm:$false | Out-Null
        $exposure = Set-VoidAgentPausedExposure $target $CommandPath
    }
    return [ordered]@{ status = $(if ($All) { 'paused_all' } else { 'paused' }); id = $target.id; root = $target.root
        operations = 'refused'; readOnly = 'available'; skills = $(if ($All) { 'hidden' } else { 'visible' })
        nativeExposure = $exposure; resume = "& '$CommandPath' resume -Id $($target.id)" }
}

function Invoke-VoidAgentResume {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path)
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    # Restoring discovery links is already a mutation, before the registry update.
    Assert-VawWritableGeneration $target.infrastructureRoot
    if ((Get-VoidAgentActivationRestrictions -Path $target.root -RuntimeRoot $target.infrastructureRoot)['adapterTransition']) {
        throw 'Recover the interrupted workspace adapter transition before restoring native links.'
    }
    $exposure = Restore-VoidAgentExposure $target
    Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $InfrastructureRoot -Id $target.id -Action enable -Confirm:$false | Out-Null
    Invoke-VoidAgentActivationLifecycle -InfrastructureRoot $InfrastructureRoot -Id $target.id -Action resume -Confirm:$false | Out-Null
    return [ordered]@{ status = 'resumed'; id = $target.id; root = $target.root; operations = 'allowed'; skills = 'visible'
        nativeExposure = $exposure }
}

# ---- update ----------------------------------------------------------------------------------------

function Get-VoidAgentTreeDigest([string]$Root) {
    if (!(Test-Path -LiteralPath $Root -PathType Container)) { return 'absent' }
    $rows = foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Force | Sort-Object FullName) {
        $file.FullName.Substring($Root.Length).Replace('\', '/') + ':' + (Get-VoidAgentFileHash -Path $file.FullName)
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($rows -join "`n"))
    return ([BitConverter]::ToString([Security.Cryptography.SHA256]::HashData($bytes)).Replace('-', '').ToLowerInvariant())
}

function Get-VoidAgentUpdateContext {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [string]$ProfilesPath, [string]$WorkplacesPath)
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    if ($target.type -cne 'workspace') { throw "Update supports workspace installations; '$($target.id)' is a $($target.type)." }
    $active = Read-ActivationMap (Get-ActivationPath $target.activationPath)
    $packages = @($active['packages'])
    if ($packages.Count -eq 0) { throw "Installation '$($target.id)' has no selected packages to update." }
    $manifest = Read-ActivationMap (Join-Path $packages[0] 'void-package.json')
    $governance = Join-Path $target.root '.governance'
    if (!$ProfilesPath) { $ProfilesPath = if (Test-Path -LiteralPath (Join-Path $governance 'profiles')) { Join-Path $governance 'profiles' } else { Join-Path $packages[0] 'project-binding/scripts/runtime/profiles' } }
    if (!$WorkplacesPath) { $WorkplacesPath = if (Test-Path -LiteralPath (Join-Path $governance 'workplaces')) { Join-Path $governance 'workplaces' } else { Join-Path $packages[0] 'project-binding/scripts/runtime/workplaces' } }
    $workplaceId = [string]$manifest.workplace.id
    $definition = Read-ActivationMap (Join-Path $WorkplacesPath "$workplaceId/workplace.json")
    return [ordered]@{ target = $target; active = $active; workplaceId = $workplaceId; definition = $definition
        profilesPath = [IO.Path]::GetFullPath($ProfilesPath); workplacesPath = [IO.Path]::GetFullPath($WorkplacesPath) }
}

function Get-VoidAgentUpdateCheck {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [string]$ProfilesPath, [string]$WorkplacesPath)
    $context = Get-VoidAgentUpdateContext @PSBoundParameters
    $infrastructure = $context.target.infrastructureRoot
    $active = $context.active
    $definition = $context.definition
    $sourceVersion = [string](Read-ActivationMap (Join-Path $infrastructure 'version.json')).version
    $head = [string]@((Invoke-ActivationGit $infrastructure @('rev-parse', 'HEAD')).output)[0]
    $dirty = @((Invoke-ActivationGit $infrastructure @('status', '--porcelain=v1', '--untracked-files=normal')).output |
        ForEach-Object { [string]$_ } | Where-Object { $_ })
    $changes = [Collections.Generic.List[object]]::new()
    function AddChange([string]$Name, $From, $To) { if ([string]$From -cne [string]$To) { $changes.Add([ordered]@{ item = $Name; from = [string]$From; to = [string]$To }) } }
    AddChange 'platformVersion' $active['platformVersion'] $sourceVersion
    AddChange 'workplaceRevision' $active['workplaceRevision'] $definition.revision
    AddChange 'profileRevision' $active['profileRevision'] $definition.profileRevision
    AddChange 'sourceCommit' $active['sourceCommit'] $head
    $blockers = [Collections.Generic.List[string]]::new()
    if ([string]$definition.platformVersion -cne $sourceVersion) {
        $blockers.Add("The workplace definition '$($context.workplaceId)' revision $($definition.revision) pins platform $($definition.platformVersion); the source is $sourceVersion. Add a workplace revision that pins $sourceVersion first.")
    }
    $warnings = [Collections.Generic.List[string]]::new()
    if ($dirty.Count) { $warnings.Add("The source tree has $($dirty.Count) uncommitted changes; they would be packaged.") }
    $restrictions = Get-VoidAgentActivationRestrictions -Path $context.target.root -RuntimeRoot $infrastructure
    if ($restrictions.paused) { $warnings.Add('The installation is paused; update and apply are refused until resume.') }
    $fingerprint = [ordered]@{
        head = $head; dirty = (($dirty | Sort-Object) -join "`n"); sourceVersion = $sourceVersion
        activation = (Get-VoidAgentFileHash -Path (Get-ActivationPath $context.target.activationPath))
        profiles = (Get-VoidAgentTreeDigest $context.profilesPath); workplaces = (Get-VoidAgentTreeDigest $context.workplacesPath)
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($fingerprint | ConvertTo-Json -Compress))
    $checkId = ([BitConverter]::ToString([Security.Cryptography.SHA256]::HashData($bytes)).Replace('-', '').ToLowerInvariant()).Substring(0, 16)
    $held = !$blockers.Count -and $changes.Count -gt 0
    if ($held) {
        $blockers.Add('General generation switching is suspended. For a same-revision adapter refresh, use the source runtime with update -AdaptersOnly -Check -Id ' + $context.target.id)
    }
    $status = if ($blockers.Count) { 'blocked' } else { 'up_to_date' }
    return [ordered]@{ status = $status; id = $context.target.id; root = $context.target.root; checkId = $checkId
        transitionHeld = $held
        from = [ordered]@{ platformVersion = $active['platformVersion']; generation = $active['artifactEdition']; sourceCommit = $active['sourceCommit'] }
        to = [ordered]@{ platformVersion = $sourceVersion; sourceCommit = $head; workplaceRevision = $definition.revision; profileRevision = $definition.profileRevision }
        changes = @($changes); blockers = @($blockers); warnings = @($warnings)
        profilesPath = $context.profilesPath; workplacesPath = $context.workplacesPath }
}

function Get-VoidAgentRegistryPaths($Active) {
    $paths = [Collections.Generic.List[string]]::new()
    foreach ($registry in @([string]$Active['bindingsPath']) + @($Active['registryMirrors'])) {
        if (!$registry) { continue }
        foreach ($path in @($registry, (Join-Path (Split-Path -Parent $registry) 'workplace-bindings.json'))) {
            $full = [IO.Path]::GetFullPath($path)
            if (!($paths | Where-Object { $_.Equals($full, $pathComparison) })) { $paths.Add($full) }
        }
    }
    return @($paths)
}

function Find-VoidAgentPreparedUpdate($Target, [string]$DestinationRoot) {
    if ($DestinationRoot) { return [IO.Path]::GetFullPath($DestinationRoot) }
    $deployments = Join-Path (Get-VawStateDirectory $Target.infrastructureRoot Selection) 'deployments'
    $candidates = @(Get-ChildItem -LiteralPath $deployments -Directory -ErrorAction SilentlyContinue | Where-Object {
        (Test-Path -LiteralPath (Join-Path $_.FullName 'update.json')) -and
        ((Read-ActivationMap (Join-Path $_.FullName 'update.json')).id -ceq $Target.id) } | Sort-Object LastWriteTimeUtc -Descending)
    if ($candidates.Count -eq 0) { throw "No prepared update for '$($Target.id)'. Run 'vaw.ps1 update -Check' and 'vaw.ps1 update' first." }
    return $candidates[0].FullName
}

function Assert-VoidAgentSelectablePackages($Selection) {
    $packages = @($Selection['packages'] | Where-Object { $_ })
    if (!$packages.Count) { throw 'The installation selection must identify its packages.' }
    foreach ($package in $packages) {
        $manifest = Read-ActivationMap (Join-Path $package 'void-package.json')
        if (!$manifest.Contains('capabilities')) { throw "The package at '$package' has no capability inventory." }
        if ('worktree-closure' -in $manifest.capabilities.id) {
            throw "The package at '$package' selects retired capability worktree-closure/1. Choose a compatible generation."
        }
    }
}

function Invoke-VoidAgentUpdateApply {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [string]$DestinationRoot)
    Assert-VawTransitionAllowed 'Invoke-VoidAgentUpdateApply'
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    Assert-VoidAgentActivationAllowsWork -Path $target.root -RuntimeRoot $target.infrastructureRoot
    $generation = Find-VoidAgentPreparedUpdate $target $DestinationRoot
    $update = Read-ActivationMap (Join-Path $generation 'update.json')
    $prepared = Read-ActivationMap (Join-Path $generation 'prepared-update.json')
    $activationPath = Get-ActivationPath $target.activationPath
    if ((Get-VoidAgentFileHash -Path $activationPath) -cne $prepared.activationSha256) {
        throw 'The selection changed after this update was prepared. Run update -Check and update again.'
    }
    $selection = $prepared.selection
    if ((Get-VoidAgentFileHash -Path $selection.packageInventoryPath) -cne $selection.packageInventorySha256) { throw 'The prepared package inventory changed.' }
    $inventory = Read-ActivationMap $selection.packageInventoryPath
    foreach ($file in @($inventory.files.Keys)) {
        if ((Get-VoidAgentFileHash -Path $file) -cne $inventory.files[$file]) { throw "A prepared package file changed: '$file'." }
    }
    Assert-VoidAgentSelectablePackages $selection
    $active = Read-ActivationMap $activationPath
    $registries = @(Get-VoidAgentRegistryPaths $active | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    $window = Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) 'maintenance-window.json'
    $lockPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) 'update.lock')
    $lease = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    $recovery = Join-Path $generation ('recovery-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))
    [IO.Directory]::CreateDirectory($recovery) | Out-Null
    $saved = [ordered]@{}
    $i = 0
    foreach ($path in @($activationPath) + $registries + @($window)) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { $saved[$path] = $null; continue }
        $copy = Join-Path $recovery ("{0:d2}-{1}" -f $i++, (Split-Path -Leaf $path))
        [IO.File]::Copy($path, $copy, $false)
        $saved[$path] = $copy
    }
    $exposureRows = [Collections.Generic.List[object]]::new()
    $state = [ordered]@{ id = $target.id; generation = $generation; recovery = $recovery; saved = $saved; exposure = $exposureRows }
    Write-VoidAgentJsonFile -Path (Join-Path $recovery 'controls.json') -Value $state | Out-Null
    function Restore-All {
        foreach ($path in @($saved.Keys)) {
            if ($saved[$path]) { [IO.File]::Copy($saved[$path], $path, $true) }
            elseif (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
        }
        foreach ($row in $exposureRows) { Set-VoidAgentLink $row.path $row.from }
    }
    try {
        $windowValue = [ordered]@{ status = 'paused'; transition = "$($active['artifactEdition']) -> $(Split-Path -Leaf $generation)"; evidence = $recovery; writerLeasesHeld = $false }
        Write-VoidAgentJsonFile -Path $window -Value $windowValue | Out-Null
        Import-Module (Join-Path $target.infrastructureRoot 'src/VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Force
        $definition = Read-ActivationMap (Join-Path $update.workplacesPath "$($update.workplaceId)/workplace.json")
        foreach ($registry in @($registries | Where-Object { (Split-Path -Leaf $_) -cne 'workplace-bindings.json' })) {
            $result = Register-VoidAgentWorkplaceBinding -WorkplacePath $active['workplacePath'] -WorkplaceId $update.workplaceId `
                -WorkplaceRevision ([string]$definition.revision) -BindingsPath $registry -ProfilesPath $update.profilesPath `
                -WorkplacesPath $update.workplacesPath -Force -Confirm:$false
            if ($result.status -notin 'registered', 'already_bound') { throw "Registry update failed for '$registry': $($result.status)" }
        }
        $next = [ordered]@{}
        foreach ($key in @($active.Keys)) { $next[$key] = $active[$key] }
        foreach ($key in 'platformVersion', 'profileRevision', 'workplaceRevision', 'packages', 'packageInventoryPath', 'packageInventorySha256') {
            $next[$key] = $selection[$key]
        }
        $next['sourceCommit'] = $update.sourceHead
        $next['artifactEdition'] = Split-Path -Leaf $generation
        $next['evidence'] = $generation
        if ($next.Contains('sourceAmendment')) { $next['sourceAmendment'] = $null }
        $temp = Join-Path (Split-Path -Parent $activationPath) ('.vaw-update-' + [Guid]::NewGuid().ToString('N') + '.tmp')
        Write-VoidAgentJsonFile -Path $temp -Value $next | Out-Null
        [IO.File]::Replace($temp, $activationPath, [NullString]::Value)
        # Native exposure: links of this installation that point to a package of the same profile and agent.
        $byKey = @{}
        foreach ($package in @($selection.packages)) { $byKey["$(Split-Path -Leaf (Split-Path -Parent $package))/$(Split-Path -Leaf $package)".ToLowerInvariant()] = $package }
        foreach ($link in @(Get-VoidAgentExposureLinks $target | Where-Object { $_.managed })) {
            $key = "$(Split-Path -Leaf (Split-Path -Parent $link.target))/$(Split-Path -Leaf $link.target)".ToLowerInvariant()
            if ($byKey.ContainsKey($key) -and !$link.target.Equals($byKey[$key], $pathComparison)) {
                Set-VoidAgentLink $link.path $byKey[$key]
                $exposureRows.Add([ordered]@{ path = $link.path; from = $link.target; to = $byKey[$key] })
                Write-VoidAgentJsonFile -Path (Join-Path $recovery 'controls.json') -Value $state | Out-Null
            }
        }
        $resolver = Join-Path $selection.packages[0] 'project-binding/scripts/resolve-workplace-binding.ps1'
        # -File cannot carry a string array, so pass the package list through an encoded command.
        $quote = { param($s) "'" + ([string]$s).Replace("'", "''") + "'" }
        $call = "& $(& $quote $resolver) -WorkplacePath $(& $quote $active['workplacePath']) -PackageRoot @($((@($selection.packages) | ForEach-Object { & $quote $_ }) -join ','))"
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("$call; exit `$LASTEXITCODE"))
        $check = ((& pwsh -NoProfile -NonInteractive -EncodedCommand $encoded) -join "`n") | ConvertFrom-Json -AsHashtable
        if ($LASTEXITCODE -ne 0 -or $check.status -cne 'workplace_bound' -or -not $check.packages.checked) {
            throw "The new generation did not bind the workplace: $($check | ConvertTo-Json -Depth 6 -Compress)"
        }
        $windowValue = [ordered]@{ status = 'completed'; completedAt = [DateTimeOffset]::UtcNow.ToString('o'); generation = (Split-Path -Leaf $generation); evidence = $recovery; writerLeasesHeld = $false }
        Write-VoidAgentJsonFile -Path $window -Value $windowValue | Out-Null
    } catch {
        $reason = $_.Exception.Message
        Restore-All
        $lease.Dispose()
        throw "Update was not applied; the previous selection, registries, maintenance window and skill links were restored. $reason"
    }
    try {
        $after = [ordered]@{}
        foreach ($path in @($saved.Keys)) { $after[$path] = if (Test-Path -LiteralPath $path -PathType Leaf) { Get-VoidAgentFileHash -Path $path } }
        $historyPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) "updates/$($target.id).json")
        # Always a list: a history written by 0.15.0.0 before this fix may hold its single entry as an object.
        $history = [Collections.Generic.List[object]]::new()
        if (Test-Path -LiteralPath $historyPath) { foreach ($entry in @((Read-ActivationMap $historyPath).entries)) { $history.Add($entry) } }
        $history.Add([ordered]@{ action = 'apply'; at = [DateTimeOffset]::UtcNow.ToString('o'); from = $active['artifactEdition']; to = (Split-Path -Leaf $generation)
            recovery = $recovery; after = $after; exposure = @($exposureRows); checkId = $update['checkId']; unchecked = [bool]$update['unchecked'] })
        [IO.Directory]::CreateDirectory((Split-Path -Parent $historyPath)) | Out-Null
        Write-VoidAgentJsonFile -Path $historyPath -Value ([ordered]@{ id = $target.id; entries = $history.ToArray() }) | Out-Null
    } finally { $lease.Dispose() }
    return [ordered]@{ status = 'applied'; id = $target.id; from = $active['artifactEdition']; to = (Split-Path -Leaf $generation)
        platformVersion = $selection.platformVersion; workplace = $check.status; skillLinks = @($exposureRows | ForEach-Object { $_.path })
        recovery = $recovery; rollback = "vaw.ps1 rollback -Id $($target.id)" }
}

function Invoke-VoidAgentRollback {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path)
    Assert-VawTransitionAllowed 'Invoke-VoidAgentRollback'
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    Assert-VoidAgentActivationAllowsWork -Path $target.root -RuntimeRoot $target.infrastructureRoot
    $historyPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) "updates/$($target.id).json")
    $activationPath = Get-ActivationPath $target.activationPath
    $maintenanceWindow = Get-ActivationPath (Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) 'maintenance-window.json')
    $lease = [IO.File]::Open((Get-ActivationPath (Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) 'update.lock')), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        if ((Test-Path -LiteralPath $maintenanceWindow -PathType Leaf) -and
            (Read-ActivationMap $maintenanceWindow)['status'] -in 'paused','failed') {
            throw 'Rollback is held by the installation maintenance window.'
        }
        if (!(Test-Path -LiteralPath $historyPath)) { throw "No applied update is recorded for '$($target.id)'." }
        $entries = @((Read-ActivationMap $historyPath).entries)
        $last = $entries[-1]
        if ($last.action -cne 'apply') { throw 'The last recorded update was already rolled back.' }
        $controls = Read-ActivationMap (Join-Path $last.recovery 'controls.json')
        foreach ($path in @($last.after.Keys | Where-Object { ![string]::Equals($_, $maintenanceWindow, $pathComparison) })) {
            $now = if (Test-Path -LiteralPath $path -PathType Leaf) { Get-VoidAgentFileHash -Path $path }
            if ([string]$now -cne [string]$last.after[$path]) { throw "'$path' changed after the update; rollback would overwrite newer state." }
        }
        $savedActivation = $controls.saved[$activationPath]
        if (!$savedActivation) { throw 'Rollback has no saved installation selection.' }
        Assert-VoidAgentSelectablePackages (Read-ActivationMap $savedActivation)
        # The maintenance window is shared by all installations at this root.
        foreach ($path in @($controls.saved.Keys | Where-Object { ![string]::Equals($_, $maintenanceWindow, $pathComparison) })) {
            if ($controls.saved[$path]) { [IO.File]::Copy($controls.saved[$path], $path, $true) }
            elseif (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
        }
        foreach ($row in @($last.exposure)) { Set-VoidAgentLink $row.path $row.from }
        $entries += [ordered]@{ action = 'rollback'; at = [DateTimeOffset]::UtcNow.ToString('o'); from = $last.to; to = $last.from; recovery = $last.recovery }
        Write-VoidAgentJsonFile -Path $historyPath -Value ([ordered]@{ id = $target.id; entries = $entries }) | Out-Null
    } finally { $lease.Dispose() }
    return [ordered]@{ status = 'rolled_back'; id = $target.id; from = $last.to; to = $last.from; skillLinks = @($last.exposure | ForEach-Object { $_.path }) }
}
