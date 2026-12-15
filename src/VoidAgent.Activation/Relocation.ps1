# Installation relocation (void.installation-relocation/1): move a registered project or workspace folder
# and keep the two absolute references mirrored. VAW finds the installation through the activation index
# and the active-installation selector; the installation finds VAW through its own activation record.

function Convert-RelocatedPath([string]$Value, [string]$From, [string]$To) {
    # Returns the rewritten path, or $null when the value is not the old root or below it.
    $normalized = $Value.Replace('/', '\')
    $root = $From.Replace('/', '\')
    if ($normalized.Equals($root, $pathComparison)) { return $To }
    if ($normalized.StartsWith($root + '\', $pathComparison)) { return $To + $normalized.Substring($root.Length) }
    return $null
}

function Convert-RelocatedDocument($Node, [string]$From, [string]$To, [string]$Where, [Collections.Generic.List[object]]$Changes) {
    if ($Node -is [Collections.IDictionary]) {
        foreach ($key in @($Node.Keys)) {
            $value = $Node[$key]
            if ($value -is [string]) {
                $next = Convert-RelocatedPath $value $From $To
                if ($null -ne $next) { $Node[$key] = $next; $Changes.Add([ordered]@{ field = "$Where.$key"; from = $value; to = $next }) }
            } else { Convert-RelocatedDocument $value $From $To "$Where.$key" $Changes }
        }
    } elseif ($Node -is [Collections.IList]) {
        for ($i = 0; $i -lt $Node.Count; $i++) {
            $value = $Node[$i]
            if ($value -is [string]) {
                $next = Convert-RelocatedPath $value $From $To
                if ($null -ne $next) { $Node[$i] = $next; $Changes.Add([ordered]@{ field = "$Where[$i]"; from = $value; to = $next }) }
            } else { Convert-RelocatedDocument $value $From $To "$Where[$i]" $Changes }
        }
    }
}

function Get-RelocatedJson([string]$Path, [string]$From, [string]$To) {
    $document = (Read-VoidAgentJsonFile -Path $Path).Text | ConvertFrom-Json -AsHashtable -Depth 64 -DateKind String
    $changes = [Collections.Generic.List[object]]::new()
    Convert-RelocatedDocument $document $From $To '$' $changes
    return [ordered]@{ path = $Path; document = $document; changes = $changes.ToArray() }
}

function Invoke-RelocationGit([string]$Root, [string[]]$Arguments) {
    $PSNativeCommandUseErrorActionPreference = $false
    $output = @(& git --no-optional-locks -C $Root @Arguments 2>&1)
    return [ordered]@{ code = $LASTEXITCODE; output = @($output | ForEach-Object { "$_" }) }
}

function Get-RelocationGitLinks([string]$Root) {
    # Worktree connections that cross the folder boundary or live inside it. Each row names a main
    # repository and the linked worktrees whose two-way pointers must be repaired after the move.
    $rows = [Collections.Generic.List[object]]::new()
    $mains = @($Root) + @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object FullName)
    foreach ($main in $mains) {
        if (!(Test-Path -LiteralPath (Join-Path $main '.git') -PathType Container)) { continue }
        $list = Invoke-RelocationGit $main @('worktree', 'list', '--porcelain')
        if ($list.code -ne 0) { continue }
        $paths = @($list.output | Where-Object { $_ -like 'worktree *' } | ForEach-Object { [IO.Path]::GetFullPath($_.Substring(9)) })
        $linked = @($paths | Select-Object -Skip 1 | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
        $missing = @($paths | Select-Object -Skip 1 | Where-Object { !(Test-Path -LiteralPath $_ -PathType Container) })
        if ($linked.Count -or $missing.Count) { $rows.Add([ordered]@{ repository = $main; worktrees = $linked; missing = $missing }) }
    }
    # Linked worktrees inside the folder whose repository stays outside it (shallow scan).
    $queue = [Collections.Generic.Queue[object]]::new()
    $queue.Enqueue(@($Root, 0))
    $skip = @('.git', 'bin', 'obj', 'node_modules', 'external', '.vs', 'packages')
    while ($queue.Count) {
        $folder, $depth = $queue.Dequeue()
        $marker = Join-Path $folder '.git'
        if ($depth -gt 0 -and (Test-Path -LiteralPath $marker -PathType Leaf)) {
            $line = (Get-Content -LiteralPath $marker -TotalCount 1)
            if ($line -match '^gitdir:\s*(.+)$') {
                $gitdir = [IO.Path]::GetFullPath($Matches[1].Trim(), $folder)
                $main = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $gitdir))
                if (!(Test-LifecycleDescendant $main $Root) -and !$main.Equals($Root, $pathComparison)) {
                    $rows.Add([ordered]@{ repository = $main; worktrees = @($folder); missing = @() })
                }
            }
        }
        if ($depth -ge 3) { continue }
        foreach ($child in @(Get-ChildItem -LiteralPath $folder -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($child.Name -in $skip -or ($child.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
            $queue.Enqueue(@($child.FullName, ($depth + 1)))
        }
    }
    return $rows.ToArray()
}

function Get-VoidAgentRelocationPlan {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [Parameter(Mandatory)][string]$To)
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    $infrastructure = $target.infrastructureRoot
    $from = $target.root
    $blockers = [Collections.Generic.List[string]]::new()
    $warnings = [Collections.Generic.List[string]]::new()
    if (![IO.Path]::IsPathFullyQualified($To)) { throw "-To must be an absolute path: '$To'." }
    $destination = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($To))
    $parent = Split-Path -Parent $destination
    if (Test-Path -LiteralPath $destination) { $blockers.Add("The destination '$destination' already exists.") }
    if (!$parent -or !(Test-Path -LiteralPath $parent -PathType Container)) { $blockers.Add("The destination's parent folder does not exist.") }
    else { try { Get-ActivationPath $parent | Out-Null } catch { $blockers.Add($_.Exception.Message) } }
    if (![IO.Path]::GetPathRoot($destination).Equals([IO.Path]::GetPathRoot($from), $pathComparison)) {
        $blockers.Add('The destination is on another volume; a relocation is a single rename and never copies.')
    }
    if ($destination.Equals($from, $pathComparison) -or (Test-LifecycleDescendant $destination $from) -or (Test-LifecycleDescendant $from $destination)) {
        $blockers.Add('The destination cannot be the folder itself, inside it, or one of its parents.')
    }

    $index = Read-ActivationIndex (Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Registry) 'activations.json'))
    $own = $index.activations[$target.id]
    if ($own['deletionId'] -or $own['deleted']) { $blockers.Add('The installation is deleted or being deleted.') }
    $ready = [bool]$own['paused'] -and [bool]$own['skillsDisabled']
    $window = Join-Path (Get-VawStateDirectory $infrastructure Selection) 'maintenance-window.json'
    $selector = Join-Path (Get-VawStateDirectory $infrastructure Selection) 'installation.json'
    $selected = $false
    if (Test-Path -LiteralPath $selector -PathType Leaf) {
        $selected = [string](Read-ActivationMap $selector)['activationPath'] -and
            ([string](Read-ActivationMap $selector)['activationPath']).Equals($target.activationPath, $pathComparison)
    }
    if ($selected -and (Test-Path -LiteralPath $window -PathType Leaf) -and (Read-ActivationMap $window)['status'] -in 'paused', 'failed') {
        $blockers.Add('The maintenance window is paused or failed; finish or inspect that transition first.')
    }

    # VAW -> installation: index entries (this one and any registered below it) and the selector.
    $entries = @(foreach ($key in @($index.activations.Keys)) {
        $next = Convert-RelocatedPath ([string]$index.activations[$key].activationPath) $from $destination
        if ($null -ne $next) { [ordered]@{ id = [string]$key; from = [string]$index.activations[$key].activationPath; to = $next } }
    })
    # Installation -> VAW: each record below the folder, and location registries those records name.
    $records = @(foreach ($entry in $entries) {
        if (Test-Path -LiteralPath $entry.from -PathType Leaf) {
            $rewritten = Get-RelocatedJson $entry.from $from $destination
            $infra = [string]$rewritten.document['infrastructureRoot']
            if (!$infra -or !(Get-ActivationPath $infra).Equals($infrastructure, $pathComparison)) {
                $blockers.Add("The record '$($entry.from)' belongs to another VAW installation.")
            }
            $rewritten
        } else { $warnings.Add("The record of '$($entry.id)' is missing at '$($entry.from)'.") }
    })
    $locationFiles = @(foreach ($record in $records) {
        foreach ($file in @(Get-RelocationLocationFields (Read-ActivationMap $record.path))) {
            if ($null -ne (Convert-RelocatedPath $file $from $destination) -and (Test-Path -LiteralPath $file -PathType Leaf)) { [IO.Path]::GetFullPath($file) }
        }
    }) | Sort-Object -Unique
    $locations = @(foreach ($file in @($locationFiles)) { Get-RelocatedJson $file $from $destination })
    # Baseline stores named by those registries keep immutable, hash-pinned workspace registrations.
    # They are never rewritten; registrations that name the old folder must be registered again after the move.
    $baseline = @(foreach ($row in $locations) {
        foreach ($value in @($row.document['locations'].Values | Where-Object { $_ -is [string] })) {
            $store = Convert-RelocatedPath $value $destination $from   # original value (the document is already rewritten)
            if ($null -eq $store) { $store = $value }
            $workspaces = Join-Path $store 'workspaces'
            if (!(Test-Path -LiteralPath $workspaces -PathType Container)) { continue }
            foreach ($registration in @(Get-ChildItem -LiteralPath $workspaces -Filter registration.json -Recurse -Depth 1 -File -ErrorAction SilentlyContinue)) {
                $root = try { [string]((Get-Content -LiteralPath $registration.FullName -Raw | ConvertFrom-Json -AsHashtable).payload.workspace.root) } catch { '' }
                if ($root -and $null -ne (Convert-RelocatedPath $root $from $destination)) {
                    [ordered]@{ store = $store; workspaceId = $registration.Directory.Name; root = $root }
                }
            }
        }
    })
    if ($baseline.Count) {
        $warnings.Add("$($baseline.Count) baseline workspace registration(s) name the old folder. They are immutable and stay as they are; register those workspaces again (new IDs) after the move, then sync them.")
    }
    $exposure = @(foreach ($entry in $entries) {
        $file = Join-Path (Get-VawStateDirectory $infrastructure Selection) "paused-skills/$($entry.id)/exposure.json"
        if (Test-Path -LiteralPath $file -PathType Leaf) { Get-RelocatedJson $file $from $destination }
    })
    $links = @(Get-VoidAgentExposureLinks $target | Where-Object { $_.target -and (Convert-RelocatedPath $_.target $from $destination) })
    $git = @(Get-RelocationGitLinks $from)
    foreach ($row in $git) { foreach ($gone in $row.missing) { $warnings.Add("Worktree '$gone' of '$($row.repository)' is already missing; it is left as it is.") } }

    $active = Read-ActivationMap $target.activationPath
    $packages = @($active['packages'] | Where-Object { $_ })
    $embedded = 0
    foreach ($package in $packages) {
        foreach ($file in @(Get-ChildItem -LiteralPath $package -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object Length -lt 1MB)) {
            $text = [IO.File]::ReadAllText($file.FullName)
            if ($text.IndexOf($from, $pathComparison) -ge 0 -or $text.IndexOf($from.Replace('\', '/'), $pathComparison) -ge 0 -or
                $text.IndexOf($from.Replace('\', '\\'), $pathComparison) -ge 0) { $embedded++ }
        }
    }
    if ($embedded) { $warnings.Add("$embedded file(s) in the selected packages name the old folder; prepare an update after the move.") }
    $warnings.Add('Open handles cannot be detected in advance: close every session, IDE and terminal whose folder is inside the installation.')

    return [ordered]@{
        id = $target.id; type = $target.type; from = $from; to = $destination; infrastructureRoot = $infrastructure
        activationPath = $target.activationPath; ready = $ready; blockers = $blockers.ToArray(); warnings = $warnings.ToArray()
        index = $entries; selector = $(if ($selected) { [ordered]@{ path = $selector; to = (Convert-RelocatedPath $target.activationPath $from $destination) } } else { $null })
        records = $records; locations = $locations; exposure = $exposure; links = $links; git = $git; packages = $packages; baseline = $baseline
    }
}

function Get-RelocationLocationFields($Node) {
    # Location registries: string values of keys named '*LocationsPath' anywhere in a record.
    if ($Node -is [Collections.IDictionary]) {
        foreach ($key in @($Node.Keys)) {
            if ($key -like '*LocationsPath' -and $Node[$key] -is [string]) { $Node[$key] }
            elseif ($Node[$key] -isnot [string]) { Get-RelocationLocationFields $Node[$key] }
        }
    } elseif ($Node -is [Collections.IList]) { foreach ($item in $Node) { Get-RelocationLocationFields $item } }
}

function Format-VoidAgentRelocationPlan($Plan) {
    $map = { param($rows) @($rows | ForEach-Object { [ordered]@{ file = $_.path; changes = $_.changes } }) }
    return [ordered]@{
        status = $(if ($Plan.blockers.Count) { 'blocked' } else { 'preview' }); id = $Plan.id; type = $Plan.type
        from = $Plan.from; to = $Plan.to; requiresPauseAll = !$Plan.ready; blockers = $Plan.blockers; warnings = $Plan.warnings
        vawToInstallation = [ordered]@{ index = @($Plan.index); selector = $Plan.selector; pausedSkillLinks = @(& $map $Plan.exposure) }
        installationToVaw = [ordered]@{ records = @(& $map $Plan.records); locations = @(& $map $Plan.locations) }
        skillLinks = @($Plan.links | ForEach-Object { [ordered]@{ path = $_.path; target = $_.target } })
        gitWorktrees = @($Plan.git | ForEach-Object { [ordered]@{ repository = $_.repository; worktrees = $_.worktrees } })
        baselineRegistrations = @($Plan.baseline | ForEach-Object { [ordered]@{ workspaceId = $_.workspaceId; root = $_.root; store = $_.store } })
        historicalFiles = 'Evidence and receipts that name the old folder are not rewritten; the relocation record maps old to new.'
    }
}

function Invoke-RelocationRewrite($Plan, [string]$From, [string]$To, [hashtable]$Backups, [switch]$Reverse) {
    # Writes every planned document at its location after the move (or restores the backups when reversing).
    $mapFile = { param($path) $moved = Convert-RelocatedPath $path $From $To; if ($null -ne $moved) { $moved } else { $path } }
    foreach ($row in @($Plan.records) + @($Plan.locations) + @($Plan.exposure)) {
        $path = & $mapFile $row.path
        if ($Reverse) { [IO.File]::WriteAllBytes($path, $Backups[$row.path]) }
        else { Write-VoidAgentJsonFile -Path $path -Value $row.document | Out-Null }
    }
    $indexPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $Plan.infrastructureRoot Registry) 'activations.json')
    $lockPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $Plan.infrastructureRoot Registry) 'activations.lock')
    $lease = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        if ($Reverse) { [IO.File]::WriteAllBytes($indexPath, $Backups[$indexPath]) }
        else {
            $index = Read-ActivationIndex $indexPath
            foreach ($row in $Plan.index) { $index.activations[$row.id].activationPath = $row.to }
            Write-VoidAgentJsonFile -Path $indexPath -Value $index | Out-Null
        }
    } finally { $lease.Dispose() }
    if ($Plan.selector) {
        if ($Reverse) { [IO.File]::WriteAllBytes($Plan.selector.path, $Backups[$Plan.selector.path]) }
        else {
            $selector = Read-ActivationMap $Plan.selector.path
            $selector.activationPath = $Plan.selector.to
            Write-VoidAgentJsonFile -Path $Plan.selector.path -Value $selector | Out-Null
        }
    }
    foreach ($link in $Plan.links) {
        $path = & $mapFile $link.path
        $target = if ($Reverse) { $link.target } else { Convert-RelocatedPath $link.target $From $To }
        Set-VoidAgentLink $path $target
    }
}

function Invoke-RelocationGitRepair($Plan, [string]$From, [string]$To) {
    # Repairs both directions of every worktree connection for the given location of the folder.
    $failures = @()
    foreach ($row in $Plan.git) {
        $repository = Convert-RelocatedPath $row.repository $From $To
        if ($null -eq $repository) { $repository = $row.repository }
        $worktrees = @($row.worktrees | ForEach-Object { $moved = Convert-RelocatedPath $_ $From $To; if ($null -ne $moved) { $moved } else { $_ } })
        if (!$worktrees.Count) { continue }
        $repair = Invoke-RelocationGit $repository (@('worktree', 'repair') + $worktrees)
        if ($repair.code -ne 0) { $failures += "git worktree repair in '$repository': $($repair.output -join ' ')" }
        foreach ($worktree in $worktrees) {
            $probe = Invoke-RelocationGit $worktree @('rev-parse', '--git-common-dir')
            $common = if ($probe.code -eq 0) { [IO.Path]::GetFullPath(($probe.output | Select-Object -Last 1), $worktree) }
            if (!$common -or !$common.Equals((Join-Path $repository '.git'), $pathComparison)) {
                $failures += "Worktree '$worktree' does not reach '$repository'."
            }
        }
    }
    return $failures
}

function Test-RelocationMirror($Plan, [string]$Root) {
    # Both directions: index -> record -> the same VAW, and the selected packages bind the moved folder.
    $problems = @()
    foreach ($row in $Plan.index) {
        try {
            $resolved = Get-VoidAgentLocalActivation -InfrastructureRoot $Plan.infrastructureRoot -Id $row.id
            $expected = Convert-RelocatedPath $row.from $Plan.from $Root
            if ($resolved.status -notin 'resolved' -or !$resolved.activationPath.Equals($expected, $pathComparison)) {
                $problems += "Installation '$($row.id)' resolves to '$($resolved['activationPath'])' ($($resolved.status))."
            }
        } catch { $problems += "Installation '$($row.id)': $($_.Exception.Message)" }
    }
    if ($Plan.type -ceq 'workspace' -and $Plan.packages.Count) {
        $resolver = Join-Path $Plan.packages[0] 'project-binding/scripts/resolve-workplace-binding.ps1'
        if (Test-Path -LiteralPath $resolver -PathType Leaf) {
            $quote = { param($s) "'" + ([string]$s).Replace("'", "''") + "'" }
            $call = "& $(& $quote $resolver) -WorkplacePath $(& $quote $Root) -PackageRoot @($((@($Plan.packages) | ForEach-Object { & $quote $_ }) -join ','))"
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes("$call; exit `$LASTEXITCODE"))
            $text = (& pwsh -NoProfile -NonInteractive -EncodedCommand $encoded) -join "`n"
            $check = try { $text | ConvertFrom-Json -AsHashtable } catch { @{ status = 'unreadable' } }
            if ($LASTEXITCODE -ne 0 -or $check.status -cne 'workplace_bound' -or -not $check['packages'].checked) {
                $problems += "The selected packages do not bind '$Root': $($check.status)."
            }
        }
    }
    return $problems
}

