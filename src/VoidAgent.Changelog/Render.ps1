# Only the public copy, canonical version and date can supply Markdown prose.
function Assert-PublicText([object]$Value, [int]$Limit = 380) {
    if ($Value -isnot [string] -or $Value.Length -gt $Limit -or
        ($Value -creplace '\bC#(?=\s|[.,)]|\z)','CSharp') -cnotmatch "\A(?:[\p{L}0-9]|\.NET\b)[\p{L}\p{M}0-9 ,.'’?!()+%–—-]*\z" -or
        $Value -match '\b[a-f0-9]{7,}\b|\p{L}\.[\p{L}0-9]|[0-9]\.\p{L}|--|(?:^|[ (])\.(?!NET\b)[\p{L}0-9]|[ ]$' -or
        $Value -match '\b(?:WIP|TODO|FIXME|uncommitted|untracked|(?:PR|issue|commit|build|ticket) +\d+)\b' -or
        ($Value -replace '\b(?:UTF-(?:8|16|32)|SHA-(?:256|512))\b','') -match '\b[a-z][a-z0-9]*-(?:[a-z]+-)*[a-z]*[0-9]+\b') {
        throw 'Expected reviewed public prose without links, markup or private references.'
    }
}

function Assert-NoPrivateSlugs($Text, $Source) {
    # Single words such as "export" can legitimately appear in normal prose.
    $ids = @(
        $Source.changes.id
        foreach ($record in $Source.builds) {
            $record.id
            $record.revisions.Keys
            if ($record.origin -cne 'source') {
                $record.qualification.receipt
                $record.qualification.checks.Keys
            }
        }
        if ($Source.Contains('publication') -and $Source.publication) { $Source.publication['receipt'] }
    )
    $private = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $ids) { if ($id -like '*-*') { $null = $private.Add($id) } }
    foreach ($match in [regex]::Matches($Text,'(?i)\b[a-z][a-z0-9-]*-[a-z0-9-]+\b')) {
        if ($private.Contains($match.Value)) { throw 'Expected reviewed public prose without private record IDs.' }
    }
}

function Format-PublicNotes($Copybook, $Release, $Expected, $Source) {
    Assert-PublicText $Copybook.product 72
    Assert-PublicText $Copybook.summary 480
    $groups = 'Features','Changes','Deprecations','Removals','Fixes','Security','Compatibility','Upgrading','Known limitations'
    if ($Copybook.items -isnot [array]) { throw 'Expected public items.' }
    $titles = @{}
    $texts = @{}
    $sections = @{}
    foreach ($item in $Copybook.items) {
        Assert-Id $item.id
        Assert-PublicText $item.title 80
        Assert-PublicText $item.text
        if ($item.group -isnot [string] -or $item.group -cnotin $groups -or
            $titles.ContainsKey($item.title) -or $texts.ContainsKey($item.text)) {
            throw 'Expected unique entries in known groups.'
        }
        $titles[$item.title] = $texts[$item.text] = $true
        $section = $item.group
        if ($item.Contains('theme')) {
            Assert-PublicText $item.theme 60
            $section += " · $($item.theme)"
        }
        if (!$sections.ContainsKey($item.group)) { $sections[$item.group] = [ordered]@{} }
        $topics = $sections[$item.group]
        if (!$topics.Contains($section)) { $topics[$section] = [Collections.Generic.List[object]]::new() }
        $topics[$section].Add($item)
    }
    $lines = [Collections.Generic.List[string]]::new()
    if ($null -eq $Release) {
        $lines.Add("# $($Copybook.product) · Unreleased")
        $lines.Add('')
        $lines.Add('> **Draft** · These changes are under review.')
    } else {
        $version = $Copybook.version.Substring(0, $Copybook.version.LastIndexOf('.'))
        $lines.Add("# $($Copybook.product) $version")
        $lines.Add('')
        $lines.Add("*Released $($Release.date)*")
    }
    $lines.Add('')
    $lines.Add('## Summary')
    $lines.Add('')
    $lines.Add($Copybook.summary)
    $lines.Add('')
    $lines.Add('## All changes')
    $entries = @(foreach ($group in $groups) {
        if (!$sections.ContainsKey($group)) { continue }
        foreach ($section in $sections[$group].Keys) {
            $lines.Add('')
            $lines.Add("### $section")
            $lines.Add('')
            $lines.Add('| Area | What changes for you |')
            $lines.Add('| --- | --- |')
            foreach ($item in $sections[$group][$section]) {
                if (!$Expected.ContainsKey($item.id)) { throw 'Duplicate, excluded or unknown public entry.' }
                $lines.Add("| **$($item.title)** | $($item.text) |")
                $change = $Expected[$item.id]
                $row = [ordered]@{ line = $lines.Count; title = $item.title; id = $item.id; commits = $change.commits }
                if ($change.Contains('sources')) { $row.sources = $change.sources }
                $row
                $Expected.Remove($item.id)
            }
        }
    })
    if ($Expected.Count -or !$entries.Count) { throw 'Incomplete shipped change coverage.' }
    $markdown = ($lines -join [char]10) + [char]10
    Assert-NoPrivateSlugs $markdown $Source
    [ordered]@{ markdown = $markdown; entries = $entries }
}

function Format-InternalNotes($Trace) {
    function Format-Commits($Commits) {
        ($Commits | ForEach-Object { "$($_.repo) @$($_.hash.Substring(0,12))" }) -join ', '
    }
    $lines = @(
        '# Internal changelog'
        ''
        "Version $($Trace.version) · Selected $($Trace.selected)"
        ''
        '| Public row | Effect | Commits |'
        '| --- | --- | --- |'
        foreach ($row in $Trace.entries) { "| $($row.line) | $($row.title) | $(Format-Commits $row.commits) |" }
        ''
        '## Builds'
        ''
        '| Build | State | Artifact | Qualification |'
        '| --- | --- | --- | --- |'
        foreach ($record in $Trace.builds) {
            if ($record.origin -eq 'source') { "| $($record.id) | source | — | — |"; continue }
            $checks = $record.qualification.checks
            $passed = @($checks.Values | Where-Object { $_ -ceq 'passed' }).Count
            "| $($record.id) | $($record.state) | $($record.artifact.Substring(0,12)) | $passed of $($checks.Count) passed · $($record.qualification.receipt) |"
        }
        if ($Trace.excluded.Count) {
            ''
            '## Excluded'
            ''
            '| Change | Reason | Commits |'
            '| --- | --- | --- |'
            foreach ($row in $Trace.excluded) {
                $commits = Format-Commits $row.commits
                if ($row.Contains('revertedBy')) { $commits += ' → ' + (Format-Commits @($row.revertedBy)) }
                "| $($row.id) | $($row.reason) | $commits |"
            }
        }
    )
    ($lines -join [char]10) + [char]10
}
