Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '../VoidAgent.Filesystem/VoidAgent.Filesystem.psm1')
. (Join-Path $PSScriptRoot 'Markdown.ps1')

function Test-VoidAgentDocumentationTracking {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepositoryPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Configuration
    )
    $ErrorActionPreference = 'Stop'
    $root = [IO.Path]::GetFullPath($RepositoryPath).TrimEnd('/', '\')
    $prefix = $root + [IO.Path]::DirectorySeparatorChar
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $pathComparer = if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }
    $errors = [Collections.Generic.List[string]]::new()
    $entries = [Collections.Generic.List[object]]::new()
    $identities = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $targets = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $documents = [Collections.Generic.HashSet[string]]::new($pathComparer)
    $reports = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $histories = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $changelogs = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $parents = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $children = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $corrections = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $legacyTargets = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $documentKinds = [Collections.Generic.Dictionary[string,string]]::new($pathComparer)
    $required = @{
        roadmap = @('Work ID', 'Parent', 'Status', 'Acceptance', 'Child report')
        todo = @('Work ID', 'Parent', 'Status', 'Acceptance', 'Child report')
        tasklist = @('Work ID', 'Parent', 'Status', 'Acceptance')
        findings = @('Record ID', 'Scope', 'Status', 'Observation', 'Evidence', 'Disposition')
        issues = @('Record ID', 'Scope', 'Status', 'Problem', 'Evidence', 'Finding', 'Resolution')
        changelog = @('Record ID', 'Scope', 'Change ID', 'Date', 'Work', 'Summary', 'History')
        history = @('Record ID', 'Scope', 'Entry kind', 'Date', 'Work', 'Summary', 'Reason', 'Evidence', 'Limitations')
    }
    function Report($entry, [string]$message) { $errors.Add("$($entry.Path)#$($entry.Anchor): $message") }
    function Field($entry, [string]$name) { return [string]$entry.Fields[$name] }
    function Need($entry, [string[]]$names) {
        foreach ($name in $names) {
            if ([string]::IsNullOrWhiteSpace((Field $entry $name))) { Report $entry "missing $name" }
        }
    }
    function Is-Identifier([string]$value) { return $value -cmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$' }
    function Target-Key([string]$file, [string]$anchor) {
        $normalized = if ($IsWindows) { $file.ToUpperInvariant() } else { $file }
        return $normalized + '#' + $anchor
    }
    function Resolve-Entry($entry, [string]$name, [switch]$AllowLegacy) {
        $value = Field $entry $name
        if ($value -notmatch '^\[[^\]]+\]\(([^)]+)\)$') { Report $entry "$name must be one local entry link"; return $null }
        $link = $Matches[1]
        if ($link -match '^[A-Za-z][A-Za-z0-9+.-]*:' -or $link.StartsWith('/')) {
            Report $entry "$name must stay in the selected scope"; return $null
        }
        $parts = $link.Split('#', 2)
        if ($parts.Count -ne 2 -or -not $parts[1]) { Report $entry "$name must name an entry anchor"; return $null }
        try {
            $file = if ($parts[0]) {
                [IO.Path]::GetFullPath((Join-Path (Split-Path $entry.FullPath) ([Uri]::UnescapeDataString($parts[0]))))
            } else { $entry.FullPath }
            if (-not $file.StartsWith($prefix, $comparison)) { throw 'outside repository' }
            $key = Target-Key $file ([Uri]::UnescapeDataString($parts[1]))
        } catch { Report $entry "$name has an unsafe target"; return $null }
        if ($AllowLegacy -and $legacyTargets.ContainsKey($key)) { return $legacyTargets[$key] }
        if (-not $targets.ContainsKey($key)) { Report $entry "$name target is not a selected tracking entry"; return $null }
        return $targets[$key]
    }
    if (-not $Configuration.Contains('version') -or $Configuration.version -ne 1 -or
        -not $Configuration.Contains('documents') -or $Configuration.documents -isnot [array]) {
        return [pscustomobject]@{ Valid = $false; Errors = @('tracking requires version 1 and a documents array.'); DocumentCount = 0; EntryCount = 0 }
    }
    foreach ($selection in $Configuration.documents) {
        try {
            if ($selection -isnot [Collections.IDictionary] -or -not $selection.Contains('kind') -or
                -not $selection.Contains('path') -or -not $required.ContainsKey([string]$selection.kind)) {
                throw 'Each tracking document needs a supported kind and relative path.'
            }
            $path = [string]$selection.path
            $kind = [string]$selection.kind
            $full = Resolve-VoidAgentContainedPath -Root $root -RelativePath $path
            if (-not $documents.Add($full)) { throw "Duplicate tracking document: $path" }
            $documentKinds[$full] = $kind
            $item = Get-Item -LiteralPath $full -Force
            if ($item.PSIsContainer) { throw "Tracking document is not a file: $path" }
            while ($null -ne $item) {
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Tracking document traverses a reparse point: $path" }
                $item = if ($item -is [IO.FileInfo]) { $item.Directory } else { $item.Parent }
            }
            $text = [IO.File]::ReadAllText($full, [Text.UTF8Encoding]::new($false, $true))
            # Fenced examples must not create entries or adoption markers.
            $text = Remove-VoidAgentMarkdownFences $text
            $markers = [regex]::Matches($text, '(?m)^<!-- vaw-tracking:1 -->\s*$')
            if ($markers.Count -ne 1) { throw "Tracking document needs exactly one adoption marker: $path" }
            $contentStart = $markers[0].Index + $markers[0].Length
            # Derive real Markdown anchors from the whole document, including legacy
            # headings. Otherwise a new heading could silently link to old content.
            $headingAnchors = @{}
            $headingCounts = @{}
            foreach ($heading in [regex]::Matches($text, '(?m)^#{1,6}\s+(.+?)\s*#*\s*$')) {
                $label = [regex]::Replace($heading.Groups[1].Value, '\[([^\]]+)\]\([^)]+\)', '$1')
                $slug = [regex]::Replace($label.ToLowerInvariant(), '[^\w\- ]', '').Replace(' ', '-')
                if ($headingCounts.ContainsKey($slug)) { $headingCounts[$slug]++; $slug += '-' + $headingCounts[$slug] }
                else { $headingCounts[$slug] = 0 }
                $headingAnchors[$heading.Index - $contentStart] = $slug
            }
            $text = $text.Substring($contentStart)
            $heads = [regex]::Matches($text, '(?m)^## ([^\r\n]+)\r?$')
            foreach ($index in 0..($heads.Count - 1)) {
                if ($heads.Count -eq 0) { break }
                $head = $heads[$index]
                $end = if ($index + 1 -lt $heads.Count) { $heads[$index + 1].Index } else { $text.Length }
                $body = $text.Substring($head.Index, $end - $head.Index)
                $anchor = $headingAnchors[$head.Index]
                $fields = @{}
                $entry = [pscustomobject]@{ Id = ''; Kind = $kind; Path = $path; FullPath = $full; Anchor = $anchor; Fields = $fields; Date = $null; Work = $null }
                foreach ($field in [regex]::Matches($body, '(?m)^\*\*([^*\r\n]+):\*\*[ \t]*([^\r\n]*)')) {
                    $name = $field.Groups[1].Value
                    if ($fields.ContainsKey($name)) { Report $entry "duplicate field $name" }
                    $fields[$name] = $field.Groups[2].Value.Trim()
                }
                Need $entry $required[$kind]
                $idName = if ($kind -in @('roadmap', 'todo', 'tasklist')) { 'Work ID' } else { 'Record ID' }
                $entry.Id = Field $entry $idName
                if (-not (Is-Identifier $entry.Id)) { Report $entry "invalid $idName"; continue }
                if ($identities.ContainsKey($entry.Id)) { Report $entry "duplicate identity $($entry.Id)"; continue }
                $identities.Add($entry.Id, $entry)
                $key = Target-Key $full $anchor
                if ($targets.ContainsKey($key)) { Report $entry 'duplicate entry anchor'; continue }
                $targets.Add($key, $entry)
                $entries.Add($entry)
            }
        } catch { $errors.Add($_.Exception.Message) }
    }
    # Legacy targets are explicit, read-only leaves. Their old schemas are not reinterpreted.
    if ($Configuration.Contains('legacyRecords')) {
        if ($Configuration.legacyRecords -isnot [array]) { $errors.Add('legacyRecords must be an array.') }
        else {
            foreach ($legacy in $Configuration.legacyRecords) {
                try {
                    if ($legacy -isnot [Collections.IDictionary] -or -not $legacy.Contains('path') -or
                        -not $legacy.Contains('anchor') -or -not $legacy.Contains('kind') -or
                        $legacy.kind -cnotin @('findings','issues','changelog','history') -or -not $legacy.anchor) {
                        throw 'Legacy records require path, anchor and a record kind.'
                    }
                    $full = Resolve-VoidAgentContainedPath -Root $root -RelativePath $legacy.path
                    $item = Get-Item -LiteralPath $full -Force
                    if ($item.PSIsContainer) { throw 'Legacy record must be a file.' }
                    while ($null -ne $item) {
                        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Legacy record traverses a reparse point.' }
                        $item = if ($item -is [IO.FileInfo]) { $item.Directory } else { $item.Parent }
                    }
                    $key = Target-Key $full $legacy.anchor
                    if ($targets.ContainsKey($key) -or $legacyTargets.ContainsKey($key)) { throw 'Duplicate or modern legacy record target.' }
                    if ($documentKinds.ContainsKey($full) -and $documentKinds[$full] -cne $legacy.kind) { throw 'Legacy record kind disagrees with its document.' }
                    $text = [IO.File]::ReadAllText($full, [Text.UTF8Encoding]::new($false, $true))
                    if ($legacy.anchor -cnotin @(Get-VoidAgentMarkdownAnchors $text)) { throw 'Legacy record anchor is missing.' }
                    $legacyTargets.Add($key, [pscustomobject]@{ Id = $key; Kind = $legacy.kind })
                } catch { $errors.Add($_.Exception.Message) }
            }
        }
    }
    $scopes = @($entries | Where-Object Kind -NotIn @('roadmap', 'todo', 'tasklist') |
        ForEach-Object { Field $_ 'Scope' } | Sort-Object -Unique -CaseSensitive)
    if ($scopes.Count -gt 1) { $errors.Add('A tracking document set must describe one record scope.') }
    foreach ($entry in $entries) {
        if ($entry.Kind -in @('roadmap', 'todo', 'tasklist')) {
            $status = Field $entry 'Status'
            if ($status -cnotin @('planned', 'active', 'blocked', 'completed', 'cancelled')) { Report $entry 'invalid work status' }
            if ($status -ceq 'completed') { Need $entry @('Evidence') }
            if ((Field $entry 'Parent') -ceq 'none') {
                if ($entry.Kind -cne 'roadmap') { Report $entry 'only a roadmap root may have no parent' }
            } else {
                $parent = Resolve-Entry $entry 'Parent'
                if ($null -ne $parent) {
                    $expected = if ($entry.Kind -ceq 'tasklist') { 'todo' } else { 'roadmap' }
                    if ($parent.Kind -cne $expected) { Report $entry "parent must be $expected" }
                    $parents[$entry.Id] = $parent.Id
                    if (-not $children.ContainsKey($parent.Id)) { $children[$parent.Id] = [Collections.Generic.List[object]]::new() }
                    $children[$parent.Id].Add($entry)
                }
            }
            if ($entry.Kind -ceq 'tasklist' -and $entry.Fields.ContainsKey('Child report')) { Report $entry 'individual tasks must not carry child reports' }
            continue
        }
        if ($entry.Kind -ceq 'findings') {
            if ((Field $entry 'Status') -cnotin @('open', 'dismissed', 'promoted')) { Report $entry 'invalid finding status; a confirmed observation is not a confirmed issue' }
            if ((Field $entry 'Status') -ceq 'promoted') {
                $issue = Resolve-Entry $entry 'Issue'
                if ($null -ne $issue -and $issue.Kind -cne 'issues') { Report $entry 'Issue must target an issue entry' }
            }
        } elseif ($entry.Kind -ceq 'issues') {
            if ((Field $entry 'Status') -cnotin @('confirmed', 'in-progress', 'fixed', 'accepted-risk')) { Report $entry 'invalid issue status' }
            if ((Field $entry 'Evidence') -ceq 'none') { Report $entry 'confirmed problems require evidence' }
            if ((Field $entry 'Finding') -cne 'none') {
                $finding = Resolve-Entry $entry 'Finding'
                if ($null -ne $finding -and ($finding.Kind -cne 'findings' -or (Field $finding 'Status') -cne 'promoted')) {
                    Report $entry 'Finding must target a promoted finding'
                }
            }
        } else {
            $date = [DateTimeOffset]::MinValue
            $value = Field $entry 'Date'
            if (-not [DateTimeOffset]::TryParseExact($value, 'dd/MM/yyyy HH:mm zzz', [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$date) -or $date.ToString('dd/MM/yyyy HH:mm zzz') -cne $value) {
                Report $entry 'Date must be DD/MM/YYYY HH:mm +/-HH:mm'
            } else { $entry.Date = $date }
            $entry.Work = Resolve-Entry $entry 'Work'
            if ($null -ne $entry.Work -and $entry.Work.Kind -cnotin @('roadmap', 'todo', 'tasklist')) { Report $entry 'Work must target a work entry' }
            if ($entry.Kind -ceq 'history') {
                $entryKind = Field $entry 'Entry kind'
                if ($entryKind -ceq 'closure') {
                    Need $entry @('Change ID', 'Outcome', 'Planning baseline', 'Acceptance')
                    if ((Field $entry 'Outcome') -cne 'completed') { Report $entry 'closure Outcome must record completed' }
                    if ($null -ne $entry.Work -and $entry.Work.Kind -cne 'roadmap') { Report $entry 'closure Work must target a roadmap item' }
                    # Current reopening must not invalidate a preserved historical outcome.
                } elseif ($entryKind -ceq 'correction') {
                    if (-not (Field $entry 'Corrects') -and -not (Field $entry 'Retired report')) { Report $entry 'correction needs Corrects or Retired report' }
                    if (Field $entry 'Corrects') {
                        $corrected = Resolve-Entry $entry 'Corrects' -AllowLegacy
                        if ($null -ne $corrected) {
                            if ($corrected.Kind -cnotin @('findings','issues','changelog','history')) { Report $entry 'Corrects must target a record' }
                            elseif ($corrected.Id -ceq $entry.Id) { Report $entry 'Corrects cannot target itself' }
                            else { $corrections[$entry.Id] = $corrected.Id }
                        }
                    }
                    if ((Field $entry 'Retired report') -and -not (Is-Identifier (Field $entry 'Retired report'))) { Report $entry 'invalid retired report ID' }
                } else { Report $entry 'invalid history Entry kind' }
            }
            $changeId = Field $entry 'Change ID'
            if ($changeId) {
                if (-not (Is-Identifier $changeId)) { Report $entry 'invalid Change ID' }
                $index = if ($entry.Kind -ceq 'history') { $histories } else { $changelogs }
                if ($index.ContainsKey($changeId)) { Report $entry "duplicate change event $changeId in $($entry.Kind)" }
                else { $index.Add($changeId, $entry) }
            }
        }
    }
    foreach ($entry in @($entries | Where-Object Kind -In @('roadmap', 'todo', 'tasklist'))) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $cursor = $entry.Id
        while ($parents.ContainsKey($cursor)) {
            if (-not $seen.Add($cursor)) { Report $entry 'planning cycle'; break }
            $cursor = $parents[$cursor]
        }
        $owned = @(if ($children.ContainsKey($entry.Id)) { $children[$entry.Id] })
        if ($entry.Fields.ContainsKey('Breakdown')) {
            $breakdown = Field $entry 'Breakdown'
            if ($entry.Kind -cne 'todo') { Report $entry 'Breakdown belongs to a TODO entry' }
            elseif ($breakdown -notmatch '^\[[^\]]+\]\(([^)#]+)\)$') { Report $entry 'Breakdown must be one local tasklist document link' }
            else {
                try {
                    $link = [Uri]::UnescapeDataString($Matches[1])
                    if ($link -match '^[A-Za-z][A-Za-z0-9+.-]*:' -or [IO.Path]::IsPathRooted($link)) { throw 'nonlocal link' }
                    $target = [IO.Path]::GetFullPath((Join-Path (Split-Path $entry.FullPath) $link))
                    if (-not $documentKinds.ContainsKey($target) -or $documentKinds[$target] -cne 'tasklist') { throw 'target is not a selected tasklist' }
                    if (@($owned | Where-Object { $_.Kind -ceq 'tasklist' -and $_.FullPath.Equals($target, $comparison) }).Count -eq 0) {
                        throw 'target has no tasks owned by this TODO'
                    }
                } catch { Report $entry "invalid Breakdown: $($_.Exception.Message)" }
            }
        }
        $kinds = @($owned | ForEach-Object Kind | Sort-Object -Unique)
        if ($entry.Kind -ceq 'roadmap' -and $kinds.Count -gt 1) { Report $entry 'roadmap cannot mix roadmap and TODO children' }
        if ((Field $entry 'Status') -ceq 'completed') {
            if (@($owned | Where-Object { (Field $_ 'Status') -cne 'completed' }).Count) { Report $entry 'completed parent has unfinished children' }
            if ($entry.Kind -ceq 'roadmap' -and $owned.Count -eq 0) { Report $entry 'completed roadmap needs a declared child group' }
        }
        if ($entry.Kind -ceq 'tasklist') { continue }
        $childKind = if ($entry.Kind -ceq 'roadmap') { 'todo' } else { 'tasklist' }
        $group = @($owned | Where-Object Kind -CEQ $childKind)
        $complete = $group.Count -gt 0 -and @($group | Where-Object { (Field $_ 'Status') -cne 'completed' }).Count -eq 0
        $reportId = Field $entry 'Child report'
        if ($reportId -and $reportId -cne 'none') {
            if (-not (Is-Identifier $reportId) -or -not $reports.Add($reportId) -or $identities.ContainsKey($reportId)) { Report $entry 'invalid or duplicate child report ID' }
            if (-not $complete) { Report $entry 'child report requires a nonempty completed group' }
        } elseif ($complete) { Report $entry 'completed child group needs its consolidated report' }
    }
    foreach ($entry in @($entries | Where-Object Kind -CEQ 'history')) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $cursor = $entry.Id
        while ($corrections.ContainsKey($cursor)) {
            if (-not $seen.Add($cursor)) { Report $entry 'correction cycle'; break }
            $cursor = $corrections[$cursor]
        }
        $retired = Field $entry 'Retired report'
        if ($retired -and $reports.Contains($retired)) { Report $entry 'retired report is still active' }
    }
    foreach ($entry in $changelogs.Values) {
        $history = Resolve-Entry $entry 'History'
        if ($null -eq $history) { continue }
        if ($history.Kind -cne 'history' -or (Field $history 'Change ID') -cne (Field $entry 'Change ID')) { Report $entry 'History must identify the same change event'; continue }
        if ((Field $history 'Scope') -cne (Field $entry 'Scope') -or
            ($null -ne $history.Work -and $null -ne $entry.Work -and $history.Work.Id -cne $entry.Work.Id) -or
            ($null -ne $history.Date -and $null -ne $entry.Date -and $history.Date.UtcTicks -ne $entry.Date.UtcTicks)) {
            Report $entry 'changelog/history pair disagrees on scope, work or date'
        }
    }
    return [pscustomobject]@{ Valid = $errors.Count -eq 0; Errors = @($errors); DocumentCount = $documents.Count; EntryCount = $entries.Count }
}

Export-ModuleMember -Function 'Test-VoidAgentDocumentationTracking', 'Remove-VoidAgentMarkdownFences', 'Get-VoidAgentMarkdownAnchors'