function Move-RelocationFolder([string]$From, [string]$To, [string]$Safe) {
    [Environment]::CurrentDirectory = $Safe
    Push-Location -LiteralPath $Safe
    try { [IO.Directory]::Move($From, $To) }
    catch [IO.IOException], [UnauthorizedAccessException] {
        throw "The folder '$From' is in use (an open session, IDE, terminal or file). Close it and run the command again. Nothing was changed."
    } finally { Pop-Location }
}

function Invoke-VoidAgentRelocation {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path, [Parameter(Mandatory)][string]$To, [switch]$Apply)
    $plan = Get-VoidAgentRelocationPlan -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path -To $To
    if (!$Apply -or $plan.blockers.Count) { return (Format-VoidAgentRelocationPlan $plan) }
    Assert-VawTransitionAllowed 'relocate'
    if (!$plan.ready) { throw "Pause the installation fully first: vaw.ps1 pause -All -Id $($plan.id)" }

    $infrastructure = $plan.infrastructureRoot
    # Child processes must never start inside the folder while it moves.
    [Environment]::CurrentDirectory = $infrastructure
    Push-Location -LiteralPath $infrastructure
    $lease = [IO.File]::Open((Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Selection) 'update.lock')), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        $stamp = [DateTimeOffset]::UtcNow.ToString('yyyyMMddTHHmmssZ')
        $journalRoot = Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Selection) "relocations/$($plan.id)-$stamp")
        [IO.Directory]::CreateDirectory($journalRoot) | Out-Null
        $backups = @{}
        $files = @(@($plan.records) + @($plan.locations) + @($plan.exposure) | ForEach-Object path) +
            @((Get-ActivationPath (Join-Path (Get-VawStateDirectory $infrastructure Registry) 'activations.json'))) + @($(if ($plan.selector) { $plan.selector.path }))
        $copies = @(for ($i = 0; $i -lt $files.Count; $i++) {
            $bytes = [IO.File]::ReadAllBytes($files[$i]); $backups[$files[$i]] = $bytes
            $copy = Join-Path $journalRoot ('{0:D3}-{1}' -f $i, [IO.Path]::GetFileName($files[$i]))
            [IO.File]::WriteAllBytes($copy, $bytes)
            [ordered]@{ original = $files[$i]; copy = $copy; sha256 = (Get-VoidAgentFileHash -Path $copy) }
        })
        $journal = [ordered]@{ schemaVersion = 1; id = $plan.id; type = $plan.type; from = $plan.from; to = $plan.to; state = 'started'
            startedAt = [DateTimeOffset]::UtcNow.ToString('o'); files = $copies; plan = (Format-VoidAgentRelocationPlan $plan)
            git = $plan.git; links = @($plan.links | ForEach-Object { [ordered]@{ path = $_.path; target = $_.target } }) }
        $journalPath = Join-Path $journalRoot 'relocation.json'
        Write-VoidAgentJsonFile -Path $journalPath -Value $journal | Out-Null

        Move-RelocationFolder $plan.from $plan.to $infrastructure
        $journal.state = 'moved'; Write-VoidAgentJsonFile -Path $journalPath -Value $journal | Out-Null
        try {
            Invoke-RelocationRewrite $plan $plan.from $plan.to $backups
            $problems = @(Invoke-RelocationGitRepair $plan $plan.from $plan.to) + @(Test-RelocationMirror $plan $plan.to)
            if ($problems.Count) { throw ($problems -join ' ') }
        } catch {
            $reason = $_.Exception.Message
            Invoke-RelocationRewrite $plan $plan.from $plan.to $backups -Reverse
            Move-RelocationFolder $plan.to $plan.from $infrastructure
            Invoke-RelocationGitRepair $plan $plan.to $plan.from | Out-Null
            $journal.state = 'restored'; $journal.reason = $reason; Write-VoidAgentJsonFile -Path $journalPath -Value $journal | Out-Null
            throw "Relocation was not applied; the folder, records, index and worktrees were restored. $reason"
        }
        $journal.state = 'applied'; $journal.appliedAt = [DateTimeOffset]::UtcNow.ToString('o')
        Write-VoidAgentJsonFile -Path $journalPath -Value $journal | Out-Null
        Write-VoidAgentJsonFile -Path (Join-Path (Get-VawStateDirectory $infrastructure Selection) "relocations/$($plan.id).json") -Value ([ordered]@{ journal = $journalPath }) | Out-Null
    } finally { $lease.Dispose(); Pop-Location }
    return [ordered]@{ status = 'relocated'; id = $plan.id; from = $plan.from; to = $plan.to
        index = @($plan.index | ForEach-Object id); records = @($plan.records).Count; locations = @($plan.locations).Count
        gitWorktrees = @($plan.git | ForEach-Object { $_.worktrees }).Count; journal = $journalPath
        resume = "vaw.ps1 resume -Id $($plan.id)"; undo = "vaw.ps1 relocate -Undo -Id $($plan.id)" }
}

