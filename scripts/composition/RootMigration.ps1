#Requires -Version 7.5
# The source is never a checkout destination. All live paths are derived
# from the validated root, a fixed file list and a private operation ID.
function Open-RootMigration([string]$Root,[string]$Id,[switch]$Create) {
    Assert-RootGitContext
    if (!$IsWindows -or $Root -notmatch '^[A-Za-z]:[\\/].' -or $Root -match '(^|[\\/])\.\.?([\\/]|$)' -or
        $Id -cne ([guid]::ParseExact($Id,'D')).ToString('D')) { throw 'Invalid local root or operation ID.' }
    $rootPath=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
    $session=@{Root=$rootPath; OperationId=$Id; Pins=@{}; Mutex=$null
        Store=Join-Path $rootPath '.governance/state/composition/transactions'
        Folder=Join-Path $rootPath '.governance/state/root-migration'
        Source="$rootPath.Composition"}
    try {
        for ($parent=$rootPath; $parent; $parent=[IO.Path]::GetDirectoryName($parent)) {
            $null=Get-CompositionDirectory $session $parent -Required
            if ($parent -ine $rootPath -and (Test-Path -LiteralPath (Join-Path $parent '.git'))) {
                throw 'A workspace cannot inherit a parent repository.'
            }
        }
        $session.RootId=$session.Pins[$rootPath].Id
        $created=$false
        $lock=[Threading.Mutex]::new($true,"Global\VAW-Composition-$($session.RootId)",[ref]$created)
        if (!$created) { $lock.Dispose(); throw 'Another composition writer is active.' }
        $session.Mutex=$lock
        $session.Journal=Join-Path $session.Store $Id
        $session.Staging=Join-Path $session.Store "staging-$Id"
        $session.Pending=Join-Path $session.Folder 'pending.json'
        $session.Run=Join-Path $session.Folder $Id
        $session.Repo=Join-Path $session.Run 'candidate'
        $session.Bundle=Join-Path $session.Run 'source.bundle'
        $folder=$rootPath
        foreach ($name in '.governance','state','root-migration',$Id) {
            $folder=Join-Path $folder $name
            if ((Get-CompositionDirectory $session $folder) -eq 'absent') {
                if (!$Create -or $name -in '.governance','state') { throw "Missing migration path '$folder'." }
                [VoidAgent.CompositionLease]::CreateDirectory($folder)
                $null=Get-CompositionDirectory $session $folder -Required
            } elseif ($name -eq $Id -and $Create) { throw 'Migration ID reused.' }
        }
        if ($Create -and (Test-Path -LiteralPath $session.Pending)) { throw 'Recover the pending root operation first.' }
        Assert-CompositionStoreReady $session
        $session
    } catch { Close-CompositionSession $session; throw }
}

function Get-RootObservation($Session, $Source, [string]$Runtime) {
    $base=$Session.Root
    $definition=$Source.Definition
    $members=@(Get-CompositionSources -Root $base -Definition $definition.Definition -RequireClean)
    $roots=Get-CompositionMemberMap $definition $members qualified
    $null=Get-CompositionPackages $base $definition.Definition $roots qualified
    $worktrees=[ordered]@{}
    foreach ($member in $members) {
        # Do not include worker HEADs. A private worktree may advance during the migration.
        $identity=Invoke-RootGit $member.Root @('rev-parse','--path-format=absolute','--git-common-dir')
        $registered=@(Invoke-RootGit $member.Root @('worktree','list','--porcelain') |
            Where-Object { $_ -match '^(worktree |branch |detached|prunable)' })
        $worktrees[$member.Id]=@($identity,$member.Commit,(Get-CompositionDirectory $Session $member.Root -Required)) + $registered
    }
    $authority='unregistered'
    $gov=Join-Path $base '.governance'
    if ((Test-Path -LiteralPath "$gov/state/activation.json") -or (Test-Path -LiteralPath "$gov/.local/activation.json")) {
        $active=Get-CompositionAuthority -Root $base -RuntimeRoot $Runtime -FullInventory
        $projection=[IO.Path]::GetFullPath(".governance/workplaces/$($definition.Workplace.id)/workplace.json",$base)
        if ($active.Workplace.id -cne $definition.Workplace.id -or
            (Get-CompositionStamp $projection).Split(':')[-1] -ine $definition.Definition.workplaceSha256) {
            throw 'Installed membership differs from the selected composition.'
        }
        $null=Get-CompositionMemberMap $definition $active.Members qualified
        $authority=$active.Fingerprint
    } elseif (Test-Path -LiteralPath "$gov/workplaces") { throw 'Unresolved installation. Inspect the local owner.' }
    $existing=[ordered]@{}
    foreach ($item in Get-ChildItem -Force -LiteralPath $base -File | Sort-Object Name) {
        if ($item.Name -notin $script:rootPaths) { $existing[$item.Name]=Get-CompositionStamp $item.FullName }
    }
    [ordered]@{ RootId=$Session.RootId; Membership=$definition.Workplace.id; Authority=$authority
        Existing=$existing; Checkouts=$worktrees; Head=$Source.Head; Refs=$Source.Refs; GitId=$Source.GitId }
}

