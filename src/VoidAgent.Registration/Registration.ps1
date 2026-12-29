. (Join-Path $PSScriptRoot '../VoidAgent.Filesystem/Storage.ps1')
# Shared registration primitives. Their callers supply the runtime and repository roots.
function Get-LifecycleTargetRoot([string]$ActivationPath) {
    $path = Get-ActivationPath $ActivationPath
    $root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $path))
    # Deleted entries may no longer have an anchor. Accept either exact canonical spelling here.
    # Active records also go through Get-VawProjectState before use.
    if (!$root -or (!(Join-Path $root '.governance/state/activation.json').Equals($path,$pathComparison) -and
        !(Join-Path $root '.governance/.local/activation.json').Equals($path,$pathComparison))) {
        throw 'The activation is outside its canonical governance location.'
    }
    return $root
}

function Get-ActivationPath([string]$Path) {
    if (![IO.Path]::IsPathFullyQualified($Path)) { throw "Activation paths must be absolute: '$Path'." }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    for ($cursor = $full; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        $entry = Get-Item -LiteralPath $cursor -Force -ErrorAction SilentlyContinue
        if ($entry -and ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Activation paths may not traverse a symbolic link or junction: '$cursor'."
        }
    }
    return $full
}

function Invoke-ActivationGit([string]$Root, [string[]]$Arguments, [int[]]$AllowedExit = @(0)) {
    $PSNativeCommandUseErrorActionPreference = $false
    $output = & git --no-optional-locks -C $Root @Arguments 2>&1
    if ($LASTEXITCODE -notin $AllowedExit) {
        throw "Could not check local Git protection at '$Root': $($output -join ' ')"
    }
    return @{code=$LASTEXITCODE; output=@($output)}
}

function Test-ActivationGitIgnored([string]$Root, [string]$Path) {
    $result = Invoke-ActivationGit $Root @('check-ignore','--verbose','--no-index','--',$Path) @(0,1)
    if ($result.code -ne 0 -or $result.output.Count -ne 1) { return $false }
    # An empty or negated pattern can be reported even when Git does not ignore the path.
    return $result.output[0] -cmatch '^.+:\d+:[^!\t][^\t]*\t'
}

