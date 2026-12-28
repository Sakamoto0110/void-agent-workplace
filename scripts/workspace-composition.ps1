#Requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('inspect','acquire','preview','prepare','verify','restore')][string]$Action,
    [Parameter(Mandatory)][string]$Root,
    [string]$DefinitionRoot,
    [string]$Revision,
    [ValidateSet('development','qualified')][string]$Mode='qualified',
    [string]$PlanId,
    [string]$OperationId,
    [ValidateRange(0,[long]::MaxValue)][long]$MaxBytes=16MB,
    [ValidateRange(0,[long]::MaxValue)][long]$SourceBytes=0
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$runtimePath = [IO.Path]::GetDirectoryName($PSScriptRoot)
foreach ($part in 'Transaction','Definition','Authority','FreshSources','Requirements') {
    . (Join-Path $runtimePath "src/VoidAgent.Composition/$part.ps1")
}
. (Join-Path $PSScriptRoot 'composition/Solutions.ps1')

function Get-WorkspaceDirectory([string]$Path) {
    if (!$IsWindows -or $Path -notmatch '^[A-Za-z]:[\\/].' -or $Path -match '(?:^|[\\/])\.\.?(?:[\\/]|$)') {
        throw 'Supply an absolute local Windows path.'
    }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    $lease = [VoidAgent.CompositionLease]::Open($full,$true,0)
    if (!$lease) { throw "Directory unavailable: $full" }
    $lease.Dispose()
    $full
}

function Test-InstalledWorkplace([string]$Path) {
    # A fresh preparation can already have a composition journal. Other
    # governance records require the actual installation and its authority.
    $gov = Join-Path $Path '.governance'
    foreach ($folder in $gov,(Join-Path $gov 'state')) {
        if (![IO.Directory]::Exists($folder)) { return $false }
        $null = Get-WorkspaceDirectory $folder
        $own = if ($folder -eq $gov) { 'state' } else { 'composition' }
        foreach ($entry in [IO.Directory]::EnumerateFileSystemEntries($folder)) {
            if ([IO.Path]::GetFileName($entry) -cne $own) { return $true }
        }
    }
    $false
}

function Get-WorkspaceReview($Context) {
    $inputSet = Read-CompositionDefinition $Context.Repo $Context.Revision
    $sources = @(Get-CompositionSources -Root $Context.Root -Definition $inputSet.Definition)
    $memberRoots = Get-CompositionMemberMap $inputSet $sources $Context.Mode
    $fingerprint = 'unregistered'
    if (Test-InstalledWorkplace $Context.Root) {
        $installed = Get-CompositionAuthority -Root $Context.Root -RuntimeRoot $Context.Runtime
        $null = Get-CompositionMemberMap $inputSet $installed.Members $Context.Mode
        $activeFile = [IO.Path]::GetFullPath(".governance/workplaces/$($inputSet.Workplace.id)/workplace.json",$Context.Root)
        if ($installed.Workplace.id -cne $inputSet.Workplace.id -or
            (Get-CompositionStamp $activeFile).Split(':')[-1] -ne $inputSet.Definition.workplaceSha256) {
            throw 'The local workplace projection differs from the approved definition.'
        }
        foreach ($expected in $sources) {
            $actual = $installed.Members | Where-Object Id -CEQ $expected.Id
            if ($actual.Root -ine $expected.Root -or $actual.Commit -cne $expected.Commit -or $actual.Dirty -ne $expected.Dirty) {
                throw 'Installed and independent source resolutions differ.'
            }
        }
        $fingerprint = $installed.Fingerprint
    }
    $subdir = if ($fingerprint -eq 'unregistered') { 'Integration' } else { '.governance/state/composition/current' }
    $destination = [IO.Path]::GetFullPath($subdir,$Context.Root)
    $packages = @(Get-CompositionPackages $Context.Root $inputSet.Definition $memberRoots $Context.Mode)
    $recipePath = Join-Path $Context.Repo 'recipes/solution.json'
    $solution = New-VawCompositionSolutionPlan -WorkspaceRoot $Context.Root -RecipePath $recipePath -Members $memberRoots -OutputRoot $destination
    if ($solution.Inputs[$recipePath] -ne $inputSet.Definition.recipeSha256) { throw 'Solution recipe changed during review.' }
    if ($Context.Mode -eq 'qualified') { Assert-CompositionInputs $solution $memberRoots $inputSet.Recipe $recipePath }
    $digests = [ordered]@{}
    foreach ($output in $solution.Files) {
        $key = "$subdir/$($output.Path.Replace('\','/'))"
        Assert-CompositionOutputPath $key
        $digests.Add($key,(Get-CompositionDigest $output.Bytes))
    }
    $drift = @(foreach ($member in $sources) {
        $pin = $inputSet.Definition.sources | Where-Object id -CEQ $member.Id
        if ($member.Commit -cne $pin.commit -or $member.Dirty) { $member.Id }
    })
    $observation = [ordered]@{
        Context=$Context; Authority=$fingerprint; Sources=$sources; Packages=$packages
        Inputs=$solution.Inputs; Tools=$solution.Tools; Outputs=$digests
    }
    [pscustomobject]@{
        Identity=Get-CompositionObjectDigest $observation
        Workspace=$inputSet.Workplace.id; Sources=$sources; Order=$inputSet.Order; Drift=$drift
        Packages=$packages; Prefix=$subdir; Solution=$solution; OutputHashes=$digests
    }
}