function Write-RootRecord([string]$Path,$Value) {
    $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 20 -Compress))
    $draft="$Path.$([guid]::NewGuid().ToString('N')).tmp"
    Write-CompositionBytes $draft $bytes
    [IO.File]::Move($draft,$Path)
}

function Read-RootRecord([string]$Path) {
    $lease=[VoidAgent.CompositionLease]::Open($Path,$false,1MB)
    if (!$lease) { throw "Missing operation record '$Path'." }
    try { [Text.Encoding]::UTF8.GetString($lease.ReadBytes()) | ConvertFrom-Json -AsHashtable -DateKind String }
    finally { $lease.Dispose() }
}

function Get-RootEntry([string]$Base,[string]$Name) {
    $path=Join-Path $Base $Name
    if ($Name -notin '.git','recipes') { return Get-CompositionStamp $path }
    $dir=[VoidAgent.CompositionLease]::Open($path,$true,0)
    if (!$dir) { return 'absent' }
    try {
        if ($Name -eq '.git') { return $dir.Id }
        if (@([IO.Directory]::EnumerateFileSystemEntries($path)).Count -ne 1) { throw 'Unexpected recipe directory contents.' }
        $stamp=Get-CompositionStamp (Join-Path $path 'solution.json')
        if ($stamp -eq 'absent') { throw 'Missing recipe.' }
        "$($dir.Id):$stamp"
    } finally { $dir.Dispose() }
}

function Assert-RootVacant([string]$Base) {
    foreach ($name in $script:rootPaths) {
        if ((Get-RootEntry $Base $name) -ne 'absent') { throw "Occupied target '$name'." }
    }
}

