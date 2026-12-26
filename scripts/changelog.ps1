#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position=0)]
    [ValidateSet('history','draft','review','published')][string]$Action,
    [string]$Repository,
    [string]$From,
    [string]$To = 'HEAD',
    [string]$Manifest,
    [string]$Copy,
    [string]$Build,
    [hashtable]$Repositories,
    [ValidateSet('Public','Evidence','Internal')][string]$View = 'Public',
    [string]$CheckPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot 'runtime'
if (Test-Path -LiteralPath $root -PathType Container) {
    $package = Get-Content -LiteralPath (Join-Path $PSScriptRoot '../../void-package.json') -Raw | ConvertFrom-Json
    if (@($package.capabilities | Where-Object { $_.id -ceq 'changelog' -and $_.version -ceq '1' }).Count -ne 1) {
        throw 'The installed profile does not select changelog/1.'
    }
} else {
    $root = Split-Path $PSScriptRoot -Parent
}
Import-Module (Join-Path $root 'src/VoidAgent.Changelog/VoidAgent.Changelog.psm1') -Force

$history = $Action -eq 'history'
$allowed = if ($history) { 'Repository','From','To' } else { 'Manifest','Copy','Repositories','View','CheckPath','Build' }
foreach ($key in $PSBoundParameters.Keys) {
    if ($key -in 'Repository','From','To','Manifest','Copy','Repositories','View','CheckPath','Build' -and $key -notin $allowed) {
        throw "Parameter -$key does not apply to $Action."
    }
}
if ($history) {
    if (!$Repository) { throw 'Specify -Repository for a private Git inventory.' }
    Get-VawChangelogHistory -Repository $Repository -From $From -To $To | ConvertTo-Json -Depth 8 -Compress
    return
}
if (!$Manifest -or !$Copy) { throw 'Specify both -Manifest and -Copy.' }
if (($Action -eq 'draft') -ne [bool]$Build) { throw 'Provide -Build only for a draft, where it is required.' }
if ($Action -eq 'review' -and ($CheckPath -or $PSBoundParameters.ContainsKey('View'))) {
    throw 'Review returns a single private review record. Use draft or published for public output.'
}
if ($PSBoundParameters.ContainsKey('CheckPath') -and (!$CheckPath -or $View -ne 'Public')) {
    throw 'CheckPath compares a public file only.'
}
if ($PSBoundParameters.ContainsKey('Repositories') -and !$Repositories.Count) { throw 'Provide all repository roots.' }
$options = @{
    Action = $Action; Manifest = $Manifest; Copy = $Copy; Build = $Build
    Repositories = $Repositories
}
if ($Action -ne 'review') { $options.View = $View }
$outputText = Get-VawChangelog @options
if ($CheckPath) {
    $file = Get-Item -LiteralPath $CheckPath -Force
    if ($file -isnot [IO.FileInfo] -or
        ![Linq.Enumerable]::SequenceEqual([IO.File]::ReadAllBytes($file.FullName), [Text.Encoding]::UTF8.GetBytes($outputText))) {
        throw 'Public file differs from the reviewed rendering. Expect UTF-8 without BOM and LF endings.'
    }
    return '{"contractId":"void.changelog/1","status":"valid"}'
}
$outputText