$Root = Get-WorkspaceDirectory $Root
if ($Action -eq 'restore') {
    if (!$OperationId) { throw 'Specify the exact composition OperationId to restore.' }
    return Undo-CompositionWrite -Root $Root -OperationId $OperationId
}
$DefinitionRoot = Get-WorkspaceDirectory $DefinitionRoot
if ($Root -ieq $DefinitionRoot -or [IO.Path]::GetDirectoryName($Root) -ine [IO.Path]::GetDirectoryName($DefinitionRoot)) {
    throw 'Keep the independent definition repository beside the workspace root.'
}
foreach ($key in 'GIT_DIR','GIT_WORK_TREE','GIT_COMMON_DIR','GIT_INDEX_FILE','GIT_OBJECT_DIRECTORY',
    'GIT_ALTERNATE_OBJECT_DIRECTORIES','GIT_CONFIG_PARAMETERS','GIT_TEMPLATE_DIR') {
    if ([Environment]::GetEnvironmentVariable($key)) { throw "Conflicting Git context ($key)." }
}
if ($Action -in 'inspect','acquire') {
    $definition = Read-CompositionDefinition $DefinitionRoot $Revision
    if ($Action -eq 'acquire' -and ((Test-InstalledWorkplace $Root) -or !$SourceBytes)) {
        throw 'Acquisition needs an unregistered destination and a separate nonzero SourceBytes budget.'
    }
    $members = @(Get-CompositionSources -Root $Root -Definition $definition.Definition -Acquire:($Action -eq 'acquire') -RequireClean:($Mode -eq 'qualified') -MaxBytes $SourceBytes)
    $null = Get-CompositionMemberMap $definition $members $Mode
    return [pscustomobject]@{ State='inspected'; Revision=$Revision; Members=$members; Order=$definition.Order; Files=$definition.Files }
}

$reviewContext = [ordered]@{
    Root=$Root; Repo=$DefinitionRoot; Runtime=$runtimePath; Revision=$Revision; Mode=$Mode; MaxBytes=$MaxBytes
}
$review = Get-WorkspaceReview $reviewContext
$proposed = @(foreach ($output in $review.Solution.Files) {
    $key = "$($review.Prefix)/$($output.Path.Replace('\','/'))"
    $stamp = Get-CompositionStamp ([IO.Path]::GetFullPath($key,$Root))
    $previous = $stamp.Split(':')[-1]
    # Never claim a foreign file for replacement, even at a known name.
    # Restore a prior generation with its transaction before changing it.
    if ($previous -ne 'absent' -and $previous -ne $review.OutputHashes[$key]) {
        throw "Different output at '$key'. Review the file or restore its previous operation first."
    }
    @{ Path=$key; Bytes=$output.Bytes; Before=$previous; Stamp=$stamp }
})
$prior = @($proposed | ForEach-Object { $_.Stamp })
$approval = Get-CompositionObjectDigest ([ordered]@{ Review=$review.Identity; Prior=$prior })
if ($Action -eq 'prepare' -and $PlanId -cne $approval) { throw 'Missing or stale PlanId. Review a new preview.' }
if ($Action -eq 'verify' -and 'absent' -in $prior) { throw 'Missing composition output.' }
$reviewedIdentity = $review.Identity
$verify = {
    param($phase)
    if ($phase -eq 'before') {
        foreach ($expected in $proposed) {
            Assert-CompositionStamp ([IO.Path]::GetFullPath($expected.Path,$reviewContext.Root)) $expected.Stamp
        }
    }
    if ($Action -ne 'preview') {
        $current = Get-WorkspaceReview $reviewContext
        if ($current.Identity -cne $reviewedIdentity) { throw 'Composition inputs changed after review.' }
        if ($phase -eq 'after') {
            $checked = Test-VawCompositionSolution -WorkspaceRoot $reviewContext.Root -OutputRoot $current.Solution.OutputRoot -Plan $current.Solution
            if (!$checked.Verified) { throw 'Solution verification failed.' }
        }
    }
}
$tx = Invoke-CompositionWrite -Root $Root -Files $proposed -MaxBytes $MaxBytes -Validate $verify -WhatIf:($Action -ne 'prepare')
[pscustomobject]@{
    State=$tx.State; OperationId=$tx.OperationId; PlanId=$approval; Mode=$Mode
    Workspace=$review.Workspace; Revision=$Revision; Members=$review.Sources; Drift=$review.Drift
    Packages=$review.Packages; Order=$review.Order; Tools=$review.Solution.Tools
    SdkProperties=$review.Solution.SdkProperties; Changed=$tx.Changed
    Solution=Join-Path $review.Solution.OutputRoot $review.Solution.Solution
    Filter=Join-Path $review.Solution.OutputRoot $review.Solution.Filter
    Projects=$review.Solution.ProjectCount; Filtered=$review.Solution.FilterCount
    References=$review.Solution.ReferenceCount; Files=$proposed.Count
    Bytes=($proposed | ForEach-Object { $_.Bytes.Length } | Measure-Object -Sum).Sum
}