function Protect-ActivationFiles([string]$Directory, [string[]]$Files, [switch]$SingleFile) {
    $ignore = Get-ActivationPath (Join-Path $Directory '.gitignore')
    if (!$SingleFile) { $Files += $ignore }
    # A governance directory can be a separate Git repository inside another checkout.
    for ($root = $Directory; $root; $root = [IO.Path]::GetDirectoryName($root)) {
        if (!(Test-Path -LiteralPath (Join-Path $root '.git'))) { continue }
        $top = (Invoke-ActivationGit $root @('rev-parse','--show-toplevel')).output[0]
        if (![IO.Path]::GetFullPath($top).Equals($root,$pathComparison)) {
            throw "Could not verify the enclosing repository at '$root'."
        }
        $relative = [IO.Path]::GetRelativePath($root,$Directory).Replace('\','/') + '/'
        $paths = @($Files | ForEach-Object { [IO.Path]::GetRelativePath($root,$_).Replace('\','/') })
        $tracked = Invoke-ActivationGit $root (@('--literal-pathspecs','ls-files','--') + $paths)
        if ($tracked.output.Count) { throw "An activation path is tracked in '$root'. Remove it from the index before recording paths." }
        if ($SingleFile) { $relative = $paths[0] }
        if (!(Test-ActivationGitIgnored $root $relative)) {
            $exclude = (Invoke-ActivationGit $root @('rev-parse','--path-format=absolute','--git-path','info/exclude')).output[0]
            $exclude = Get-ActivationPath $exclude
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($exclude)) | Out-Null
            # Store only a repository-relative ignore rule in Git administration.
            $pattern = '/' + [regex]::Replace($relative,'[!#\[\]*? ]','\$0')
            $stream = [IO.File]::Open($exclude,'OpenOrCreate','ReadWrite','Read')
            try {
                $reader = [IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true,1024,$true)
                try { $rules = $reader.ReadToEnd() -split '\r?\n' }
                finally { $reader.Dispose() }
                if ($pattern -cnotin $rules) {
                    $null = $stream.Seek(0,[IO.SeekOrigin]::End)
                    $newline = [Environment]::NewLine
                    $bytes = [Text.Encoding]::UTF8.GetBytes($newline + $pattern + $newline)
                    $stream.Write($bytes,0,$bytes.Length)
                }
            } finally { $stream.Dispose() }
        }
        foreach ($path in @($relative) + $paths) {
            if (!(Test-ActivationGitIgnored $root $path)) {
                throw "Git does not ignore '$path' in '$root'. No activation paths were written."
            }
        }
    }
    if ($SingleFile) { return }
    # Keep paths ignored if a workspace later initializes a nested Git repository.
    [IO.Directory]::CreateDirectory($Directory) | Out-Null
    $stream = [IO.File]::Open($ignore,'OpenOrCreate','ReadWrite','Read')
    try {
        $reader = [IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$true,1024,$true)
        try { $content = $reader.ReadToEnd().TrimEnd() }
        finally { $reader.Dispose() }
        if ((($content -split '\r?\n') | Select-Object -Last 1) -cne '*') {
            $null = $stream.Seek(0,[IO.SeekOrigin]::End)
            $newline = [Environment]::NewLine
            $bytes = [Text.Encoding]::UTF8.GetBytes($newline + '*' + $newline)
            $stream.Write($bytes,0,$bytes.Length)
        }
    } finally { $stream.Dispose() }
}

function Read-ActivationMap([string]$Path) {
    (Read-VoidAgentJsonFile -Path (Get-ActivationPath $Path)).Text | ConvertFrom-Json -AsHashtable
}

. (Join-Path $PSScriptRoot 'ProjectIdentity.ps1')

function Read-ActivationIndex([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { return @{schemaVersion=1; activations=[ordered]@{}} }
    $index = Read-ActivationMap $Path
    if ($index['schemaVersion'] -ne 1 -or $index['activations'] -isnot [System.Collections.IDictionary]) {
        throw 'Unsupported local activation index.'
    }
    foreach ($key in $index.activations.Keys) {
        $entry = $index.activations[$key]
        if ($key -cnotmatch $idPattern -or $entry['type'] -cnotin 'project','workspace' -or
            $entry['activationPath'] -isnot [string] -or ![IO.Path]::IsPathFullyQualified($entry.activationPath)) {
            throw "Invalid local activation index entry '$key'."
        }
        foreach ($field in 'paused','skillsDisabled','deleted') {
            if ($entry.Contains($field) -and $entry[$field] -isnot [bool]) {
                throw "Invalid activation lifecycle field '$field' for '$key'."
            }
        }
        if ($entry.Contains('deletionId') -and $entry.deletionId -cnotmatch '^[a-f0-9]{32}$') {
            throw "Invalid pending deletion for '$key'."
        }
        if ($entry.Contains('deletionActivationHash') -and $entry.deletionActivationHash -notmatch '^[a-f0-9]{64}$') {
            throw "Invalid activation pin for pending deletion of '$key'."
        }
    }
    return $index
}

function Read-ActivationEntry([string]$Path, [string]$Id, [string]$Type, [string]$InfrastructureRoot) {
    $entry = Read-ActivationMap $Path
    if (!$entry['infrastructureRoot'] -or !(Get-ActivationPath $entry.infrastructureRoot).Equals($InfrastructureRoot,$pathComparison)) {
        throw 'The activation belongs to a different VAW installation.'
    }
    if (($entry['id'] -and $entry.id -cne $Id) -or ($entry['type'] -and $entry.type -cne $Type)) {
        throw 'The activation identifier or type differs from the requested entry.'
    }
    $rootKey = if ($Type -eq 'project') { 'projectPath' } else { 'workplacePath' }
    if (!$entry[$rootKey]) { throw "The activation has no '$rootKey'." }
    return @{document=$entry; root=(Get-ActivationPath $entry[$rootKey]); rootKey=$rootKey}
}

function Register-VoidAgentLocalActivation {
    [CmdletBinding()]
    param(
        [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$Id,
        [Parameter(Mandatory)][ValidateSet('project','workspace')][string]$Type,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$InfrastructureRoot,
        [switch]$Relocate,
        [ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string]$ProfileId,
        [string]$ProfileRevision,
        [switch]$ReplaceProfile,
        [string]$DefinitionId,
        [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$WorkspaceOwnerId,
        [switch]$CreatedGovernance,
        [string]$DefinitionRoot
    )
    $type = $Type.ToLowerInvariant()
    if ([bool]$ProfileId -ne [bool]$ProfileRevision -or ($ProfileId -and $type -cne 'project')) {
        throw 'A local profile binding requires a project, profile ID, and revision.'
    }
    $root = Get-ActivationPath $Root
    if ($type -ceq 'project' -and (Test-VawWorkspaceDeclaration $root)) {
        throw 'Select Workspace for a portable workspace definition.'
    }
    if ($type -ceq 'workspace' -and (Test-Path -LiteralPath (Join-Path $root '.git'))) {
        Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Workplace/VoidAgent.Workplace.psm1') -Scope Local
        Assert-VoidAgentWorkspaceRoot -Root $root
    }
    $vaw = Get-ActivationPath $InfrastructureRoot
    Assert-VawWritableGeneration $vaw
    $indexDirectory = Get-ActivationPath (Get-VawStateDirectory $vaw Registry)
    $localDirectory = Get-ActivationPath (Get-VawProjectState $root)
    $indexPath = Get-ActivationPath (Join-Path $indexDirectory 'activations.json')
    $indexLock = Get-ActivationPath (Join-Path $indexDirectory 'activations.lock')
    $activationPath = Get-ActivationPath (Join-Path $localDirectory 'activation.json')
    $activationLock = Get-ActivationPath (Join-Path $localDirectory 'activation.lock')
    Protect-ActivationFiles $indexDirectory @($indexPath,$indexLock)
    $indexLease = [IO.File]::Open($indexLock,'OpenOrCreate','ReadWrite','None')
    try {
        Assert-VawNoRootMigration $root
        if ($type -ceq 'project') { Assert-VawNoRootMigration ([IO.Path]::GetDirectoryName($root)) }
        $index = Read-ActivationIndex $indexPath
        if (!$Id) {
            $existing = @($index.activations.Keys | Where-Object {
                $index.activations[$_].activationPath.Equals($activationPath,$pathComparison)
            })
            if ($existing.Count -gt 1) { throw 'More than one activation ID points to this target.' }
            if ($existing.Count -eq 1) { $Id = $existing[0] }
            if (!$Id -and (Test-Path -LiteralPath $activationPath -PathType Leaf)) {
                $Id = (Read-ActivationMap $activationPath)['id']
            }
            if (!$Id) {
                $leaf = [IO.Path]::GetFileName($root).ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
                $leaf = [regex]::Replace($leaf,'\p{M}','')
                $Id = [regex]::Replace($leaf,'[^a-z0-9._-]+','-').Trim('.','_','-')
            }
        }
        $Id = $Id.ToLowerInvariant()
        if ($Id -cnotmatch $idPattern) { throw 'The folder does not yield a valid activation ID. Supply -ActivationId explicitly.' }
        $old = $index.activations[$Id]
        if ($old -and $old['deletionId']) { throw 'Finish the pending activation deletion before registering again.' }
        if ($WorkspaceOwnerId) {
            $parent = Get-VoidAgentLocalActivation -InfrastructureRoot $vaw -Id $WorkspaceOwnerId
            if ($type -cne 'project' -or $parent.status -cne 'resolved' -or $parent.type -cne 'workspace' -or
                $parent.installedSelection -or ![IO.Path]::GetDirectoryName($root).Equals($parent.root,$pathComparison) -or
                !(Test-Path -LiteralPath (Join-Path $root '.git')) -or [IO.Path]::GetFileName($root) -eq '.governance' -or
                ($old -and $old['workspaceId'] -and $old.workspaceId -cne $WorkspaceOwnerId)) {
                throw 'This project cannot be added to the selected workspace.'
            }
        }
        $moving = $old -and !$old.activationPath.Equals($activationPath,$pathComparison)
        if ($old -and ($old.type -cne $type -or ($moving -and (!$Relocate -or (Test-Path -LiteralPath $old.activationPath))))) {
            throw "Activation ID '$Id' is already registered for a different target. Choose another -ActivationId or explicitly relocate it if the old path is gone."
        }
        foreach ($otherId in $index.activations.Keys) {
            if ($otherId -cne $Id -and $index.activations[$otherId].activationPath.Equals($activationPath,$pathComparison)) {
                throw "This activation is already registered as '$otherId'."
            }
        }
        foreach ($parent in $index.activations.Values) {
            if (!$parent['memberPolicies']) { continue }
            foreach ($key in $parent.memberPolicies.Keys) {
                $recorded = $parent.memberPolicies[$key]
                if ($recorded.root.Equals($root,$pathComparison)) {
                    if ($key -cne $Id -or $parent['deleted']) { throw 'Member policy belongs to a different identity.' }
                    if (!$old) { throw 'Reconcile the workspace member policy before creating a standalone registration.' }
                }
            }
        }
        $privateFiles = @($activationPath,$activationLock)
        if ($type -ceq 'project') {
            $privateFiles += (Get-ActivationPath (Join-Path $localDirectory 'project-setup.json'))
            $privateFiles += (Get-ActivationPath (Join-Path $localDirectory 'project-setup.lock'))
            $marker = Get-ActivationPath (Join-Path $localDirectory 'governance-origin.json')
            if ($CreatedGovernance) { $privateFiles += $marker }
        }
        Protect-ActivationFiles $localDirectory $privateFiles
        $localLease = [IO.File]::Open($activationLock,'OpenOrCreate','ReadWrite','None')
        try {
            $needsWrite = $false
            if (Test-Path -LiteralPath $activationPath -PathType Leaf) {
                $entry = Read-ActivationEntry $activationPath $Id $type $vaw
                $record = $entry.document
                if (!$entry.root.Equals($root,$pathComparison)) {
                    $expectedOld = Join-Path (Get-VawProjectState $entry.root) 'activation.json'
                    if (!$moving -or $entry.document['kind'] -cne 'locator' -or $entry.document['id'] -cne $Id -or
                        !$old.activationPath.Equals($expectedOld,$pathComparison)) {
                        throw 'The activation records another root. Use the qualified installation procedure for a deployed workspace.'
                    }
                    $record[$entry.rootKey] = $root
                    $needsWrite = $true
                }
            } else {
                $record = @{schemaVersion=1; kind='locator'; id=$Id; type=$type; infrastructureRoot=$vaw}
                $rootKey = if ($type -eq 'project') { 'projectPath' } else { 'workplacePath' }
                $record[$rootKey] = $root
                $needsWrite = $true
            }
            if ($ProfileId) {
                $previous = $record['profileBinding']
                if (!$previous -or $previous.profileId -cne $ProfileId -or $previous.profileRevision -cne $ProfileRevision) {
                    if ($previous -and !$ReplaceProfile) { throw 'A different local profile is already bound. Review it before replacing the binding.' }
                    $record.profileBinding = @{profileId=$ProfileId; profileRevision=$ProfileRevision}
                    $needsWrite = $true
                }
            }
            if ($type -ceq 'project') {
                $definition = if ($DefinitionId) { $DefinitionId } elseif ($record['profileBinding']) { $record.profileBinding.profileId }
                Initialize-ProjectIdentity $root $vaw $Id $definition $DefinitionRoot
            }
            if ($needsWrite) {
                Write-VoidAgentJsonFile -Path $activationPath -Value $record | Out-Null
            }
            if (!$old -or $moving -or $old['deleted'] -or ($WorkspaceOwnerId -and !$old['workspaceId']) -or $CreatedGovernance) {
                $next = if ($old -and !$old['deleted']) { $old } else { @{type=$type} }
                $next.activationPath = $activationPath
                if ($WorkspaceOwnerId) { $next.workspaceId = $WorkspaceOwnerId }
                if ($type -ceq 'project' -and $CreatedGovernance) {
                    if (Test-Path -LiteralPath $marker) { throw 'A governance origin record already exists.' }
                    $next.governanceId = [guid]::NewGuid().ToString('N')
                    Write-VoidAgentJsonFile -Path $marker -Value @{id=$Id; governanceId=$next.governanceId} | Out-Null
                } elseif ($old -and $old['governanceId'] -and !$moving) {
                    $next.governanceId = $old.governanceId
                }
                $index.activations[$Id] = $next
                Write-VoidAgentJsonFile -Path $indexPath -Value $index | Out-Null
            }
        } finally { $localLease.Dispose() }
    } finally { $indexLease.Dispose() }
    return @{status='registered'; id=$Id; type=$type; root=$root; infrastructureRoot=$vaw; activationPath=$activationPath; indexPath=$indexPath}
}

function Get-VoidAgentLocalActivation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InfrastructureRoot,
        [ValidatePattern('^[a-z0-9][a-z0-9._-]{0,79}$')][string]$Id
    )
    $vaw = Get-ActivationPath $InfrastructureRoot
    $indexPath = Get-ActivationPath (Join-Path (Get-VawStateDirectory $vaw Registry) 'activations.json')
    $index = Read-ActivationIndex $indexPath
    $maintenance = Test-VawMaintenanceHold $vaw
    if (!$Id) {
        $entries = @(foreach ($key in ($index.activations.Keys | Sort-Object)) {
            $entry = $index.activations[$key]
            $unavailable = $entry['deletionId'] -or $entry['deleted']
            @{id=$key; type=$entry.type; activationPath=$entry.activationPath
                paused=($maintenance -or $unavailable -or $entry['paused']); skillsEnabled=(!$unavailable -and !$entry['skillsDisabled'])
                status=$(if ($entry['deletionId']) { 'deleting' } elseif ($entry['deleted']) { 'deleted' } else { 'registered' })}
        })
        return @{status='listed'; indexPath=$indexPath; activations=$entries}
    }
    $Id = $Id.ToLowerInvariant()
    $indexed = $index.activations[$Id]
    if (!$indexed) { return @{status='not_registered'; id=$Id; indexPath=$indexPath} }
    if ($indexed['deletionId'] -or $indexed['deleted']) {
        return @{status=$(if ($indexed['deletionId']) { 'deleting' } else { 'deleted' }); id=$Id; type=$indexed.type
            root=(Get-LifecycleTargetRoot $indexed.activationPath); activationPath=$indexed.activationPath
            paused=$true; skillsEnabled=$false}
    }
    if (!(Test-Path -LiteralPath $indexed.activationPath -PathType Leaf)) {
        return @{status='activation_missing'; id=$Id; type=$indexed.type; activationPath=$indexed.activationPath}
    }
    $entry = Read-ActivationEntry $indexed.activationPath $Id $indexed.type $vaw
    $expected = Join-Path (Get-VawProjectState $entry.root) 'activation.json'
    if (!(Test-Path -LiteralPath $entry.root -PathType Container) -or !$expected.Equals($indexed.activationPath,$pathComparison)) {
        throw 'The activation index and the target root no longer agree.'
    }
    return @{
        status='resolved'; id=$Id; type=$indexed.type; root=$entry.root; infrastructureRoot=$vaw
        governancePath=(Join-Path $entry.root '.governance'); activationPath=$indexed.activationPath
        workspaceId=$indexed['workspaceId']
        installedSelection=[bool]$entry.document['packages']
        profileBinding=$entry.document['profileBinding']
        paused=($maintenance -or $indexed['paused']); skillsEnabled=!$indexed['skillsDisabled']
    }
}

function Get-VoidAgentProjectActivation {
    param([Parameter(Mandatory)][string]$RepositoryRoot)
    $root = Get-ActivationPath $RepositoryRoot
    $path = Join-Path (Get-VawProjectState $root) 'activation.json'
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $record = Read-ActivationMap $path
    if ($record['type'] -cne 'project') { return $null }
    if ($record['id'] -cnotmatch $idPattern) { throw 'Invalid project activation ID.' }
    $resolved = Get-VoidAgentLocalActivation -InfrastructureRoot $record.infrastructureRoot -Id $record.id
    if ($resolved.status -cne 'resolved' -or $resolved.type -cne 'project' -or
        !$resolved.root.Equals($root,$pathComparison) -or !$resolved.activationPath.Equals($path,$pathComparison)) {
        throw 'The project activation does not match its registered checkout.'
    }
    $identity = Read-ProjectIdentity $root $resolved.infrastructureRoot $resolved.id
    if ($identity) { $resolved.definitionId = $identity.profileId }
    return $resolved
}

function Resolve-VoidAgentProjectPackageDestination {
    param(
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$Path
    )
    $root = Get-ActivationPath $RepositoryRoot
    $target = Get-ActivationPath ([IO.Path]::GetFullPath($Path,$root))
    $prefix = $root + [IO.Path]::DirectorySeparatorChar
    if (!$target.StartsWith($prefix,$pathComparison)) { throw 'An adapter destination must be inside the project checkout.' }
    for ($cursor = $target; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        if (!(Test-Path -LiteralPath (Join-Path $cursor '.git'))) { continue }
        $relative = [IO.Path]::GetRelativePath($cursor,$target).Replace('\','/')
        if ($relative -ceq '.' -or !(Test-ActivationGitIgnored $cursor "$relative/") -or
            (Invoke-ActivationGit $cursor @('--literal-pathspecs','ls-files','--',$relative)).output.Count) {
            throw "Adapter destination '$relative' needs an ignored local directory with no tracked files in '$cursor'."
        }
    }
    return $target
}
