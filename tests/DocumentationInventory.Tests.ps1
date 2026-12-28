#Requires -Version 7.3
<#
.SYNOPSIS
Compare tracked VAW document names with the approved search manifest.
.DESCRIPTION
Reads Git paths and the manifest only. An undeclared path requires a scope
decision. This check never reads an undeclared document or enrolls it.
#>
[CmdletBinding()]
param([string]$RepositoryPath = (Join-Path $PSScriptRoot '..'))
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path -LiteralPath $RepositoryPath).Path
$manifest = Get-Content -LiteralPath (Join-Path $root 'docs/search-scope.json') -Raw |
    ConvertFrom-Json -AsHashtable
if ($manifest.scope -cne 'vaw' -or $manifest.repository -cne 'VAW' -or $manifest.default -cne 'exclude') {
    throw 'Expected the VAW manifest with default exclusion.'
}

# Compare exact repository-relative names, including casing on Windows.
$tracked = @(git --no-optional-locks -C $root -c core.quotepath=false ls-files -- docs contracts schemas)
if ($LASTEXITCODE -or !$tracked.Count) { throw 'Cannot inspect the tracked VAW document roots.' }
$control = 'contracts/storage/layout.json','docs/checkdocs.json','docs/search-scope.json'
$content = @($manifest.sources | Where-Object kind -CNE 'pointer')
$pointers = @($manifest.sources | Where-Object kind -CEQ 'pointer')
$gaps = [Collections.Generic.List[string]]::new()
$ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($entry in $manifest.sources) {
    if (!$ids.Add($entry.id) -or !$paths.Add($entry.path)) { throw 'Duplicate source identity or path.' }
}
foreach ($path in $tracked) {
    if ($path -cin $control) {
        if ($path -cin $content.path) { $gaps.Add("Control file enrolled as content: $path") }
        continue
    }
    if ($path -cnotin $manifest.sources.path) { $gaps.Add("Review undeclared path: $path") }
}
foreach ($entry in $content) {
    if ($entry.path -cnotin $tracked) { $gaps.Add("Missing tracked source: $($entry.path)") }
    if ($entry.path.StartsWith('contracts/', [StringComparison]::Ordinal) -and $entry.kind -cne 'contract') {
        $gaps.Add("Expected contract source: $($entry.path)")
    }
}
if ($gaps.Count) { throw ($gaps -join [Environment]::NewLine) }
Write-Output "PASS VAW inventory: $($tracked.Count) tracked paths, $($content.Count) texts, $($pointers.Count) references."
