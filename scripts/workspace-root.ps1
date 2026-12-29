#Requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('inspect','stage','apply','verify','recover','audit')][string]$Action,
    [Parameter(Mandatory)][string]$Root,
    [ValidatePattern('^[a-f0-9]{40}$')][string]$SourceRevision,
    [string]$OperationId,
    [ValidatePattern('^[a-f0-9]{64}$')][string]$PlanId
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runtime=Split-Path $PSScriptRoot
. (Join-Path $runtime 'src/VoidAgent.Filesystem/Storage.ps1')
foreach ($part in 'Transaction','Definition','Authority','FreshSources','Requirements') {
    . (Join-Path $runtime "src/VoidAgent.Composition/$part.ps1")
}
foreach ($part in 'Solutions','Bootstrap','RootHistory','RootMigration') {
    . (Join-Path $PSScriptRoot "composition/$part.ps1")
}
$script:rootPaths=@('.gitignore','.gitattributes','workplace.json','composition.json','recipes','README.md','Bootstrap.ps1','.git')
if (!$IsWindows -or ![IO.Path]::IsPathFullyQualified($Root)) { throw 'Use an absolute Windows workspace path.' }
$Root=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Root))
if ($Action -in 'inspect','audit') {
    $info=if ($Action -eq 'inspect') { Get-RootHistory "$Root.Composition" -Source } else { Get-RootHistory $Root -Audit }
    return [pscustomobject]@{State=$Action; Head=$info.Head; Refs=$info.Refs; Commits=$info.Commits
        Files=$info.Definition.Files; Membership=$info.Definition.Workplace.id}
}
if ($Action -eq 'stage') {
    if (!$SourceRevision) { throw 'Specify the exact original composition revision.' }
    $OperationId=[guid]::NewGuid().ToString('D')
} elseif (!$PlanId -or !$OperationId) { throw 'Supply the reviewed operation and plan IDs.' }
$session=Open-RootMigration $Root $OperationId -Create:($Action -eq 'stage')
try {
    if ($Action -eq 'stage') {
        $null=Get-CompositionDirectory $session $session.Source -Required
        $original=Get-RootHistory $session.Source -Source
        if ($original.Head -cne $SourceRevision) { throw 'Different composition tip.' }
        $plan=New-RootCandidate $session $original $runtime
        $PlanId=Get-RootObjectDigest $plan
        $state='staged'
    } else {
        $plan=Read-RootRecord (Join-Path $session.Run 'plan.json')
        if ((Get-RootObjectDigest $plan) -cne $PlanId) { throw 'Wrong plan ID.' }
        $state=Invoke-RootSwitch $session $plan $Action $runtime
    }
    [pscustomobject]@{
        State=$state; Root=$session.Root; OperationId=$session.OperationId; PlanId=$PlanId
        Original=$plan.Before.Head; Successor=$plan.Next; Members=@($plan.Before.Checkouts.Keys)
        Paths=@($plan.Entries.Keys); Recovery=$session.Run; SourcePreserved=$true
    }
} finally { Close-CompositionSession $session }