function New-RootCandidate($Session,$Original,[string]$Runtime) {
    $source=$Session.Source
    $repo=$Session.Repo
    Assert-RootVacant $Session.Root
    $observation=Get-RootObservation $Session $Original $Runtime
    if ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($repo)).AvailableFreeSpace -lt 64MB) {
        throw 'Insufficient recovery space.'
    }
    $files=New-CompositionRootFiles -DefinitionRoot $source
    $null=Invoke-RootGit $source @('bundle','create',$Session.Bundle,'--all')
    $null=Invoke-RootGit $source @('bundle','verify',$Session.Bundle)
    [VoidAgent.CompositionLease]::CreateDirectory($repo)
    $null=Get-CompositionDirectory $Session $repo -Required
    $null=Invoke-RootGit $repo @('init','--quiet','--initial-branch=unborn')
    $null=Invoke-RootGit $repo @('fetch','--quiet','--no-tags','--no-write-fetch-head',$Session.Bundle,
        'refs/heads/*:refs/heads/*','refs/tags/*:refs/tags/*')
    if (Compare-Object $Original.Refs @(Get-RootRefs $repo) -CaseSensitive) { throw 'Bundle ref verification failed.' }
    $null=Invoke-RootGit $repo @('switch','--quiet','main')
    $restored=Get-RootHistory $repo -Source
    if ($restored.Head -cne $Original.Head -or (Compare-Object $restored.Commits $Original.Commits)) {
        throw 'Original history did not survive the rehearsal.'
    }
    $topic="migration/root-$($Session.OperationId)"
    $null=Invoke-RootGit $repo @('switch','--quiet','-c',$topic)
    $names=@($script:rootPaths | Where-Object { $_ -notin '.git','recipes' }) + @('recipes/solution.json')
    if (Compare-Object $names @($files.Keys) -CaseSensitive) { throw 'Unexpected successor file set.' }
    foreach ($name in $names) {
        $path=[IO.Path]::GetFullPath($name,$repo)
        [IO.File]::WriteAllBytes($path,[byte[]]$files[$name])
    }
    $null=Invoke-RootGit $repo (@('add','--')+$names)
    $null=Invoke-RootGit $repo @('commit','--quiet','-m','Adopt portable workspace integration at the Git root')
    $tip=Invoke-RootGit $repo @('rev-parse','HEAD')
    if ((Invoke-RootGit $repo @('rev-parse','HEAD^')) -cne $Original.Head) { throw 'Unexpected migration parent.' }
    $null=Read-CompositionDefinition $repo $tip
    $null=Invoke-RootGit $repo @('switch','--quiet','main')
    $null=Invoke-RootGit $repo @('merge','--quiet','--ff-only',$tip)
    $next=Get-RootHistory $repo
    $entries=[ordered]@{}
    foreach ($name in $script:rootPaths) { $entries[$name]=Get-RootEntry $repo $name }
    $plan=[ordered]@{
        Version=1; Id=$Session.OperationId; Before=$observation; Next=$tip; NextRefs=$next.Refs
        Index=$next.Index; Bundle=Get-CompositionStamp $Session.Bundle; Entries=$entries
        CandidateId=$Session.Pins[$repo].Id; Root=$Session.Root
    }
    Write-RootRecord (Join-Path $Session.Run 'plan.json') $plan
    $plan
}

function Get-RootPosition($Session,$Plan) {
    $last=0
    $missing=$false
    foreach ($name in $script:rootPaths) {
        $live=Get-RootEntry $Session.Root $name
        $draft=Get-RootEntry $Session.Repo $name
        if ($live -ceq $Plan.Entries[$name] -and $draft -eq 'absent' -and !$missing) { $last++; continue }
        if ($live -eq 'absent' -and $draft -ceq $Plan.Entries[$name]) { $missing=$true; continue }
        throw "Root migration conflict at '$name'. Preserve both locations."
    }
    $last
}

function Assert-RootCandidate($Session,$Plan,[string]$Directory) {
    $current=Get-RootHistory $Directory
    if ($current.Head -cne $Plan.Next -or $current.Index -cne $Plan.Index -or
        $current.GitId -cne $Plan.Entries['.git'] -or (Compare-Object $current.Refs $Plan.NextRefs -CaseSensitive) -or
        (Invoke-RootGit $Directory @('rev-parse','HEAD^')) -cne $Plan.Before.Head) {
        throw 'The successor or its references changed. Preserve both repositories.'
    }
    $null=Invoke-RootGit $Directory @('merge-base','--is-ancestor',$Plan.Before.Head,$Plan.Next)
}

function Set-RootPending($Session,$Plan,[string]$Runtime) {
    $lock=$null
    if ($Plan.Before.Authority -ne 'unregistered') {
        $directory=Get-VawStateDirectory $Runtime Registry
        $lock=[IO.File]::Open((Join-Path $directory 'activations.lock'),'OpenOrCreate','ReadWrite','None')
    }
    try {
        if (Test-Path -LiteralPath $Session.Pending) { throw 'A migration is already pending.' }
        Write-RootRecord $Session.Pending ([ordered]@{Operation=$Plan.Id; PlanId=Get-RootObjectDigest $Plan})
    } finally { if ($lock) { $lock.Dispose() } }
}

function Test-RootPending($Session,$Plan) {
    if (!(Test-Path -LiteralPath $Session.Pending)) { return $false }
    $pending=Read-RootRecord $Session.Pending
    if ($pending.Operation -cne $Session.OperationId -or $pending.PlanId -cne (Get-RootObjectDigest $Plan)) {
        throw 'A different root migration is pending.'
    }
    $true
}