function Undo-VoidAgentRelocation {
    param([Parameter(Mandatory)][string]$InfrastructureRoot, [string]$Id, [string]$Path)
    Assert-VawTransitionAllowed 'Undo-VoidAgentRelocation'
    $target = Resolve-VoidAgentInstallationTarget -InfrastructureRoot $InfrastructureRoot -Id $Id -Path $Path
    $pointer = Get-ActivationPath (Join-Path (Get-VawStateDirectory $target.infrastructureRoot Selection) "relocations/$($target.id).json")
    if (!(Test-Path -LiteralPath $pointer -PathType Leaf)) { throw "No relocation of '$($target.id)' to undo." }
    $journal = (Read-VoidAgentJsonFile -Path (Read-ActivationMap $pointer).journal).Text | ConvertFrom-Json -AsHashtable -DateKind String
    if ($journal['undoOf']) { throw "The last relocation of '$($target.id)' already undid an earlier one; run a new relocation instead." }
    if ($journal.state -cne 'applied') { throw "The last relocation of '$($target.id)' is '$($journal.state)', not applied; nothing to undo." }
    if (!$target.root.Equals($journal.to, $pathComparison)) { throw "The installation is no longer at '$($journal.to)'." }
    # Moving back is a relocation in the other direction, planned and verified like the first one.
    $result = Invoke-VoidAgentRelocation -InfrastructureRoot $target.infrastructureRoot -Id $target.id -To $journal.from -Apply
    if ($result['status'] -cne 'relocated') { return $result }
    $journalPath = (Read-ActivationMap $pointer).journal
    $journal.state = 'undone'; $journal.undoneBy = $result.journal
    Write-VoidAgentJsonFile -Path $journalPath -Value $journal | Out-Null
    $undo = (Read-VoidAgentJsonFile -Path $result.journal).Text | ConvertFrom-Json -AsHashtable -DateKind String
    $undo.undoOf = $journalPath
    Write-VoidAgentJsonFile -Path $result.journal -Value $undo | Out-Null
    Write-VoidAgentJsonFile -Path $pointer -Value ([ordered]@{ journal = $result.journal }) | Out-Null
    $result.status = 'relocation_undone'
    return $result
}
