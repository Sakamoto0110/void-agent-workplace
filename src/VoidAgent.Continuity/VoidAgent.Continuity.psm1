Set-StrictMode -Version Latest

$filesystemModule = Join-Path $PSScriptRoot '..\VoidAgent.Filesystem\VoidAgent.Filesystem.psm1'
$contractsModule = Join-Path $PSScriptRoot '..\VoidAgent.Contracts\VoidAgent.Contracts.psm1'
Import-Module $filesystemModule -Force
Import-Module $contractsModule -Force

function Invoke-VoidAgentContinuityGit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [switch]$AllowFailure
    )

    $output = @(& git -C $RepositoryPath @Arguments 2>$null)
    $exitCode = $LASTEXITCODE
    if (-not $AllowFailure -and $exitCode -ne 0) {
        throw "Git command failed: git $($Arguments -join ' ')"
    }
    return [pscustomobject]@{ Output = $output; ExitCode = $exitCode }
}

function Get-VoidAgentRepositorySnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath
    )

    $rootResult = Invoke-VoidAgentContinuityGit `
        -RepositoryPath $RepositoryPath -Arguments @('rev-parse', '--show-toplevel')
    $root = [IO.Path]::GetFullPath([string]$rootResult.Output[0])
    $branchResult = Invoke-VoidAgentContinuityGit `
        -RepositoryPath $root -Arguments @('branch', '--show-current')
    $branch = if ($branchResult.Output.Count -gt 0) { [string]$branchResult.Output[0] } else { '' }
    if (-not $branch) { $branch = '(detached)' }
    $headResult = Invoke-VoidAgentContinuityGit `
        -RepositoryPath $root -Arguments @('rev-parse', 'HEAD')
    $head = [string]$headResult.Output[0]
    $statusResult = Invoke-VoidAgentContinuityGit `
        -RepositoryPath $root -Arguments @('status', '--porcelain=v1', '--untracked-files=all')
    $status = @($statusResult.Output)

    return [pscustomobject]@{
        root = $root
        branch = $branch
        head = $head
        treeState = if ($status.Count -eq 0) { 'clean' } else { 'dirty' }
        status = @($status)
    }
}

function Get-VoidAgentDefaultCheckpointPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RecordId
    )

    if ($RecordId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        throw "Unsafe checkpoint record ID '$RecordId'."
    }
    return Join-Path (Get-VoidAgentDataRoot) "continuity\$RecordId.json"
}

function ConvertTo-VoidAgentCheckpointPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $normalized = $Path.TrimEnd('/')
    if (-not (Test-VoidAgentRelativePath -Path $normalized) -or $normalized.Contains(':') -or
        @($normalized.Split('/')) -contains '' -or @($normalized.Split('/')) -contains '.' -or
        @($normalized.Split('/')) -contains '.git') {
        throw "Checkpoint paths must be literal, contained file/directory paths without Git internals: '$Path'."
    }
    return $normalized
}

function Add-VoidAgentCheckpointPathSnapshot {
    param([string]$Root, [string]$RelativePath, $Entries)
    $path = Resolve-VoidAgentContainedPath -Root $Root -RelativePath $RelativePath
    if ($Entries.ContainsKey($RelativePath)) { return }
    try { $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop }
    catch [System.Management.Automation.ItemNotFoundException] {
        $Entries.Add($RelativePath, [pscustomobject]@{ path = $RelativePath; kind = 'missing'; sha256 = $null })
        return
    }
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Checkpoint scope contains an unsupported link/reparse point: '$RelativePath'."
    }
    if ($item.PSIsContainer) {
        $Entries.Add($RelativePath, [pscustomobject]@{ path = $RelativePath; kind = 'directory'; sha256 = $null })
        foreach ($child in @(Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop)) {
            $childPath = ConvertTo-VoidAgentCheckpointPath -Path ($RelativePath + '/' + $child.Name)
            Add-VoidAgentCheckpointPathSnapshot -Root $Root -RelativePath $childPath -Entries $Entries
        }
    }
    else {
        $Entries.Add($RelativePath, [pscustomobject]@{ path = $RelativePath; kind = 'file'; sha256 = Get-VoidAgentFileHash -Path $path })
    }
}