function Move-RootEntries($Session,$Plan,[switch]$Reverse,[scriptblock]$Checkpoint) {
    $count=Get-RootPosition $Session $Plan
    $from=$Session.Repo
    $to=$Session.Root
    if ($Reverse) { $from=$Session.Root; $to=$Session.Repo }
    while (($Reverse -and $count -gt 0) -or (!$Reverse -and $count -lt $script:rootPaths.Count)) {
        $index=if ($Reverse) { $count-1 } else { $count }
        $name=$script:rootPaths[$index]
        if ((Get-RootEntry $from $name) -cne $Plan.Entries[$name] -or (Get-RootEntry $to $name) -cne 'absent') {
            throw "Ownership conflict at '$name'."
        }
        $record=Join-Path $Session.Run "intent-$([int]$Reverse.IsPresent)-$index.json"
        if (!(Test-Path -LiteralPath $record)) { Write-RootRecord $record @{ Name=$name; Stamp=$Plan.Entries[$name] } }
        $origin=Join-Path $from $name
        $target=Join-Path $to $name
        if ($name -in '.git','recipes') { [IO.Directory]::Move($origin,$target) }
        else { [IO.File]::Move($origin,$target) }
        if ($Checkpoint) { & $Checkpoint $name }
        if ((Get-RootEntry $to $name) -cne $Plan.Entries[$name]) { throw "Changed entry '$name'." }
        if ($Reverse) { $count-- } else { $count++ }
    }
}

function Complete-RootSwitch($Session,$Plan,[string]$Result) {
    if (!(Test-RootPending $Session $Plan)) { throw 'The operation marker was lost.' }
    $record=Join-Path $Session.Run "$Result.json"
    if (Test-Path -LiteralPath $record) { throw 'Conflicting terminal state.' }
    [IO.File]::Move($Session.Pending,$record)
}

function Invoke-RootSwitch($Session,$Plan,[string]$Action,[string]$Runtime) {
    if ($Plan.Id -cne $Session.OperationId -or $Plan.Root -cne $Session.Root -or
        $Plan.Before.RootId -cne $Session.RootId -or $Plan.Version -ne 1 -or
        (Get-CompositionDirectory $Session $Session.Repo -Required) -cne $Plan.CandidateId) {
        throw 'Wrong workspace or candidate directory.'
    }
    Assert-CompositionStamp $Session.Bundle $Plan.Bundle
    $pending=Test-RootPending $Session $Plan
    $applied=Test-Path -LiteralPath (Join-Path $Session.Run 'applied.json')
    $rolled=Test-Path -LiteralPath (Join-Path $Session.Run 'recovered.json')
    $position=Get-RootPosition $Session $Plan
    if ($Action -eq 'recover') {
        if ($rolled -and !$pending -and !$position) { return 'recovered' }
        if (!$pending -and !$applied) { throw 'No applied or interrupted migration to recover.' }
        if ($position -eq $script:rootPaths.Count) {
            Assert-RootCandidate $Session $Plan $Session.Root
        }
        if (!$pending) { Set-RootPending $Session $Plan $Runtime }
        Move-RootEntries $Session $Plan -Reverse
        Assert-RootVacant $Session.Root
        Assert-RootCandidate $Session $Plan $Session.Repo
        Complete-RootSwitch $Session $Plan 'recovered'
        return 'recovered'
    }
    if ($pending -or $rolled) { throw 'An interrupted or reverted operation cannot be applied. Recover or stage a new plan.' }
    if ($applied) {
        if ($position -ne $script:rootPaths.Count) { throw 'Incomplete root. Recover the recorded operation.' }
        Assert-RootCandidate $Session $Plan $Session.Root
        return 'verified'
    }
    if ($position -or $Action -ne 'apply') { throw 'Expected a staged migration.' }
    Assert-RootCandidate $Session $Plan $Session.Repo
    $source=Get-RootHistory $Session.Source -Source
    $now=Get-RootObservation $Session $source $Runtime
    if ((Get-RootObjectDigest $now) -cne (Get-RootObjectDigest $Plan.Before)) { throw 'Stale migration plan.' }
    Set-RootPending $Session $Plan $Runtime
    Move-RootEntries $Session $Plan
    Assert-RootCandidate $Session $Plan $Session.Root
    Complete-RootSwitch $Session $Plan 'applied'
    'applied'
}
