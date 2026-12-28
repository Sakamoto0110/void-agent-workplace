#Requires -Version 7.0
<#
.SYNOPSIS
Preview the documentation set for one existing project or workspace root.
.DESCRIPTION
Run again with -Apply to create only missing files. Use -ConfigPath to opt
into a separate checkdocs configuration. Existing documents without an
adoption marker stay outside tracking. Review existing marked records for
compatibility before opting in. No repository or installation is initialized.
.PARAMETER Paths
Override a kind with a root-relative Markdown path. Keys are readme, roadmap,
todo, findings, issues, requirements, validations and changelog. Use history
with -IncludeHistory. Repeat all options when applying a reviewed layout.
.PARAMETER IncludeHistory
Add the companion technical history for internal changelog entries.
.PARAMETER ConfigPath
Root-relative JSON destination. An existing different configuration blocks
creation. Choose a fresh path and reconcile existing selections separately.
.EXAMPLE
./scripts/documentation-pack.ps1 -RepositoryPath . -Paths @{ findings = 'notes/Observations.md' }
.EXAMPLE
./scripts/documentation-pack.ps1 -RepositoryPath . -Scope workspace -IncludeHistory -ConfigPath docs/checkdocs.json -Apply
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepositoryPath,
    [ValidateSet('project','workspace')][string]$Scope = 'project',
    [hashtable]$Paths = @{},
    [switch]$IncludeHistory,
    [string]$ConfigPath,
    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../src/VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
Import-Module (Join-Path $PSScriptRoot '../src/VoidAgent.Documentation/VoidAgent.Documentation.psm1')

$root = [IO.Path]::TrimEndingDirectorySeparator($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($RepositoryPath))
if ($root -eq [IO.Path]::GetPathRoot($root)) { throw 'Choose a project or workspace directory.' }
$templates = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../templates/documentation'))
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$names = [ordered]@{
    readme = 'README.md'
    roadmap = 'ROADMAP.md'
    todo = 'TODO.md'
    findings = 'FINDINGS.md'
    issues = 'ISSUES.md'
    requirements = 'VALIDATION_REQUIREMENTS.md'
    validations = 'VALIDATIONS.md'
    changelog = 'CHANGELOG.md'
}
if ($IncludeHistory) { $names.history = 'HISTORY.md' }
foreach ($key in $Paths.Keys) {
    if (!$names.Contains($key) -or $Paths[$key] -isnot [string]) { throw "Unknown document kind or invalid path for '$key'." }
}

function Assert-PackRoot([IO.DirectoryInfo]$Directory) {
    if ($Directory.Parent) { Assert-PackRoot $Directory.Parent }
    $attr = [IO.File]::GetAttributes($Directory.FullName)
    if ($Directory.Name -eq '.git' -or $attr -band [IO.FileAttributes]::ReparsePoint -or
        !($attr -band [IO.FileAttributes]::Directory)) {
        throw "Unsafe root or linked ancestor: $Directory"
    }
}

