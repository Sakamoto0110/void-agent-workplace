#Requires -Version 7.0
[CmdletBinding()]
param([string]$InfrastructureRoot = (Join-Path $PSScriptRoot '..'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$pack = Join-Path $InfrastructureRoot 'scripts/documentation-pack.ps1'
$checker = Join-Path $InfrastructureRoot 'scripts/checkdocs.ps1'
$base = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath([IO.Path]::GetTempPath()))
$fixture = Join-Path $base ('vaw-doc-pack-' + [guid]::NewGuid().ToString('N'))
$count = 0
function Assert-PackTest([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:count++
}
function New-PackFixture([string]$Name) {
    [IO.Directory]::CreateDirectory((Join-Path $fixture $Name)).FullName
}
function Get-PackSnapshot([string]$Root) {
    $rows = foreach ($item in Get-ChildItem -LiteralPath $Root -Recurse -Force | Sort-Object FullName) {
        if ($item.PSIsContainer) { $item.FullName; continue }
        "$($item.FullName) $((Get-FileHash -LiteralPath $item.FullName).Hash) $($item.LastWriteTimeUtc.Ticks)"
    }
    $rows -join [Environment]::NewLine
}
function Assert-PackBlocked([hashtable]$Options, [string]$Reason) {
    $before = Get-PackSnapshot $Options.RepositoryPath
    $message = ''
    try { $null = & $pack @Options -Apply } catch { $message = $_.Exception.Message }
    Assert-PackTest ($message -match $Reason) "Expected '$Reason', got '$message'."
    $after = Get-PackSnapshot $Options.RepositoryPath
    Assert-PackTest ($after -ceq $before) "Failed preflight for '$Reason' modified the tree."
}
function Test-PackSelection([hashtable]$Options, [int]$Documents, [int]$Entries) {
    $config = Join-Path $Options.RepositoryPath $Options.ConfigPath
    $output = & pwsh -NoProfile -File $checker -RepositoryPath $Options.RepositoryPath -ConfigPath $config -TrackingOnly 2>&1
    Assert-PackTest ($LASTEXITCODE -eq 0 -and ($output -join ' ') -like "*$Documents tracking documents, $Entries declared entries*") "Unexpected checkdocs result: $output"
}

try {
    $project = New-PackFixture 'project'
    $preview = @(& $pack -RepositoryPath $project)
    Assert-PackTest ($preview.Count -eq 8 -and !@(Get-ChildItem -LiteralPath $project -Force).Count) 'Preview changed the empty project.'
    $standard = @('README.md','docs/ROADMAP.md','docs/TODO.md','docs/FINDINGS.md','docs/ISSUES.md',
        'docs/VALIDATION_REQUIREMENTS.md','docs/VALIDATIONS.md','docs/CHANGELOG.md')
    $first = @(& $pack -RepositoryPath $project -Apply)
    Assert-PackTest (($first.Path -join ',') -ceq ($standard -join ',') -and !($first.Action -ne 'created')) 'The default set differs.'
    Assert-PackTest (@(Get-ChildItem -LiteralPath $project -Recurse -File -Force).Count -eq 8) 'Unexpected default output.'
    $before = Get-PackSnapshot $project
    $second = @(& $pack -RepositoryPath $project -Apply)
    Assert-PackTest (!($second.Action -ne 'preserve') -and (Get-PackSnapshot $project) -ceq $before) 'Repeating the pack wrote to the project.'
    $options = @{ RepositoryPath = $project; ConfigPath = 'docs/checkdocs.json' }
    $null = & $pack @options -Apply
    Test-PackSelection $options 7 0

    # No Git metadata or member registration is needed for a workspace.
    $workspace = New-PackFixture 'workspace'
    $options = @{
        RepositoryPath = $workspace
        Scope = 'workspace'
        Paths = @{ findings = 'review/Notes (old).md'; requirements = 'Criteria.md'; history = 'archive/History.md' }
        ConfigPath = 'settings/checkdocs.json'
        IncludeHistory = $true
    }
    $preview = @(& $pack @options)
    Assert-PackTest ($preview.Count -eq 10 -and !@(Get-ChildItem -LiteralPath $workspace -Force).Count) 'Workspace preview wrote output.'
    $rows = @(& $pack @options -Apply)
    $config = Get-Content -LiteralPath (Join-Path $workspace $options.ConfigPath) -Raw | ConvertFrom-Json
    Assert-PackTest ($config.tracking.version -eq 1 -and $config.tracking.foundation -eq $true -and $config.tracking.documents.Count -eq 8) 'Wrong configuration.'
    $readme = [IO.File]::ReadAllText((Join-Path $workspace 'README.md'))
    Assert-PackTest ($readme.Contains('# Workspace guide') -and $readme.Contains('[findings](review/Notes%20%28old%29.md)')) 'Missing workspace navigation.'
    Test-PackSelection $options 8 0
    $before = Get-PackSnapshot $workspace
    $again = @(& $pack @options -Apply)
    Assert-PackTest (!($again.Action -ne 'preserve') -and (Get-PackSnapshot $workspace) -ceq $before) 'Existing configuration or documents changed.'
    # Copy each sample into the adopted segment. Verify the full set of links,
    # fields and closure relationships with the same CLI used by consumers.
    foreach ($row in $rows | Where-Object Tracking -eq 'selected') {
        $path = Join-Path $workspace $row.Path
        $text = [IO.File]::ReadAllText($path)
        $match = [regex]::Match($text, '(?ms)^```markdown\r?\n(.+?)^```\r?$')
        Assert-PackTest ($match.Success -and $match.Index -lt $text.IndexOf('<!-- vaw-tracking:1 -->')) "Missing fenced example in $($row.Path)."
        if ($row.Kind -notin 'roadmap','todo') {
            Assert-PackTest ($match.Value.Contains('**Scope:** workspace')) "Missing workspace scope in $($row.Path)."
        }
        [IO.File]::AppendAllText($path, [Environment]::NewLine + $match.Groups[1].Value)
    }
    Test-PackSelection $options 8 8

    $legacy = New-PackFixture 'legacy'
    $legacyDocs = New-PackFixture 'legacy/docs'
    $old = Join-Path $legacy 'findings.MD'
    [IO.File]::WriteAllText($old, "~~~markdown`r`n<!-- vaw-tracking:1 -->`r`n~~~`r`nRésumé", [Text.UTF8Encoding]::new($true))
    $original = (Get-FileHash -LiteralPath $old).Hash
    [IO.File]::WriteAllText((Join-Path $legacyDocs 'README.md'), 'Existing guide')
    $options = @{ RepositoryPath = $legacy; ConfigPath = 'checks.json' }
    $rows = @(& $pack @options -Apply)
    Assert-PackTest (($rows | Where-Object Kind -eq 'readme').Path -ceq 'docs/README.md' -and !(Test-Path -LiteralPath (Join-Path $legacy 'README.md'))) 'Duplicate guide.'
    Assert-PackTest (($rows | Where-Object Kind -eq 'findings').Tracking -eq 'legacy' -and (Get-FileHash -LiteralPath $old).Hash -ceq $original) 'Legacy findings changed.'
    Assert-PackTest (!(Test-Path -LiteralPath (Join-Path $legacyDocs 'FINDINGS.md'))) 'A preserved path was duplicated.'
    Test-PackSelection $options 6 0

    $collision = New-PackFixture 'collision'
    $docs = New-PackFixture 'collision/docs'
    [IO.File]::WriteAllText((Join-Path $collision 'TODO.md'), 'Original')
    [IO.File]::WriteAllText((Join-Path $docs 'TODO.md'), 'Other')
    Assert-PackBlocked @{ RepositoryPath = $collision } 'Ambiguous'
    $resolved = @(& $pack -RepositoryPath $collision -Paths @{ todo = 'TODO.md' })
    Assert-PackTest (($resolved | Where-Object Kind -eq 'todo').Path -ceq 'TODO.md') 'Explicit disambiguation failed.'
    Assert-PackBlocked @{ RepositoryPath = $collision; Paths = @{ todo = 'new.md' } } 'duplicated'

    $unsafe = New-PackFixture 'unsafe'
    [IO.File]::WriteAllText((Join-Path $unsafe 'checks.json'), '{}')
    Assert-PackBlocked @{ RepositoryPath = $unsafe; ConfigPath = 'checks.json' } 'configuration differs'
    Assert-PackBlocked @{ RepositoryPath = $unsafe; Paths = @{ findings = 'docs/ISSUES.md' } } 'Conflicting'
    Assert-PackBlocked @{ RepositoryPath = $unsafe; Paths = @{ findings = 'README.md/entry.md' } } 'Conflicting'
    Assert-PackBlocked @{ RepositoryPath = $unsafe; Paths = @{ findings = 'DOCS/entry.md' } } 'Conflicting directory casing'
    Assert-PackBlocked @{ RepositoryPath = $unsafe; Paths = @{ unknown = 'extra.md' } } 'Unknown document kind'
    foreach ($path in @('../outside.md','/outside.md','.local/notes.md','file:stream.md','nul.md','docs./notes.md','a//b.md','.git/notes.md')) {
        Assert-PackBlocked @{ RepositoryPath = $unsafe; Paths = @{ changelog = $path } } 'Unsafe'
    }
    $null = New-PackFixture 'unsafe/member/.git'
    Assert-PackBlocked @{ RepositoryPath = $unsafe; Paths = @{ issues = 'member/reports.md' } } 'nested repository'
    $null = New-PackFixture 'unsafe/docs/CHANGELOG.md'
    Assert-PackBlocked @{ RepositoryPath = $unsafe } 'regular, unlinked file'

    $outside = New-PackFixture 'outside'
    $linked = New-PackFixture 'linked'
    $link = Join-Path $linked 'docs'
    $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    $null = New-Item -ItemType $linkType -Path $link -Target $outside
    try {
        Assert-PackBlocked @{ RepositoryPath = $linked } 'Unsafe link'
        Assert-PackBlocked @{ RepositoryPath = $link } 'linked ancestor'
        Assert-PackTest (!@(Get-ChildItem -LiteralPath $outside -Force).Count) 'A linked destination was modified.'
    } finally { Remove-Item -LiteralPath $link -Force }
    $original = Join-Path $outside 'private.md'
    [IO.File]::WriteAllText($original, 'Private synthetic text')
    $null = New-Item -ItemType HardLink -Path (Join-Path $linked 'TODO.md') -Target $original
    Assert-PackBlocked @{ RepositoryPath = $linked } 'regular, unlinked file'
    Write-Output "PASS: $count documentation pack assertions"
} finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ((Split-Path $resolved -Parent) -ne $base -or (Split-Path $resolved -Leaf) -notmatch '^vaw-doc-pack-[a-f0-9]{32}$') {
        throw 'Unsafe fixture cleanup.'
    }
    if (Test-Path -LiteralPath $resolved) { Remove-Item -LiteralPath $resolved -Recurse -Force }
}