function Get-VoidAgentCheckpointPathSnapshots {
    param([string]$Root, [string[]]$OwnedPaths)
    $comparer = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $entries = [Collections.Generic.Dictionary[string, object]]::new($comparer)
    foreach ($ownedPath in $OwnedPaths) {
        $relative = ConvertTo-VoidAgentCheckpointPath -Path $ownedPath
        # Existing ancestors must be directories; the selected leaf may be a file.
        # Inspect the leaf too so neither traversal nor selection follows links.
        $ancestor = $Root
        $segments = @('') + @($relative.Split('/'))
        for ($index = 0; $index -lt $segments.Count; $index++) {
            $segment = $segments[$index]
            if ($segment) { $ancestor = Join-Path $ancestor $segment }
            try { $item = Get-Item -LiteralPath $ancestor -Force -ErrorAction Stop }
            catch [System.Management.Automation.ItemNotFoundException] { break }
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Checkpoint scope traverses an unsupported link/reparse point: '$relative'."
            }
            if ($index -lt ($segments.Count - 1) -and -not $item.PSIsContainer) {
                throw "Checkpoint scope traverses a non-directory ancestor: '$relative'."
            }
        }
        Add-VoidAgentCheckpointPathSnapshot -Root $Root -RelativePath $relative -Entries $entries
    }
    return @($entries.Values | Sort-Object -Property path -CaseSensitive)
}

function New-VoidAgentContinuityCheckpoint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $WorkflowRecord,

        [Parameter(Mandatory = $true)]
        [string]$RecordId,

        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [Parameter(Mandatory = $true)]
        [string]$AgentId,

        [Parameter(Mandatory = $true)]
        [string]$AdapterId,

        [string[]]$OwnedPaths = @(),

        [string[]]$PreExistingPaths = @(),

        [string[]]$Completed = @(),

        [string[]]$Pending = @(),

        [Parameter(Mandatory = $true)]
        [string]$NextAction,

        [string[]]$Evidence = @(),

        [string[]]$Blockers = @(),

        [string]$StateMachineDefinitionPath,
        [string]$ProfileId,
        [string]$ProfileRevision
    )

    Assert-VoidAgentRecord -Record $WorkflowRecord -StateMachineDefinitionPath $StateMachineDefinitionPath | Out-Null
    Assert-VoidAgentContinuationContext -Record $WorkflowRecord -ProfileId $ProfileId -ProfileRevision $ProfileRevision
    if ([string]$WorkflowRecord.recordType -cne 'workflow-state' -or
        [string]$WorkflowRecord.payload.state -cne 'paused') {
        throw 'A continuity checkpoint requires a workflow-state record in paused state.'
    }

    $snapshot = Get-VoidAgentRepositorySnapshot -RepositoryPath $RepositoryPath
    $normalizedOwned = @($OwnedPaths | ForEach-Object { ConvertTo-VoidAgentCheckpointPath -Path $_ } | Sort-Object -Unique -CaseSensitive)
    $normalizedPreExisting = @($PreExistingPaths | ForEach-Object { ConvertTo-VoidAgentCheckpointPath -Path $_ } | Sort-Object -Unique -CaseSensitive)
    $pathSnapshots = @(Get-VoidAgentCheckpointPathSnapshots -Root $snapshot.root -OwnedPaths $normalizedOwned)
    $payload = [pscustomobject]@{
        workflowRecordId = [string]$WorkflowRecord.recordId
        repository = [pscustomobject]@{
            root = [string]$snapshot.root
            branch = [string]$snapshot.branch
            head = [string]$snapshot.head
            treeState = [string]$snapshot.treeState
        }
        ownedPaths = $normalizedOwned
        preExistingPaths = $normalizedPreExisting
        pathSnapshotVersion = 1
        pathSnapshots = $pathSnapshots
        completed = @($Completed | Sort-Object -Unique)
        pending = @($Pending | Sort-Object -Unique)
        nextAction = $NextAction
        evidence = @($Evidence | Sort-Object -Unique)
        blockers = @($Blockers | Sort-Object -Unique)
    }

    return New-VoidAgentRecordEnvelope `
        -RecordType continuity-checkpoint `
        -RecordId $RecordId `
        -AgentId $AgentId `
        -AdapterId $AdapterId `
        -ProjectIdentity ([string]$WorkflowRecord.scope.projectIdentity) `
        -ProfileId ([string]$WorkflowRecord.scope.profileId) `
        -ProfileRevision ([string]$WorkflowRecord.scope.profileRevision) `
        -Payload $payload
}