# Inspect each existing component before descending. Preserve its real spelling
# and reject ambiguous names even on case-sensitive volumes.
$scan = [IO.EnumerationOptions]@{
    MatchCasing = [IO.MatchCasing]::CaseInsensitive
    MatchType = [IO.MatchType]::Simple
    AttributesToSkip = 0
    IgnoreInaccessible = $false
}
function Resolve-PackFile([string]$Relative, [string]$Extension = '.md') {
    $Relative = $Relative.Replace('\','/')
    if (!$Relative.EndsWith($Extension, [StringComparison]::OrdinalIgnoreCase) -or
        !(Test-VoidAgentRelativePath $Relative) -or $Relative -match '[:<>"|\p{Cc}]') {
        throw "Unsafe documentation path: $Relative"
    }
    $cursor = $root
    $exists = $true
    $parts = $Relative.Split('/')
    for ($i = 0; $i -lt $parts.Length; $i++) {
        $name = $parts[$i]
        if (!$name -or $name -match '[. ]$|^(con|prn|aux|nul|com[1-9¹²³]|lpt[1-9¹²³])(\.|$)' -or
            $name -in '.git','.local','.claude','.codex','node_modules','bin','obj','worktrees') {
            throw "Unsafe documentation path: $Relative"
        }
        if ($exists) {
            $hits = [IO.Directory]::GetFileSystemEntries($cursor, $name, $scan)
            if ($hits.Length -gt 1) { throw "Ambiguous casing for $Relative." }
            $exists = $hits.Length -eq 1
            # Windows can resolve a short name that wasn't in the listing.
            if (!$exists -and $IsWindows) {
                $candidate = [IO.Path]::Combine($cursor, $name)
                if ([IO.File]::Exists($candidate) -or [IO.Directory]::Exists($candidate)) {
                    throw "Unsafe path alias: $Relative"
                }
            }
        }
        if (!$exists) {
            $cursor = [IO.Path]::Combine($cursor, $name)
            continue
        }
        $cursor = $hits[0]
        $attr = [IO.File]::GetAttributes($cursor)
        if ($attr -band ([IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Device)) {
            throw "Unsafe link or device: $cursor"
        }
        if ($i -lt $parts.Length - 1) {
            if (!($attr -band [IO.FileAttributes]::Directory)) { throw "Expected a directory: $cursor" }
            if ([IO.Directory]::GetFileSystemEntries($cursor, '.git', $scan).Length) {
                throw "Document would enter a nested repository: $Relative"
            }
        } elseif (($attr -band [IO.FileAttributes]::Directory) -or (Get-Item -LiteralPath $cursor -Force).LinkType) {
            throw "Expected a regular, unlinked file: $cursor"
        }
    }
    [pscustomobject]@{
        Path = [IO.Path]::GetRelativePath($root, $cursor).Replace('\','/')
        FullName = $cursor
        Exists = $exists
    }
}

function Select-PackFile([string]$Kind) {
    $name = $names[$Kind]
    $top = Resolve-PackFile $name
    $docs = Resolve-PackFile "docs/$name"
    $existing = @($top, $docs | Where-Object Exists)
    if ($Paths.ContainsKey($Kind)) {
        $choice = Resolve-PackFile $Paths[$Kind]
        if ($existing.Count -and !$choice.Exists) {
            throw "An existing $Kind document would be duplicated. Map its existing path."
        }
        return $choice
    }
    if ($existing.Count -gt 1) { throw "Ambiguous $Kind documents. Choose the authoritative path with -Paths." }
    if ($existing.Count) { return $existing[0] }
    if ($Kind -eq 'readme') { return $top }
    return $docs
}

function New-PackRow([string]$Kind, $File, [string]$Tracking) {
    # Two names for the same planned directory would make the second write
    # disagree with its preview once the first write creates that directory.
    $parent = [IO.Path]::GetDirectoryName($File.Path)
    while ($parent) {
        if ($directories.ContainsKey($parent) -and $directories[$parent] -cne $parent) {
            throw "Conflicting directory casing: $parent and $($directories[$parent])"
        }
        $directories[$parent] = $parent
        $parent = [IO.Path]::GetDirectoryName($parent)
    }
    foreach ($row in $plan) {
        if ($row.Path -eq $File.Path -or $row.Path.StartsWith($File.Path + '/', [StringComparison]::OrdinalIgnoreCase) -or
            $File.Path.StartsWith($row.Path + '/', [StringComparison]::OrdinalIgnoreCase)) {
            throw "Conflicting documentation paths: $($row.Path) and $($File.Path)"
        }
    }
    $plan.Add([pscustomobject]@{
        Kind = $Kind
        Path = $File.Path
        Action = if ($File.Exists) { 'preserve' } else { 'create' }
        Tracking = $Tracking
    })
}

Assert-PackRoot $root
$plan = [Collections.Generic.List[object]]::new()
$files = @{}
$directories = @{}
foreach ($kind in $names.Keys) {
    $file = Select-PackFile $kind
    $files[$kind] = $file
    $tracking = 'selected'
    if ($kind -eq 'readme') { $tracking = 'guide' }
    elseif ($file.Exists) {
        $text = Remove-VoidAgentMarkdownFences ([IO.File]::ReadAllText($file.FullName))
        $markers = [regex]::Matches($text, '(?m)^<!-- vaw-tracking:1 -->\s*$')
        if ($markers.Count -gt 1) { throw "Multiple tracking markers in $($file.Path)." }
        if (!$markers.Count) { $tracking = 'legacy' }
    }
    New-PackRow $kind $file $tracking
}

# Resolve links against the reviewed layout, including links inside examples.
$content = @{}
Assert-PackRoot $templates
foreach ($row in $plan) {
    if ($row.Action -eq 'preserve') { continue }
    $source = Join-Path $templates $names[$row.Kind]
    if ((Get-Item -LiteralPath $source -Force).LinkType -or
        [IO.File]::GetAttributes($source) -band [IO.FileAttributes]::ReparsePoint) {
        throw "Expected an unlinked template: $source"
    }
    $text = [IO.File]::ReadAllText($source, $utf8)
    if ($Scope -eq 'workspace') {
        $text = $text.Replace('**Scope:** project','**Scope:** workspace')
        $text = $text.Replace('# Project guide','# Workspace guide')
    }
    $from = [IO.Path]::GetDirectoryName($files[$row.Kind].FullName)
    $content[$row.Kind] = [regex]::Replace($text, '(?<=\]\()[A-Z_]+\.md(?=[#)])', {
        param($match)
        foreach ($target in $names.Keys) {
            if ($names[$target] -ceq $match.Value) {
                $relative = [IO.Path]::GetRelativePath($from, $files[$target].FullName).Replace('\','/')
                return ($relative.Split('/') | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/'
            }
        }
        return $match.Value
    })
}
if ($PSBoundParameters.ContainsKey('ConfigPath')) {
    $file = Resolve-PackFile $ConfigPath '.json'
    $documents = @(foreach ($row in $plan) {
        if ($row.Tracking -eq 'selected') { [ordered]@{ path = $row.Path; kind = $row.Kind } }
    })
    if (!$documents.Count) { throw 'No marked tracking documents. Review adoption before requesting a configuration.' }
    $config = [ordered]@{ tracking = [ordered]@{ version = 1; foundation = $true; documents = $documents } }
    $content.config = ($config | ConvertTo-Json -Depth 6) + [Environment]::NewLine
    if ($file.Exists -and [IO.File]::ReadAllText($file.FullName, $utf8) -cne $content.config) {
        throw "Existing configuration differs. Choose another -ConfigPath to preserve $($file.Path)."
    }
    New-PackRow 'config' $file 'configuration'
}

# Finish all layout checks and template reads before creating any directory.
# Never truncate an existing file, including one created after preflight.
if ($Apply) {
    foreach ($row in $plan) {
        if ($row.Action -ne 'create') { continue }
        Assert-PackRoot $root
        $extension = [IO.Path]::GetExtension($row.Path)
        $file = Resolve-PackFile $row.Path $extension
        if ($file.Exists -or $file.Path -cne $row.Path) { throw "Destination changed: $($row.Path)" }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file.FullName))
        $file = Resolve-PackFile $row.Path $extension
        if ($file.Exists -or $file.Path -cne $row.Path) { throw "Destination changed: $($row.Path)" }
        $bytes = $utf8.GetBytes($content[$row.Kind])
        $stream = [IO.File]::Open($file.FullName, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
        $row.Action = 'created'
    }
}
$plan
