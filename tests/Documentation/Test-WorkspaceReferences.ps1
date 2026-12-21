#Requires -Version 7.2
# Read only a prepared review. Links are coordinates, never additional read permissions.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Sandbox, [switch]$CheckNative)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$base = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../.local/t18-replay'))
if (![IO.Path]::IsPathFullyQualified($Sandbox)) { throw 'Expected an absolute review directory.' }
$root = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Sandbox))
if ([IO.Path]::GetDirectoryName($root) -ne $base) { throw 'Expected a workspace review in .local/t18-replay.' }
Import-Module (Join-Path $PSScriptRoot '../../src/VoidAgent.Documentation/VoidAgent.Documentation.psm1')

function Read-ReviewText([string]$Name) {
    $path = [IO.Path]::GetFullPath($Name, $root)
    if (!$path.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal) -or
        $Name -match '(^|/)\.{1,2}(/|$)|[:\\]') { throw 'Invalid review path.' }
    for ($cursor = $path; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        if ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked review path.' }
    }
    [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false,$true))
}

$review = Read-ReviewText 'review.json' | ConvertFrom-Json -AsHashtable
$registry = Read-ReviewText '.governance/workplaces/void-workplace/docs/governance/registry.json' | ConvertFrom-Json -AsHashtable
$folders = @{}
$tracked = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$anchors = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$texts = @{}
foreach ($scope in $review.scopes) {
    $folder = $scope.folder
    if ($folder -notmatch '^[\w.-]+$' -or $folder -in '.','..','.git','.local' -or $folder -in $folders.Values) { throw 'Invalid scope directory.' }
    $folders.Add($scope.id, $folder)
    foreach ($path in $scope.tracked) {
        $name = "$folder/$path"
        while ($name -and $tracked.Add($name)) {
            $name = [IO.Path]::GetDirectoryName($name).Replace('\','/')
        }
    }
    foreach ($path in $scope.markdown) {
        $name = "$folder/$path"
        if ($path -notmatch '\.md$' -or $path -match '(^|/)(\.git|\.local)(/|$)' -or !$tracked.Contains($name)) {
            throw 'Expected a tracked Markdown source.'
        }
        $text = Read-ReviewText $name
        $texts.Add($name, (Remove-VoidAgentMarkdownFences $text))
        $anchors.Add($name, [Collections.Generic.HashSet[string]]::new(
            [string[]]@(Get-VoidAgentMarkdownAnchors $text), [StringComparer]::Ordinal))
    }
}

function Get-Problem([string]$Path, [string]$Anchor) {
    if ($Path.Split('/')[0] -cnotin $folders.Values -or $Path -match '(^|/)(\.git|\.local)(/|$)') { return 'outside' }
    if (!$tracked.Contains($Path)) { return 'missing path' }
    if ($Anchor -and $Path -match '\.md$') {
        if (!$anchors.ContainsKey($Path)) { return 'unverified' }
        if (!$anchors[$Path].Contains($Anchor)) { return 'missing anchor' }
    }
}

function Get-Coordinate($Entry) {
    $name = "$($folders[$Entry.scope])/$($Entry.path)"
    if ($Entry['anchor']) { $name += '#' + $Entry.anchor }
    return $name
}

$canonical = @{}
foreach ($entry in $registry.identities) { $canonical.Add($entry.key, (Get-Coordinate $entry)) }
$aliases = @{}
foreach ($alias in $registry.aliases) {
    $aliases.Add((Get-Coordinate $alias), [ordered]@{key=$alias.key; target=$alias.target; status='unverified'})
}
$coordinates = @($registry.identities) + @($registry.aliases) + @($registry.locationAliases) + @($registry.projections)
$registryIssues = @(foreach ($item in $coordinates) {
    $source = Get-Coordinate $item
    $reason = Get-Problem "$($folders[$item.scope])/$($item.path)" $item['anchor']
    if ($item['target'] -and !$canonical.ContainsKey($item.target)) { $reason = 'missing canonical key' }
    if ($reason) { @{source=$source; target=$item['target'] ?? $item['key'] ?? $source; reason=$reason} }
})

# Mirror the native checker's inline and reference-style link grammar.
$targets = '\]\((?:<([^>\r\n]+)>|([^\s)>]+))(?:\s+"[^"]*")?\)|(?m)^\s*\[[^\]]+\]:\s*(?:<([^>\r\n]+)>|([^\s>]+))'
$results = foreach ($scope in $review.scopes) {
    $omissions = [Collections.Generic.List[string]]::new()
    $counts = [ordered]@{id=$scope.id; files=$scope.markdown.Count; links=0; verified=0; trackedOnly=0; missing=0; unverified=0; outside=0}
    $counts.issues = @(foreach ($path in $scope.markdown) {
        $source = "$($scope.folder)/$path"
        $dir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($source, $root))
        $body = [regex]::Replace($texts[$source], '`[^`\r\n]*`', '')
        $alias = $aliases[$source]
        foreach ($match in [regex]::Matches($body, $targets)) {
            foreach ($n in 1..4) {
                if ($match.Groups[$n].Success) { $link = $match.Groups[$n].Value; break }
            }
            if ($link -match '^[a-zA-Z][a-zA-Z0-9+.-]*:') { continue }
            $counts.links++
            $pieces = $link.Split('#',2)
            $relative = [Uri]::UnescapeDataString($pieces[0].Split('?')[0])
            $anchor = if ($pieces.Count -gt 1) { [Uri]::UnescapeDataString($pieces[1]) } else { '' }
            $dest = $source
            if ($relative) {
                $dest = if ([IO.Path]::IsPathRooted($relative)) { '[outside]' } else {
                    [IO.Path]::GetRelativePath($root, [IO.Path]::GetFullPath($relative, $dir)).Replace('\','/').TrimEnd('/')
                }
            }
            $reason = Get-Problem $dest $anchor
            $target = if ($anchor) { "$dest#$anchor" } else { $dest }
            if ($reason) {
                $counts[($reason.Split(' ')[0])]++
                @{source=$source; target=$target; reason=$reason}
            } else {
                $counts.verified++
                # A tracked name can establish the route even when its body was deliberately omitted.
                if (!(Test-Path -LiteralPath (Join-Path $root $dest))) {
                    $counts.trackedOnly++
                    $omissions.Add("${path}: ${link}: missing link")
                }
                if ($alias -and $canonical[$alias.target] -ceq $target) { $alias.status = 'linked' }
            }
        }
        if ($alias) {
            $header = [regex]::Split($body, '(?m)^## ')[0]
            $id = [regex]::Match($header, '(?m)^\*\*Canonical scope:\*\*[ \t]*([^\r\n]+)').Groups[1].Value.Trim()
            $canonicalPath = [regex]::Match($header, '(?m)^\*\*Canonical:\*\*[ \t]*([^\r\n]+)').Groups[1].Value.Trim()
            if ($id -and $canonicalPath) {
                $alias.status = if ("$($folders[$id])/$canonicalPath" -ceq $canonical[$alias.target]) { 'canonical' } else { 'mismatch' }
            }
        }
    })
    if ($CheckNative) {
        $directory = Join-Path $root $scope.folder
        $config = if ($scope.folder -eq '.governance') {
            'workplaces/void-workplace/docs/governance/checkdocs.mapped.json'
        } else { 'scripts/checkdocs.workspace.json' }
        # The isolated directory has no tracked files of its own. Supply the
        # reviewed paths explicitly and reconcile each missing file by name.
        $log = @(& "$PSScriptRoot/../../scripts/checkdocs.ps1" -RepositoryPath $directory -ConfigPath (Join-Path $directory $config) -AdditionalPath $scope.markdown)
        if ($log[-1] -notlike "$($counts.files) documents checked, $($omissions.Count) problem(s).*" -or
            ($log.Count -ne 1 + $omissions.Count) -or
            ($omissions.Count -and (Compare-Object -CaseSensitive $omissions $log[0..($log.Count - 2)]))) {
            throw "Unreconciled checker output for $($scope.id): $($log[-1])"
        }
        $counts.reconciled = $omissions.Count
    }
    [pscustomobject]$counts
}
[pscustomobject]@{
    scopes=@($results)
    registry=@{
        coordinates=$coordinates.Count; verified=$coordinates.Count - $registryIssues.Count
        issues=$registryIssues; aliases=@($aliases.Values | Sort-Object { $_.key })
    }
}