function Save-VoidAgentContinuityCheckpoint {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        $Checkpoint,

        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\continuity-checkpoint.schema.json'),
        [string]$ProfileId,
        [string]$ProfileRevision
    )

    if (-not $Path) { $Path = Get-VoidAgentDefaultCheckpointPath -RecordId ([string]$Checkpoint.recordId) }
    Assert-VoidAgentJsonValue -Value $Checkpoint -SchemaPath $SchemaPath | Out-Null
    Assert-VoidAgentRecord -Record $Checkpoint | Out-Null
    Assert-VoidAgentContinuationContext -Record $Checkpoint -ProfileId $ProfileId -ProfileRevision $ProfileRevision
    if (Test-Path -LiteralPath $Path) { throw 'Checkpoint records are immutable; choose a new record ID and path.' }
    if ($Checkpoint.recordType -cne 'continuity-checkpoint') { throw 'Expected a continuity checkpoint record.' }
    if ($Checkpoint.payload.PSObject.Properties.Name -notcontains 'pathSnapshotVersion') {
        throw 'New checkpoint writes require scoped path snapshots; legacy evidence must not be invented at save time.'
    }

    return Write-VoidAgentJsonFile -Path $Path -Value $Checkpoint -WhatIf:$WhatIfPreference
}

function Read-VoidAgentContinuityCheckpoint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [string]$SchemaPath = (Join-Path $PSScriptRoot '..\..\schemas\records\continuity-checkpoint.schema.json')
    )

    $checkpoint = (Read-VoidAgentJsonFile -Path $Path).Value
    Assert-VoidAgentJsonValue -Value $checkpoint -SchemaPath $SchemaPath | Out-Null
    Assert-VoidAgentRecord -Record $checkpoint | Out-Null
    if ($checkpoint.recordType -cne 'continuity-checkpoint') { throw 'Expected a continuity checkpoint record.' }
    return $checkpoint
}

