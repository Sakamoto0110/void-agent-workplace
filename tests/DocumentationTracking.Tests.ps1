param(
    [string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'),
    [string]$CheckerScript = (Join-Path $PSScriptRoot '../scripts/checkdocs.ps1')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $InfrastructureRoot 'src/VoidAgent.Documentation/VoidAgent.Documentation.psm1') -Force
$base = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$fixture = Join-Path $base ('vaw-tracking-' + [Guid]::NewGuid().ToString('N'))
$example = Join-Path $PSScriptRoot '../examples/documentation/tracking'
$destination = Join-Path $fixture 'examples/documentation/tracking'
[IO.Directory]::CreateDirectory((Split-Path $destination)) | Out-Null
Copy-Item -LiteralPath $example -Destination $destination -Recurse
$configuration = (Get-Content (Join-Path $destination 'checkdocs.json') -Raw | ConvertFrom-Json -AsHashtable).tracking
$originals = @{}
Get-ChildItem -LiteralPath $destination -File | ForEach-Object { $originals[$_.Name] = [IO.File]::ReadAllText($_.FullName) }
$script:assertions = 0
function Reset-Fixture { foreach ($name in $originals.Keys) { [IO.File]::WriteAllText((Join-Path $destination $name), $originals[$name]) } }
function Replace-Text([string]$file, [string]$old, [string]$new) {
    $path = Join-Path $destination $file
    $text = [IO.File]::ReadAllText($path)
    if (-not $text.Contains($old)) { throw "Test mutation did not match: $file / $old" }
    [IO.File]::WriteAllText($path, $text.Replace($old, $new))
}
function Check([bool]$expected, [string]$diagnostic = '') {
    $result = Test-VoidAgentDocumentationTracking -RepositoryPath $fixture -Configuration $configuration
    if ($result.Valid -ne $expected -or ($diagnostic -and ($result.Errors -join ' ') -notlike "*$diagnostic*")) {
        throw "Expected valid=$expected / $diagnostic; actual: $($result.Errors -join ' | ')"
    }
    $script:assertions++
}
try {
    & git -C $fixture init --quiet
    Check $true
    # Read-only checking preserves legacy entries and all current bytes.
    foreach ($name in $originals.Keys) {
        if ([IO.File]::ReadAllText((Join-Path $destination $name)) -cne $originals[$name]) { throw 'Validation rewrote records.' }
    }
    $script:assertions++
    $cases = @(
        @('TASKLIST-A1.2.md', '**Status:** completed', '**Status:** active', 'completed parent has unfinished children'),
        @('TODO.md', '**Child report:** REPORT-A1.2-1', '**Child report:** none', 'completed child group needs'),
        @('ROADMAP.md', '**Child report:** REPORT-A1-1', '**Child report:** REPORT-A1.2-1', 'duplicate child report'),
        @('ROADMAP.md', '**Parent:** none', '**Parent:** [A1](ROADMAP.md#a1)', 'planning cycle'),
        @('TODO.md', '**Parent:** [A1](ROADMAP.md#a1)', '**Parent:** [A0](ROADMAP.md#a0)', 'cannot mix'),
        @('TASKLIST-A1.2.md', '**Parent:** [A1.2](TODO.md#a12)', '**Parent:** [A1](ROADMAP.md#a1)', 'parent must be todo'),
        @('ROADMAP.md', '**Work ID:** A2', '**Work ID:** A1', 'duplicate identity'),
        @('HISTORY.md', '13/11/2026 12:00 -03:00', '31/11/2026 12:00 -03:00', 'Date must be'),
        @('HISTORY.md', '13/11/2026 12:00 -03:00', '13/11/2026', 'Date must be'),
        @('CHANGELOG.md', '13/11/2026 12:00 -03:00', '13/11/2026 12:01 -03:00', 'pair disagrees'),
        @('CHANGELOG.md', '**Change ID:** EVENT-A1-1', '**Change ID:** EVENT-A2-1', 'same change event'),
        @('HISTORY.md', '**Retired report:** REPORT-OLD-A2-1', '**Retired report:** REPORT-A1-1', 'retired report is still active'),
        @('FINDINGS.md', '**Status:** open', '**Status:** confirmed', 'invalid finding status'),
        @('HISTORY.md', '**Work:** [A1](ROADMAP.md#a1)', '**Work:** [A1.2](TODO.md#a12)', 'closure Work must target a roadmap'),
        @('TODO.md', 'ROADMAP.md#a1', 'ROADMAP.md#A1', 'not a selected tracking entry'),
        @('TODO.md', '**Acceptance:**', ('**Acceptance:**' + "`n**Acceptance:**"), 'duplicate field'),
        @('TODO.md', '[Tasks for A1.2](TASKLIST-A1.2.md)', 'Missing tasklist relation', 'Breakdown must be'),
        @('TODO.md', '[Tasks for A1.2](TASKLIST-A1.2.md)', '[Wrong group](TASKLIST-A1.5.md)', 'no tasks owned'),
        @('HISTORY.md', '**Retired report:** REPORT-OLD-A2-1', '**Corrects:** [Work](ROADMAP.md#a2)', 'Corrects must target a record'),
        @('HISTORY.md', '**Retired report:** REPORT-OLD-A2-1', '**Corrects:** [Self](HISTORY.md#history-002)', 'cannot target itself')
    )
    foreach ($case in $cases) {
        Reset-Fixture
        Replace-Text $case[0] $case[1] $case[2]
        Check $false $case[3]
    }
    Reset-Fixture
    Replace-Text 'HISTORY.md' '**Retired report:** REPORT-OLD-A2-1' '**Corrects:** [Original](HISTORY.md#history-001)'
    Check $true
    Replace-Text 'HISTORY.md' '**Entry kind:** closure' ("**Entry kind:** correction`n**Corrects:** [Cycle](HISTORY.md#history-002)")
    Check $false 'correction cycle'
    Reset-Fixture
    Replace-Text 'HISTORY.md' '<!-- vaw-tracking:1 -->' ("## Legacy claim`nOriginal content with its original format.`n`n<!-- vaw-tracking:1 -->")
    Replace-Text 'HISTORY.md' '**Retired report:** REPORT-OLD-A2-1' '**Corrects:** [Legacy](HISTORY.md#legacy-claim)'
    Check $false 'not a selected tracking entry'
    $configuration.legacyRecords = @(@{path='examples/documentation/tracking/HISTORY.md'; anchor='legacy-claim'; kind='history'})
    Check $true
    $configuration.Remove('legacyRecords')
    Reset-Fixture
    $shared = $originals['TASKLIST-A1.2.md'] + ($originals['TASKLIST-A1.5.md'].Split('<!-- vaw-tracking:1 -->')[1])
    [IO.File]::WriteAllText((Join-Path $destination 'TASKLIST-A1.2.md'), $shared)
    Replace-Text 'TASKLIST-A1.5.md' $originals['TASKLIST-A1.5.md'] '# Now shared'
    Replace-Text 'TODO.md' '[Tasks for A1.5](TASKLIST-A1.5.md)' '[Shared tasks](TASKLIST-A1.2.md)'
    $configuration.documents = @($configuration.documents | Where-Object path -ne 'examples/documentation/tracking/TASKLIST-A1.5.md')
    Check $true
    $configuration = (Get-Content (Join-Path $destination 'checkdocs.json') -Raw | ConvertFrom-Json -AsHashtable).tracking
    Reset-Fixture
    $ticks = ([string][char]96) * 3
    foreach ($fence in @(($ticks + "markdown`n## Example`n**Record ID:** invalid example`n[Broken](missing.md)`n" + $ticks + [char]96),
        "~~~`n## Example`n**Record ID:** invalid example`n~~~~~",
        ($ticks + [char]96 + "`n## Unclosed example`n**Record ID:** invalid example`n" + $ticks))) {
        Reset-Fixture
        [IO.File]::AppendAllText((Join-Path $destination 'FINDINGS.md'), "`n" + $fence)
        Check $true
        $output = @(& pwsh -NoProfile -File $CheckerScript -RepositoryPath $fixture -ConfigPath (Join-Path $destination 'checkdocs.json') -TrackingOnly 2>&1)
        if ($LASTEXITCODE -ne 0) { throw "Fenced example leaked into CLI validation: $output" }
        $script:assertions++
    }
    Reset-Fixture
    $excluded = Get-Content (Join-Path $destination 'checkdocs.json') -Raw | ConvertFrom-Json -AsHashtable
    $excluded.exclude = @('examples/documentation/tracking/HISTORY.md')
    $excluded | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $destination 'checkdocs.json')
    Replace-Text 'HISTORY.md' 'EVIDENCE.md#fixture' 'MISSING-EVIDENCE.md#fixture'
    $output = @(& pwsh -NoProfile -File $CheckerScript -RepositoryPath $fixture -ConfigPath (Join-Path $destination 'checkdocs.json') 2>&1)
    if ($LASTEXITCODE -ne 1 -or ($output -join ' ') -notlike '*conflicts with exclude*' -or ($output -join ' ') -notlike '*missing link*') {
        throw "Selected/excluded evidence escaped checking: $output"
    }
    $script:assertions++
    Reset-Fixture
    [IO.File]::WriteAllText((Join-Path $destination 'EVIDENCE-UPPER.MD'), $originals['EVIDENCE.md'])
    Replace-Text 'HISTORY.md' 'EVIDENCE.md#fixture' 'EVIDENCE-UPPER.MD#missing'
    $output = @(& pwsh -NoProfile -File $CheckerScript -RepositoryPath $fixture -ConfigPath (Join-Path $destination 'checkdocs.json') -TrackingOnly 2>&1)
    if ($LASTEXITCODE -ne 1 -or ($output -join ' ') -notlike '*missing anchor*') { throw 'Uppercase Markdown extension escaped anchor checks.' }
    $script:assertions++
    Reset-Fixture
    # Children can finish while the parent is still awaiting its own acceptance.
    Replace-Text 'ROADMAP.md' '**Status:** completed' '**Status:** active'
    Check $true
    # Preserved historical closure remains valid after reopening; no timestamp rewrite.
    if ([IO.File]::ReadAllText((Join-Path $destination 'HISTORY.md')) -cne $originals['HISTORY.md']) { throw 'Reopening changed history.' }
    $script:assertions++
    Reset-Fixture
    Replace-Text 'HISTORY.md' '<!-- vaw-tracking:1 -->' ''
    Check $false 'exactly one adoption marker'
    Reset-Fixture
    Replace-Text 'ROADMAP.md' '<!-- vaw-tracking:1 -->' ("## A1`nLegacy text.`n`n<!-- vaw-tracking:1 -->")
    Check $false 'not a selected tracking entry'
    Reset-Fixture
    $configuration.documents += @{ path = '../outside.md'; kind = 'history' }
    Check $false
    $configuration.documents = @($configuration.documents | Where-Object path -ne '../outside.md')
    Replace-Text 'ROADMAP.md' '<!-- vaw-tracking:1 -->' ("## Preserved legacy plan`n**Parent:** Former prose without a link`n`n<!-- vaw-tracking:1 -->")
    # Actual CLI must combine tracking relationships with normal link verification.
    $output = @(& pwsh -NoProfile -File $CheckerScript -RepositoryPath $fixture -ConfigPath (Join-Path $destination 'checkdocs.json') -IncludeUntracked 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Checker CLI failed: $output" }
    $script:assertions++
    Replace-Text 'HISTORY.md' 'EVIDENCE.md#fixture' 'EVIDENCE.md#missing'
    $output = @(& pwsh -NoProfile -File $CheckerScript -RepositoryPath $fixture -ConfigPath (Join-Path $destination 'checkdocs.json') -IncludeUntracked 2>&1)
    if ($LASTEXITCODE -ne 1 -or ($output -join ' ') -notlike '*missing anchor*') { throw 'Checker missed a broken evidence link.' }
    $script:assertions++
    Write-Output "PASS: $script:assertions tracking behavior assertions"
}
finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ((Split-Path $resolved) -ne $base -or (Split-Path $resolved -Leaf) -notlike 'vaw-tracking-*') { throw 'Unsafe fixture cleanup.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
