$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$checker = Join-Path $PSScriptRoot '../scripts/checkdocs.ps1'
$base = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../.local/documentation-pilot/fixtures'))
[IO.Directory]::CreateDirectory($base) | Out-Null
$fixture = Join-Path $base ('vaw-docs-' + [Guid]::NewGuid().ToString('N'))
if (-not ([IO.Path]::GetFullPath($fixture)).StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture path.' }
New-Item -ItemType Directory -Path $fixture | Out-Null
$script:count = 0
function Save([string]$name, [string]$value) {
    $path = Join-Path $fixture $name
    [IO.Directory]::CreateDirectory((Split-Path $path)) | Out-Null
    [IO.File]::WriteAllText($path, $value)
}
function Check([int]$expected, [string]$message, [string]$diagnostic = '') {
    $output = & pwsh -NoProfile -File $checker -RepositoryPath $fixture -ConfigPath (Join-Path $fixture 'config.json') -IncludeUntracked 2>&1
    if ($LASTEXITCODE -ne $expected -or ($diagnostic -and ($output -join "`n") -notlike "*$diagnostic*")) { throw "$message : $output" }
    $script:count++
}
try {
    & git -C $fixture init --quiet
    Save 'config.json' '{"requiredDocuments":["ROADMAP.md"],"closureDirectory":"docs/history","closureIndex":"docs/history/README.md"}'
    Save 'ROADMAP.md' "# Direction`n`n[Current guide](docs/guide.md#details)`n"
    Save 'docs/guide.md' "# Guide`n`n## Details`n"
    Save '.gitignore' "scratch/`n"
    Save 'scratch/ignored.md' '[broken](absent.md)'
    Save '.claude/worktrees/other/README.md' '[broken](absent.md)'
    Check 0 'A small project needs no TASKLIST; ignored and nested agent worktrees are outside scope'
    Save 'docs/guide.md' "# Guide`n## Wrong`n"
    Check 1 'Broken anchor must fail' 'missing anchor'
    Save 'docs/guide.md' "# Guide`n## Details`n[missing](missing.md)"
    Check 1 'Broken file link must fail' 'missing link'
    Save 'docs/guide.md' "# Guide`n## Details`n[escape](../../outside.md)"
    Check 1 'Repository escape must fail' 'leaves repository'
    Save 'docs/guide.md' "# Guide`n## Details`n[local](../.local/private.md)"
    Check 1 'Local state cannot own linked durable facts' 'local state'
    Save 'docs/guide.md' "# Guide`n**Document ID:** DUPLICATE`n## Details`n"
    Save 'docs/other.md' "# Other`n**Document ID:** DUPLICATE`n"
    Check 1 'Duplicate identity must fail' 'duplicate Document ID'
    Save 'docs/other.md' "# Other`n**Lifecycle:** historical`n## Old plan`n**Parent:** old task identity`n"
    Check 0 'Historical task prose need not obey current work syntax'
    Save 'docs/history/README.md' '# History'
    Save 'docs/history/closed.md' '# Closed'
    Check 1 'Incomplete closure must fail' 'closure missing'
    Save 'docs/history/closed.md' @'
# Closed
**Roadmap source:** ROADMAP.md
**Planning baseline:** previous commit
**Work IDs:** EXAMPLE-1
**Outcome:** Delivered
**Evidence:** Existing record
**Limitations:** Local only
## Preserved roadmap
Original direction.
## Acceptance disposition
Bounded result.
'@
    Check 1 'Closure must be discoverable' 'not discoverable'
    Save 'docs/history/README.md' '[Outcome](closed.md)'
    Check 0 'Complete closure with one owner must pass'
    Write-Output "PASS: $script:count documentation boundary assertions"
}
finally {
    if ((Split-Path $fixture -Parent) -ne $base.TrimEnd('/','\') -or (Split-Path $fixture -Leaf) -notlike 'vaw-docs-*') { throw 'Unsafe cleanup path.' }
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