function Test-VoidAgentContinuityCheckpoint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        $Checkpoint,

        [Parameter(Mandatory = $true)]
        [string]$RepositoryPath,

        [string]$ProfileId,

        [string]$ProfileRevision
    )

    $errors = New-Object 'System.Collections.Generic.List[string]'
    try {
        Assert-VoidAgentJsonValue -Value $Checkpoint -SchemaPath (Join-Path $PSScriptRoot '..\..\schemas\records\continuity-checkpoint.schema.json') | Out-Null
    }
    catch {
        return [pscustomobject]@{ Compatible = $false; Errors = @($_.Exception.Message); CurrentRepository = $null }
    }
    $snapshot = Get-VoidAgentRepositorySnapshot -RepositoryPath $RepositoryPath
    try { Assert-VoidAgentContinuationContext -Record $Checkpoint -ProfileId $ProfileId -ProfileRevision $ProfileRevision }
    catch { $errors.Add($_.Exception.Message) }
    $comparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else { [StringComparison]::Ordinal }

    if (-not ([string]$Checkpoint.payload.repository.root).Equals([string]$snapshot.root, $comparison)) {
        $errors.Add('Checkpoint repository root does not match the current repository.')
    }
    if ([string]$Checkpoint.payload.repository.branch -cne [string]$snapshot.branch) {
        $errors.Add('Checkpoint branch does not match the current branch.')
    }
    if ($ProfileId -and [string]$Checkpoint.scope.profileId -cne $ProfileId) {
        $errors.Add('Checkpoint profile ID does not match the requested profile.')
    }
    if ($ProfileRevision -and [string]$Checkpoint.scope.profileRevision -cne $ProfileRevision) {
        $errors.Add('Checkpoint profile revision does not match the requested revision.')
    }

    $baseline = [string]$Checkpoint.payload.repository.head
    $commitCheck = Invoke-VoidAgentContinuityGit -RepositoryPath $snapshot.root `
        -Arguments @('cat-file', '-e', "$baseline^{commit}") -AllowFailure
    $ancestorCheck = if ($commitCheck.ExitCode -eq 0) {
        Invoke-VoidAgentContinuityGit -RepositoryPath $snapshot.root `
            -Arguments @('merge-base', '--is-ancestor', $baseline, 'HEAD') -AllowFailure
    }
    else { [pscustomobject]@{ ExitCode = 1 } }
    if ($commitCheck.ExitCode -ne 0 -or $ancestorCheck.ExitCode -ne 0) {
        $errors.Add('Checkpoint baseline is missing or no longer an ancestor of HEAD.')
    }

    if ($Checkpoint.payload.PSObject.Properties.Name -notcontains 'pathSnapshotVersion') {
        $errors.Add('Legacy checkpoint has no scoped path snapshots; safe path continuity cannot be established.')
    }
    if ($errors.Count -eq 0) {
        try {
            $owned = @($Checkpoint.payload.ownedPaths | ForEach-Object { ConvertTo-VoidAgentCheckpointPath -Path $_ })
            foreach ($path in @($Checkpoint.payload.preExistingPaths)) { ConvertTo-VoidAgentCheckpointPath -Path $path | Out-Null }
            $comparer = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
            $previous = [Collections.Generic.Dictionary[string, object]]::new($comparer)
            foreach ($entry in @($Checkpoint.payload.pathSnapshots)) {
                $path = ConvertTo-VoidAgentCheckpointPath -Path ([string]$entry.path)
                $inScope = @($owned | Where-Object { $path.Equals($_, $comparison) -or $path.StartsWith($_ + '/', $comparison) }).Count -gt 0
                if (-not $inScope -or $previous.ContainsKey($path)) { throw "Invalid or duplicate checkpoint snapshot path '$path'." }
                $previous.Add($path, $entry)
            }
            $current = [Collections.Generic.Dictionary[string, object]]::new($comparer)
            foreach ($entry in @(Get-VoidAgentCheckpointPathSnapshots -Root $snapshot.root -OwnedPaths $owned)) { $current.Add($entry.path, $entry) }
            $paths = [Collections.Generic.HashSet[string]]::new($comparer)
            foreach ($path in @($previous.Keys) + @($current.Keys)) { [void]$paths.Add($path) }
            foreach ($path in $paths) {
                if (-not $previous.ContainsKey($path) -or -not $current.ContainsKey($path) -or
                    $previous[$path].kind -cne $current[$path].kind -or $previous[$path].sha256 -cne $current[$path].sha256) {
                    $errors.Add("Checkpoint scoped path changed: '$path'.")
                }
            }
        }
        catch { $errors.Add($_.Exception.Message) }
    }

    return [pscustomobject]@{
        Compatible = ($errors.Count -eq 0)
        Errors = @($errors)
        CurrentRepository = $snapshot
    }
}

Export-ModuleMember -Function @(
    'Get-VoidAgentDefaultCheckpointPath',
    'Get-VoidAgentRepositorySnapshot',
    'New-VoidAgentContinuityCheckpoint',
    'Read-VoidAgentContinuityCheckpoint',
    'Save-VoidAgentContinuityCheckpoint',
    'Test-VoidAgentContinuityCheckpoint'
)
